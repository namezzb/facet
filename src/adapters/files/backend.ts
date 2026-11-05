import { stat } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { posix } from 'node:path';
import type { PlatformKind } from '../../contracts/platform.js';
import type { FileScope, FileEntry } from '../../contracts/files.js';

export type CommandRunner = (file: string, args: string[]) => Promise<{ stdout: string }>;
export interface DeviceMgmtResponse { status: number; body: Record<string, unknown> }

/**
 * 设备文件面（planning/233 Phase 2）。
 *
 * 为什么要有这层：外部测试工程为了推语料 / 拉日志，直接调了 `adb push`、`adb shell rm`、
 * `run-as <pkg> cat`、`devicectl device copy to|from` —— 一共 6 类调用。它们在
 * 「用例机器 = 设备 USB 直连机器」时能跑，**在 hub 远程设备上全部断**：跑用例的机器上
 * 既没有 adb/xcrun，也没有到设备的网络路径。而语料推不进去 = 整个 fixture 档不可用。
 *
 * 设计上只有一个关键决定：**`scope` 用枚举把三端路径差异收敛掉**，调用方不写平台路径。
 * 让调用方写 `/sdcard/Android/data/<pkg>/files/...` 等于把平台知识泄漏到用例里，
 * 换个平台整段重写 —— 那正是这层要消灭的东西。
 */

/**
 * 文件作用域。三端语义对齐，各自的物理位置见 `resolveRemotePath`。
 *
 * - `app-data`   App 的可外部访问数据目录（推语料的默认去处）
 * - `app-private` App 私有沙盒（Android 要 debuggable，iOS 与 app-data 同一个容器）
 * - `external`   设备公共可写区（与具体 App 无关的临时文件）
 */
type DeviceFileScope = FileScope;

export const DEVICE_FILE_SCOPES: readonly DeviceFileScope[] = ['app-data', 'app-private', 'external'];

export interface DeviceFileTarget {
  platform: PlatformKind;
  serial: string;
  scope: DeviceFileScope;
  /** scope 根之下的相对路径。禁止绝对路径与 `..`，见 `checkRemotePath`。 */
  remotePath: string;
  /** `app-data` / `app-private` 必填。 */
  bundleId?: string | undefined;
}

type DeviceFileEntry = FileEntry;

/**
 * 一个 scope 在某个平台上可不可用，以及为什么。
 *
 * **能力不可用就明确报错，不返回空集** —— 这是外部工程报告里反复被提的那条原则
 * （他们踩过版本不配套时 `query` 静默返 0、以及 app-plane 未就绪时同样静默返 0，
 * 两次都把排查带到完全错误的方向）。文件面从第一天就按这条来：
 * `app-private` 在 release 包上不可用，就报出来并说清原因，绝不假装推成功了。
 */
export interface ScopeAvailability {
  available: boolean;
  reason?: string;
}

export function scopeAvailability(platform: PlatformKind, scope: DeviceFileScope): ScopeAvailability {
  if (platform === 'android') return { available: true };
  if (platform === 'ios-usb') {
    if (scope === 'external') {
      return {
        available: false,
        reason: 'iOS has no shared external storage; use scope=app-data with a bundleId',
      };
    }
    return { available: true };
  }
  if (platform === 'harmony') {
    if (scope === 'external') return { available: true };
    // 诚实声明：`hdc file send/recv` 本身可用（gateway 已在用 `file recv` 拉截图与
    // dumpLayout），但 HarmonyOS 应用沙盒的可写路径约定我们尚未在真机上验证过。
    // 与其猜一个路径然后静默推到别处，不如现在就说不可用 —— 见 planning/233 §7 风险。
    return {
      available: false,
      reason: 'HarmonyOS app sandbox paths are not verified yet; use scope=external (/data/local/tmp)',
    };
  }
  return { available: false, reason: `device files are not implemented for ${platform}` };
}

