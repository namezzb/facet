import { open } from 'node:fs/promises';
import type { PlatformExec } from './process.js';

/**
 * adb server "didn't ACK" 的当场取证（原 gateway adb-server-diagnostics）。
 *
 * ACK 失败的真因写在 adb 客户端自报的 `Full server startup log:` 里，而它在系统 tmpdir、
 * 几天内必被清掉；复盘时什么都不剩。所以失败那一刻就把证据取走：启动日志尾部（有界）、
 * 5037 的监听者（「被别的 adb build 占了」的头号假设要有据可查）、本客户端版本。
 * 取证绝不变成新的故障源：所有分支吞异常、带超时，返回值只进错误详情。
 */

const STARTUP_LOG_PATTERN = /Full server startup log:\s*(\S+)/iu;

/** 日志尾部读取上限：ACK 失败的真因就在最后几行，读多了只是噪音。 */
export const ADB_STARTUP_LOG_TAIL_BYTES = 8 * 1024;
export const ADB_SERVER_PORT = 5037;

export interface AdbServerAckDiagnostics {
  /** adb 客户端 stderr 自报的 server 启动日志路径；没自报为 null。 */
  startupLogPath: string | null;
  /** 该日志的尾部。必须在出错当场读——事后必然已被清。 */
  startupLogTail: string | null;
  /** 读日志失败的原因（已被清/无权限/没自报路径）。与 tail 互斥。 */
  startupLogError: string | null;
  /** 5037 的实际监听者，形如 `adb(1234)`。空数组 = 没人监听或取证不可用。 */
  portHolders: string[];
  /** 本次要用的 adb 客户端自报版本，用于和监听者对质。 */
  clientVersion: string | null;
}

export interface AdbServerDiagnosticsDeps {
  readLogTail: (path: string, maxBytes: number) => Promise<string>;
  listPortHolders: (port: number) => Promise<string[]>;
  clientVersion: () => Promise<string>;
}

export function parseAdbServerStartupLogPath(text: string): string | null {
  return STARTUP_LOG_PATTERN.exec(text)?.[1] ?? null;
}

/** `lsof` 表头之后每行一个监听者，取 `COMMAND(PID)`。 */
export function parseLsofListeners(output: string): string[] {
  return output
    .split('\n')
    .slice(1)
    .map(line => line.trim().split(/\s+/))
    .filter(parts => parts.length >= 2 && /^\d+$/.test(parts[1]!))
    .map(parts => `${parts[0]}(${parts[1]})`);
}

/** 从一条 adb 失败的错误文本里把能拿的证据都拿走。永不抛：取证失败只是少一项证据。 */
export async function collectAdbServerAckDiagnostics(
  errorText: string,
  deps: AdbServerDiagnosticsDeps,
): Promise<AdbServerAckDiagnostics> {
  const startupLogPath = parseAdbServerStartupLogPath(errorText);
  const [tail, portHolders, clientVersion] = await Promise.all([
    readStartupLogTail(startupLogPath, deps),
    deps.listPortHolders(ADB_SERVER_PORT).catch(() => []),
    deps.clientVersion().then(v => v.trim() || null).catch(() => null),
  ]);
  return { startupLogPath, startupLogTail: tail.text, startupLogError: tail.error, portHolders, clientVersion };
}

/** 空文件与读不到是两回事：空说明 server 连一行都没写就死了，这本身是条线索。 */
async function readStartupLogTail(path: string | null, deps: AdbServerDiagnosticsDeps): Promise<{ text: string | null; error: string | null }> {
  if (!path) return { text: null, error: 'adb did not report a server startup log path' };
  try {
    const text = await deps.readLogTail(path, ADB_STARTUP_LOG_TAIL_BYTES);
    return { text: text.trim() ? text : '(empty)', error: null };
  } catch (error) {
    return { text: null, error: error instanceof Error ? error.message : String(error) };
  }
}

/** 真实依赖：全部只读、全部带超时；任何一项不可用都降级成缺这一项，不恢复、不改行为。 */
export function createAdbServerDiagnosticsDeps(adbBin: string, execute: PlatformExec): AdbServerDiagnosticsDeps {
  return {
    readLogTail: async (path, maxBytes) => {
      const handle = await open(path, 'r');
      try {
        const { size } = await handle.stat();
        const length = Math.min(size, maxBytes);
        const buffer = Buffer.allocUnsafe(length);
        await handle.read(buffer, 0, length, Math.max(0, size - length));
        return buffer.toString('utf8');
      } finally { await handle.close(); }
    },
    // lsof 失败（没装/没权限/没人监听）一律降级为空数组：对取证三者确实没有区别。
    listPortHolders: async port => parseLsofListeners(await execute('lsof', ['-nP', `-iTCP:${port}`, '-sTCP:LISTEN'], 3000)),
    clientVersion: async () => (await execute(adbBin, ['version'], 3000)).split('\n')[0] ?? '',
  };
}
