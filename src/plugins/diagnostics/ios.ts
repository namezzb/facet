import { createHash } from 'node:crypto';
import { mkdtemp, rm, lstat, readdir, readFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, basename } from 'node:path';
import { authority } from '../../contracts/authority.js';
import { iosDiagnostics } from '../../contracts/diagnostics.js';
import { platformAuthorityTarget } from '../../contracts/device-management.js';
import { FacetError } from '../../contracts/errors.js';
import { platformDiscovery } from '../../contracts/platform.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

/** Original go-ios ps / crash commands, separated from App management and optional on every profile. */
export function iosDiagnosticsPlugin(enableControl = false): PluginDefinition {
  return { id: 'builtin.diagnostics-ios-usb', title: 'iOS 真机诊断', description: '进程/崩溃列表与带目标租约的报告读取。', provides: [iosDiagnostics], requires: [platformDiscovery['ios-usb'], ...(enableControl ? [authority] : [])],
    load: async () => {
      const [{ PlatformProcesses }, { findGoIosBinary, tunnelArguments }, { validateTarget }] = await Promise.all([
        import('../../adapters/platform/process.js'), import('../../adapters/platform/go-ios.js'), import('../../adapters/platform/target.js'),
      ]);
      return { activate(ctx) {
        const processes = new PlatformProcesses(ctx.signal); const pending = new Set<Promise<unknown>>();
        const discovery = ctx.use(platformDiscovery['ios-usb']); const gate = enableControl ? ctx.use(authority) : undefined;
        ctx.effect('iOS diagnostic operations', () => async () => { await Promise.allSettled([...pending]); await processes.drain(); });
        const track = <T>(work: Promise<T>) => { pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work; };
        const scope = (timeout = 30000, caller?: AbortSignal) => {
          if (!Number.isInteger(timeout) || timeout < 1 || timeout > 120000) throw new FacetError('E_DIAGNOSTIC_TIMEOUT', 'timeoutMs must be 1..120000');
          const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeout), ...(caller ? [caller] : [])]); signal.throwIfAborted(); return signal;
        };
        const list = (target: Parameters<import('../../contracts/diagnostics.js').IosDiagnostics['processes']>[0], kind: 'processes' | 'crashes', options: import('../../contracts/diagnostics.js').IosDiagnosticOptions = {}) => {
          validateTarget(target, 'ios-usb'); const selected = structuredClone(target); const signal = scope(options.timeoutMs, options.signal);
          const tunnel = tunnelArguments(options.tunnelInfoPort);
          return track((async () => {
            const raw = await processes.executor(signal)(await findGoIosBinary(), [...(kind === 'processes' ? ['ps'] : ['crash', 'ls']), `--udid=${selected.serial}`, ...tunnel], 30000);
            signal.throwIfAborted();
            let rows: unknown[] | null = null;
            try { const parsed: unknown = JSON.parse(raw); if (Array.isArray(parsed)) rows = parsed; } catch { /* Preserve unknown native output instead of reporting no processes/crashes. */ }
            return { target: selected, observedAt: new Date().toISOString(), rows, ...(rows === null ? { raw } : {}) };
          })());
        };
        ctx.provide(iosDiagnostics, {
          target(target) { validateTarget(target, 'ios-usb'); return { target: structuredClone(target), authorityTarget: platformAuthorityTarget(target), scope: 'platform-serial' }; },
          processes: (target, options) => list(target, 'processes', options),
          crashes: (target, options) => list(target, 'crashes', options),
          readCrash(input, options = {}) {
            const request = structuredClone(input); validateTarget(request.target, 'ios-usb');
            if (!gate) throw new FacetError('E_CONTROL_DISABLED', 'Report content requires the authority/control profile');
            if (typeof request.name !== 'string' || !/^[A-Za-z0-9._][A-Za-z0-9._/\- ]{0,255}$/.test(request.name) || request.name.split('/').some(p => p === '' || p === '.' || p === '..')) throw new FacetError('E_CRASH_NAME', 'Expected a literal relative crash-report path without traversal or wildcard');
            if (pending.size >= 4) throw new FacetError('E_DIAGNOSTIC_BUSY', 'At most four diagnostic operations');
            const signal = scope(options.timeoutMs, options.signal); const tunnel = tunnelArguments(options.tunnelInfoPort);
            return track((async () => {
              let result: Awaited<ReturnType<import('../../contracts/diagnostics.js').IosDiagnostics['readCrash']>> | undefined;
              try {
                await gate.guard(request.task, request.lease, async current => {
                  if (current.deviceId !== platformAuthorityTarget(request.target)) throw new FacetError('E_DEVICE_LEASE_TARGET', 'Crash-report lease belongs to another target');
                  const remaining = current.expiresAt - Date.now();
                  if (remaining <= 0) throw new FacetError('E_FENCE_STALE', 'Lease expired');
                  const active = AbortSignal.any([signal, AbortSignal.timeout(Math.ceil(remaining))]);
                  if (!(await discovery.inventory({ signal: active })).devices.some(d => d.serial === request.target.serial)) throw new FacetError('E_DEVICE_UNAVAILABLE', 'Target is not present');
                  const directory = await mkdtemp(join(tmpdir(), 'facet-crash-'));
                  try {
                    const destination = join(directory, 'report');
                    await processes.executor(active)(await findGoIosBinary(), ['crash', 'cp', request.name, destination, `--udid=${request.target.serial}`, ...tunnel], 30000);
                    active.throwIfAborted();
                    const candidates: string[] = []; const queue = [destination]; let visited = 0;
                    for (const path of queue) {
                      active.throwIfAborted();
                      if (++visited > 64) throw new FacetError('E_CRASH_OUTPUT', 'Unexpected multi-file crash output');
                      const info = await lstat(path);
                      if (info.isSymbolicLink()) throw new FacetError('E_CRASH_OUTPUT', 'Crash output must not contain symlinks');
                      if (info.isDirectory()) for (const name of await readdir(path)) queue.push(join(path, name));
                      else if (info.isFile() && info.size <= 8 * 1024 * 1024) candidates.push(path);
                      else throw new FacetError('E_CRASH_SIZE', 'Report is not a regular file of at most 8 MiB');
                    }
                    if (candidates.length !== 1) throw new FacetError('E_CRASH_OUTPUT', 'Expected exactly one crash report');
                    const bytes = await readFile(candidates[0]!, { signal: active });
                    if (bytes.byteLength > 8 * 1024 * 1024) throw new FacetError('E_CRASH_SIZE', 'Report exceeds 8 MiB response budget');
                    result = { name: basename(request.name), bytes, sha256: createHash('sha256').update(bytes).digest('hex'), observedAt: new Date().toISOString() };
                  } finally {
                    try { await rm(directory, { recursive: true, force: true }); }
                    catch (error) { if (result) result.warnings = [`Temporary report cleanup: ${String(error)}`]; else throw error; }
                  }
                });
              } catch (error) { if (result) result.warnings = [...(result.warnings ?? []), `Authority bookkeeping: ${String(error)}`]; else throw error; }
              return result!;
            })());
          },
        });
      } };
    },
  };
}
