import type { PluginServerContext } from '@getpaseo/plugin/server';
import { contribute } from './server/bridge.js';

export default function activate(server: PluginServerContext) {
  return contribute(server);
}
