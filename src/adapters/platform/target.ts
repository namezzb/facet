import type { DeviceTarget } from '../../contracts/device-management.js';
import type { PlatformExec } from './process.js';
import { findAdbBinary } from './adb.js';
import { findHdcBinary } from './hdc.js';
import { resolveSimctlExecutable } from './simctl.js';
import { FacetError } from '../../contracts/errors.js';

export type DeviceRun = (args: string[], timeoutMs?: number) => Promise<string>;

export async function deviceRunner(target: DeviceTarget, execute: PlatformExec): Promise<DeviceRun> {
  if (target.platform === 'ios-usb') throw new FacetError('E_DEVICE_UNSUPPORTED', 'Physical iOS App management is not connected yet');
  const binary = target.platform === 'android' ? await findAdbBinary() : target.platform === 'harmony' ? await findHdcBinary(execute) : await resolveSimctlExecutable({ execute });
  return (args, timeoutMs = 10000) => execute(binary, target.platform === 'android' ? ['-s', target.serial, ...args]
    : target.platform === 'harmony' ? ['-t', target.serial, ...args] : [args[0]!, target.serial, ...args.slice(1)], timeoutMs);
}

export function validateTarget(target: DeviceTarget, platform: DeviceTarget['platform']): void {
  if (!target || target.platform !== platform || typeof target.serial !== 'string'
    || !/^[A-Za-z0-9][A-Za-z0-9._:\-\[\]]{0,255}$/.test(target.serial)
    || ['booted', 'all'].includes(target.serial.toLowerCase())) throw new FacetError('E_DEVICE_TARGET', 'Use an explicit platform serial/UDID, never booted or all');
  if (platform === 'ios-usb' && !/^(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16})$/.test(target.serial)) throw new FacetError('E_DEVICE_TARGET', 'Expected a complete physical iOS UDID');
  if (platform === 'ios-simulator' && !/^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$/.test(target.serial)) throw new FacetError('E_DEVICE_TARGET', 'Expected a complete Simulator UDID');
}

