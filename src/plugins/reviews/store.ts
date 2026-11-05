import { randomUUID } from 'node:crypto';
import { promises as fs, renameSync } from 'node:fs';
import { join, resolve } from 'node:path';
import type { ReviewRecord } from '../../contracts/reviews.js';
import { DirectoryLock } from '../../shared/directory-lock.js';
import { serializeOnDir } from '../../shared/serialize.js';
import { fail, MAX_STORE_BYTES, object, record, uuid } from '../../adapters/reviews/validation.js';

export interface ReviewData { schema: 'facet.reviews.v1'; storeId: string; records: ReviewRecord[]; nextOrdinal: number }
/** Adapts review-store atomic rename, with reload-under-lock for short-lived CLI writers. */
export class ReviewStore {
  private readonly root: string;
  private readonly pending = new Set<Promise<unknown>>();
  constructor(root: string, private readonly lifetime: AbortSignal) { this.root = resolve(root); }
  async close(): Promise<void> { await Promise.allSettled([...this.pending]); }
  run<T>(write: boolean, action: (data: ReviewData) => Promise<T> | T): Promise<T> {
    const operation = serializeOnDir(this.root, async () => {
      this.lifetime.throwIfAborted();
      const lock = new DirectoryLock(this.root);
      await lock.acquire(randomUUID(), 5000, this.lifetime);
      const file = join(this.root, 'reviews.json');
      const temp = join(this.root, `.reviews-${randomUUID()}.tmp`);
      try {
        let data: ReviewData;
        try {
          const handle = await fs.open(file, 'r');
          let bytes: Buffer;
          try {
            const stat = await handle.stat(); const size = stat.size;
            if (!stat.isFile() || size > MAX_STORE_BYTES) fail('Invalid or oversized review store');
            const buffer = Buffer.alloc(size + 1); let count = 0;
            while (count < buffer.length) {
              const { bytesRead } = await handle.read(buffer, count, buffer.length - count, count);
              if (!bytesRead) break; count += bytesRead;
            }
            if (count !== size) fail('Review store changed while reading');
            bytes = buffer.subarray(0, count);
          } finally { await handle.close(); }
          const parsed: unknown = JSON.parse(bytes.toString());
          if (!object(parsed) || parsed.schema !== 'facet.reviews.v1' || !Array.isArray(parsed.records) || parsed.records.length > 5000 || !Number.isSafeInteger(parsed.nextOrdinal) || (parsed.nextOrdinal as number) < 1) fail('Invalid review store; refusing to replace it');
          uuid(parsed.storeId); parsed.records.forEach(record);
          if (new Set(parsed.records.map(r => r.id)).size !== parsed.records.length || parsed.records.some(r => r.ordinal >= (parsed.nextOrdinal as number))) fail('Invalid review ids/ordinals');
          data = parsed as unknown as ReviewData;
        } catch (error) {
          if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
          data = { schema: 'facet.reviews.v1', storeId: randomUUID(), records: [], nextOrdinal: 1 };
        }
        const result = await action(data);
        if (write) {
          if (data.records.length > 5000) fail('Review store is full'); data.records.forEach(record);
          if (!Number.isSafeInteger(data.nextOrdinal) || data.nextOrdinal < 1 || data.records.some(r => r.ordinal >= data.nextOrdinal)) fail('Invalid next ordinal');
          const bytes = Buffer.from(JSON.stringify(data));
          if (bytes.byteLength > MAX_STORE_BYTES) fail('Review store exceeds byte limit');
          await fs.mkdir(this.root, { recursive: true, mode: 0o700 });
          await fs.writeFile(temp, bytes, { mode: 0o600, flag: 'wx' });
          this.lifetime.throwIfAborted(); lock.commit(() => renameSync(temp, file));
        }
        return structuredClone(result);
      } finally { try { await fs.rm(temp, { force: true }); } finally { await lock.release(); } }
    });
    this.pending.add(operation); void operation.then(() => this.pending.delete(operation), () => this.pending.delete(operation));
    return operation;
  }
}
