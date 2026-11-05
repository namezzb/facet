// Migrated from plugins/installer/lock.ts; explicit root, no global configuration or server logger.
import * as fs from 'node:fs';
import * as path from 'node:path';
import { randomUUID } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';

export interface LockInfo {
  pid: number;
  instanceId: string;
  startedAt: string;
  leaseTimeoutMs: number;
}

const DEFAULT_LOCK_TIMEOUT_MS = 30_000;
const OWNER_FILE = /^owner-[0-9a-f-]{36}\.json$/;
const log = { warn: (message: string, details: unknown) => console.error(message, details) };
interface LockEntry { name: string; stat: fs.Stats; owner: boolean; lease: number; }

export class CatalogLockLostError extends Error {
  readonly code = 'E_CATALOG_LOCK_LOST';
  constructor() { super('Catalog lock lease or ownership was lost'); }
}

/** Local filesystem lease. PID is diagnostic only: it may be reused or namespaced. */
export class DirectoryLock {
  private readonly lockDir: string;
  private owner: { file: string; fd: number } | undefined;
  private heartbeat?: ReturnType<typeof setInterval>;
  private held = false;

  constructor(root: string, private readonly leaseTimeoutMs = DEFAULT_LOCK_TIMEOUT_MS) {
    if (!Number.isFinite(leaseTimeoutMs) || leaseTimeoutMs <= 0) throw new Error('Lock lease must be finite and positive');
    this.lockDir = path.join(root, 'locks', 'catalog.lock');
  }

