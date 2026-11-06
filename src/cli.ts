#!/usr/bin/env node
import { parseArgs } from 'node:util';
import { resolve } from 'node:path';
import { homedir } from 'node:os';
import { Runtime } from './runtime/host.js';
import { agentProfile } from './profiles.js';
import { commandLine } from './plugins/cli/index.js';
import { remoteClientPlugin } from './plugins/remote-client/index.js';
import { mcpPlugin, remoteMcpPlugin } from './plugins/mcp/index.js';

const abort = new AbortController();
let runtime: Runtime | undefined;
let stopping: Promise<void> | undefined;
const stop = () => stopping ??= runtime?.stop() ?? Promise.resolve();
const interrupt = () => { abort.abort(); process.exitCode = 130; void stop().catch(error => console.error(String(error))); };
process.once('SIGINT', interrupt); process.once('SIGTERM', interrupt);
try {
  const { values, positionals } = parseArgs({ allowPositionals: true, options: {
    'sdk-url': { type: 'string' }, app: { type: 'string' }, 'data-dir': { type: 'string' },
    input: { type: 'string', default: '{}' }, timeout: { type: 'string', default: '30000' },
    pretty: { type: 'boolean', default: false }, help: { type: 'boolean', short: 'h' },
    control: { type: 'boolean', default: false }, 'authority-dir': { type: 'string' },
    'platform-tools': { type: 'boolean', default: false }, 'design-catalog': { type: 'string' }, 'plugin-dir': { type: 'string' },
    workspace: { type: 'string' }, 'agents-config': { type: 'string' },
    'remote-url': { type: 'string' }, 'remote-token': { type: 'string' },
  } });
  const command = positionals[0] ?? 'help';
  const output = (data: unknown) => process.stdout.write(`${JSON.stringify(data, null, values.pretty ? 2 : undefined)}\n`);
  if (values.help || command === 'help') {
    console.log(`Facet — plugin-based device tools
  facet tools                          List active tool schemas
  facet status                         Runtime diagnostics
  facet capture --sdk-url ws://…        Capture tree + screenshot into evidence
  facet call TOOL --input '{…}'         Call the same tool used by MCP
  facet mcp [--sdk-url ws://…]          MCP stdio server
Options: --data-dir DIR  --app EXPECTED_APP  --timeout MS  --pretty
         --control (task/lease tools without SDK)  --authority-dir DIR
         --platform-tools (on-demand ADB/HDC/Simulator inventory and doctor)
         --design-catalog DIR (external design token catalog files)
         --plugin-dir DIR (external plugin registry; default ~/.facet/plugins)
         --workspace DIR (workspace files/diff and ACP Agent sessions)
         --agents-config FILE (default ~/.facet/agents.json)
         --remote-url URL --remote-token TOKEN (remote device-host tools; MCP supported)
Without opt-in flags, only offline evidence/query/runtime plugins load.
Evidence defaults to ~/.facet/evidence. Tools report platform limits explicitly.`);
  } else {
    if (!['tools', 'status', 'capture', 'call', 'mcp'].includes(command) || positionals.length > (command === 'call' ? 2 : 1)) throw new Error('Unknown command or extra arguments; use facet --help');
    if (command === 'call' && !positionals[1]) throw new Error('call requires a tool name');
    const timeoutMs = Number(values.timeout);
    if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new Error('--timeout must be 1..120000');
    const definitions = values['remote-url']
      ? [remoteClientPlugin(values['remote-url'], values['remote-token'])]
      : agentProfile({
        directory: resolve(values['data-dir'] ?? resolve(homedir(), '.facet/evidence')),
        ...(values['sdk-url'] ? { sdkUrl: values['sdk-url'] } : {}), ...(values.app ? { expectedApp: values.app } : {}),
        control: values.control, ...(values['authority-dir'] ? { authorityDirectory: resolve(values['authority-dir']) } : {}),
        platformTools: values['platform-tools'],
        ...(values['design-catalog'] ? { designCatalog: resolve(values['design-catalog']) } : {}),
        ...(values['plugin-dir'] ? { pluginDirectory: resolve(values['plugin-dir']) } : {}),
        ...(values.workspace ? { workspaceRoot: resolve(values.workspace) } : {}),
        ...(values['agents-config'] ? { agentsConfig: resolve(values['agents-config']) } : {}),
      });
    if (command === 'mcp') definitions.push((values['remote-url'] ? remoteMcpPlugin : mcpPlugin)({ onClose: () => { void stop().catch(error => console.error(String(error))); } }));
    runtime = new Runtime(values['remote-url'] ? 'remote-client' : values['sdk-url'] ? 'local-agent' : 'offline-agent', definitions);
    await runtime.start();
    abort.signal.throwIfAborted();
    if (command !== 'mcp') {
      const cli = runtime.service(commandLine)!;
      if (command === 'tools') output(await cli.tools());
      else {
        const input: unknown = JSON.parse(values.input);
        if (!input || typeof input !== 'object' || Array.isArray(input)) throw new Error('--input must be a JSON object');
        const result = await cli.call(command === 'call' ? positionals[1]! : `facet_${command}`, input as Record<string, unknown>, { timeoutMs, signal: abort.signal });
        output(result); if (!result.ok) process.exitCode = 1;
      }
      await stop();
    }
  }
} catch (error) {
  const e = error as { code?: string; message?: string };
  process.stderr.write(`${JSON.stringify({ ok: false, error: { code: e.code ?? 'E_CLI', message: e.message ?? String(error) } })}\n`);
  process.exitCode = 1; await stop().catch(cleanup => console.error(String(cleanup)));
}
