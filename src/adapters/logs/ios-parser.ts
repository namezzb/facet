import type { LogEntry } from '../../contracts/logs.js';

export function parseIosAppExecutable(raw: string, bundleId: string): string | null {
  try {
    const parsed = JSON.parse(raw) as unknown;
    if (!Array.isArray(parsed)) return null;
    for (const item of parsed) {
      if (!item || typeof item !== 'object') continue;
      const app = item as Record<string, unknown>;
      const id = app['CFBundleIdentifier'] ?? app['bundleID'];
      const executable = app['CFBundleExecutable'];
      if (id === bundleId && typeof executable === 'string' && executable.trim()) return executable.trim();
    }
  } catch {
    return null;
  }
  return null;
}


export interface ParsedIosOsTraceLine {
  timestamp: string;
  level: LogEntry['level'];
  processId: number;
  /** `[subsystem:category]` 段；这段是可选的，见 `parseIosOsTraceLine` 的实测说明。 */
  subsystem?: string;
  message: string;
}

/**
 * `ios ostrace --nojson` 的结构化前缀：
 *
 * ```
 * 2026-08-08T09:49:54.833+08:00  PID:45617  <Debug  >  [com.apple.defaults:User Defaults]  looked up …
 * ```
 *
 * **设备时间戳、真 level、pid、subsystem:category 全在这一行里** —— 此前一个都没解析，
 * 整行原样塞进 message、`timestampOrigin` 写死 `host`、level 用正则从文本猜。
 * 猜的代价 CR 实测就在打脸：`<Default> … error=1` 被判成 error。
 * 而 `<Error  >` 行"侥幸"对，只是因为这个标记本身就在行里被正则扫到了 —— 那不是设计。
 */
export function parseIosOsTraceLine(line: string): ParsedIosOsTraceLine | null {
  // `[subsystem:category]` 段是**可选**的 —— 这条是真机实测改出来的：
  // iPhone 13 / iOS 26，6 秒 7075 行里有 570 行长这样（有时间戳、PID、level，
  // 但没有中括号段）：
  //   `2026-08-09T06:55:08.367+08:00  PID:65  <Default>  BaselineHarmony: Current strength: …`
  // 强制要求中括号会把这 8% 的**独立记录**误判成续行并进上一条，连带丢掉它们自己的
  // 时间戳与 level。要求可选后命中率从 91.0% → 99.08%，剩下的 65 行才是真续行
  // （缩进的字典结构，典型的多行 os_log）。
  const m = /^(\S+)\s+PID:(\d+)\s+<(\w+)\s*>\s+(?:\[([^\]]*)\]\s+)?(.*)$/.exec(line);
  if (!m) return null;
  const [, ts, pid, level, subsystem, message] = m;
  if (!ts || !pid || !level || message === undefined) return null;
  const parsed = new Date(ts);
  if (!Number.isFinite(parsed.getTime())) return null;
  const processId = Number(pid);
  if (!Number.isSafeInteger(processId)) return null;
  return {
    timestamp: parsed.toISOString(),
    level: osLogTypeLevel(level),
    processId,
    // 没有中括号段时不编一个 —— 缺失就是缺失，投影里留空。
    ...(subsystem !== undefined ? { subsystem } : {}),
    message,
  };
}

/** os_log 的原生类型 → 统一 level。**这是映射，不是猜。** */
function osLogTypeLevel(type: string): LogEntry['level'] {
  const t = type.toLowerCase();
  if (t === 'debug') return 'debug';
  if (t === 'error' || t === 'fault') return 'error';
  // os_log 没有 warn 这一档；Default 归 info 而不是 warn，免得整屏都是"警告"。
  return 'info';
}


export function goIosStderrLevel(message: string): LogEntry['level'] {
  const m = /\blevel=([A-Za-z]+)/.exec(message);
  if (!m?.[1]) return 'error';
  const level = m[1].toUpperCase();
  if (level === 'DEBUG' || level === 'TRACE') return 'debug';
  if (level === 'INFO') return 'info';
  if (level === 'WARN' || level === 'WARNING') return 'warn';
  return 'error';
}