/**
 * 单次 pull 的字节上限，**gateway 与 server 共用这一个常量**。
 *
 * 原来只有 server 侧有一份（32 MiB），而 gateway 本地处理那条路
 *（`op === 'pull'` 直接 readFile → base64 → buffered proxy）没有任何限制。
 * 更麻烦的是 server 那份也是**读完整个文件之后**才检查，所以它是"响应上限"，
 * 不是内存保护：一个 2 GiB 的文件会同时产出原始 Buffer、4/3 倍的 base64 字符串
 * 和代理响应的副本。所以有了下面的 `assertPullSize`：**读之前先 stat**。
 */
export const MAX_DEVICE_PULL_BYTES = 32 * 1024 * 1024;

/**
 * 读之前先按大小拒掉。返回 null = 可以读。
 *
 * 放在这里而不是各调用点，是因为"限制多少"和"什么时候判"必须只有一个真相 ——
 * 两条路径各写一遍就是它们此前分叉的原因。
 */
export async function assertPullSize(localPath: string): Promise<DeviceMgmtResponse | null> {
  const info = await stat(localPath).catch(() => null);
  if (!info) return null;                       // 拉失败时由上层的 status 说话，不在这里造错
  if (info.size <= MAX_DEVICE_PULL_BYTES) return null;
  return err(413, 'E_FILES_TOO_LARGE',
    `pulled file is ${info.size} bytes, over the ${MAX_DEVICE_PULL_BYTES} limit; `
    + 'use a log capture session or recording package for payloads this size');
}

function err(status: number, code: string, message: string, extra: Record<string, unknown> = {}): DeviceMgmtResponse {
  return { status, body: { error: message, code, ...extra } };
}

function errBody(e: unknown): DeviceMgmtResponse {
  const error = e as { code?: string; message?: string; details?: { stderr?: string } };
  const detail = error.details?.stderr?.trim().slice(0, 4096);
  const message = `${error.message ?? String(e)}${detail ? `: ${detail}` : ''}`;
  return { status: 500, body: { error: message, code: /not debuggable|run-as:|unknown package/i.test(message) ? 'E_FILES_SCOPE_UNAVAILABLE' : error.code ?? 'E_FILE_COMMAND' } };
}

/**
 * 设备端 shell 元字符。
 *
 * **为什么必须挡在这里**：`adb shell <argv>` / `hdc shell <argv>` 的参数会被**设备端 sh**
 * 二次拼接解释（`device-management.ts` 的 `BUNDLE_ID_RE` 就是为同一件事存在的），
 * 所以"用 argv 不过宿主 shell"这件事一点也保护不到设备侧。放行 `;` `$()` 反引号
 * 就等于把 `device.files` 变成一个 `device.exec` —— 而后者需要独立的 device-exec 授权。
 *
 * glob 一并挡：`rm -rf` 收到 `*` 会删掉同级全部内容，而调用方写的是一个具体路径。
 */
