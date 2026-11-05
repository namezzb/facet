import type { LogEntry } from '../../contracts/logs.js';

export function parseAndroidPackageUid(raw: string, packageName: string): number | null {
  for (const line of raw.split(/\r?\n/)) {
    const match = /^package:(\S+).*?\buid:(\d+)\b/.exec(line.trim());
    if (!match || match[1] !== packageName) continue;
    const uid = Number(match[2]);
    if (Number.isSafeInteger(uid) && uid >= 0) return uid;
  }
  return null;
}

export interface ParsedAndroidLogcatLine {
  timestamp: string;
  level: LogEntry['level'];
  processId: number;
  threadId: number;
  tag: string;
  message: string;
}

export function parseAndroidLogcatLine(line: string): ParsedAndroidLogcatLine | null {
  const match = /^\s*(\d{9,}(?:\.\d+)?)\s+(\d+)\s+(\d+)\s+([VDIWEFA])\s+(.+?)\s*:\s?(.*)$/.exec(line);
  if (!match) return null;
  const [, epoch, process, thread, priority, rawTag, message] = match;
  if (!epoch || !process || !thread || !priority || !rawTag || message === undefined) return null;
  const timestampMs = Number(epoch) * 1_000;
  const processId = Number(process);
  const threadId = Number(thread);
  if (!Number.isFinite(timestampMs) || !Number.isSafeInteger(processId) || !Number.isSafeInteger(threadId)) return null;
  const timestamp = new Date(timestampMs);
  if (!Number.isFinite(timestamp.getTime())) return null;
  return {
    timestamp: timestamp.toISOString(),
    level: androidPriorityLevel(priority),
    processId,
    threadId,
    tag: rawTag.trim(),
    message,
  };
}

function androidPriorityLevel(priority: string): LogEntry['level'] {
  if (priority === 'V' || priority === 'D') return 'debug';
  if (priority === 'W') return 'warn';
  if (priority === 'E' || priority === 'F' || priority === 'A') return 'error';
  return 'info';
}

