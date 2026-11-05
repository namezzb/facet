import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

/**
 * P25 依赖准备：聚合本机工具就绪探针。逐项只读（版本命令不启动 daemon、不触碰设备），
 * 结果只说明「本机装没装、能不能跑」，不证明设备或 SDK 就绪。单项失败降级为
 * available:false + error，不让整份报告失败。
 */
export function dependenciesToolsPlugin(): PluginDefinition {
  return {
    id: 'builtin.tools-dependencies', title: '依赖就绪工具', description: '聚合检查本机工具（node/adb/hdc/simctl/go-ios/ffmpeg）；只读探针。',
    provides: [], requires: [toolCatalog],
    load: async () => {
      const [{ PlatformProcesses }, adb, hdc, simctl, goios, media] = await Promise.all([
        import('../../adapters/platform/process.js'), import('../../adapters/platform/adb.js'),
        import('../../adapters/platform/hdc.js'), import('../../adapters/platform/simctl.js'),
        import('../../adapters/platform/go-ios.js'), import('../../adapters/media/video-package.js'),
      ]);
      return { activate(ctx) {
        const processes = new PlatformProcesses(ctx.signal);
        ctx.effect('dependency probes', () => () => processes.drain());
        const probe = async (
          capability: string,
          requiredFor: readonly string[],
          locate: () => Promise<string>,
          versionArgs: readonly string[],
        ): Promise<Record<string, unknown>> => {
          const base = { capability, requiredFor };
          try {
            const executable = await locate();
            const output = await processes.executor(ctx.signal)(executable, [...versionArgs], 8000);
            const version = output.split('\n')[0]?.trim().slice(0, 256) ?? '';
            return { ...base, available: true, executable, ...(version ? { version } : {}) };
          } catch (error) {
            const e = error as { code?: string; message?: string };
            return { ...base, available: false, error: e.message ?? String(error) };
          }
        };
        ctx.use(toolCatalog).register([{
          name: 'facet_dependencies',
          description: '聚合检查本机工具就绪：node/adb/hdc/simctl/go-ios/ffmpeg 与各自支撑的 Facet 能力。逐项只读（版本命令不启动 daemon、不触碰设备）；单项失败降级为 available:false。工具就绪不等于设备或 SDK 就绪。',
          inputSchema: { type: 'object', properties: {}, additionalProperties: false },
          annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
          run: async () => {
            const execute = processes.executor(ctx.signal);
            return [
              { capability: 'node', requiredFor: ['runtime'], available: true, executable: process.execPath, version: process.versions.node },
              await probe('adb', ['Android 清单/doctor/App 管理/日志/文件/exec'], () => adb.findAdbBinary(), ['version']),
              await probe('hdc', ['Harmony 清单/doctor/App 管理/日志/文件/exec'], () => hdc.findHdcBinary(execute), ['-v']),
              await probe('simctl', ['Simulator 清单/doctor/App 管理'], () => simctl.resolveSimctlExecutable({ execute }), ['help']),
              await probe('go-ios', ['iOS 真机清单/诊断/App 管理/崩溃报告'], () => goios.findGoIosBinary(), ['--help']),
              await probe('ffmpeg', ['视频封装/抽帧'], () => media.findFfmpegBinary(), ['-version']),
            ];
          },
        }], ctx.signal);
      } };
    },
  };
}
