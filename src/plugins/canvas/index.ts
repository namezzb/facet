import { randomUUID } from 'node:crypto';
import { mkdir, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises';
import { basename, join } from 'node:path';
import { canvases } from '../../contracts/canvas.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { DirectoryLock } from '../../shared/directory-lock.js';
import { applyCanvasOperations, emptyCanvas, summarizeCanvas, validateCanvasDocument } from '../../adapters/canvas/document.js';

const ID = /^[0-9a-f-]{36}$/;
export function canvasPlugin(directory: string): PluginDefinition {
  return { id: 'builtin.canvases', title: '世界画布', description: '持久泳道/设备槽/证据编排；op 批次原子提交。', provides: [canvases], requires: [],
    load: async () => ({ async activate(ctx) {
      const root = join(directory, 'canvases'); await mkdir(root, { recursive: true });
      let queue = Promise.resolve();
      const serial = <T>(body: () => Promise<T>) => { const task = queue.then(body, body); queue = task.then(() => {}, () => {}); return task; };
      const file = (id: string) => { if (!ID.test(id)) throw new FacetError('E_CANVAS_INPUT', 'Invalid canvas id'); return join(root, `${id}.json`); };
      const read = async (id: string) => {
        try { return validateCanvasDocument(JSON.parse(await readFile(file(id), 'utf8'))); }
        catch (error) { if ((error as NodeJS.ErrnoException).code === 'ENOENT') throw new FacetError('E_CANVAS_NOT_FOUND', 'Canvas not found'); throw error; }
      };
      const transaction = <T>(body: (lock: DirectoryLock) => Promise<T>) => serial(async () => {
        const lock = new DirectoryLock(root); await lock.acquire(randomUUID(), 30000, ctx.signal);
        try { return await body(lock); } finally { await lock.release(); }
      });
      const write = async (document: ReturnType<typeof validateCanvasDocument>, lock: DirectoryLock) => {
        const bytes = JSON.stringify(document, null, 2);
        if (Buffer.byteLength(bytes) > 4 * 1024 * 1024) throw new FacetError('E_CANVAS_BUDGET', 'Canvas exceeds 4 MiB');
        const target = file(document.id); const temporary = join(root, `.${basename(target)}.${randomUUID()}.tmp`);
        await writeFile(temporary, bytes, { mode: 0o600, flag: 'wx' });
        try { lock.commit(() => {}); await rename(temporary, target); } finally { await rm(temporary, { force: true }).catch(() => {}); }
      };
      ctx.effect('canvas transactions', () => async () => { await queue; });
      ctx.provide(canvases, {
        list: () => serial(async () => {
          const names = (await readdir(root)).filter(name => ID.test(name.replace(/\.json$/, '')) && name.endsWith('.json'));
          const documents = await Promise.all(names.map(name => read(name.slice(0, -5))));
          return documents.map(summarizeCanvas).sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
        }),
        get: id => serial(() => read(id)),
        create: input => transaction(async lock => {
          const id = input?.id ?? randomUUID();
          try { await read(id); throw new FacetError('E_CANVAS_CONFLICT', 'Canvas id already exists'); } catch (error) { if ((error as { code?: string }).code !== 'E_CANVAS_NOT_FOUND') throw error; }
          const document = emptyCanvas(input?.name ?? '', id); await write(document, lock); return document;
        }),
        apply: (id, revision, operations) => transaction(async lock => {
          const current = await read(id); if (current.revision !== revision) throw new FacetError('E_CANVAS_REVISION', 'Canvas revision conflict', { current: current.revision });
          const next = applyCanvasOperations(current, operations); if (next.revision !== current.revision) await write(next, lock); return next;
        }),
        remove: (id, revision) => transaction(async lock => {
          const current = await read(id); if (current.revision !== revision) throw new FacetError('E_CANVAS_REVISION', 'Canvas revision conflict', { current: current.revision });
          lock.commit(() => {}); await rm(file(id));
        }),
      });
    } }),
  };
}
