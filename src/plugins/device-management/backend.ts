import { mkdtemp, rm, writeFile, stat, realpath, cp } from 'node:fs/promises';
import { createReadStream } from 'node:fs';
import { createHash } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join, extname } from 'node:path';
import type { DeviceTarget, InstalledApp, AppInventory, DeviceOperation } from '../../contracts/device-management.js';
import type { PlatformExec } from '../../adapters/platform/process.js';
import { FacetError } from '../../contracts/errors.js';
import { parseAndroidPackageList, parseAndroidPackageVersions, parseHarmonyBundleLabels, parseHarmonyBundleDetails, plistVersion, versionFields, IOS_HOME_SCREEN_SYSTEM_APPS, parseHarmonyDisplayPowerState, parseAndroidLocked, parseAndroidKeyguardDismissible, parseAndroidForegroundPackage } from './parsers.js';

import { deviceRunner, validateTarget, type DeviceRun } from '../../adapters/platform/target.js';
export { deviceRunner, validateTarget };

function identifier(value: unknown, label: string): asserts value is string {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_][A-Za-z0-9._-]{0,255}$/.test(value)) throw new FacetError('E_DEVICE_ARGS', `Invalid ${label}`);
}
/** Same check as the internal assertion, usable from dynamically imported modules. */
export function requireIdentifier(value: unknown, label: string): string {
  identifier(value, label);
  return value as string;
}

export interface PreparedOperation { operation: DeviceOperation; cleanup(): Promise<void> }
export async function prepareOperation(target: DeviceTarget, operation: DeviceOperation, signal: AbortSignal): Promise<PreparedOperation> {
  if (!operation || typeof operation !== 'object') throw new FacetError('E_DEVICE_ARGS', 'operation is required');
  switch (operation.kind) {
    case 'launch':
      identifier(operation.bundleId, 'bundleId');
      if (operation.activity !== undefined) {
        if (target.platform !== 'android' || !/^[A-Za-z0-9_.]+(?:\/[A-Za-z0-9_.]+)?$/.test(operation.activity)) throw new FacetError('E_DEVICE_ARGS', 'activity is an Android component');
        if (operation.activity.includes('/') && operation.activity.split('/')[0] !== operation.bundleId) throw new FacetError('E_DEVICE_ARGS', 'activity must belong to bundleId');
      }
      if (operation.abilityName !== undefined) {
        if (target.platform !== 'harmony') throw new FacetError('E_DEVICE_UNSUPPORTED', 'abilityName is Harmony-only');
        identifier(operation.abilityName, 'abilityName');
      }
      if (operation.args !== undefined && (!Array.isArray(operation.args) || operation.args.length > 64 || operation.args.some(arg => typeof arg !== 'string' || arg.includes('\0') || arg.length > 4096))) throw new FacetError('E_DEVICE_ARGS', 'Invalid launch args');
      if (target.platform !== 'ios-simulator' && operation.args?.length) throw new FacetError('E_DEVICE_UNSUPPORTED', 'argv is only supported for Simulator launch');
      break;
    case 'stop': case 'uninstall': identifier(operation.bundleId, 'bundleId'); break;
    case 'rotate':
      if (!['portrait', 'landscape'].includes(operation.orientation)) throw new FacetError('E_DEVICE_ARGS', 'Expected portrait or landscape');
      if (target.platform === 'ios-simulator') throw new FacetError('E_DEVICE_UNSUPPORTED', 'Simulator rotation requires its native device provider');
      break;
    case 'wake': case 'sleep':
      if (target.platform === 'ios-simulator') throw new FacetError('E_DEVICE_UNSUPPORTED', 'Simulator power control requires its native device provider');
      break;
    case 'reboot':
      // 重启是破坏性操作：发送后设备离线属预期结果，回执 acknowledged 不代表已重新可用。
      if (target.platform !== 'android' && target.platform !== 'harmony') throw new FacetError('E_DEVICE_UNSUPPORTED', 'Reboot requires an Android or Harmony device');
      break;
    case 'setLocation':
      if (target.platform !== 'ios-usb') throw new FacetError('E_DEVICE_UNSUPPORTED', 'Location simulation currently requires a physical iOS device');
      if (!Number.isFinite(operation.latitude) || operation.latitude < -90 || operation.latitude > 90
        || !Number.isFinite(operation.longitude) || operation.longitude < -180 || operation.longitude > 180) throw new FacetError('E_DEVICE_ARGS', 'latitude must be -90..90 and longitude -180..180');
      break;
    case 'resetLocation':
      if (target.platform !== 'ios-usb') throw new FacetError('E_DEVICE_UNSUPPORTED', 'Location reset currently requires a physical iOS device');
      break;
    case 'install': {
      if (typeof operation.path !== 'string' || operation.path.includes('\0')) throw new FacetError('E_INSTALL_PATH', 'Expected a local artifact path');
      const originalPath = await realpath(operation.path); const info = await stat(originalPath);
      const extension = extname(originalPath).toLowerCase();
      if (target.platform === 'ios-simulator') {
        if (!info.isDirectory() || extension !== '.app') throw new FacetError('E_INSTALL_ARTIFACT', 'Simulator install currently requires an unpacked .app directory');
        if (operation.sha256) throw new FacetError('E_INSTALL_ARTIFACT', 'Directory hashing is not supported; provide a verified unpacked bundle');
      } else if (target.platform === 'ios-usb') {
        if (!info.isFile() || info.size === 0 || info.size > 1024 ** 3 || extension !== '.ipa') throw new FacetError('E_INSTALL_ARTIFACT', 'Expected a non-empty .ipa of at most 1 GiB for a physical iOS device');
      } else {
        if (!info.isFile() || info.size === 0 || info.size > 1024 ** 3 || extension !== (target.platform === 'android' ? '.apk' : '.hap')) throw new FacetError('E_INSTALL_ARTIFACT', 'Expected a non-empty platform artifact of at most 1 GiB');
      }
      const directory = await mkdtemp(join(tmpdir(), 'facet-install-'));
      const cleanup = () => rm(directory, { recursive: true, force: true });
      try {
        const path = join(directory, `artifact${extension}`);
        await cp(originalPath, path, { recursive: info.isDirectory(), filter: () => { signal.throwIfAborted(); return true; } });
        if (!info.isDirectory() && operation.sha256 !== undefined) {
          if (!/^[a-fA-F0-9]{64}$/.test(operation.sha256)) throw new FacetError('E_INSTALL_HASH', 'Expected SHA-256 hex digest');
          const hash = createHash('sha256'); const input = createReadStream(path, { signal });
          for await (const chunk of input) hash.update(chunk as Buffer);
          if (hash.digest('hex') !== operation.sha256.toLowerCase()) throw new FacetError('E_INSTALL_HASH', 'Artifact SHA-256 mismatch');
        }
        signal.throwIfAborted();
        return { operation: { ...operation, path }, cleanup };
      } catch (error) { await cleanup(); throw error; }
    }
    default: throw new FacetError('E_DEVICE_UNSUPPORTED', 'Unknown operation');
  }
  return { operation: structuredClone(operation), cleanup: async () => {} };
}

