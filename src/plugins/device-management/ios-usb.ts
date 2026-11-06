import { authority } from '../../contracts/authority.js';
import { deviceManagement, platformAuthorityTarget, type DeviceExecReceipt, type DeviceOperationReceipt } from '../../contracts/device-management.js';
import { platformDiscovery } from '../../contracts/platform.js';
import type { ReadOptions } from '../../contracts/sdk.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

/** go-ios 通道的 iOS 真机 App 管理：launch/kill/uninstall/install(.ipa)；App 列表与旧实现同样未提供。 */
export function iosUsbDeviceManagementPlugin(enableControl = false): PluginDefinition {
  return {
    id: 'builtin.device-management-ios-usb', title: 'iOS 真机 App 管理',
    description: 'go-ios launch/kill/uninstall 与 .ipa 安装；写入受租约保护，失败不重试。',
    provides: [deviceManagement['ios-usb']], requires: [platformDiscovery['ios-usb'], ...(enableControl ? [authority] : [])],
    load: async () => {
      const [{ PlatformProcesses }, { findGoIosBinary }, { validateTarget, prepareOperation, checkExecArgv, requireIdentifier }] = await Promise.all([
        import('../../adapters/platform/process.js'), import('../../adapters/platform/go-ios.js'), import('./backend.js'),
      ]);
      return { activate(ctx) {
        const processes = new PlatformProcesses(ctx.signal); const pending = new Set<Promise<unknown>>();
        const discovery = ctx.use(platformDiscovery['ios-usb']); const control = enableControl ? ctx.use(authority) : undefined;
        ctx.effect('iOS USB device commands and staged artifacts', () => async () => { await processes.drain(); await Promise.allSettled([...pending]); });
        const track = <T>(work: Promise<T>): Promise<T> => { pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work; };
        ctx.provide(deviceManagement['ios-usb'], {
          target(target) {
            validateTarget(target, 'ios-usb');
            return { target: structuredClone(target), authorityTarget: platformAuthorityTarget(target), scope: 'platform-serial' };
          },
          apps() {
            // 与原实现同范围：真机 App 清单从未实现（Simulator 走 simctl）。如实拒绝，不返回空列表。
            throw new FacetError('E_DEVICE_UNSUPPORTED', 'Physical iOS app inventory is not implemented; use launch/stop/uninstall/install');
          },
          perform(request, options: ReadOptions = {}) {
            validateTarget(request.target, 'ios-usb'); const selected = structuredClone(request);
            if (pending.size >= 4) throw new FacetError('E_DEVICE_BUSY', 'At most four App/management operations may run per platform plugin');
            return track((async (): Promise<DeviceOperationReceipt> => {
              const startedAt = new Date().toISOString(); const steps: DeviceOperationReceipt['steps'] = [];
              let issued = false; let receipt: DeviceOperationReceipt | undefined; let staged: Awaited<ReturnType<typeof prepareOperation>> | undefined;
              const finish = (state: DeviceOperationReceipt['state'], fields: Partial<DeviceOperationReceipt> = {}): DeviceOperationReceipt => ({ state, target: selected.target, startedAt, completedAt: new Date().toISOString(), steps, ...fields });
              try {
                if (!control) throw new FacetError('E_CONTROL_DISABLED', 'Load the authority/control profile before device writes');
                const timeout = options.timeoutMs ?? 120000;
                if (!Number.isInteger(timeout) || timeout < 1 || timeout > 120000) throw new FacetError('E_DEVICE_TIMEOUT', 'timeoutMs must be 1..120000');
                const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeout), ...(options.signal ? [options.signal] : [])]);
                signal.throwIfAborted();
                const dispatchArgs = (): string[] => {
                  const op = selected.operation;
                  switch (op.kind) {
                    case 'launch': return ['launch', requireIdentifier(op.bundleId, 'bundleId')];
                    case 'stop': return ['kill', requireIdentifier(op.bundleId, 'bundleId')];
                    case 'uninstall': return ['uninstall', requireIdentifier(op.bundleId, 'bundleId')];
                    case 'install': return ['install', `--path=${op.path}`];
                    case 'setLocation': return ['setlocation', `--lat=${op.latitude}`, `--lon=${op.longitude}`];
                    case 'resetLocation': return ['resetlocation'];
                    default: throw new FacetError('E_DEVICE_UNSUPPORTED', 'Physical iOS power/rotation/reboot is not part of the go-ios App channel');
                  }
                };
                staged = await prepareOperation(selected.target, selected.operation, signal);
                const args = dispatchArgs();
                await control.guard(selected.task, selected.lease, async current => {
                  if (current.deviceId !== platformAuthorityTarget(selected.target)) throw new FacetError('E_DEVICE_LEASE_TARGET', 'Lease belongs to a different platform target');
                  const remainingLease = current.expiresAt - Date.now();
                  if (remainingLease <= 0) throw new FacetError('E_FENCE_STALE', 'Lease expired before dispatch');
                  const dispatchSignal = AbortSignal.any([signal, AbortSignal.timeout(Math.ceil(remainingLease))]);
                  const inventory = await discovery.inventory({ signal: dispatchSignal });
                  if (!inventory.devices.some(row => row.serial === selected.target.serial)) throw new FacetError('E_DEVICE_UNAVAILABLE', 'Target is not present over USB');
                  issued = true;
                  const output = await processes.executor(dispatchSignal)(await findGoIosBinary(), [...args, `--udid=${selected.target.serial}`], Math.min(timeout, 120000));
                  steps.push({ operation: selected.operation.kind, output: output.trim().slice(0, 4096) });
                });
                receipt = finish('acknowledged');
                return receipt;
              } catch (error) {
                const e = error as { code?: string; name?: string; message?: string; details?: { stderr?: unknown } };
                if (receipt) {
                  receipt.warnings = [`Authority bookkeeping: ${e.message ?? String(error)}`];
                  return receipt;
                }
                // go-ios 原样输出等于什么都没说：主干常是 deviceprocesscontrolservice 域码，
                // 最常见成因是企业证书未信任（修复路径在设备上）。措辞保持「疑似」，不是结论。
                const launchHint = selected.operation.kind === 'launch'
                  ? ' 疑似设备未信任该 App 的签名证书：设置 → 通用 → VPN 与设备管理；也可能是其它拒绝原因，先看设备屏幕。'
                  : '';
                receipt = finish(issued ? 'unknown' : 'not-dispatched', {
                  error: { code: e.code ?? (e.name === 'AbortError' ? 'E_CANCELLED' : e.name === 'TimeoutError' ? 'E_TIMEOUT' : 'E_DEVICE_OPERATION'), message: `${e.message ?? String(error)}${launchHint}`.slice(0, 8192) },
                });
                return receipt;
              } finally {
                try { await staged?.cleanup(); }
                catch (error) {
                  const warning = `Staged artifact cleanup failed: ${String(error)}`;
                  if (receipt) receipt.warnings = [...(receipt.warnings ?? []), warning];
                  ctx.log(warning);
                }
              }
            })());
          },
          exec(request, options: ReadOptions = {}) {
            validateTarget(request.target, 'ios-usb');
            const argv = checkExecArgv(request.argv);
            // go-ios 没有 shell 形态，exec 一律按写入对待：必须走使用权门。
            if (pending.size >= 4) throw new FacetError('E_DEVICE_BUSY', 'At most four App/management operations may run per platform plugin');
            return track((async (): Promise<DeviceExecReceipt> => {
              const startedAt = new Date().toISOString();
              const resolvedArgv = [...argv, `--udid=${request.target.serial}`];
              let issued = false;
              const finish = (fields: Omit<DeviceExecReceipt, 'target' | 'resolvedArgv' | 'startedAt' | 'completedAt'>): DeviceExecReceipt => ({
                target: structuredClone(request.target), resolvedArgv, startedAt, completedAt: new Date().toISOString(), ...fields,
              });
              try {
                if (!control) throw new FacetError('E_CONTROL_DISABLED', 'Load the authority/control profile before device writes');
                if (!request.task || !request.lease) throw new FacetError('E_DEVICE_LEASE_REQUIRED', 'go-ios exec requires task and lease');
                const timeout = request.timeoutMs ?? options.timeoutMs ?? 30000;
                if (!Number.isInteger(timeout) || timeout < 1000 || timeout > 120000) throw new FacetError('E_DEVICE_TIMEOUT', 'exec timeoutMs must be 1000..120000');
                const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeout), ...(options.signal ? [options.signal] : [])]);
                signal.throwIfAborted();
                await control.guard(request.task, request.lease, async current => {
                  if (current.deviceId !== platformAuthorityTarget(request.target)) throw new FacetError('E_DEVICE_LEASE_TARGET', 'Lease belongs to a different platform target');
                  if (current.expiresAt - Date.now() <= 0) throw new FacetError('E_FENCE_STALE', 'Lease expired before dispatch');
                });
                const inventory = await discovery.inventory({ signal });
                if (!inventory.devices.some(row => row.serial === request.target.serial)) throw new FacetError('E_DEVICE_UNAVAILABLE', 'Target is not present over USB');
                issued = true;
                const stdout = await processes.executor(signal)(await findGoIosBinary(), resolvedArgv, timeout);
                return finish({ state: 'acknowledged', exitCode: 0, stdout: stdout.slice(0, 4 * 1024 * 1024) });
              } catch (error) {
                const e = error as { code?: string; message?: string; details?: { exitCode?: unknown; stderr?: unknown } };
                const exitCode = e.details?.exitCode;
                if (typeof exitCode === 'number' && Number.isFinite(exitCode)) {
                  return finish({ state: 'acknowledged', exitCode, stdout: '', ...(typeof e.details?.stderr === 'string' ? { stderr: (e.details.stderr as string).slice(0, 4096) } : {}) });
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
