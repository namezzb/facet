import { authority } from '../../contracts/authority.js';
import { deviceManagement, platformAuthorityTarget, type DeviceExecReceipt, type DeviceOperationReceipt, type ManagedPlatformKind } from '../../contracts/device-management.js';
import { platformDiscovery } from '../../contracts/platform.js';
import type { ReadOptions } from '../../contracts/sdk.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function deviceManagementPlugin(platform: ManagedPlatformKind, enableControl = false): PluginDefinition {
  return {
    id: `builtin.device-management-${platform}`, title: `${platform} App 与设备管理`,
    description: '迁移平台 App/设备命令；写入受租约保护，失败不重试。',
    provides: [deviceManagement[platform]], requires: [platformDiscovery[platform], ...(enableControl ? [authority] : [])],
    load: async () => {
      const [{ PlatformProcesses }, backend] = await Promise.all([import('../../adapters/platform/process.js'), import('./backend.js')]);
      return { activate(ctx) {
        const processes = new PlatformProcesses(ctx.signal); const pending = new Set<Promise<unknown>>();
        const discovery = ctx.use(platformDiscovery[platform]); const control = enableControl ? ctx.use(authority) : undefined;
        ctx.effect('device commands and staged artifacts', () => async () => { await processes.drain(); await Promise.allSettled([...pending]); });
        const track = <T>(work: Promise<T>): Promise<T> => {
          pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work;
        };
        const operationSignal = (options: ReadOptions = {}) => {
          const timeout = options.timeoutMs ?? 120000;
          if (!Number.isInteger(timeout) || timeout < 1 || timeout > 120000) throw new FacetError('E_DEVICE_TIMEOUT', 'timeoutMs must be 1..120000');
          const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeout), ...(options.signal ? [options.signal] : [])]);
          signal.throwIfAborted(); return signal;
        };
        ctx.provide(deviceManagement[platform], {
          target(target) {
            backend.validateTarget(target, platform);
            return { target: structuredClone(target), authorityTarget: platformAuthorityTarget(target), scope: 'platform-serial' };
          },
          apps(target, options = {}) {
            backend.validateTarget(target, platform); const selected = structuredClone(target); const signal = operationSignal(options);
            return track((async () => {
              const execute = processes.executor(signal); const read = await backend.deviceRunner(selected, execute);
              const result = await backend.listApps(selected, read, execute, options.withVersion ?? false, options.includeSystem ?? false);
              signal.throwIfAborted(); return result;
            })());
          },
          perform(request, options = {}) {
            backend.validateTarget(request.target, platform); const selected = structuredClone(request);
            if (pending.size >= 4) throw new FacetError('E_DEVICE_BUSY', 'At most four App/management operations may run per platform plugin');
            return track((async (): Promise<DeviceOperationReceipt> => {
              const startedAt = new Date().toISOString(); const steps: DeviceOperationReceipt['steps'] = [];
              let issued = false; let receipt: DeviceOperationReceipt | undefined; let prepared: Awaited<ReturnType<typeof backend.prepareOperation>> | undefined;
              const finish = (state: DeviceOperationReceipt['state'], fields: Partial<DeviceOperationReceipt> = {}): DeviceOperationReceipt => ({ state, target: selected.target, startedAt, completedAt: new Date().toISOString(), steps, ...fields });
              try {
                if (!control) throw new FacetError('E_CONTROL_DISABLED', 'Load the authority/control profile before device writes');
                const signal = operationSignal(options);
                await control.guard(selected.task, selected.lease, async current => {
                  if (current.deviceId !== platformAuthorityTarget(selected.target)) throw new FacetError('E_DEVICE_LEASE_TARGET', 'Lease belongs to a different platform target');
                  const remainingLease = current.expiresAt - Date.now();
                  if (remainingLease <= 0) throw new FacetError('E_FENCE_STALE', 'Lease expired before dispatch');
                  const dispatchSignal = AbortSignal.any([signal, AbortSignal.timeout(Math.ceil(remainingLease))]);
                  const inventory = await discovery.inventory({ signal: dispatchSignal });
                  const device = inventory.devices.find(row => row.serial === selected.target.serial);
                  if (!device || (device.state !== 'online' && !(platform === 'harmony' && device.state === 'unknown'))) throw new FacetError('E_DEVICE_UNAVAILABLE', 'Target is absent, offline or unauthorized');
                  const read = await backend.deviceRunner(selected.target, processes.executor(dispatchSignal));
                  if (platform === 'harmony' && (await read(['shell', 'echo', 'facet_probe'])).trim() !== 'facet_probe') throw new FacetError('E_DEVICE_CHANNEL', 'Harmony shell authorization/health is not proven');
                  prepared = await backend.prepareOperation(selected.target, selected.operation, dispatchSignal);
                  const operation = prepared.operation;
                  const write: typeof read = async (args, timeoutMs) => {
                    dispatchSignal.throwIfAborted();
                    if (Date.now() >= current.expiresAt) throw new FacetError('E_FENCE_STALE', 'Lease expired before a device command');
                    issued = true;
                    const output = await read(args, timeoutMs);
                    if (/(?:^|\n)\s*(?:Error:|Failure\b|\[Fail\]|error:)/i.test(output)) throw new FacetError('E_DEVICE_COMMAND_REJECTED', output.trim().slice(0, 4096));
                    steps.push({ operation: operation.kind, output: output.trim().slice(0, 4096) });
                    return output;
                  };
                  const observations = await backend.runOperation(selected.target, operation, read, write);
                  dispatchSignal.throwIfAborted();
                  receipt = finish('acknowledged', { observations });
                });
                return receipt!;
              } catch (error) {
                const e = error as { code?: string; name?: string; message?: string };
                if (receipt) {
                  receipt.warnings = [`Authority bookkeeping: ${e.message ?? String(error)}`];
                  return receipt;
                }
                receipt = finish(issued ? 'unknown' : 'not-dispatched', { error: { code: e.code ?? (e.name === 'AbortError' ? 'E_CANCELLED' : e.name === 'TimeoutError' ? 'E_TIMEOUT' : 'E_DEVICE_OPERATION'), message: e.message ?? String(error) } });
                return receipt;
              } finally {
                try { await prepared?.cleanup(); }
                catch (error) {
                  const warning = `Staged artifact cleanup failed: ${String(error)}`;
                  if (receipt) receipt.warnings = [...(receipt.warnings ?? []), warning];
                  ctx.log(warning);
                }
              }
            })());
          },
          exec(request, options = {}) {
            backend.validateTarget(request.target, platform);
            const argv = backend.checkExecArgv(request.argv);
            const readOnly = backend.isReadOnlyDeviceExec(argv);
            if (pending.size >= 4) throw new FacetError('E_DEVICE_BUSY', 'At most four App/management operations may run per platform plugin');
            return track((async (): Promise<DeviceExecReceipt> => {
              const startedAt = new Date().toISOString();
              const resolvedArgv = backend.resolvedExecArgv(request.target, argv);
              let issued = false;
              const finish = (fields: Omit<DeviceExecReceipt, 'target' | 'resolvedArgv' | 'startedAt' | 'completedAt'>): DeviceExecReceipt => ({
                target: structuredClone(request.target), resolvedArgv, startedAt, completedAt: new Date().toISOString(), ...fields,
              });
              try {
                const timeout = request.timeoutMs ?? options.timeoutMs ?? 30000;
                if (!Number.isInteger(timeout) || timeout < 1000 || timeout > 120000) throw new FacetError('E_DEVICE_TIMEOUT', 'exec timeoutMs must be 1000..120000');
                const signal = operationSignal({ ...options, timeoutMs: timeout });
                if (!readOnly) {
                  // 非只读按写入对待：与 perform 同一使用权门，包括可见性探针与租约到期检查。
                  if (!control) throw new FacetError('E_CONTROL_DISABLED', 'Load the authority/control profile before device writes');
                  if (!request.task || !request.lease) throw new FacetError('E_DEVICE_LEASE_REQUIRED', 'Non read-only exec requires task and lease');
                  await control.guard(request.task, request.lease, async current => {
                    if (current.deviceId !== platformAuthorityTarget(request.target)) throw new FacetError('E_DEVICE_LEASE_TARGET', 'Lease belongs to a different platform target');
                    if (current.expiresAt - Date.now() <= 0) throw new FacetError('E_FENCE_STALE', 'Lease expired before dispatch');
                  });
                  const inventory = await discovery.inventory({ signal });
                  const device = inventory.devices.find(row => row.serial === request.target.serial);
                  if (!device || (device.state !== 'online' && !(platform === 'harmony' && device.state === 'unknown'))) throw new FacetError('E_DEVICE_UNAVAILABLE', 'Target is absent, offline or unauthorized');
                }
                const read = await backend.deviceRunner(request.target, processes.executor(signal));
                if (platform === 'harmony') {
                  const probe = await read(['shell', 'echo', 'facet_probe']);
                  if (probe.trim() !== 'facet_probe') throw new FacetError('E_DEVICE_CHANNEL', 'Harmony shell authorization/health is not proven');
                }
                issued = true;
                const stdout = await read(argv, timeout);
                return finish({ state: 'acknowledged', exitCode: 0, stdout: stdout.slice(0, 4 * 1024 * 1024) });
              } catch (error) {
                const e = error as { code?: string; message?: string; details?: { exitCode?: unknown; stderr?: unknown } };
                // 非 0 退出是设备侧事实（pm list 找不到包也非 0），不是调用失败。
                const exitCode = e.details?.exitCode;
                if (typeof exitCode === 'number' && Number.isFinite(exitCode)) {
                  return finish({
                    state: 'acknowledged', exitCode, stdout: '',
                    ...(typeof e.details?.stderr === 'string' ? { stderr: (e.details.stderr as string).slice(0, 4096) } : {}),
                  });
                }
                return finish({ state: issued ? 'unknown' : 'not-dispatched', exitCode: 0, stdout: '', error: { code: e.code ?? 'E_DEVICE_EXEC', message: e.message ?? String(error) } });
              }
            })());
          },
        });
      } };
    },
  };
}