// Same command sequences as the former device-management backend. No write retries or fallback writes.
export async function runOperation(target: DeviceTarget, op: DeviceOperation, read: DeviceRun, write: DeviceRun): Promise<Record<string, unknown>> {
  const android = target.platform === 'android'; const harmony = target.platform === 'harmony';
  if (op.kind === 'install') { await write(android ? ['install', '-t', '-r', op.path] : harmony ? ['install', '-r', op.path] : ['install', op.path], 120000); return {}; }
  if (op.kind === 'uninstall') { await write(['uninstall', op.bundleId]); return {}; }
  if (op.kind === 'stop') { await write(android ? ['shell', 'am', 'force-stop', op.bundleId] : harmony ? ['shell', 'aa', 'force-stop', op.bundleId] : ['terminate', op.bundleId]); return {}; }
  if (op.kind === 'launch') {
    const args = android ? op.activity ? ['shell', 'am', 'start', '-n', op.activity.includes('/') ? op.activity : `${op.bundleId}/${op.activity}`]
      : ['shell', 'monkey', '-p', op.bundleId, '-c', 'android.intent.category.LAUNCHER', '1']
      : harmony ? ['shell', 'aa', 'start', '-a', op.abilityName ?? 'EntryAbility', '-b', op.bundleId]
      : ['launch', op.bundleId, ...(op.args ?? [])];
    await write(args, 30000);
    if (android) {
      const foreground = parseAndroidForegroundPackage(await read(['shell', 'dumpsys', 'activity', 'activities']));
      return { foregroundBundleId: foreground, foregroundMatches: foreground === null ? null : foreground === op.bundleId };
    }
    return {};
  }
  if (op.kind === 'rotate') {
    if (android) await write(['shell', 'cmd', 'window', 'user-rotation', 'lock', op.orientation === 'portrait' ? '0' : '1']);
    else {
      await write(['shell', 'hidumper', '-s', 'DisplayManagerService', '-a', '-rotationlock,0']);
      await write(['shell', 'hidumper', '-s', 'DisplayManagerService', '-a', `-motion,${op.orientation === 'portrait' ? '0' : '1'}`]);
    }
    return { requestedOrientation: op.orientation };
  }
  if (op.kind === 'reboot') {
    await write(android ? ['reboot'] : ['shell', 'reboot'], 30000);
    return { dispatched: true };
  }
  if (op.kind === 'setLocation' || op.kind === 'resetLocation') throw new FacetError('E_DEVICE_UNSUPPORTED', 'Location simulation is provided by the iOS USB plugin');
  if (android) {
    await write(['shell', 'input', 'keyevent', op.kind === 'wake' ? '224' : '223']);
    if (op.kind === 'sleep') return {};
    let locked = parseAndroidLocked(await read(['shell', 'dumpsys', 'window']));
    const dismissible = locked === true ? parseAndroidKeyguardDismissible(await read(['shell', 'dumpsys', 'trust'])) : null;
    if (locked === true && dismissible === true) {
      await write(['shell', 'wm', 'dismiss-keyguard']);
      locked = parseAndroidLocked(await read(['shell', 'dumpsys', 'window']));
    }
    return { keyguardCleared: locked === null ? null : !locked, keyguardDismissible: dismissible };
  }
  const prior = parseHarmonyDisplayPowerState(await read(['shell', 'hidumper', '-s', 'DisplayPowerManagerService', '-a', 'dump']));
  if (prior === null) throw new FacetError('E_DISPLAY_STATE', 'Cannot safely toggle an unknown display power state');
  const shouldToggle = op.kind === 'wake' ? prior === 0 : prior !== 0;
  if (shouldToggle) await write(['shell', 'uitest', 'uiInput', 'keyEvent', 'Power']);
  return { previousDisplayState: prior, powerKeySent: shouldToggle };
}

