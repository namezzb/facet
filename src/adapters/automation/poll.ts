/** 轮询默认参数：客户端实现 auto-wait / 轮询断言（原 automation/poll.ts）。 */
export const DEFAULT_POLL_TIMEOUT_MS = 5000;
export const DEFAULT_POLL_INTERVAL_MS = 300;

export interface PollOptions {
  /** 总超时（ms），默认 5000。 */
  timeout?: number;
  /** 轮询间隔（ms），默认 300。 */
  interval?: number;
}

export type Attempt<T> = { ok: true; value: T } | { ok: false; reason: string };

const sleep = (ms: number): Promise<void> => new Promise((r) => setTimeout(r, ms));

/**
 * 反复执行 attempt 直到 ok，或超时后抛 timeoutError(最后一次 reason)。
 * attempt 抛出的异常视为致命（strict 违规 / 网络错误），直接冒泡不重试。
 */
export async function poll<T>(
  attempt: () => Promise<Attempt<T>>,
  timeoutError: (lastReason: string) => Error,
  options: PollOptions = {},
): Promise<T> {
  const timeout = options.timeout ?? DEFAULT_POLL_TIMEOUT_MS;
  const interval = options.interval ?? DEFAULT_POLL_INTERVAL_MS;
  const deadline = Date.now() + timeout;
  let lastReason = 'timeout before first attempt';
  // 至少尝试一次，即使 timeout=0。
  for (;;) {
    const result = await attempt();
    if (result.ok) return result.value;
    lastReason = result.reason;
    if (Date.now() >= deadline) break;
    await sleep(interval);
  }
  throw timeoutError(lastReason);
}
