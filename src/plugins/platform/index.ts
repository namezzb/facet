import { platformDiscovery, type PlatformKind, type PlatformDevice, type PlatformDoctor } from '../../contracts/platform.js';
import type { ReadOptions } from '../../contracts/sdk.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

/** Three independently selectable providers; activation does not spawn daemons or poll devices. */
export function platformPlugin(platform: PlatformKind): PluginDefinition {
  return {
    id: `builtin.platform-${platform}`, title: `${platform} 设备发现`, description: '按次查询平台清单和工具诊断；不抢占设备，不自动修复 daemon。',
    provides: [platformDiscovery[platform]], requires: [],
    load: async () => {
      const [{ PlatformProcesses }, adb, hdc, simctl, goios] = await Promise.all([
        import('../../adapters/platform/process.js'), import('../../adapters/platform/adb.js'), import('../../adapters/platform/hdc.js'), import('../../adapters/platform/simctl.js'),
        import('../../adapters/platform/go-ios.js'),
      ]);
      return { activate(ctx) {
        const processes = new PlatformProcesses(ctx.signal);
        ctx.effect('platform child processes', () => () => processes.drain());
        const operation = (options: ReadOptions = {}) => {
          const timeout = options.timeoutMs ?? 15000;
          if (!Number.isInteger(timeout) || timeout < 1 || timeout > 120000) throw new FacetError('E_PLATFORM_TIMEOUT', 'timeoutMs must be 1..120000');
          const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeout), ...(options.signal ? [options.signal] : [])]);
          signal.throwIfAborted();
          return { signal, execute: processes.executor(signal) };
        };
        ctx.provide(platformDiscovery[platform], {
          async inventory(options) {
            const { execute, signal } = operation(options);
            let devices: PlatformDevice[];
            try {
              if (platform === 'android') {
                devices = (await adb.listAdbDevices(await adb.findAdbBinary(), execute)).map(device => ({
                  id: `android:${device.serial}`, serial: device.serial, state: device.state === 'device' ? 'online' : device.state,
                  ...(device.model ? { name: device.model } : {}), metadata: { ...device },
                }));
              } else if (platform === 'harmony') {
                devices = (await hdc.listHdcDevices(await hdc.findHdcBinary(execute), execute)).map(device => ({
                  id: `harmony:${device.serial}`, serial: device.serial,
                  // list targets establishes presence, not authorization or channel health.
                  state: 'unknown', metadata: { listed: true },
                }));
              } else if (platform === 'ios-usb') {
                devices = goios.parseGoIosDeviceList(await execute(await goios.findGoIosBinary(), ['list'], 10000)).map(serial => ({ id: `ios-usb:${serial}`, serial, state: 'unknown', metadata: { listed: true, pairingProbed: false } }));
              } else {
                const source = new simctl.SimctlInventorySource({ execute });
                devices = (await source.listBooted()).map(device => ({
                  id: `ios-simulator:${device.udid}`, serial: device.udid, state: 'online', name: device.name, metadata: { ...device },
                }));
              }
            } catch (error) {
              signal.throwIfAborted();
              throw error;
            }
            signal.throwIfAborted();
            return { platform, observedAt: new Date().toISOString(), devices, sdkProbed: false };
          },
          async doctor(options): Promise<PlatformDoctor> {
            const { execute, signal } = operation(options);
            try {
              const executable = platform === 'android' ? await adb.findAdbBinary()
                : platform === 'harmony' ? await hdc.findHdcBinary(execute)
                : platform === 'ios-usb' ? await goios.findGoIosBinary()
                : await simctl.resolveSimctlExecutable({ execute });
              const version = await execute(executable, platform === 'android' ? ['version'] : platform === 'harmony' ? ['-v'] : platform === 'ios-usb' ? ['--help'] : ['help'], 5000);
              signal.throwIfAborted();
              return { platform, state: 'available', executable, version: version.trim().slice(0, 1024) };
            } catch (error) {
              signal.throwIfAborted();
              const e = error as { code?: string; message?: string };
              return { platform, state: 'unavailable', error: { code: e.code ?? 'E_PLATFORM_UNAVAILABLE', message: e.message ?? String(error) } };
            }
          },
        });
      } };
    },
  };
}
