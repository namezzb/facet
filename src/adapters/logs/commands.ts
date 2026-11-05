import type { LogCaptureRequest } from '../../contracts/logs.js';
import type { PlatformExec } from '../platform/process.js';
import { findAdbBinary } from '../platform/adb.js';
import { findHdcBinary } from '../platform/hdc.js';
import { findGoIosBinary, tunnelArguments } from '../platform/go-ios.js';
import { FacetError } from '../../contracts/errors.js';
import { parseAndroidPackageUid } from './android-parser.js';
import { parseHarmonyPid } from './harmony-parser.js';
import { parseIosAppExecutable } from './ios-parser.js';

export async function logCommand(request: LogCaptureRequest, execute: PlatformExec) {
  const { target, bundleId } = request;
  if (typeof bundleId !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,254}$/.test(bundleId)) throw new FacetError('E_LOG_APP', 'Expected an explicit App bundle/package ID');
  if (target.platform !== 'ios-usb' && request.tunnelInfoPort !== undefined) throw new FacetError('E_LOG_ARGS', 'tunnelInfoPort is iOS-only');
  if (target.platform === 'android') {
    const file = await findAdbBinary(); const base = ['-s', target.serial];
    const uid = parseAndroidPackageUid(await execute(file, [...base, 'shell', 'pm', 'list', 'packages', '-U', bundleId], 10000), bundleId);
    if (uid === null) throw new FacetError('E_LOG_APP', 'Package UID not found');
    const api = Number((await execute(file, [...base, 'shell', 'getprop', 'ro.build.version.sdk'], 5000)).trim());
    let filter: string;
    if (Number.isSafeInteger(api) && api >= 31) filter = `--uid=${uid}`;
    else {
      const pids = (await execute(file, [...base, 'shell', 'pidof', bundleId], 5000)).trim().split(/\s+/).map(Number);
      if (pids.length !== 1 || !Number.isSafeInteger(pids[0]) || pids[0]! <= 0) throw new FacetError('E_LOG_PID', 'PID fallback requires exactly one running App process');
      filter = `--pid=${pids[0]}`;
    }
    return { file, args: [...base, 'logcat', '-v', 'epoch', '-T', '1', filter], backend: 'logcat' as const, effectiveFilter: filter,
      warnings: ['Starts with at most one buffered line; initial attachment is not atomic with App launch.', ...(filter.startsWith('--uid') ? ['UID filtering may include Apps that share the same UID.'] : ['PID filter does not follow App restart.'])] };
  }
  if (target.platform === 'harmony') {
    const file = await findHdcBinary(execute); const base = ['-t', target.serial];
    const raw = (await execute(file, [...base, 'shell', 'pidof', bundleId], 5000)).trim();
    const pid = /^\d+$/.test(raw) ? Number(raw) : parseHarmonyPid(raw);
    if (!pid || !Number.isSafeInteger(pid) || pid <= 0) throw new FacetError('E_LOG_PID', 'Harmony logs require one observable running PID');
    return { file, args: [...base, 'shell', 'hilog', '-P', String(pid)], backend: 'hilog' as const, effectiveFilter: `pid=${pid}`,
      warnings: ['PID filter does not follow App restart.', 'HiLog has no year/timezone in this format; host year/timezone are inferred.', 'History uses the tool default; this is not an exact start-time boundary.'] };
  }
  if (target.platform !== 'ios-usb') throw new FacetError('E_LOG_UNSUPPORTED', 'This provider requires Android, Harmony or physical iOS');
  const file = await findGoIosBinary(); const base = [`--udid=${target.serial}`, ...tunnelArguments(request.tunnelInfoPort)];
  const executable = parseIosAppExecutable(await execute(file, ['apps', ...base], 10000), bundleId);
  if (!executable) throw new FacetError('E_LOG_APP', 'Cannot resolve CFBundleExecutable for the selected App');
  return { file, args: ['ostrace', ...base, `--process=${executable}`, '--nojson'], backend: 'ostrace' as const, effectiveFilter: `process=${executable}`,
    warnings: ['No App restart supervisor; process-name filtering does not prove unique bundle ownership.', 'Existing device pairing/tunnel prerequisites must already be ready.'] };
}
