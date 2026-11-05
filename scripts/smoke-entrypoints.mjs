import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { resolve } from 'node:path';
import { parseArgs, promisify } from 'node:util';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';

const { values } = parseArgs({ options: { url: { type: 'string' }, app: { type: 'string' } } });
if (!values.url || !values.app) throw new Error('Pass --url SDK_URL --app EXPECTED_APP_ID');
await mkdir('.run', { recursive: true });
const directory = await mkdtemp(resolve('.run/entrypoints-'));
const cliPath = resolve('dist/cli.js');
const run = promisify(execFile);
const cli = async (...args) => {
  const { stdout, stderr } = await run(process.execPath, [cliPath, ...args, '--data-dir', directory], { timeout: 15000, maxBuffer: 4 * 1024 * 1024 });
  assert.equal(stderr, ''); return JSON.parse(stdout);
};
let client;
try {
  const capture = await cli('capture', '--sdk-url', values.url, '--app', values.app);
  assert.equal(capture.ok, true); assert.ok(capture.data.nodes > 0); assert.equal(capture.data.assets.length, 1);
  const offlineTools = await cli('tools'); assert.ok(!offlineTools.some(t => t.name === 'facet_capture'));
  const offline = await cli('call', 'facet_query', '--input', JSON.stringify({ id: capture.data.id, selector: { op: 'all' } }));
  assert.equal(offline.data.total, capture.data.nodes);
  const transport = new StdioClientTransport({ command: process.execPath, args: [cliPath, 'mcp', '--data-dir', directory], stderr: 'pipe' });
  let stderr = ''; transport.stderr.on('data', b => { stderr += b; });
  client = new Client({ name: 'facet-smoke', version: '1.0.0' });
  await client.connect(transport);
  const listed = await client.listTools();
  assert.deepEqual(listed.tools.map(t => t.name), offlineTools.map(t => t.name));
  const response = await client.callTool({ name: 'facet_query', arguments: { id: capture.data.id, selector: { op: 'all' } } });
  assert.equal(response.structuredContent.ok, true);
  assert.equal(response.structuredContent.data.total, capture.data.nodes);
  assert.equal((await client.callTool({ name: 'facet_query', arguments: { bad: true } })).isError, true);
  const pid = transport.pid; await client.close(); client = undefined;
  assert.throws(() => process.kill(pid, 0)); assert.equal(stderr, '');
  console.log(JSON.stringify({ result: 'PASS', nodes: capture.data.nodes, offlineTools: listed.tools.length, checks: ['real-cli-capture', 'clean-exit', 'offline-cli-query', 'mcp-initialize', 'same-catalog', 'mcp-query', 'schema-error', 'stdio-cleanup'] }));
} finally { await client?.close(); await rm(directory, { recursive: true, force: true }); }
