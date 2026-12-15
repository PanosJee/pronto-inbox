import { afterEach, describe, expect, it, vi } from "vitest";
import { createDiscovery } from "../server/discovery.js";

const suffix = "example.ts.net";
const port = 6789;
const local = {
  ID: "local-node",
  HostName: "Local Mac",
  DNSName: `Local.${suffix}.`,
  Online: true,
};

function peer(label: string, online = true, os = "macOS") {
  return { ID: `${label}-node`, HostName: label, DNSName: `${label}.${suffix}.`, Online: online, OS: os };
}

function status(...peers: Array<Record<string, unknown>>) {
  return JSON.stringify({
    BackendState: "Running",
    Self: local,
    CurrentTailnet: { MagicDNSSuffix: suffix },
    Peer: Object.fromEntries(peers.map((entry, i) => [`nodekey:${i}`, entry])),
  });
}

function health(label: string, changes: Record<string, unknown> = {}) {
  return Response.json({
    version: 1,
    hostId: `host-${label}`,
    hostname: label,
    tailnetDnsName: `${label}.${suffix}`,
    paseoVersion: "0.19.1",
    ok: true,
    serverTime: "2026-12-04T10:00:00.000Z",
    ...changes,
  });
}

afterEach(() => {
  vi.useRealTimers();
});