// ───────────── 受控 exec（原 gateway device-exec 的 argv 校验与只读判定） ─────────────

/** argv 校验：非空、≤64 项、全字符串、不含 NUL（会截断底层 execve 的参数）。 */
export function checkExecArgv(argv: unknown): string[] {
  if (!Array.isArray(argv) || argv.length === 0) throw new FacetError('E_EXEC_BAD_ARGV', 'argv must be a non-empty array of strings');
  if (argv.length > 64) throw new FacetError('E_EXEC_BAD_ARGV', `argv has ${argv.length} entries, over the 64 limit`);
  for (const item of argv) {
    if (typeof item !== 'string') throw new FacetError('E_EXEC_BAD_ARGV', `argv entries must be strings, got ${typeof item}`);
    if (item.includes('\0')) throw new FacetError('E_EXEC_BAD_ARGV', 'argv entries must not contain NUL');
    if (item.length > 4096) throw new FacetError('E_EXEC_BAD_ARGV', 'argv entry exceeds 4096 characters');
  }
  return argv as string[];
}

/**
 * 一条 exec 是不是纯读——只读形态免 task/lease（占用者不打断别人的验证，读一行版本号无妨）。
 * 默认拒，宁可少放行也不能把改状态的命令误判成读。判据刻意窄：
 * - 只认 `shell <只读二进制>` 这一种形状；host 侧动作（install/push/pull/reboot）argv[0] 不是 shell。
 * - 任何参数含 shell 元字符就拒：`adb shell dumpsys battery` 会把后续参数拼进设备端 sh 执行，
 *   一个 `;`/`|`/`$()` 就能把只读命令拼成 `dumpsys battery; reboot`。host 侧不过 shell 不代表设备侧不过。
 * - 读写同名的二进制（pm/settings/bm）只放行列出的读子命令。
 */
