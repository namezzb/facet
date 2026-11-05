import { deviceLogs, type LogPlatform, type LogEntry } from '../../contracts/logs.js';
import { platformDiscovery } from '../../contracts/platform.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const rank = { debug: 0, info: 1, warn: 2, error: 3 };
export function logsPlugin(platform: LogPlatform): PluginDefinition {
  return { id: `builtin.logs-${platform}`, title: `${platform} 日志采集`, description: '按需有界日志、原生级别与来源；不启动 App。', provides: [deviceLogs[platform]], requires: [platformDiscovery[platform]],
    load: async () => {
      const [{ PlatformProcesses }, { validateTarget }, { collectLines }, { logCommand }, android, harmony, ios] = await Promise.all([
        import('../../adapters/platform/process.js'), import('../../adapters/platform/target.js'), import('../../adapters/platform/lines.js'), import('../../adapters/logs/commands.js'),
        import('../../adapters/logs/android-parser.js'), import('../../adapters/logs/harmony-parser.js'), import('../../adapters/logs/ios-parser.js'),
      ]);
      return { activate(ctx) {
        const processes = new PlatformProcesses(ctx.signal); const pending = new Set<Promise<unknown>>(); const discovery = ctx.use(platformDiscovery[platform]);
        ctx.effect('log collectors', () => async () => { await Promise.allSettled([...pending]); await processes.drain(); });
        ctx.provide(deviceLogs[platform], { capture(input, options = {}) {
          const request = structuredClone(input); validateTarget(request.target, platform);
          if (pending.size >= 4) throw new FacetError('E_LOG_BUSY', 'At most four captures per platform');
          const maxEntries = request.maxEntries ?? 500; const maxBytes = request.maxBytes ?? 1024 * 1024; const timeoutMs = options.timeoutMs ?? Math.min(120000, request.durationMs + 30000);
          if (!Number.isInteger(request.durationMs) || request.durationMs < 100 || request.durationMs > 60000 || !Number.isInteger(maxEntries) || maxEntries < 1 || maxEntries > 2000
            || !Number.isInteger(maxBytes) || maxBytes < 1 || maxBytes > 4 * 1024 * 1024 || !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new FacetError('E_LOG_BUDGET', 'duration 100..60000 ms, entries 1..2000, bytes <=4 MiB, timeout <=120000 ms');
          const filter = request.filter ?? {};
          if ((filter.minLevel !== undefined && !Object.hasOwn(rank, filter.minLevel)) || [filter.contains, filter.tag].some(s => s !== undefined && (typeof s !== 'string' || s.length > 4096))) throw new FacetError('E_LOG_FILTER', 'Invalid log filter');
          const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeoutMs), ...(options.signal ? [options.signal] : [])]); signal.throwIfAborted();
          const work = (async () => {
            const inventory = await discovery.inventory({ signal });
            const device = inventory.devices.find(d => d.serial === request.target.serial);
            if (!device || ['offline', 'unauthorized'].includes(device.state)) throw new FacetError('E_DEVICE_UNAVAILABLE', 'Log target is absent/offline/unauthorized');
            const command = await logCommand(request, processes.executor(signal)); signal.throwIfAborted();
            const startedAt = new Date().toISOString(); const entries: LogEntry[] = [];
            let bytes = 0; let filtered = 0; let discarded = 0; let sequence = 0; let readerConfirmed = false; let last: LogEntry | undefined; let full = false;
            const write = (entry: LogEntry): boolean => {
              if (entry.type === 'log' && ((filter.minLevel !== undefined && rank[entry.level] < rank[filter.minLevel])
                || (filter.contains !== undefined && !entry.message.includes(filter.contains)) || (filter.tag !== undefined && entry.tag !== filter.tag))) { filtered++; return true; }
              const size = Buffer.byteLength(JSON.stringify(entry));
              if (full || entries.length >= maxEntries || bytes + size > maxBytes) { full = true; discarded++; return false; }
              entries.push(entry); bytes += size; return true;
            };
            const flush = () => { if (!last) return !full; const entry = last; last = undefined; return write(entry); };
            const outcome = await collectLines(command.file, command.args, { signal, durationMs: request.durationMs, maxRawBytes: 8 * 1024 * 1024, line(line, stream) {
              const receivedAt = new Date().toISOString();
              if (stream === 'stderr' || /^-{5,}\s+beginning of\s+/i.test(line)) {
                if (!flush()) return false;
                return write({ type: 'diagnostic', sequence: ++sequence, timestamp: receivedAt, receivedAt, timestampOrigin: 'host', level: stream === 'stderr' ? platform === 'ios-usb' ? ios.goIosStderrLevel(line) : 'error' : 'info', message: line });
              }
              const parsed = platform === 'android' ? android.parseAndroidLogcatLine(line) : platform === 'harmony' ? harmony.parseHarmonyHilogLine(line) : ios.parseIosOsTraceLine(line);
              if (parsed) {
                readerConfirmed = true;
                if (!flush()) return false;
                last = { ...parsed, type: 'log', sequence: ++sequence, receivedAt, timestampOrigin: platform === 'harmony' ? 'inferred-device' : 'device' };
              } else if (last && Buffer.byteLength(last.message) + Buffer.byteLength(line) + 1 <= 64 * 1024) {
                // Same bounded continuation merge as the source stream adapter, before serialization/filtering.
                last.message += `\n${line}`;
              } else {
                if (!flush()) return false;
                last = { type: 'log', sequence: ++sequence, timestamp: receivedAt, receivedAt, timestampOrigin: 'host', level: 'info', message: line };
              }
              return true;
            } });
            flush();
            const warnings = [...command.warnings];
            if (!readerConfirmed) warnings.push('No parsed device log received; reader readiness is unconfirmed.');
            if (outcome.error) warnings.push(outcome.error);
            if (outcome.reason === 'error') warnings.push(`Collector exited with code ${outcome.exitCode}; partial logs may be incomplete.`);
            if (full || outcome.reason === 'budget') warnings.push('Capture stopped at a budget; further loss count is unknown.');
            return { target: request.target, bundleId: request.bundleId, backend: command.backend, startedAt, completedAt: new Date().toISOString(), ...outcome,
              readerConfirmed, effectiveFilter: command.effectiveFilter, restartTracking: false as const, bytes, filtered, discarded, truncated: full || outcome.reason === 'budget', entries, warnings };
          })();
          pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work;
        } });
      } };
    },
  };
}