  /** Infinity is reserved for capacity-bounded queue admission; shutdown can abort it. */
  async acquire(instanceId: string, timeoutMs = DEFAULT_LOCK_TIMEOUT_MS, signal?: AbortSignal): Promise<void> {
    if (this.owner) throw new Error('Lock instance is already acquired');
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      signal?.throwIfAborted();
      if (this.tryAcquire(instanceId)) return;
      if (this.tryCleanStaleLock()) continue;
      await sleep(Math.min(200, Math.max(1, deadline - Date.now())), undefined, { signal });
    }
    throw new Error(`Failed to acquire catalog lock within ${timeoutMs}ms. Another operation may be in progress.`);
  }

  /** A stale owner removes only its own nonce, never a replacement owner's metadata. */
  async release(): Promise<void> {
    clearInterval(this.heartbeat);
    const owner = this.owner;
    this.owner = undefined;
    this.held = false;
    if (!owner) return;
    fs.closeSync(owner.fd);
    try { fs.unlinkSync(owner.file); } catch (error) { if (missing(error)) return; throw error; }
    try { fs.rmdirSync(this.lockDir); } catch (error) {
      if (!missing(error) && (error as NodeJS.ErrnoException).code !== 'ENOTEMPTY') throw error;
    }
  }

  get isHeld(): boolean { return this.held; }

  /** Fail closed after suspension/expiry. Renewal cannot resurrect an expired holder. */
  assertHeld(): void {
    if (!this.held || !this.owner) throw new CatalogLockLostError();
    try {
      const current = fs.statSync(this.owner.file);
      const opened = fs.fstatSync(this.owner.fd);
      if (current.ino !== opened.ino || current.dev !== opened.dev || Date.now() - current.mtimeMs >= this.leaseTimeoutMs) {
        throw new CatalogLockLostError();
      }
    } catch (error) {
      this.held = false;
      clearInterval(this.heartbeat);
      if (missing(error)) throw new CatalogLockLostError();
      throw error;
    }
  }

  /** Queue commits do not yield between ownership validation, renewal and atomic mutation. */
  commit<T>(action: () => T): T {
    this.renew();
    return action();
  }

  private renew(): void {
    this.assertHeld();
    const now = new Date();
    // The descriptor refers to this acquisition's inode, even if the path was reclaimed.
    fs.futimesSync(this.owner!.fd, now, now);
  }

  private tryAcquire(instanceId: string): boolean {
    fs.mkdirSync(path.dirname(this.lockDir), { recursive: true });
    try { fs.mkdirSync(this.lockDir); }
    catch (error) { if ((error as NodeJS.ErrnoException).code === 'EEXIST') return false; throw error; }
    const file = path.join(this.lockDir, `owner-${randomUUID()}.json`);
    let fd: number | undefined;
    try {
      fd = fs.openSync(file, 'wx', 0o600);
      const info: LockInfo = { pid: process.pid, instanceId, startedAt: new Date().toISOString(), leaseTimeoutMs: this.leaseTimeoutMs };
      fs.writeFileSync(fd, JSON.stringify(info));
      // A process paused between mkdir and metadata publication must not join a new owner.
      if (fs.readdirSync(this.lockDir).some(name => name !== path.basename(file))) throw new CatalogLockLostError();
      this.owner = { file, fd }; this.held = true;
      this.renew();
      this.heartbeat = setInterval(() => {
        try { this.renew(); } catch { this.held = false; clearInterval(this.heartbeat); }
      }, Math.max(1, Math.floor(this.leaseTimeoutMs / 3)));
      this.heartbeat.unref();
      return true;
    } catch (error) {
      this.owner = undefined; this.held = false;
      if (fd !== undefined) fs.closeSync(fd);
      try { fs.unlinkSync(file); } catch { /* only our own unpublished token */ }
      try { fs.rmdirSync(this.lockDir); } catch { /* a replacement may already own it */ }
      if (missing(error) || error instanceof CatalogLockLostError) return false;
      throw error;
    }
  }

  private tryCleanStaleLock(): boolean {
    let quarantine: string | undefined;
    let moved = 0;
    try {
      const directory = fs.lstatSync(this.lockDir);
      if (!directory.isDirectory()) throw new Error('Catalog lock path must be a directory');
      const entries = this.lockEntries();
      // Do not disturb an active owner or a freshly published/modified unknown entry.
      if (entries.some(entry => Date.now() - entry.stat.mtimeMs < entry.lease)) return false;
      // A fresh mkdir may still belong to a paused acquirer, even when someone copied
      // an old backup into it. Empty and unknown-only directories get the same grace.
      if ((!entries.length || entries.some(entry => !entry.owner)) && Date.now() - directory.mtimeMs < DEFAULT_LOCK_TIMEOUT_MS) return false;
      for (const entry of entries) {
        if (!sameInode(directory, fs.lstatSync(this.lockDir))) return false;
        const file = path.join(this.lockDir, entry.name);
        const current = fs.lstatSync(file);
        if (!sameInode(current, entry.stat) || current.mtimeMs !== entry.stat.mtimeMs || current.ctimeMs !== entry.stat.ctimeMs) return false;
        if (entry.owner) fs.unlinkSync(file);
        else {
          if (!quarantine) {
            quarantine = path.join(path.dirname(this.lockDir), 'quarantine', randomUUID());
            fs.mkdirSync(quarantine, { recursive: true, mode: 0o700 });
          }
          const latest = fs.lstatSync(file);
          if (!sameInode(directory, fs.lstatSync(this.lockDir)) || !sameInode(latest, entry.stat)
            || latest.mtimeMs !== entry.stat.mtimeMs || latest.ctimeMs !== entry.stat.ctimeMs) return false;
          // Preserve bytes/directories/symlinks without following targets or replacing
          // the entire lock directory, which could already belong to a new acquirer.
          try { fs.renameSync(file, path.join(quarantine, entry.name)); }
          catch (error) {
            // Concurrent reclaimers can get EINVAL as well as ENOENT from rename
            // on macOS. Yield only if the source has actually disappeared/changed;
            // an unchanged source means a real I/O failure, which must surface.
            let remaining: fs.Stats;
            try { remaining = fs.lstatSync(file); }
            catch (checkError) { if (missing(checkError)) return true; throw error; }
            if (!sameInode(remaining, entry.stat) || remaining.mtimeMs !== entry.stat.mtimeMs || remaining.ctimeMs !== entry.stat.ctimeMs) return false;
            throw error;
          }
          moved++;
        }
      }
      if (!sameInode(directory, fs.lstatSync(this.lockDir))) return false;
      // Never recursively remove: a concurrently published new token prevents rmdir.
      fs.rmdirSync(this.lockDir);
      return true;
    } catch (error) {
      if (missing(error)) return true;
      if ((error as NodeJS.ErrnoException).code === 'ENOTEMPTY') return false;
      throw error;
    } finally {
      if (quarantine && moved) log.warn('stale lock entries quarantined', { recoveryId: path.basename(quarantine), entries: moved });
      else if (quarantine) { try { fs.rmdirSync(quarantine); } catch { /* retain evidence after a partial filesystem failure */ } }
    }
  }

  private lockEntries(): LockEntry[] {
    return fs.readdirSync(this.lockDir).map(name => {
      const file = path.join(this.lockDir, name);
      const stat = fs.lstatSync(file);
      const owner = OWNER_FILE.test(name) && stat.isFile();
      let lease = DEFAULT_LOCK_TIMEOUT_MS;
      if (owner) {
        try {
          const info = JSON.parse(fs.readFileSync(file, 'utf8')) as LockInfo;
          if (Number.isFinite(info.leaseTimeoutMs) && info.leaseTimeoutMs > 0) lease = info.leaseTimeoutMs;
        } catch { /* malformed owner metadata still has a finite expiry */ }
      }
      return { name, stat, owner, lease };
    });
  }
}

function missing(error: unknown): boolean { return (error as NodeJS.ErrnoException).code === 'ENOENT'; }
function sameInode(a: fs.Stats, b: fs.Stats): boolean { return a.ino === b.ino && a.dev === b.dev; }
