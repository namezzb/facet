// Migrated from device-management.ts at cf21b70; pure parsing only.
import type { InstalledApp } from '../../contracts/device-management.js';
import { parseAndroidForegroundActivity } from './android-foreground.js';

/**
 * `dumpsys window` 里 keyguard 在不在 —— 亮着但锁着同样点不动。
 *
 * 先认 `mDreamingLockscreen`；有的 ROM 的 policy 段不打这个字段（MI 8 / MIUI 12、Android 10 实测），
 * 再认同一段里 `KeyguardServiceDelegate` 的 `showing=` 与 `KeyguardStateMonitor` 的 `mIsShowing=`。
 * 原来只认第一个，这类设备上一律读成「问不出来」，LiveView 起流前的门于是每次都去 wake。
 */
export function parseAndroidLocked(stdout: string): boolean | null {
  const m = /mDreamingLockscreen=(true|false)/.exec(stdout)
    ?? /KeyguardServiceDelegate\s*\n\s*showing=(true|false)/.exec(stdout)
    ?? /KeyguardStateMonitor\s*\n(?:[^\n]*\n)*?\s*mIsShowing=(true|false)/.exec(stdout);
  if (!m) return null;
  return m[1] === 'true';
}

/**
 * `dumpsys trust` 判**当前这道锁能不能不用凭据就清掉**：
 * `deviceLocked=0` 且 `strongAuthRequired=0x0` → 能（上滑即解那种）。
 *
 * 问的是"现在能不能清"而不是"设备有没有设密码"：设了 PIN 但当前处于受信任状态时
 * `deviceLocked` 同样是 0，而那时 keyguard 确实清得掉。这正是调用方要的那个问题。
 * 两个字段一个都没找到就返回 null —— 不猜。
 */
export function parseAndroidKeyguardDismissible(stdout: string): boolean | null {
  const locked = /deviceLocked=(\d+)/.exec(stdout);
  const strongAuth = /strongAuthRequired=0x([0-9a-fA-F]+)/.exec(stdout);
  if (!locked && !strongAuth) return null;
  if (locked && locked[1] !== '0') return false;
  if (strongAuth && parseInt(strongAuth[1] as string, 16) !== 0) return false;
  return true;
}

/**
 * `hidumper -s DisplayPowerManagerService -a dump` 的 `Display Id=0 State=<n>`。
 *
 * 口径不查规范、直接沿用 wake / sleep 那条**已经在真机 gate 过**的解释：
 * `0` = 灭，非 `0` = 亮（`wakeDevice` 只在 0 时发 Power 键、`sleepDevice` 只在非 0 时发，
 * 见 planning/117 第一百五十九批的三端 strict 验收）。认不出来时返回 null，不猜一个数。
 */
export function parseHarmonyDisplayPowerState(output: string): number | null {
  const match = /\bDisplay\s+Id=\d+\s+State=(\d+)\b/.exec(output);
  if (!match) return null;
  const state = Number(match[1]);
  return Number.isFinite(state) ? state : null;
}

/** 只要包名的调用方（拉起后核对前台）。解析本身在 `adb-utils`（297 收敛的唯一一份）。 */
export function parseAndroidForegroundPackage(stdout: string): string | null {
  return parseAndroidForegroundActivity(stdout)?.packageName ?? null;
}



/**
 * Apple 自带、会出现在 iPhone 主屏上的 App（planning/356：Duo 分屏要从主屏图标长按进入，
 * LiveView 的右半屏要让人挑一个放左边）。`simctl listapps` 的系统 App 里还混着壁纸 poster、
 * 辅助功能守护进程、SpringBoard 自己，而 `IsHidden` / `SBAppTags` / Info.plist 的图标声明
 * 都分不开它们（CarPlay、Xcode Previews 也声明了图标却不在主屏上，2026-10-26 iOS 27.1 实测），
 * 所以按名单取交集：模拟器上实际装了哪些，就列哪些。
 */
export const IOS_HOME_SCREEN_SYSTEM_APPS: ReadonlySet<string> = new Set([
  'com.apple.AppStore', 'com.apple.calculator', 'com.apple.camera', 'com.apple.compass',
  'com.apple.DocumentsApp', 'com.apple.facetime', 'com.apple.findmy', 'com.apple.Fitness',
  'com.apple.freeform', 'com.apple.Health', 'com.apple.Home', 'com.apple.iBooks',
  'com.apple.journal', 'com.apple.Magnifier', 'com.apple.Maps', 'com.apple.measure',
  'com.apple.MobileAddressBook', 'com.apple.mobilecal', 'com.apple.mobilemail', 'com.apple.mobilenotes',
  'com.apple.mobilephone', 'com.apple.mobilesafari', 'com.apple.mobileslideshow', 'com.apple.mobiletimer',
  'com.apple.MobileSMS', 'com.apple.Music', 'com.apple.news', 'com.apple.Passbook',
  'com.apple.Passwords', 'com.apple.podcasts', 'com.apple.Preferences', 'com.apple.reminders',
  'com.apple.shortcuts', 'com.apple.stocks', 'com.apple.tips', 'com.apple.Translate',
  'com.apple.tv', 'com.apple.VoiceMemos', 'com.apple.weather',
]);



/** 只在真有值时带上 version/build。 */
export function versionFields(version?: string, build?: string): Pick<InstalledApp, 'version' | 'build'> {
  return { ...(version ? { version } : {}), ...(build ? { build } : {}) };
}