const SHELL_UNSAFE_RE = /[;&|<>$`'"\\*?[\]{}()!#\n\r\t\v\f\0]/;

/**
 * remotePath 必须是 scope 根之下的相对路径，且不含设备端 shell 元字符。
 *
 * 绝对路径与 `..` 一律拒：scope 的全部意义就是"调用方不写平台路径"，放行绝对路径等于
 * 让这层退化成一个换了名字的 shell —— 而且远程设备上还会变成越权写。
 */
export function checkRemotePath(remotePath: unknown): string | DeviceMgmtResponse {
  if (typeof remotePath !== 'string' || remotePath.trim().length === 0) {
    return err(400, 'E_FILES_BAD_PATH', 'remotePath is required');
  }
  const p = remotePath;
  if (p !== p.trim() || p.length > 4096) return err(400, 'E_FILES_BAD_PATH', 'remotePath must have no surrounding whitespace and be at most 4096 characters');
  if (p.startsWith('/') || /^[A-Za-z]:/.test(p)) {
    return err(400, 'E_FILES_BAD_PATH', `remotePath must be relative to the ${'scope'} root, got an absolute path: ${p}`);
  }
  if (p.split('/').some((seg) => seg === '..')) {
    return err(400, 'E_FILES_BAD_PATH', `remotePath must not escape the scope root: ${p}`);
  }
  const bad = SHELL_UNSAFE_RE.exec(p);
  if (bad) {
    return err(400, 'E_FILES_BAD_PATH',
      `remotePath must not contain shell metacharacters (found ${JSON.stringify(bad[0])}): ${p}`);
  }
  // eslint-disable-next-line no-control-regex
  if (/[\u0000-\u001f\u007f]/.test(p)) {
    return err(400, 'E_FILES_BAD_PATH', `remotePath must not contain control characters: ${JSON.stringify(p)}`);
  }
  return p;
}

/**
 * 设备端 shell 的单引号包裹。
 *
 * 与 `checkRemotePath` 是**两道**而不是二选一：校验管住"什么能进来"，引用管住
 * "进来之后怎么拼"。只留校验的话，将来放宽字符集（空格、中文文件名）就会重新开洞；
 * 只留引用的话，`rm -rf '*'` 这类语义仍然过得去。
 */
function shq(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

/**
 * 破坏性操作不接受"归一化后就是 scope 根"的路径。
 *
 * `remotePath: "."`（或 `"a/.."` 之类）会被 `posix.join` 归一化成 `/sdcard`、
 * App 数据根或私有沙盒根，于是**一次 rm 删掉整棵**。`ls` 上这是合法用法，
 * 所以这条只能按 op 判，不能塞进 `checkRemotePath`。
 */
function refuseScopeRoot(target: DeviceFileTarget, bundleId: string | undefined, rel: string): DeviceMgmtResponse | null {
  const resolved = resolveRemotePath(target, bundleId, rel);
  const root = resolveRemotePath(target, bundleId, '.');
  if (resolved !== root) return null;
  return err(400, 'E_FILES_REFUSE_SCOPE_ROOT',
    `refusing to modify the whole ${target.scope} root (${root}); name the file or subdirectory to delete`);
}

function checkBundleForScope(scope: DeviceFileScope, bundleId: unknown): string | DeviceMgmtResponse | undefined {
  if (scope === 'external') return undefined;
  if (typeof bundleId !== 'string' || !/^[A-Za-z0-9_][A-Za-z0-9._-]{0,254}$/.test(bundleId)) {
    return err(400, 'E_FILES_BAD_BUNDLE_ID', `scope=${scope} requires a valid bundleId/packageName`);
  }
  return bundleId;
}

/** Android/HarmonyOS 侧的绝对路径。iOS 不走这条（devicectl 收的是容器内相对路径）。 */
function resolveRemotePath(target: DeviceFileTarget, bundleId: string | undefined, rel: string): string {
  if (target.platform === 'android') {
    if (target.scope === 'external') return posix.join('/sdcard', rel);
    if (target.scope === 'app-data') return posix.join('/sdcard/Android/data', bundleId!, 'files', rel);
    return posix.join('/data/data', bundleId!, rel);
  }
  // harmonyos：只有 external 可用（见 scopeAvailability），落在 hdc 已验证在用的临时区。
  return posix.join('/data/local/tmp', rel);
}

/**
 * Android 私有目录只能经 `run-as`，而 `run-as` 只对 debuggable 包生效。
 * 失败信息要**指向真因**（包不是 debuggable），否则调用方会以为是路径写错了。
 */
function androidRunAsUnavailable(bundleId: string, raw: string): DeviceMgmtResponse {
  return err(
    409,
    'E_FILES_SCOPE_UNAVAILABLE',
    `run-as ${bundleId} failed — scope=app-private needs a debuggable build of that package. `
    + `Use scope=app-data for release builds. Device said: ${raw.trim().slice(0, 200)}`,
    { scope: 'app-private', bundleId },
  );
}

const RUN_AS_DENIED = /not debuggable|unknown package|run-as: |Package .* is unknown/i;

async function androidShell(serial: string, argv: string[], run: CommandRunner): Promise<string> {
  const { stdout } = await run('adb', ['-s', serial, 'shell', ...argv]);
  return stdout;
}

/** `run-as <pkg> sh -c '<cmd>'`：单引号包裹，内部单引号按 shell 规则转义。 */
function runAsArgv(bundleId: string, command: string): string[] {
  const quoted = `'${command.replace(/'/g, `'\\''`)}'`;
  return ['run-as', bundleId, 'sh', '-c', quoted];
}

