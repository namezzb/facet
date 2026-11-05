import { createHash } from 'node:crypto';
import { constants, createReadStream } from 'node:fs';
import { mkdtemp, rm, writeFile, lstat, open } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { authority } from '../../contracts/authority.js';
import { platformAuthorityTarget } from '../../contracts/device-management.js';
import { deviceFiles, type FilePlatform, type FileLocation, type FileReceipt, type FileOperation } from '../../contracts/files.js';
import { FacetError } from '../../contracts/errors.js';
import { platformDiscovery } from '../../contracts/platform.js';
import type { ReadOptions } from '../../contracts/sdk.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function filesPlugin(platform: FilePlatform, enableControl = false): PluginDefinition {
  return { id: `builtin.files-${platform}`, title: `${platform} 文件`, description: '通用文件 scope、受控传输和临时资源清理。', provides: [deviceFiles[platform]], requires: [platformDiscovery[platform], ...(enableControl ? [authority] : [])],
    load: async () => {
      const [backend, { PlatformProcesses }, { validateTarget }, { findAdbBinary }, { findHdcBinary }] = await Promise.all([
        import('../../adapters/files/backend.js'), import('../../adapters/platform/process.js'), import('../../adapters/platform/target.js'), import('../../adapters/platform/adb.js'), import('../../adapters/platform/hdc.js'),
      ]);
      return { activate(ctx) {
        const processes = new PlatformProcesses(ctx.signal); const cleanupLifetime = new AbortController(); const cleanupProcesses = new PlatformProcesses(cleanupLifetime.signal);
        const pending = new Set<Promise<unknown>>(); const discovery = ctx.use(platformDiscovery[platform]); const gate = enableControl ? ctx.use(authority) : undefined;
        ctx.effect('file transfers and owned staging', () => async () => { await Promise.allSettled([...pending]); cleanupLifetime.abort(); await Promise.all([processes.drain(), cleanupProcesses.drain()]); });
        const track = <T>(work: Promise<T>) => { pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work; };
        const signalFor = (options: ReadOptions) => {
          const timeoutMs = options.timeoutMs ?? 30000;
          if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new FacetError('E_FILE_TIMEOUT', 'timeoutMs must be 1..120000');
          const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeoutMs), ...(options.signal ? [options.signal] : [])]); signal.throwIfAborted(); return signal;
        };
        const unwrap = (response: import('../../adapters/files/backend.js').DeviceMgmtResponse) => {
          if (response.status !== 200 || response.body.ok !== true) throw new FacetError(String(response.body.code ?? 'E_FILE_OPERATION'), String(response.body.error ?? 'File command failed'));
          return response.body;
        };
        const location = (value: FileLocation, listing = false) => {
          validateTarget(value?.target, platform);
          const target = { ...value.target, scope: value.scope, remotePath: value.path, ...(value.bundleId !== undefined ? { bundleId: value.bundleId } : {}) };
          const guard = backend.guardTarget(target, { allowEmptyPath: listing });
          if ('status' in guard) unwrap(guard);
          return target;
        };
        const binary = async (signal: AbortSignal) => platform === 'android' ? findAdbBinary() : platform === 'harmony' ? findHdcBinary(processes.executor(signal)) : 'xcrun';
        const checkOutput = (stdout: string) => {
          if (/(?:^|\n)\s*(?:Error:|Failure\b|\[Fail\]|error:|run-as:|ls:)/i.test(stdout)) throw new FacetError('E_FILE_COMMAND', stdout.trim().slice(0, 4096));
          return { stdout };
        };
        ctx.provide(deviceFiles[platform], {
          scopes: () => ({ platform, scopes: backend.DEVICE_FILE_SCOPES.map(scope => ({ scope, ...backend.scopeAvailability(platform, scope) })),
            operations: { list: platform !== 'ios-usb', pull: enableControl, push: enableControl, remove: enableControl && platform !== 'ios-usb' }, maxBytes: backend.MAX_DEVICE_PULL_BYTES, isolation: 'logical-scope-and-platform-permissions' }),
          list(input, options = {}) {
            if (pending.size >= 2) throw new FacetError('E_FILE_BUSY', 'At most two file operations per platform');
            const selected = structuredClone(input); const target = location(selected, true); const signal = signalFor(options); const limit = options.limit ?? 500;
            if (!Number.isInteger(limit) || limit < 1 || limit > 2000) throw new FacetError('E_FILE_LIMIT', 'limit must be 1..2000');
            return track((async () => {
              const file = await binary(signal); const execute = processes.executor(signal);
              const response = unwrap(await backend.listDeviceFiles(target, async (_, args) => checkOutput(await execute(file, args, 10000))));
              const entries = response.entries as import('../../contracts/files.js').FileEntry[];
              signal.throwIfAborted(); return { location: selected, entries: entries.slice(0, limit), truncated: entries.length > limit };
            })());
          },
          transfer(input, options = {}) {
            if (pending.size >= 2) throw new FacetError('E_FILE_BUSY', 'At most two file operations per platform');
            if (input.operation?.kind === 'push' && input.operation.source?.kind === 'bytes' && (!(input.operation.source.bytes instanceof Uint8Array) || input.operation.source.bytes.byteLength > backend.MAX_DEVICE_PULL_BYTES)) throw new FacetError('E_FILE_SIZE', 'Inline source must be bytes of at most 32 MiB');
            const request = structuredClone(input); const target = location(request.location); const operation = request.operation;
            if (!operation || !['pull', 'push', 'remove'].includes(operation.kind)) throw new FacetError('E_FILE_OPERATION', 'Expected pull, push or remove');
            return track((async (): Promise<FileReceipt> => {
              const startedAt = new Date().toISOString(); const warnings: string[] = []; let dispatched = false; let receipt: FileReceipt | undefined;
              const finish = (state: FileReceipt['state'], fields: Partial<FileReceipt> = {}): FileReceipt => ({ state, location: request.location, operation: operation.kind, startedAt, completedAt: new Date().toISOString(), warnings, ...fields });
              try {
                if (!gate) throw new FacetError('E_CONTROL_DISABLED', 'File transfers require the authority/control profile');
                const signal = signalFor(options);
                await gate.guard(request.task, request.lease, async current => {
                  if (current.deviceId !== platformAuthorityTarget(request.location.target)) throw new FacetError('E_DEVICE_LEASE_TARGET', 'File lease belongs to another target');
                  const remaining = current.expiresAt - Date.now();
                  if (remaining < 6000) throw new FacetError('E_FILE_LEASE', 'Lease must leave five seconds for cleanup plus transfer time');
                  const active = AbortSignal.any([signal, AbortSignal.timeout(Math.floor(remaining - 5000))]);
                  const device = (await discovery.inventory({ signal: active })).devices.find(d => d.serial === target.serial);
                  if (!device || ['offline', 'unauthorized'].includes(device.state)) throw new FacetError('E_DEVICE_UNAVAILABLE', 'File target is absent/offline/unauthorized');
                  const file = await binary(active); const execute = processes.executor(active);
                  const run: import('../../adapters/files/backend.js').CommandRunner = async (_, args) => {
                    active.throwIfAborted(); if (Date.now() >= current.expiresAt - 5000) throw new FacetError('E_FENCE_STALE', 'Transfer deadline reached');
                    dispatched = true; return checkOutput(await execute(file, args, 120000));
                  };
                  const cleanup: typeof run = async (_, args) => {
                    // Only the adapter's UUID-owned Android staging is passed here; no caller path or automatic retry.
                    if (platform !== 'android' || args.length !== 6 || args[0] !== '-s' || args[1] !== target.serial || args[2] !== 'shell' || args[3] !== 'rm' || args[4] !== '-f' || !/^'\/data\/local\/tmp\/facet-(?:push|pull)-[a-f0-9-]{36}'$/.test(args[5]!)) throw new FacetError('E_FILE_CLEANUP', 'Unexpected cleanup command');
                    try { return checkOutput(await cleanupProcesses.executor(AbortSignal.timeout(4000))(file, args, 4000)); }
                    catch (error) { warnings.push(`Owned remote staging cleanup unknown: ${String(error)}`); return { stdout: '' }; }
                  };
                  const directory = await mkdtemp(join(tmpdir(), 'facet-files-'));
                  try {
                    const local = join(directory, 'payload.bin');
                    if (operation.kind === 'push') {
                      const bytes = await sourceBytes(operation, backend.MAX_DEVICE_PULL_BYTES, active);
                      const hash = createHash('sha256').update(bytes).digest('hex');
                      if (operation.sha256 !== undefined && (!/^[a-fA-F0-9]{64}$/.test(operation.sha256) || operation.sha256.toLowerCase() !== hash)) throw new FacetError('E_FILE_HASH', 'Push source SHA-256 mismatch');
                      await writeFile(local, bytes, { mode: 0o600, signal: active });
                      const response = unwrap(await backend.pushDeviceFile(target, local, run, cleanup));
                      receipt = finish('acknowledged', { transferredBytes: bytes.byteLength, sha256: hash, remotePath: String(response.remotePath) });
                    } else if (operation.kind === 'pull') {
                      const response = unwrap(await backend.pullDeviceFile(target, local, run, cleanup));
                      const info = await lstat(local);
                      if (!info.isFile() || info.size > backend.MAX_DEVICE_PULL_BYTES) throw new FacetError('E_FILE_SIZE', 'Pull must produce one regular file of at most 32 MiB');
                      const bytes = await boundedRead(local, backend.MAX_DEVICE_PULL_BYTES, active);
                      receipt = finish('acknowledged', { bytes, transferredBytes: bytes.byteLength, sha256: createHash('sha256').update(bytes).digest('hex'), remotePath: String(response.remotePath) });
                    } else {
                      const response = unwrap(await backend.removeDeviceFile(target, run));
                      receipt = finish('acknowledged', { remotePath: String(response.remotePath) });
                    }
                  } finally {
                    try { await rm(directory, { recursive: true, force: true }); }
                    catch (error) { warnings.push(`Local staging cleanup failed: ${String(error)}`); }
                  }
                });
                return receipt!;
              } catch (error) {
                const e = error as { code?: string; message?: string };
                if (receipt) { warnings.push(`Authority bookkeeping: ${e.message ?? String(error)}`); return receipt; }
                return finish(dispatched ? 'unknown' : 'not-dispatched', { error: { code: e.code ?? 'E_FILE_OPERATION', message: e.message ?? String(error) } });
              }
            })());
          },
        });
      } };
    },
  };
}