/** Info.plist 字典里取一个版本字段：CFBundleVersion 偶尔是数字而不是字符串。 */
export function plistVersion(app: Record<string, unknown>, key: string): string | undefined {
  const raw = app[key];
  if (typeof raw === 'string') return raw.trim() || undefined;
  if (typeof raw === 'number') return String(raw);
  return undefined;
}

/**
 * 从 `dumpsys package packages` 的全量输出里解析每个包的版本。
 *
 * 为什么一次全量而不是逐包 `dumpsys package <pkg>`：全量在一台 Android 10 上是
 * 172KB / 190ms 的一次往返，逐包则是"包数"倍的往返，一台手机上就是几十次。
 *
 * 同一个包名会出现不止一次（输出末尾还有 `Hidden system packages:` 段落，里面是被
 * 系统包覆盖前的旧版本），**只认第一次出现的那一块**，后面的整块跳过。
 */
export function parseAndroidPackageVersions(stdout: string): Map<string, Pick<InstalledApp, 'version' | 'build'>> {
  const versions = new Map<string, Pick<InstalledApp, 'version' | 'build'>>();
  let current: string | undefined;
  for (const line of stdout.split('\n')) {
    const pkg = /^\s*Package \[([^\]]+)\]/.exec(line)?.[1];
    if (pkg) {
      current = versions.has(pkg) ? undefined : pkg;
      if (current) versions.set(current, {});
      continue;
    }
    if (!current) continue;
    const entry = versions.get(current);
    if (!entry) continue;
    const code = /^\s*versionCode=(\S+)/.exec(line)?.[1];
    if (code && entry.build === undefined) entry.build = code;
    const name = /^\s*versionName=(.*)$/.exec(line)?.[1];
    if (name !== undefined && entry.version === undefined) {
      const value = name.trim();
      // 没有 versionName 的包（测试 APK 常见）dumpsys 会字面打出 `versionName=null`，
      // 那是"没有"而不是一个叫 null 的版本 —— 别把它当版本号发出去。
      if (value && value !== 'null') entry.version = value;
    }
  }
  return versions;
}

/**
 * 解析 `pm list packages -3 [--show-versioncode]` 的输出。
 *
 * 带标志时每行是 `package:com.x versionCode:916`，不带时只有 `package:com.x`；
 * 两种都认，所以老设备（`--show-versioncode` 是 API 26 才有的）降级回裸命令后
 * 走的是同一条解析。
 */
export function parseAndroidPackageList(stdout: string): Array<{ bundleId: string; build?: string }> {
  const rows: Array<{ bundleId: string; build?: string }> = [];
  for (const line of stdout.split('\n')) {
    const m = /^package:(\S+?)(?:\s+versionCode:(\S+))?\s*$/.exec(line.trim());
    if (!m) continue;
    const bundleId = m[1];
    if (!bundleId) continue;
    const build = m[2];
    rows.push({ bundleId, ...(build ? { build } : {}) });
  }
  return rows;
}

/**
 * `bm dump -a -l` 的输出：一个 JSON 数组 `[{ bundleName, label }]`（HarmonyOS 6.1.1 实测）。
 * label 没解析成文字时是资源引用（`$string:app_name`），那就用包名当名字。
 */
export function parseHarmonyBundleLabels(stdout: string): InstalledApp[] {
  const start = stdout.indexOf('[');
  if (start < 0) return [];
  let parsed: unknown;
  try {
    parsed = JSON.parse(stdout.slice(start));
  } catch {
    return [];
  }
  if (!Array.isArray(parsed)) return [];
  return parsed.flatMap((entry) => {
    const bundleId = (entry as { bundleName?: unknown })?.bundleName;
    if (typeof bundleId !== 'string' || !bundleId) return [];
    const label = (entry as { label?: unknown }).label;
    const name = typeof label === 'string' && label.trim() && !label.startsWith('$') ? label.trim() : bundleId;
    return [{ bundleId, name }];
  });
}

/**
 * 设备上一次 shell 循环逐包 `bm dump -n` 的输出：`@@ <bundle>` 之后是该包顶层的
 * `"isSystemApp"` / `"versionCode"` / `"versionName"` 三行（只取每个键的第一次出现 ——
 * 嵌套的模块信息里也有同名的 versionCode:0）。
 */
export function parseHarmonyBundleDetails(stdout: string): Map<string, Pick<InstalledApp, 'version' | 'build' | 'system'>> {
  const details = new Map<string, Pick<InstalledApp, 'version' | 'build' | 'system'>>();
  let current: Pick<InstalledApp, 'version' | 'build' | 'system'> | null = null;
  for (const raw of stdout.split(/\r?\n/)) {
    const line = raw.trim();
    const header = /^@@\s+(\S+)$/.exec(line);
    if (header) {
      current = {};
      details.set(header[1]!, current);
      continue;
    }
    if (!current) continue;
    const field = /^"(isSystemApp|versionCode|versionName)":\s*("?)(.*?)\2,?$/.exec(line);
    if (!field) continue;
    const [, key, , value] = field;
    if (key === 'isSystemApp' && current.system === undefined && (value === 'true' || value === 'false')) current.system = value === 'true';
    else if (key === 'versionCode' && current.build === undefined && value) current.build = value;
    else if (key === 'versionName' && current.version === undefined && value) current.version = value;
  }
  return details;
}
