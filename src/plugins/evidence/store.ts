import { randomUUID } from 'node:crypto';
import { promises as fs, renameSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import type { Evidence, EvidenceAsset, EvidenceRecord, EvidenceSummary, RetentionPolicy } from '../../contracts/evidence.js';
import type { Observation } from '../../contracts/observation.js';
import { FacetError } from '../../contracts/errors.js';
import { DirectoryLock } from '../../shared/directory-lock.js';
import { serializeOnDir } from '../../shared/serialize.js';
import { digest, fail, filesFor, json, MAX_BYTES, pack, readFiles, safeName, unpack, type Manifest } from './package.js';

const ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
export class EvidenceStore implements Evidence {
  private readonly root: string;
  private pending = new Set<Promise<unknown>>();
  constructor(root: string, private readonly signal: AbortSignal) { this.root = resolve(root); }
  async close(): Promise<void> { await Promise.allSettled([...this.pending]); }
  private path(id: string): string {
    if (!ID.test(id)) throw new FacetError('E_EVIDENCE_ID', 'Expected an evidence UUID');
    return join(this.root, id);
  }
  private run<T>(action: (lock: DirectoryLock) => Promise<T>): Promise<T> {
    const task = serializeOnDir(this.root, async () => {
      this.signal.throwIfAborted();
      const lock = new DirectoryLock(this.root);
      await lock.acquire(randomUUID(), 5000, this.signal);
      try { return await action(lock); } finally { await lock.release(); }
    });
    this.pending.add(task);
    void task.then(() => this.pending.delete(task), () => this.pending.delete(task));
    return task;
  }
  private async read(path: string): Promise<Buffer> {
    const handle = await fs.open(path, 'r');
    try {
      const stat = await handle.stat();
      if (!stat.isFile() || stat.size > MAX_BYTES) fail('Invalid evidence file');
      return await handle.readFile();
    } finally { await handle.close(); }
  }
  private async manifest(id: string): Promise<Manifest> {
    const manifest = JSON.parse((await this.read(join(this.path(id), 'manifest.json'))).toString()) as Manifest;
    if (manifest.version !== 1 || manifest.summary?.id !== id || !Array.isArray(manifest.summary.assets)
      || typeof manifest.summary.pinned !== 'boolean' || !Number.isFinite(Date.parse(manifest.summary.storedAt))) fail('Invalid stored manifest');
    return manifest;
  }
  private async all(): Promise<EvidenceSummary[]> {
    await fs.mkdir(this.root, { recursive: true, mode: 0o700 });
    const result: EvidenceSummary[] = [];
    for (const entry of await fs.readdir(this.root, { withFileTypes: true })) {
      if (entry.isDirectory() && ID.test(entry.name)) result.push((await this.manifest(entry.name)).summary);
    }
    return result.sort((a, b) => b.storedAt.localeCompare(a.storedAt) || b.id.localeCompare(a.id));
  }
  private async get(id: string): Promise<EvidenceRecord> {
    const manifest = await this.manifest(id);
    const files: Record<string, Uint8Array> = { 'manifest.json': json(manifest), 'snapshot.json': await this.read(join(this.path(id), 'snapshot.json')) };
    let total = files['snapshot.json']!.byteLength;
    for (const asset of manifest.summary.assets) {
      safeName(asset.name);
      total += asset.bytes;
      if (total > MAX_BYTES) fail('Evidence exceeds byte budget');
      files[`assets/${asset.name}`] = await this.read(join(this.path(id), 'assets', asset.name));
    }
    return readFiles(files);
  }
  private async put(lock: DirectoryLock, snapshot: Observation, assets: EvidenceAsset[], options: { title?: string; pinned?: boolean }): Promise<EvidenceSummary> {
    const id = randomUUID();
    const title = options.title ?? '';
    if (typeof title !== 'string' || title.length > 1024 || (options.pinned !== undefined && typeof options.pinned !== 'boolean')) fail('Invalid title or pin');
    const summary: EvidenceSummary = {
      id, snapshotId: snapshot.id, storedAt: new Date().toISOString(), completedAt: snapshot.completedAt,
      target: snapshot.target, nodes: snapshot.nodes.length, title, pinned: options.pinned ?? Boolean(title), bytes: 0,
      assets: assets.map(({ bytes, ...meta }) => ({ ...meta, bytes: bytes.byteLength, sha256: digest(bytes) })),
    };
    const files = filesFor({ summary, snapshot, assets });
    // Validate the same envelope used for import before committing local input.
    readFiles(files);
    summary.bytes = Object.values(files).reduce((sum, b) => sum + b.byteLength, 0);
    for (let i = 0; i < 3; i++) {
      files['manifest.json'] = json({ version: 1, summary, snapshotHash: digest(files['snapshot.json']!) } satisfies Manifest);
      summary.bytes = Object.values(files).reduce((sum, b) => sum + b.byteLength, 0);
    }
    const stage = join(this.root, `.tmp-${id}`);
    try {
      await fs.mkdir(join(stage, 'assets'), { recursive: true, mode: 0o700 });
      for (const [name, bytes] of Object.entries(files)) await fs.writeFile(join(stage, name), bytes, { mode: 0o600, flag: 'wx' });
      this.signal.throwIfAborted();
      lock.commit(() => renameSync(stage, this.path(id)));
    } finally { await fs.rm(stage, { force: true, recursive: true }); }
    return structuredClone(summary);
  }
  save(snapshot: Observation, assets: EvidenceAsset[] = [], options: { title?: string; pinned?: boolean } = {}): Promise<EvidenceSummary> {
    const input = structuredClone({ snapshot, assets, options });
    return this.run(lock => this.put(lock, input.snapshot, input.assets, input.options));
  }
  list(): Promise<EvidenceSummary[]> { return this.run(() => this.all()); }
  load(id: string): Promise<EvidenceRecord> { return this.run(() => this.get(id)); }
  export(id: string): Promise<Uint8Array> { return this.run(async () => pack(await this.get(id))); }
  import(bytes: Uint8Array): Promise<EvidenceSummary> {
    const copy = Uint8Array.from(bytes);
    return this.run(async lock => { const record = await unpack(copy); return this.put(lock, record.snapshot, record.assets, { title: record.summary.title, pinned: record.summary.pinned }); });
  }
  pin(id: string, pinned: boolean): Promise<void> {
    return this.run(async lock => {
      if (typeof pinned !== 'boolean') fail('Expected boolean pin');
      const manifest = await this.manifest(id);
      const oldBytes = json(manifest).byteLength;
      manifest.summary.pinned = pinned;
      manifest.summary.bytes += json(manifest).byteLength - oldBytes;
      const file = join(this.path(id), 'manifest.json');
      const temp = `${file}.${randomUUID()}.tmp`;
      try { await fs.writeFile(temp, json(manifest), { mode: 0o600 }); this.signal.throwIfAborted(); lock.commit(() => renameSync(temp, file)); }
      finally { await fs.rm(temp, { force: true }); }
    });
  }
  remove(id: string): Promise<void> { return this.run(async lock => { await this.manifest(id); this.signal.throwIfAborted(); lock.commit(() => rmSync(this.path(id), { recursive: true })); }); }
  prune(policy: RetentionPolicy): Promise<{ removed: string[]; bytes: number; count: number; overLimit: boolean }> {
    for (const value of Object.values(policy)) if (!Number.isSafeInteger(value) || value < 0) fail('Retention limits must be nonnegative integers');
    return this.run(async lock => {
      const records = await this.all();
      let bytes = records.reduce((sum, r) => sum + r.bytes, 0); let count = records.length;
      const removed: string[] = [];
      const over = () => (policy.maxBytes !== undefined && bytes > policy.maxBytes) || (policy.maxCount !== undefined && count > policy.maxCount);
      for (const record of records.slice(1).reverse()) {
        if (record.pinned || (!over() && !(policy.maxAgeMs !== undefined && Date.now() - Date.parse(record.storedAt) > policy.maxAgeMs))) continue;
        this.signal.throwIfAborted(); lock.commit(() => rmSync(this.path(record.id), { recursive: true }));
        removed.push(record.id); bytes -= record.bytes; count--;
      }
      return { removed, bytes, count, overLimit: over() };
    });
  }
}