async function boundedRead(path: string, max: number, signal: AbortSignal): Promise<Uint8Array> {
  const handle = await open(path, constants.O_RDONLY | constants.O_NONBLOCK);
  try {
    const info = await handle.stat(); if (!info.isFile() || info.size > max) throw new FacetError('E_FILE_SIZE', 'Source must be a regular file of at most 32 MiB');
    const chunks: Buffer[] = []; let length = 0;
    for await (const chunk of createReadStream('', { fd: handle.fd, autoClose: false, signal })) {
      length += (chunk as Buffer).byteLength; if (length > max) throw new FacetError('E_FILE_SIZE', 'File grew beyond the transfer budget'); chunks.push(chunk as Buffer);
    }
    return Buffer.concat(chunks, length);
  } finally { await handle.close(); }
}
async function sourceBytes(operation: Extract<FileOperation, { kind: 'push' }>, max: number, signal: AbortSignal): Promise<Uint8Array> {
  if (operation.source?.kind === 'bytes' && operation.source.bytes instanceof Uint8Array && operation.source.bytes.byteLength <= max) return operation.source.bytes;
  if (operation.source?.kind !== 'local' || typeof operation.source.path !== 'string' || !operation.source.path || operation.source.path.length > 4096 || operation.source.path.includes('\0')) throw new FacetError('E_FILE_SOURCE', 'Expected bounded bytes or a local file');
  return boundedRead(operation.source.path, max, signal);
}
