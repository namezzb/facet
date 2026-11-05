// Migrated from shared/zip-async.ts. Keep fflate external: its workers serialize function source.
import { unzip, zip, type AsyncUnzipOptions, type AsyncZipOptions, type Unzipped, type Zippable } from 'fflate';

/** Promise 化的 fflate 异步 zip：压缩在 worker 线程，主线程不阻塞。 */
export function zipAsync(data: Zippable, opts: AsyncZipOptions = {}): Promise<Uint8Array> {
  return new Promise((resolve, reject) => {
    zip(data, opts, (err, out) => {
      if (err) reject(err);
      else resolve(out);
    });
  });
}

/** Promise 化的 fflate 异步 unzip：解压在 worker，filter 抛错保持 fail-closed。 */
export function unzipAsync(data: Uint8Array, opts: AsyncUnzipOptions = {}): Promise<Unzipped> {
  return new Promise((resolve, reject) => {
    unzip(data, opts, (err, out) => {
      if (err) reject(err);
      else resolve(out);
    });
  });
}
