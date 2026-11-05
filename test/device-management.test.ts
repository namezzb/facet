import { mkdtemp, rm, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { prepareOperation, runOperation, checkExecArgv, isReadOnlyDeviceExec, resolvedExecArgv } from '../src/plugins/device-management/backend.js';
import type { DeviceRun } from '../src/adapters/platform/target.js';
import type { DeviceTarget } from '../src/contracts/device-management.js';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { toolCatalog } from '../src/contracts/tools.js';

const roots: string[] = [];
afterEach(async () => { for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

const signal = new AbortController().signal;
const android: DeviceTarget = { platform: 'android', serial: 'emulator-5554' };
const harmony: DeviceTarget = { platform: 'harmony', serial: '127.0.0.1:5555' };
const simulator: DeviceTarget = { platform: 'ios-simulator', serial: 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE' };

/** 读取按调用顺序消费 fixture 输出；多余的读取报错。 */
function fakeRunner(reads: string[]) {
  const writes: string[][] = [];
  const queue = [...reads];
  const read: DeviceRun = async () => {
    if (!queue.length) throw new Error('unexpected extra read');
    return queue.shift()!;
  };
  const write: DeviceRun = async args => { writes.push(args); return ''; };
  return { read, write, writes };
}

it('dispatches reboot as a single destructive command per platform', async () => {
  const a = fakeRunner([]);
  await runOperation(android, { kind: 'reboot' }, a.read, a.write);
  expect(a.writes).toEqual([['reboot']]);
  const h = fakeRunner([]);
  await runOperation(harmony, { kind: 'reboot' }, h.read, h.write);
  expect(h.writes).toEqual([['shell', 'reboot']]);
  await expect(prepareOperation(simulator, { kind: 'reboot' }, signal)).rejects.toMatchObject({ code: 'E_DEVICE_UNSUPPORTED' });
});

it('keeps the wake sequence honest: keyguard check, dismiss only when dismissible, re-verify', async () => {
  // 锁着且可无凭据清除：keyevent 224 → 读 keyguard(true) → 读 trust(可清除) → dismiss → 复读 keyguard(false)。
  const locked = fakeRunner(['mDreamingLockscreen=true', 'deviceLocked=0 strongAuthRequired=0x0', 'mDreamingLockscreen=false']);
  const lockedResult = await runOperation(android, { kind: 'wake' }, locked.read, locked.write);
  expect(locked.writes).toEqual([
    ['shell', 'input', 'keyevent', '224'],
    ['shell', 'wm', 'dismiss-keyguard'],
  ]);
  expect(lockedResult).toMatchObject({ keyguardCleared: true, keyguardDismissible: true });

  // 锁着但需要凭据：发 224 后不清锁，如实回 keyguardCleared: false。
  const secured = fakeRunner(['mDreamingLockscreen=true', 'deviceLocked=1 strongAuthRequired=0x8']);
  const securedResult = await runOperation(android, { kind: 'wake' }, secured.read, secured.write);
  expect(secured.writes).toEqual([['shell', 'input', 'keyevent', '224']]);
  expect(securedResult).toMatchObject({ keyguardCleared: false, keyguardDismissible: false });

  // sleep 只发 223，不读不判。
  const asleep = fakeRunner([]);
  await runOperation(android, { kind: 'sleep' }, asleep.read, asleep.write);
  expect(asleep.writes).toEqual([['shell', 'input', 'keyevent', '223']]);
});

it('locks rotation through the platform command pair', async () => {
  const a = fakeRunner([]);
  await runOperation(android, { kind: 'rotate', orientation: 'landscape' }, a.read, a.write);
  expect(a.writes).toEqual([['shell', 'cmd', 'window', 'user-rotation', 'lock', '1']]);
  const h = fakeRunner([]);
  await runOperation(harmony, { kind: 'rotate', orientation: 'portrait' }, h.read, h.write);
  expect(h.writes).toEqual([
    ['shell', 'hidumper', '-s', 'DisplayManagerService', '-a', '-rotationlock,0'],
    ['shell', 'hidumper', '-s', 'DisplayManagerService', '-a', '-motion,0'],
  ]);
});

it('refuses to toggle an unknown Harmony display power state', async () => {
  const h = fakeRunner(['garbage without display state']);
  await expect(runOperation(harmony, { kind: 'wake' }, h.read, h.write)).rejects.toMatchObject({ code: 'E_DISPLAY_STATE' });
  expect(h.writes).toEqual([]);
});

it('gates exec on a deliberately narrow read-only judgment', () => {
  // 只读形态：shell + 只读二进制 / 列出的读子命令。
  expect(isReadOnlyDeviceExec(['shell', 'dumpsys', 'battery'])).toBe(true);
  expect(isReadOnlyDeviceExec(['shell', 'pm', 'list', 'packages', '-3'])).toBe(true);
  expect(isReadOnlyDeviceExec(['shell', 'settings', 'get', 'global', 'airplane_mode_on'])).toBe(true);
  // 元字符一律拒：host 侧不过 shell 不代表设备端 sh 不解释。
  expect(isReadOnlyDeviceExec(['shell', 'dumpsys', 'battery; reboot'])).toBe(false);
  expect(isReadOnlyDeviceExec(['shell', 'cat', 'x', '|', 'sh'])).toBe(false);
  // 读写同名二进制未列出的子命令、host 侧动作、空 argv 默认拒。
  expect(isReadOnlyDeviceExec(['shell', 'pm', 'clear', 'com.example'])).toBe(false);
  expect(isReadOnlyDeviceExec(['install', '-t', 'app.apk'])).toBe(false);
  expect(isReadOnlyDeviceExec([])).toBe(false);
  expect(isReadOnlyDeviceExec(['shell'])).toBe(false);

  // argv 校验：空/非字符串/NUL/超长拒绝。
  expect(() => checkExecArgv([])).toThrow('non-empty');
  expect(() => checkExecArgv(['ok', 1])).toThrow('strings');
  expect(() => checkExecArgv(['a\0b'])).toThrow('NUL');
  expect(() => checkExecArgv(new Array(65).fill('x'))).toThrow('64');
  expect(checkExecArgv(['shell', 'getprop', 'ro.build.version.sdk'])).toEqual(['shell', 'getprop', 'ro.build.version.sdk']);

  // 审计回显：host 补的寻址前缀按平台组装；Simulator 在子命令之后。
  expect(resolvedExecArgv(android, ['shell', 'getprop'])).toEqual(['-s', 'emulator-5554', 'shell', 'getprop']);
  expect(resolvedExecArgv(harmony, ['shell', 'bm', 'dump', '-a'])).toEqual(['-t', '127.0.0.1:5555', 'shell', 'bm', 'dump', '-a']);
  expect(resolvedExecArgv(simulator, ['listapps'])).toEqual(['listapps', simulator.serial]);
});

const usb: DeviceTarget = { platform: 'ios-usb', serial: 'AABBCCDD-0123456789ABCDEF' };

it('stages and validates .ipa artifacts for physical iOS devices', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-ipa-')); roots.push(directory);
  const ipa = join(directory, 'app.ipa');
  await writeFile(ipa, Buffer.alloc(64, 7));
  const prepared = await prepareOperation(usb, { kind: 'install', path: ipa }, signal);
  const staged = prepared.operation as { kind: 'install'; path: string };
  expect(staged.path).not.toBe(ipa);
  expect((await stat(staged.path)).isFile()).toBe(true);
  await prepared.cleanup();
  await expect(stat(staged.path)).rejects.toThrow();

  await expect(prepareOperation(usb, { kind: 'install', path: ipa, sha256: '0'.repeat(64) }, signal)).rejects.toMatchObject({ code: 'E_INSTALL_HASH' });
  const apk = join(directory, 'app.apk'); await writeFile(apk, Buffer.alloc(8));
  await expect(prepareOperation(usb, { kind: 'install', path: apk }, signal)).rejects.toMatchObject({ code: 'E_INSTALL_ARTIFACT' });
  const empty = join(directory, 'empty.ipa'); await writeFile(empty, Buffer.alloc(0));
  await expect(prepareOperation(usb, { kind: 'install', path: empty }, signal)).rejects.toMatchObject({ code: 'E_INSTALL_ARTIFACT' });
});

it('registers ios-usb management tools through the control assembly without touching a device', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-ios-usb-assembly-')); roots.push(directory);
  const authorityDirectory = await mkdtemp(join(tmpdir(), 'facet-ios-usb-auth-')); roots.push(authorityDirectory);
  const runtime = new Runtime('assembly', agentProfile({ directory, platformTools: true, control: true, authorityDirectory }));
  await runtime.start();
  expect(runtime.snapshot().plugins.every(plugin => plugin.state === 'active')).toBe(true);
  const tools = runtime.service(toolCatalog)!.list();
  const names = tools.map(tool => tool.name);
  for (const name of ['facet_ios_usb_target', 'facet_ios_usb_manage', 'facet_ios_usb_exec']) expect(names).toContain(name);
  const manage = tools.find(tool => tool.name === 'facet_ios_usb_manage');
  const schema = JSON.stringify(manage?.inputSchema);
  expect(schema).toContain('ios-usb');
  await runtime.stop();
}, 15000);