describe("tailnet discovery", () => {
  it("probes only distinct online non-mobile peers and publishes only verified bridges", async () => {
    const runStatus = vi.fn(async () => status(
      local,
      { ...local, DNSName: `another-name.${suffix}.` },
      { ...peer("laptop"), DNSName: `Laptop.${suffix.toUpperCase()}.` },
      peer("laptop"),
      peer("iphone", true, "iOS"),
      peer("android", true, "android"),
      peer("appletv", true, "tvOS"),
      peer("sleeping", false),
      { ...peer("shared"), DNSName: "shared.other.ts.net." },
      { ...peer("nested"), DNSName: `nested.another.${suffix}.` },
      { ...peer("suffix-only"), DNSName: `${suffix}.` },
      { ...peer("empty"), DNSName: `empty..${suffix}.` },
      { ...peer("illegal"), DNSName: `illegal_foo.${suffix}.` },
      { ...peer("illegal"), DNSName: `-illegal.${suffix}.` },
      { ...peer("illegal"), DNSName: `${"a".repeat(64)}.${suffix}.` },
      { ...peer("illegal"), DNSName: `evil.org/anything.${suffix}.` },
    ));
    const fetcher = vi.fn<typeof fetch>().mockResolvedValue(health("laptop"));
    const onChange = vi.fn();
    const discovery = createDiscovery({ port, runStatus, fetcher, onChange });

    await discovery.refresh();

    expect(fetcher.mock.calls.map(([url]) => url)).toEqual([`https://laptop.${suffix}:${port}/v1/health`]);
    const { self, peers } = discovery.snapshot();
    expect(self).toEqual({ hostname: "Local Mac", dnsName: `local.${suffix}`, online: true, nodeId: "local-node" });
    expect(peers).toEqual([
      {
        hostId: "host-laptop", hostname: "laptop", dnsName: `laptop.${suffix}`,
        baseUrl: `https://laptop.${suffix}:${port}`, online: true, bridgeReachable: true,
        paseoVersion: "0.19.1", lastSeenAt: expect.any(String),
        waitingCount: 0, runningCount: 0, reviewCount: 0,
      },
    ]);
    expect(onChange.mock.calls).toEqual(peers.map((host) => [host]));
  });

  it("retains a verified identity when a peer goes offline and clears stale status on command failure", async () => {
    vi.useFakeTimers();
    const runStatus = vi.fn<() => Promise<string>>()
      .mockResolvedValueOnce(status(peer("mac")))
      .mockResolvedValueOnce(status(peer("mac", false)))
      .mockRejectedValueOnce(new Error("tailscale unavailable"));
    const fetcher = vi.fn<typeof fetch>().mockResolvedValueOnce(health("mac"));
    const onChange = vi.fn();
    const discovery = createDiscovery({ port, runStatus, fetcher, onChange });
    await discovery.refresh();
    const lastSeenAt = discovery.snapshot().peers[0]?.lastSeenAt;
    await vi.advanceTimersByTimeAsync(15_000);
    await discovery.refresh();
    expect(fetcher).toHaveBeenCalledTimes(1);
    expect(discovery.snapshot().peers).toMatchObject([
      { hostId: "host-mac", online: false, bridgeReachable: false, paseoVersion: "0.19.1", lastSeenAt },
    ]);
    expect(onChange).toHaveBeenLastCalledWith(expect.objectContaining({ hostId: "host-mac", online: false }));

    await vi.advanceTimersByTimeAsync(15_000);
    await discovery.refresh();
    expect(discovery.snapshot().peers).toEqual([]);
    // A failed scan marks peers stale but must keep the verified local identity:
    // the bridge's HTTP authority depends on it and must keep serving tailnet requests.
    // The retained self keeps its last observed online state; only peers go stale.
    expect(discovery.snapshot().self).toEqual({
      hostname: "Local Mac", dnsName: `local.${suffix}`, online: true, nodeId: "local-node",
    });
  });

  it("reports no peers when the local node's name disagrees with the declared tailnet", async () => {
    const runStatus = async () => status(peer("mac")).replace(
      `"MagicDNSSuffix":"${suffix}"`, '"MagicDNSSuffix":"other.ts.net"',
    );
    const fetcher = vi.fn<typeof fetch>();
    const discovery = createDiscovery({ port, runStatus, fetcher });

    await discovery.refresh();

    expect(discovery.snapshot()).toEqual({ peers: [] });
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("prohibits redirects and does not report a redirect response as a bridge", async () => {
    const fetcher = vi.fn<typeof fetch>().mockResolvedValue(Response.redirect("https://other.invalid/private"));
    const discovery = createDiscovery({ port, runStatus: async () => status(peer("mac")), fetcher });
    await discovery.refresh();

    expect(fetcher.mock.calls).toEqual([
      [`https://mac.${suffix}:${port}/v1/health`, { redirect: "error", signal: expect.any(AbortSignal) }],
    ]);
    expect(discovery.snapshot().peers).toEqual([]);
  });

  it.each<[string, () => Response]>([
    ["a different DNS identity", () => health("different")],
    ["an invalid host ID", () => health("mac", { hostId: "not/a/host-id" })],
    ["an oversized health body", () => health("mac", { hostname: "a".repeat(10_000) })],
  ])("rejects %s without publishing an unverified host", async (_, response) => {
    const discovery = createDiscovery({
      port, runStatus: async () => status(peer("mac")), fetcher: async () => response(),
    });
    await discovery.refresh();

    expect(discovery.snapshot().peers).toEqual([]);
  });

  it("keeps a capped number of probes in flight and aborts their deadlines", async () => {
    vi.useFakeTimers();
    const signals: AbortSignal[] = [];
    const fetcher = vi.fn<typeof fetch>(async (_url, init) => {
      if (init?.signal) signals.push(init.signal);
      // Deliberately never settles: the service deadline must not depend on the adapter.
      return await new Promise<Response>(() => {});
    });
    const peers = Array.from({ length: 6 }, (_, index) => peer(`dev${index}`));
    const discovery = createDiscovery({ port, runStatus: async () => status(...peers), fetcher, probeTimeoutMs: 500 });
    const pending = discovery.refresh();
    await vi.advanceTimersByTimeAsync(0);
    expect(fetcher).toHaveBeenCalledTimes(4);
    expect(signals.every((signal) => !signal.aborted)).toBe(true);
    await vi.advanceTimersByTimeAsync(500);
    expect(fetcher).toHaveBeenCalledTimes(6);
    expect(signals.map((signal) => signal.aborted)).toEqual([true, true, true, true, false, false]);
    await vi.advanceTimersByTimeAsync(500);
    await pending;

    expect(signals.every((signal) => signal.aborted)).toBe(true);
    expect(discovery.snapshot().peers).toEqual([]);
  });

  it("shares background and manual refreshes, caches results, and aborts an in-flight status on stop", async () => {
    vi.useFakeTimers();
    let statusSignal: AbortSignal | undefined;
    let finishStatus!: (json: string) => void;
    const delayedStatus = new Promise<string>((resolve) => { finishStatus = resolve; });
    const runStatus = vi.fn(async (signal: AbortSignal) => {
      statusSignal = signal;
      return await delayedStatus;
    }).mockResolvedValueOnce(status(peer("cached", true)));
    const fetcher = vi.fn<typeof fetch>().mockResolvedValueOnce(health("cached"));
    const onChange = vi.fn();
    const discovery = createDiscovery({ port, runStatus, fetcher, onChange });
    discovery.start();
    discovery.start();
    const pending = discovery.refresh();
    expect(discovery.refresh()).toBe(pending);
    await pending;
    expect(discovery.snapshot().peers).toMatchObject([{ hostname: "cached" }]);
    await vi.advanceTimersByTimeAsync(14_999);
    await discovery.refresh();
    expect(runStatus).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(1);
    expect(runStatus).toHaveBeenCalledTimes(2);
    const secondRefresh = discovery.refresh();

    discovery.stop();
    expect(statusSignal?.aborted).toBe(true);
    finishStatus(status(peer("late")));
    await secondRefresh;
    await vi.advanceTimersByTimeAsync(30_000);
    expect(discovery.snapshot()).toEqual({ peers: [] });
    expect(runStatus).toHaveBeenCalledTimes(2);
    expect(fetcher).toHaveBeenCalledTimes(1);
    expect(onChange).toHaveBeenCalledTimes(1);
    expect(vi.getTimerCount()).toBe(0);
  });

  it("aborts stalled health reads and suppresses publication on stop", async () => {
    vi.useFakeTimers();
    const cancel = vi.fn();
    const fetcher = vi.fn<typeof fetch>().mockResolvedValue(new Response(new ReadableStream({ cancel })));
    const onChange = vi.fn();
    const discovery = createDiscovery({ port, runStatus: async () => status(peer("stalled")), fetcher, onChange });
    discovery.start();
    const pending = discovery.refresh();
    await vi.advanceTimersByTimeAsync(0);
    expect(fetcher).toHaveBeenCalledTimes(1);

    discovery.stop();
    await pending;

    expect(cancel).toHaveBeenCalledTimes(1);
    expect(onChange).not.toHaveBeenCalled();
    expect(discovery.snapshot()).toEqual({ peers: [] });
    expect(vi.getTimerCount()).toBe(0);
  });
});
