import { defineRpc, defineSettings } from '@getpaseo/plugin';
import { z } from 'zod';

const port = z.int().min(1).max(65535);
export const bridgeSettings = defineSettings({
  id: 'bridge', scope: 'host', version: 1,
  schema: z.strictObject({
    bindPort: port.default(6789),
    tailscaleServePort: port.default(6789),
    apnsWorkerUrl: z.url({ protocol: /^https$/ }).optional(),
    userPushSecret: z.string().min(1).optional(),
    apnsEnvironment: z.enum(['production', 'sandbox']).default('production'),
    staleAfterSeconds: z.int().positive().default(120),
    allowedTailnetLogins: z.array(z.string().trim().min(1)).optional(),
    enableTern: z.boolean().default(true),
    includeTernShells: z.boolean().default(false),
    enableAiSummary: z.boolean().default(false),
    localSummaryUrl: z.url({ protocol: /^https?$/ }).optional(),
    localSummaryModel: z.string().trim().min(1).optional(),
  }),
});

export const attachBridge = defineRpc({
  name: 'bridge.attach', input: z.strictObject({}), output: z.strictObject({ ok: z.literal(true) }),
});
