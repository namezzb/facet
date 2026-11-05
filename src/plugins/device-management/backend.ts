import { mkdtemp, rm, writeFile, stat, realpath, cp } from 'node:fs/promises';
import { createReadStream } from 'node:fs';
import { createHash } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join, extname } from 'node:path';
import type { DeviceTarget, InstalledApp, AppInventory, DeviceOperation } from '../../contracts/device-management.js';
import type { PlatformExec } from '../../adapters/platform/process.js';
import { findAdbBinary } from '../../adapters/platform/adb.js';
import { findHdcBinary } from '../../adapters/platform/hdc.js';
import { resolveSimctlExecutable } from '../../adapters/platform/simctl.js';
import { FacetError } from '../../contracts/errors.js';
import { parseAndroidPackageList, parseAndroidPackageVersions, parseHarmonyBundleLabels, parseHarmonyBundleDetails, plistVersion, versionFields, IOS_HOME_SCREEN_SYSTEM_APPS, parseHarmonyDisplayPowerState, parseAndroidLocked, parseAndroidKeyguardDismissible, parseAndroidForegroundPackage } from './parsers.js';

export type DeviceRun = (args: string[], timeoutMs?: number) => Promise<string>;

export async function deviceRunner(target: DeviceTarget, execute: PlatformExec): Promise<DeviceRun> {
  const binary = target.platform === 'android' ? await findAdbBinary() : target.platform === 'harmony' ? await findHdcBinary(execute) : await resolveSimctlExecutable({ execute });
  return (args, timeoutMs = 10000) => execute(binary, target.platform === 'android' ? ['-s', target.serial, ...args]
    : target.platform === 'harmony' ? ['-t', target.serial, ...args] : [args[0]!, target.serial, ...args.slice(1)], timeoutMs);
}

export function validateTarget(target: DeviceTarget, platform: DeviceTarget['platform']): void {
  if (!target || target.platform !== platform || typeof target.serial !== 'string'
    || !/^[A-Za-z0-9][A-Za-z0-9._:\-\[\]]{0,255}$/.test(target.serial)
    || ['booted', 'all'].includes(target.serial.toLowerCase())) throw new FacetError('E_DEVICE_TARGET', 'Use an explicit platform serial/UDID, never booted or all');
  if (platform === 'ios-simulator' && !/^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$/.test(target.serial)) throw new FacetError('E_DEVICE_TARGET', 'Expected a complete Simulator UDID');
}

function identifier(value: unknown, label: string): asserts value is string {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_][A-Za-z0-9._-]{0,255}$/.test(value)) throw new FacetError('E_DEVICE_ARGS', `Invalid ${label}`);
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
    case 'install': {
      if (typeof operation.path !== 'string' || operation.path.includes('\0')) throw new FacetError('E_INSTALL_PATH', 'Expected a local artifact path');
      const originalPath = await realpath(operation.path); const info = await stat(originalPath);
      const extension = extname(originalPath).toLowerCase();
      if (target.platform === 'ios-simulator') {
        if (!info.isDirectory() || extension !== '.app') throw new FacetError('E_INSTALL_ARTIFACT', 'Simulator install currently requires an unpacked .app directory');
        if (operation.sha256) throw new FacetError('E_INSTALL_ARTIFACT', 'Directory hashing is not supported; provide a verified unpacked bundle');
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

export async function listApps(target: DeviceTarget, read: DeviceRun, execute: PlatformExec, withVersion: boolean, includeSystem: boolean): Promise<AppInventory> {
  const warnings: string[] = []; let apps: InstalledApp[]; let includesSystem = includeSystem;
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