const SHELL_METACHARS = /[;|&$`<>()\n\r]/;
const READ_ONLY_SHELL_BINS = new Set(['dumpsys', 'getprop', 'ls', 'cat', 'ps', 'id', 'uname', 'whoami', 'df', 'du', 'printenv', 'uptime', 'getenforce', 'stat', 'wc', 'groups']);
const READ_ONLY_SHELL_SUBCOMMANDS: Readonly<Record<string, ReadonlySet<string>>> = {
  pm: new Set(['list', 'path']),
  settings: new Set(['get']),
  bm: new Set(['dump']),
};

export function isReadOnlyDeviceExec(argv: readonly unknown[]): boolean {
  if (argv.length === 0) return false;
  for (const item of argv) {
    if (typeof item !== 'string' || SHELL_METACHARS.test(item)) return false;
  }
  if (argv[0] !== 'shell') return false;
  const bin = argv[1];
  if (typeof bin !== 'string') return false;
  if (READ_ONLY_SHELL_BINS.has(bin)) return true;
  const subcommands = READ_ONLY_SHELL_SUBCOMMANDS[bin];
  if (subcommands) {
    const sub = argv[2];
    return typeof sub === 'string' && subcommands.has(sub);
  }
  return false;
}

/** 平台工具补上设备寻址后的实际参数（不含二进制路径）；审计与排查靠它。 */
export function resolvedExecArgv(target: DeviceTarget, argv: readonly string[]): string[] {
  if (target.platform === 'android') return ['-s', target.serial, ...argv];
  if (target.platform === 'harmony') return ['-t', target.serial, ...argv];
  // Simulator 的寻址在子命令之后（simctl <subcommand> <udid> …），由 deviceRunner 组装。
  return [argv[0]!, target.serial, ...argv.slice(1)];
}

export async function listApps(target: DeviceTarget, read: DeviceRun, execute: PlatformExec, withVersion: boolean, includeSystem: boolean): Promise<AppInventory> {  const warnings: string[] = []; let apps: InstalledApp[]; let includesSystem = includeSystem;
  if (target.platform === 'android') {
    const filter = includeSystem ? [] : ['-3'];
    let output: string;
    try { output = await read(['shell', 'pm', 'list', 'packages', ...filter, '--show-versioncode']); }
    catch { output = await read(['shell', 'pm', 'list', 'packages', ...filter]); }
    const rows = parseAndroidPackageList(output);
    let versions: ReturnType<typeof parseAndroidPackageVersions> | undefined;
    if (withVersion) {
      try { versions = parseAndroidPackageVersions(await read(['shell', 'dumpsys', 'package', 'packages'])); }
      catch { warnings.push('Android versionName unavailable'); }
    }
    apps = rows.map(row => ({ bundleId: row.bundleId, name: row.bundleId, ...versionFields(versions?.get(row.bundleId)?.version, row.build ?? versions?.get(row.bundleId)?.build) }));
  } else if (target.platform === 'harmony') {
    const output = await read(['shell', 'bm', 'dump', '-a', '-l'], 20000);
    if (!output.includes('[')) throw new FacetError('E_APPS_FORMAT', 'Harmony did not return bundle labels');
    if (!Array.isArray(JSON.parse(output.slice(output.indexOf('['))))) throw new FacetError('E_APPS_FORMAT', 'Expected Harmony bundle array');
    apps = parseHarmonyBundleLabels(output);
    includesSystem = true;
    if (withVersion) {
      const detailed: InstalledApp[] = [];
      for (const app of apps) {
        identifier(app.bundleId, 'bundleId');
        const raw = await read(['shell', 'bm', 'dump', '-n', app.bundleId]);
        const details = parseHarmonyBundleDetails(`@@ ${app.bundleId}\n${raw}`).get(app.bundleId);
        if (includeSystem || details?.system !== true) detailed.push({ ...app, ...details });
      }
      apps = detailed;
      includesSystem = includeSystem || apps.some(app => app.system === undefined);
    } else warnings.push('Harmony basic list includes system bundles; use withVersion to resolve system flags');
  } else {
    const raw = await read(['listapps'], 20000); const directory = await mkdtemp(join(tmpdir(), 'facet-apps-'));
    try {
      const path = join(directory, 'apps.plist'); await writeFile(path, raw, { mode: 0o600 });
      const parsed: unknown = JSON.parse(await execute('plutil', ['-convert', 'json', '-o', '-', path], 10000));
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new FacetError('E_APPS_FORMAT', 'Simulator inventory must be a dictionary');
      apps = Object.values(parsed).flatMap((entry: unknown): InstalledApp[] => {
        if (!entry || typeof entry !== 'object') return [];
        const app = entry as Record<string, unknown>; const bundleId = app.CFBundleIdentifier;
        if (typeof bundleId !== 'string' || !bundleId) return [];
        const system = app.ApplicationType === 'System';
        if (system && !(includeSystem && IOS_HOME_SCREEN_SYSTEM_APPS.has(bundleId))) return [];
        const name = app.CFBundleDisplayName ?? app.CFBundleName;
        return [{ bundleId, name: typeof name === 'string' && name ? name : bundleId, ...versionFields(plistVersion(app, 'CFBundleShortVersionString'), plistVersion(app, 'CFBundleVersion')), ...(system ? { system: true } : {}) }];
      });
    } finally { await rm(directory, { recursive: true, force: true }); }
  }
  return { target, apps, includesSystem, versionDetailsRequested: withVersion, warnings };
}
