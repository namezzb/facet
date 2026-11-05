import { createHash, randomUUID } from 'node:crypto';
import { mkdir, open, readFile, rename, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { FacetError } from '../../contracts/errors.js';

/** Adapted from the action journal: reserve once, preserve unknown after process interruption. */
export async function claimExecution<T>(directory: string, requestId: string, input: unknown, pending: T): Promise<{ existing?: T; finish?: (result: T) => Promise<void> }> {
  if (!/^[a-zA-Z0-9_-]{1,96}$/.test(requestId)) throw new FacetError('E_REQUEST_ID', 'requestId must be 1..96 letters, digits, underscores or dashes');
  await mkdir(directory, { recursive: true, mode: 0o700 });
  const path = join(directory, `${requestId}.json`);
  const fingerprint = createHash('sha256').update(JSON.stringify(input)).digest('hex');
  let file;
  try { file = await open(path, 'wx', 0o600); }
  catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error;
    const existing = JSON.parse(await readFile(path, 'utf8')) as { fingerprint: string; result: T };
    if (existing.fingerprint !== fingerprint) throw new FacetError('E_REQUEST_REUSE', 'requestId already belongs to different input');
    return { existing: existing.result };
  }
  try { await file.writeFile(JSON.stringify({ fingerprint, result: pending })); await file.sync(); }
  finally { await file.close(); }
  return { async finish(result) {
    const temp = `${path}.${randomUUID()}.tmp`;
    try {
      const output = await open(temp, 'wx', 0o600);
      try { await output.writeFile(JSON.stringify({ fingerprint, result })); await output.sync(); }
      finally { await output.close(); }
      await rename(temp, path);
    } finally { await rm(temp, { force: true }); }
  } };
}
