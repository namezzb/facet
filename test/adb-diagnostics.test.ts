import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { ADB_STARTUP_LOG_TAIL_BYTES, collectAdbServerAckDiagnostics, createAdbServerDiagnosticsDeps, parseAdbServerStartupLogPath, parseLsofListeners, type AdbServerDiagnosticsDeps } from '../src/adapters/platform/adb-server-diagnostics.js';

const roots: string[] = [];
afterEach(async () => { for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

const ACK_FAILURE = [
  'adb server didn\'t ACK',
  '* failed to start daemon',
  'Full server startup log: /var/folders/8d/xyz/T/adb.502.log',
  'error: could not install *smartsocket* listener',
].join('\n');

it('extracts the self-reported startup log path from adb failure text', () => {
  expect(parseAdbServerStartupLogPath(ACK_FAILURE)).toBe('/var/folders/8d/xyz/T/adb.502.log');
  expect(parseAdbServerStartupLogPath('adb: no devices found')).toBeNull();
  expect(parseAdbServerStartupLogPath('Full server startup log:')).toBeNull();
});

it('parses lsof listeners and drops non-process rows', () => {
  expect(parseLsofListeners(['COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME',
    'adb 1234 user 7u IPv6 0x1 0t0 TCP localhost:5037 (LISTEN)',
    'com.docke 567 user 9u IPv4 0x2 0t0 TCP *:5037 (LISTEN)',
    'garbage line without pid'].join('\n'))).toEqual(['adb(1234)', 'com.docke(567)']);
  expect(parseLsofListeners('')).toEqual([]);
});

it('collects evidence at failure time and never throws when every probe fails', async () => {
  const deps: AdbServerDiagnosticsDeps = {
    readLogTail: async () => 'cannot bind 5037: address already in use\nserver killed by signal',
    listPortHolders: async () => ['adb(4321)'],
    clientVersion: async () => 'Android Debug Bridge version 1.0.41',
  };
  const evidence = await collectAdbServerAckDiagnostics(ACK_FAILURE, deps);
  expect(evidence).toMatchObject({
    startupLogPath: '/var/folders/8d/xyz/T/adb.502.log',
    startupLogTail: 'cannot bind 5037: address already in use\nserver killed by signal',
    portHolders: ['adb(4321)'],
    clientVersion: 'Android Debug Bridge version 1.0.41',
  });

  // 全部取证依赖失败：仍然返回结构化结果，只缺项。
  const broken: AdbServerDiagnosticsDeps = {
    readLogTail: async () => { throw new Error('ENOENT'); },
    listPortHolders: async () => { throw new Error('lsof not installed'); },
    clientVersion: async () => { throw new Error('adb missing'); },
  };
  const degraded = await collectAdbServerAckDiagnostics(ACK_FAILURE, broken);
  expect(degraded).toMatchObject({ startupLogTail: null, startupLogError: 'ENOENT', portHolders: [], clientVersion: null });

  // 没自报路径：与读不到是两回事。
  const noPath = await collectAdbServerAckDiagnostics('adb server didn\'t ACK', broken);
  expect(noPath.startupLogError).toBe('adb did not report a server startup log path');

  // 空日志文件本身是线索：server 连一行都没写出来就死了。
  const empty = await collectAdbServerAckDiagnostics(ACK_FAILURE, { ...broken, readLogTail: async () => '' });
  expect(empty.startupLogTail).toBe('(empty)');
});

it('reads a bounded tail of the startup log', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-adb-diag-')); roots.push(directory);
  const log = join(directory, 'adb.log');
  const filler = 'x'.repeat(ADB_STARTUP_LOG_TAIL_BYTES);
  await writeFile(log, `${filler}tail-line-should-survive`);
  const execute = async () => { throw new Error('unused in this test'); };
  const { readLogTail } = createAdbServerDiagnosticsDeps('/usr/bin/adb', execute as never);
  const tail = await readLogTail(log, ADB_STARTUP_LOG_TAIL_BYTES);
  expect(tail.length).toBe(ADB_STARTUP_LOG_TAIL_BYTES);
  expect(tail.endsWith('tail-line-should-survive')).toBe(true);
});
