/**
 * `dumpsys activity activities` 的前台解析 —— **纯字符串函数，不碰进程**。
 *
 * 297 —— 这段输出此前在仓库里有**两份几乎相同的正则**在解：
 * `device-management.ts` 那份只取包名、把 `/` 右边的 Activity 丢了，于是想知道
 * 「落在哪一页」的调用方只能去抓一整份快照（实测均值 3.72 MB）来读一个字符串。
 * 同一事实两个真相源、还各解一半，收敛到这里。
 *
 * **为什么单开一个文件而不是塞进 `adb-utils`**：那个模块装的是 spawn adb 的副作用
 * helper，测试里被 `vi.mock` 整包替换（`android-adb-fallback-input.test.ts` 就是）。
 * 把纯函数放进去，它在那些测试里会变成 `undefined`，而调用点直到跑到才炸。
 * 纯解析没有需要被 mock 的理由，就不该待在会被 mock 的模块里。
 */

/** 当前前台的包名 + Activity；判不出来（比如息屏时一条 resumed activity 都没有）回 `null`。 */
export function parseAndroidForegroundActivity(
  stdout: string,
): { packageName: string; activityName: string } | null {
  const m = stdout.match(/(?:mResumedActivity|topResumedActivity|mFocusedApp).*?\{.*?\s+(\S+)\/([^}\s]+)/);
  return m ? { packageName: m[1] as string, activityName: m[2] as string } : null;
}

/** `.MainActivity` 这类相对名补齐成全限定；空 activity 回 `undefined`。 */
export function normalizeAndroidActivityName(packageName: string, activityName: string): string | undefined {
  const normalizedPackage = packageName.trim();
  const normalizedActivity = activityName.trim();
  if (!normalizedActivity) return undefined;
  if (normalizedActivity.startsWith('.') && normalizedPackage) return `${normalizedPackage}${normalizedActivity}`;
  return normalizedActivity;
}
