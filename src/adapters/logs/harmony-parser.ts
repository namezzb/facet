import type { LogEntry } from '../../contracts/logs.js';

export interface ParsedHarmonyHilogLine {
  timestamp: string;
  level: LogEntry['level'];
  processId: number;
  threadId: number;
  domain: string;
  tag: string;
  message: string;
}

/**
 * hilog 默认行格式：
 *
 * ```
 * 08-09 01:23:45.678  1234  1250 I A03d00/MyTag: message text
 * ```
 *
 * `MM-DD` 不带年份 —— 用主机当前年份补齐。这会在跨年那一夜的几分钟里差一年，
 * 代价可接受；反过来"因为没有年份就退回主机时钟"会把整条流的 `timestampOrigin`
 * 打成 host，那才是真正会让 `--around` 窗口算错的做法。
 */
export function parseHarmonyHilogLine(line: string, now = new Date()): ParsedHarmonyHilogLine | null {
  const m = /^(\d{2})-(\d{2})\s+(\d{2}:\d{2}:\d{2}\.\d{3})\s+(\d+)\s+(\d+)\s+([DIWEF])\s+([0-9A-Za-z]+)\/([^:]+):\s?(.*)$/.exec(line);
  if (!m) return null;
  const [, month, day, time, pid, tid, level, domain, tag, message] = m;
  if (!month || !day || !time || !pid || !tid || !level || !domain || !tag || message === undefined) return null;
  const ts = new Date(`${now.getFullYear()}-${month}-${day}T${time}`);
  if (!Number.isFinite(ts.getTime())) return null;
  const processId = Number(pid);
  const threadId = Number(tid);
  if (!Number.isSafeInteger(processId) || !Number.isSafeInteger(threadId)) return null;
  return {
    timestamp: ts.toISOString(),
    level: hilogLevel(level),
    processId,
    threadId,
    domain,
    tag: tag.trim(),
    message,
  };
}

/** hilog 的 D/I/W/E/F 是**原生级别**，直接映射，不做文本推断。 */
function hilogLevel(level: string): LogEntry['level'] {
  if (level === 'D') return 'debug';
  if (level === 'W') return 'warn';
  if (level === 'E' || level === 'F') return 'error';
  return 'info';
}

/** `bm dump` 输出里找 App 的 pid。拿不到就返回 null —— 不猜。 */
export function parseHarmonyPid(stdout: string): number | null {
  const m = /\b(?:pid|PID)[:=\s]+(\d+)/.exec(stdout);
  if (!m?.[1]) return null;
  const pid = Number(m[1]);
  return Number.isSafeInteger(pid) && pid > 0 ? pid : null;
}