// ─────────────────────────────────────────────────────────────────────────────
// push
// ─────────────────────────────────────────────────────────────────────────────

/**
 * 把本地文件/目录推到设备。
 *
 * `localPath` 由**调用方所在进程**解析 —— 在 hub 场景下那是设备所属 host，
 * 与 `install --url` 建立的「按引用安装，由设备所属 host 去取」是同一个模型：
 * 字节不跨越网络两次，调用方机器上也不需要有设备通路。
 */
export async function pushDeviceFile(
  target: DeviceFileTarget,
  localPath: string,
  run: CommandRunner,
  cleanup: CommandRunner = run,
): Promise<DeviceMgmtResponse> {
  const guard = guardTarget(target);
  if ('status' in guard) return guard;
  const { bundleId, rel } = guard;
  const rootRefusal = refuseScopeRoot(target, bundleId, rel);
  if (rootRefusal) return rootRefusal;

  try {
    if (target.platform === 'android') {
      const serial = target.serial;
      const remote = resolveRemotePath(target, bundleId, rel);
      if (target.scope === 'app-private') {
        // run-as 不能直接收宿主文件：先落公共临时区，再在设备内 cat 进私有目录。
        const staging = posix.join('/data/local/tmp', `facet-push-${randomUUID()}`);
        try {
          await run('adb', ['-s', serial, 'push', localPath, staging]);
          const out = await androidShell(
            serial,
            runAsArgv(bundleId!, `mkdir -p ${shq(posix.dirname(remote))} && cat ${shq(staging)} > ${shq(remote)}`),
            run,
          );
          if (RUN_AS_DENIED.test(out)) return androidRunAsUnavailable(bundleId!, out);
        } finally {
          await androidShell(serial, ['rm', '-f', shq(staging)], cleanup);
        }
        return { status: 200, body: { ok: true, remotePath: remote, scope: target.scope } };
      }
      await androidShell(serial, ['mkdir', '-p', shq(posix.dirname(remote))], run);
      await run('adb', ['-s', serial, 'push', localPath, remote]);
      return { status: 200, body: { ok: true, remotePath: remote, scope: target.scope } };
    }

    if (target.platform === 'ios-usb') {
      // `--destination` 是容器内相对路径。devicectl 对目录/文件都收同一组参数。
      await run('xcrun', [
        'devicectl', 'device', 'copy', 'to',
        '--device', target.serial,
        '--domain-type', 'appDataContainer',
        '--domain-identifier', bundleId!,
        '--source', localPath,
        '--destination', rel,
      ]);
      return { status: 200, body: { ok: true, remotePath: rel, scope: target.scope } };
    }

    // harmonyos（只有 external 走得到这里）
    const serial = target.serial;
    const remote = resolveRemotePath(target, bundleId, rel);
    await run('hdc', ['-t', serial, 'shell', 'mkdir', '-p', shq(posix.dirname(remote))]);
    await run('hdc', ['-t', serial, 'file', 'send', localPath, remote]);
    return { status: 200, body: { ok: true, remotePath: remote, scope: target.scope } };
  } catch (e) {
    return errBody(e);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// pull
// ─────────────────────────────────────────────────────────────────────────────

export async function pullDeviceFile(
  target: DeviceFileTarget,
  localPath: string,
  run: CommandRunner,
  cleanup: CommandRunner = run,
): Promise<DeviceMgmtResponse> {
  const guard = guardTarget(target);
  if ('status' in guard) return guard;
  const { bundleId, rel } = guard;

  try {
    if (target.platform === 'android') {
      const serial = target.serial;
      const remote = resolveRemotePath(target, bundleId, rel);
      if (target.scope === 'app-private') {
        const staging = posix.join('/data/local/tmp', `facet-pull-${randomUUID()}`);
        /**
         * 重定向必须由**外层 shell**（shell uid）做，不能落在 `run-as` 里面。
         *
         * `run-as pkg sh -c 'cat X > /data/local/tmp/y'` 会把整条命令跑在 app uid 下，
         * 而 `/data/local/tmp` 是 shell:shell 0771 —— app uid 建不了文件，
         * 报 `can't create ...: Permission denied`（MI 8 / API 29 实测）。
         * 正确形态是 `sh -c 'run-as pkg cat X > staging'`：读用 app 权限，写用 shell 权限。
         */
        const cmd = `run-as ${bundleId!} cat ${shq(remote)} > ${shq(staging)}`;
        try {
          const out = await androidShell(serial, ['sh', '-c', `'${cmd.replace(/'/g, `'\\''`)}'`], run);
          if (RUN_AS_DENIED.test(out)) return androidRunAsUnavailable(bundleId!, out);
          await run('adb', ['-s', serial, 'pull', staging, localPath]);
        } finally {
          await androidShell(serial, ['rm', '-f', shq(staging)], cleanup);
        }
        return { status: 200, body: { ok: true, localPath, remotePath: remote } };
      }
      await run('adb', ['-s', serial, 'pull', remote, localPath]);
      return { status: 200, body: { ok: true, localPath, remotePath: remote } };
    }

    if (target.platform === 'ios-usb') {
      // `--destination` 必须是**文件路径**，给目录会报 `Is a directory`（error 11001）。
      // 这条是外部工程实测踩出来的，调用方不该再踩一次 —— 由本层保证传的是文件路径。
      await run('xcrun', [
        'devicectl', 'device', 'copy', 'from',
        '--device', target.serial,
        '--domain-type', 'appDataContainer',
        '--domain-identifier', bundleId!,
        '--source', rel,
        '--destination', localPath,
      ]);
      return { status: 200, body: { ok: true, localPath, remotePath: rel } };
    }

    const serial = target.serial;
    const remote = resolveRemotePath(target, bundleId, rel);
    await run('hdc', ['-t', serial, 'file', 'recv', remote, localPath]);
    return { status: 200, body: { ok: true, localPath, remotePath: remote } };
  } catch (e) {
    return errBody(e);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// list / remove
// ─────────────────────────────────────────────────────────────────────────────

/** `ls -1p` 的输出：目录带尾随 `/`。拿不到 `-p` 支持时退化成"不知道是不是目录"。 */
export function parseLsOutput(stdout: string): DeviceFileEntry[] {
  return stdout
    .split('\n')
    .map((line) => line.replace(/\r$/, ''))
    .filter((line) => line.length > 0 && !line.startsWith('ls:'))
    .map((line) => (line.endsWith('/')
      ? { name: line.slice(0, -1), isDirectory: true }
      : { name: line, isDirectory: false }));
}

export async function listDeviceFiles(
  target: DeviceFileTarget,
  run: CommandRunner,
): Promise<DeviceMgmtResponse> {
  const guard = guardTarget(target, { allowEmptyPath: true });
  if ('status' in guard) return guard;
  const { bundleId, rel } = guard;

  try {
    if (target.platform === 'android') {
      const serial = target.serial;
      const remote = resolveRemotePath(target, bundleId, rel);
      const out = target.scope === 'app-private'
        ? await androidShell(serial, runAsArgv(bundleId!, `ls -1p ${shq(remote)}`), run)
        : await androidShell(serial, ['ls', '-1p', shq(remote)], run);
      if (target.scope === 'app-private' && RUN_AS_DENIED.test(out)) {
        return androidRunAsUnavailable(bundleId!, out);
      }
      return { status: 200, body: { ok: true, remotePath: remote, entries: parseLsOutput(out) } };
    }

    if (target.platform === 'ios-usb') {
      // devicectl 没有"列目录"子命令。拉到临时目录再读本地目录会把整棵子树搬过来，
      // 代价与语义都不对（一个 list 不该产生 GB 级传输），所以明确声明不支持而不是近似实现。
      return err(
        501,
        'E_FILES_LIST_UNSUPPORTED',
        'devicectl has no directory listing primitive; pull the file you need instead',
      );
    }

    const serial = target.serial;
    const remote = resolveRemotePath(target, bundleId, rel);
    const { stdout } = await run('hdc', ['-t', serial, 'shell', 'ls', '-1p', shq(remote)]);
    return { status: 200, body: { ok: true, remotePath: remote, entries: parseLsOutput(stdout) } };
  } catch (e) {
    return errBody(e);
  }
}

export async function removeDeviceFile(
  target: DeviceFileTarget,
  run: CommandRunner,
): Promise<DeviceMgmtResponse> {
  const guard = guardTarget(target);
  if ('status' in guard) return guard;
  const { bundleId, rel } = guard;
  const rootRefusal = refuseScopeRoot(target, bundleId, rel);
  if (rootRefusal) return rootRefusal;

  try {
    if (target.platform === 'android') {
      const serial = target.serial;
      const remote = resolveRemotePath(target, bundleId, rel);
      const out = target.scope === 'app-private'
        ? await androidShell(serial, runAsArgv(bundleId!, `rm -rf ${shq(remote)}`), run)
        : await androidShell(serial, ['rm', '-rf', shq(remote)], run);
      if (target.scope === 'app-private' && RUN_AS_DENIED.test(out)) {
        return androidRunAsUnavailable(bundleId!, out);
      }
      return { status: 200, body: { ok: true, remotePath: remote } };
    }

    if (target.platform === 'ios-usb') {
      return err(
        501,
        'E_FILES_REMOVE_UNSUPPORTED',
        'devicectl cannot delete files inside an app container',
      );
    }

    const serial = target.serial;
    const remote = resolveRemotePath(target, bundleId, rel);
    await run('hdc', ['-t', serial, 'shell', 'rm', '-rf', shq(remote)]);
    return { status: 200, body: { ok: true, remotePath: remote } };
  } catch (e) {
    return errBody(e);
  }
}

// ─────────────────────────────────────────────────────────────────────────────

export function guardTarget(
  target: DeviceFileTarget,
  opts: { allowEmptyPath?: boolean } = {},
): { bundleId: string | undefined; rel: string } | DeviceMgmtResponse {
  if (!DEVICE_FILE_SCOPES.includes(target.scope)) {
    return err(400, 'E_FILES_BAD_SCOPE', `unknown scope: ${String(target.scope)} (use ${DEVICE_FILE_SCOPES.join('/')})`);
  }
  const availability = scopeAvailability(target.platform, target.scope);
  if (!availability.available) {
    return err(501, 'E_FILES_SCOPE_UNAVAILABLE', availability.reason ?? 'scope unavailable', {
      scope: target.scope,
      platform: target.platform,
    });
  }
  const bundle = checkBundleForScope(target.scope, target.bundleId);
  if (bundle && typeof bundle !== 'string') return bundle;

  if (opts.allowEmptyPath && (target.remotePath === undefined || target.remotePath === '')) {
    return { bundleId: bundle as string | undefined, rel: '.' };
  }
  const rel = checkRemotePath(target.remotePath);
  if (typeof rel !== 'string') return rel;
  return { bundleId: bundle as string | undefined, rel };
}

