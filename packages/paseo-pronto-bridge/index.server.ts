import type { PluginServerContext } from '@getpaseo/plugin/server';
import { contribute } from './server/bridge.js';
import { createPushDispatcher } from './server/push-dispatcher.js';

export default function activate(server: PluginServerContext) {
  return contribute(server, { createPushDispatcher });
}
