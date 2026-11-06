import { randomUUID } from 'node:crypto';
import { parseArgs } from 'node:util';
import { Runtime } from './runtime/host.js';
import { profile } from './profiles.js';
import { message } from './plugins/example-contracts.js';
import { resolve } from 'node:path';
import { homedir } from 'node:os';

const { values } = parseArgs({ options: {
  profile: { type: 'string', default: 'inspector' }, port: { type: 'string', default: '49191' },
  'sdk-url': { type: 'string' }, 'data-dir': { type: 'string' }, app: { type: 'string' },
  'authority-dir': { type: 'string' }, 'design-catalog': { type: 'string' },
  workspace: { type: 'string' }, 'agents-config': { type: 'string' },
  bind: { type: 'string' }, 'auth-token': { type: 'string' }, control: { type: 'boolean', default: false },
  'platform-tools': { type: 'boolean', default: false }, 'plugin-dir': { type: 'string' },
} });
const port = Number(values.port);
if (!Number.isInteger(port) || port < 0 || port > 65535) throw new Error('Invalid port');
const instanceId = randomUUID();
const shutdownToken = randomUUID();
let url: string | undefined;
let closing = false;
const stop = async () => {
  if (closing) return;
  closing = true;
  try { await runtime.stop(); }
  catch (error) { console.error(error); process.exitCode = 1; }
};
const runtime: Runtime = new Runtime(values.profile, profile(values.profile, {
  port, instanceId, shutdownToken,
  onReady: value => { url = value; },
  onStop: () => { void stop(); },
  readExample: () => runtime.service(message)?.read(),
  directory: resolve(values['data-dir'] ?? resolve(homedir(), '.facet/evidence')),
  ...(values['sdk-url'] ? { sdkUrl: values['sdk-url'] } : {}), ...(values.app ? { expectedApp: values.app } : {}),
  ...(values['authority-dir'] ? { authorityDirectory: resolve(values['authority-dir']) } : {}),
  ...(values['design-catalog'] ? { designCatalog: resolve(values['design-catalog']) } : {}),
  ...(values.workspace ? { workspaceRoot: resolve(values.workspace) } : {}),
  ...(values['agents-config'] ? { agentsConfig: resolve(values['agents-config']) } : {}),
  ...(values.bind ? { bind: values.bind } : {}), ...(values['auth-token'] ? { authToken: values['auth-token'] } : {}),
  control: values.control, platformTools: values['platform-tools'], ...(values['plugin-dir'] ? { pluginDirectory: resolve(values['plugin-dir']) } : {}),
}));
process.once('SIGINT', () => { void stop(); });
process.once('SIGTERM', () => { void stop(); });
try {
  await runtime.start();
  if (url) {
    process.send?.({ url, pid: process.pid, instanceId, shutdownToken });
    console.log(`Server: ${url}`);
  } else {
    console.log(JSON.stringify(runtime.snapshot(), null, 2));
    await stop();
  }
} catch (error) {
  console.error(error);
  await stop();
  process.exitCode = 1;
}
