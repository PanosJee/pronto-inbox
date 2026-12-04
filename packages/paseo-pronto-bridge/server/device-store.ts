import { randomUUID } from 'node:crypto';
import { mkdir, open, readFile, rename, rm } from 'node:fs/promises';
import { dirname } from 'node:path';
import { z } from 'zod';
import { deviceRegistration, type DeviceRegistration } from '../shared/wire.js';

const storedDevices = z.array(deviceRegistration);

export function createDeviceStore(file: string) {
  let pending: Promise<unknown> = Promise.resolve();
  return {
    register(payload: DeviceRegistration): Promise<DeviceRegistration> {
      const commit = pending.then(async () => {
        const devices = await readFile(file, 'utf8').then<DeviceRegistration[], DeviceRegistration[]>(
          (contents) => storedDevices.parse(JSON.parse(contents)),
          (error: NodeJS.ErrnoException) => {
            if (error.code !== 'ENOENT') throw error;
            return [];
          },
        );
        const index = devices.findIndex((device) => device.deviceId === payload.deviceId);
        const old = devices[index];
        // Token updates are partial; never retain tokens across a bundle or APNs environment switch.
        const device = old?.bundleId === payload.bundleId && old.environment === payload.environment
          ? { ...old, ...payload, activityTokens: payload.activityTokens === undefined
              ? old.activityTokens : { ...old.activityTokens, ...payload.activityTokens } }
          : payload;
        if (index < 0) devices.push(device);
        else devices[index] = device;
        await mkdir(dirname(file), { recursive: true, mode: 0o700 });
        const temporary = `${file}.${randomUUID()}.tmp`;
        const handle = await open(temporary, 'wx', 0o600);
        try {
          try {
            await handle.writeFile(JSON.stringify(devices));
            await handle.sync();
          } finally {
            await handle.close();
          }
          await rename(temporary, file);
        } finally {
          await rm(temporary, { force: true });
        }
        return device;
      });
      pending = commit.catch(() => undefined);
      return commit;
    },
    drain: () => pending,
  };
}
