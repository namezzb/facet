import { randomUUID } from 'node:crypto';
import { appendFile, mkdir, readFile, readdir, rename, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { deviceLogs, type LogCaptureRequest, type LogPlatform } from '../../contracts/logs.js';
import { logArchive, type ArchivedLogEntry, type LogArchiveSummary, type LogMarker } from '../../contracts/log-archive.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { zipAsync } from '../../shared/zip.js';

interface Active { summary: LogArchiveSummary; controller: AbortController; promise: Promise<void>; segmentBytes: number; part: number; nextSequence: number; queue: Promise<void> }
const safeId = (id: string) => { if (!/^[a-f0-9-]{36}$/.test(id)) throw new FacetError('E_LOG_ARCHIVE_ID', 'Invalid archive id'); return id; };

export function logArchivePlugin(platform: LogPlatform, directory: string): PluginDefinition {
  return { id: `builtin.log-archive-${platform}`, title: `${platform} 持久日志`, description: '轮询有界平台日志并落盘轮转，支持 marker、回读和导出。', provides: [logArchive[platform]], requires: [deviceLogs[platform]],
    load: async () => ({ async activate(ctx) {
      const logs = ctx.use(deviceLogs[platform]); const root = join(directory, 'logs', platform); await mkdir(root, { recursive: true }); const active = new Map<string, Active>();
      const manifestPath = (id: string) => join(root, safeId(id), 'manifest.json');
      const persist = async (summary: LogArchiveSummary) => { const path = manifestPath(summary.id); const temp = `${path}.${randomUUID()}.tmp`; await writeFile(temp, JSON.stringify(summary, null, 2), { mode: 0o600, flag: 'wx' }); await rename(temp, path); };
      const load = async (id: string): Promise<LogArchiveSummary> => { try { const value = JSON.parse(await readFile(manifestPath(id), 'utf8')) as LogArchiveSummary; if (!value || value.id !== id || value.platform !== platform) throw new Error('shape'); return value; } catch (error) { throw new FacetError('E_LOG_ARCHIVE_NOT_FOUND', `Cannot read archive ${id}: ${String(error)}`); } };
      const append = async (session: Active, entry: ArchivedLogEntry) => {
        const work = session.queue.then(async () => {
          const line = `${JSON.stringify(entry)}\n`; const bytes = Buffer.byteLength(line);
          if (session.summary.bytes + bytes > 64 * 1024 * 1024) throw new FacetError('E_LOG_ARCHIVE_BUDGET', 'Archive exceeds 64 MiB');
          const current = join(root, session.summary.id, `part-${String(session.part).padStart(4, '0')}.ndjson`);
          const size = (await stat(current).catch(() => null))?.size ?? 0; if (size && size + bytes > session.segmentBytes) session.part++;
          await appendFile(join(root, session.summary.id, `part-${String(session.part).padStart(4, '0')}.ndjson`), line, { mode: 0o600 });
          session.summary.bytes += bytes; session.summary.segments = session.part + 1;
          if (entry.type === 'marker') session.summary.markers++; else session.summary.entries++;
        });
        session.queue = work.catch(() => {}); await work;
      };
      ctx.provide(logArchive[platform], {
        async start(input) {
          if (active.size >= 4) throw new FacetError('E_LOG_ARCHIVE_BUSY', 'At most four persistent log sessions per platform');
          if (!Number.isSafeInteger(input.durationMs) || input.durationMs < 100 || input.durationMs > 30 * 60 * 1000) throw new FacetError('E_LOG_ARCHIVE_BUDGET', 'durationMs must be 100..1800000');
          const segmentBytes = input.segmentBytes ?? 4 * 1024 * 1024; if (!Number.isSafeInteger(segmentBytes) || segmentBytes < 65536 || segmentBytes > 16 * 1024 * 1024) throw new FacetError('E_LOG_ARCHIVE_BUDGET', 'segmentBytes must be 64 KiB..16 MiB');
          const id = randomUUID(); const folder = join(root, id); await mkdir(folder, { recursive: false, mode: 0o700 }); const controller = new AbortController();
          const summary: LogArchiveSummary = { id, platform, target: structuredClone(input.target), bundleId: input.bundleId, state: 'running', startedAt: new Date().toISOString(), entries: 0, markers: 0, bytes: 0, segments: 1 };
          const session: Active = { summary, controller, promise: Promise.resolve(), segmentBytes, part: 0, nextSequence: 1, queue: Promise.resolve() }; active.set(id, session); await persist(summary);
          session.promise = ctx.task(`persistent logs ${platform}/${id}`, async lifetime => {
            const started = Date.now(); let error: unknown;
            try {
              while (!controller.signal.aborted && Date.now() - started < input.durationMs) {
                const durationMs = Math.max(100, Math.min(60000, input.durationMs - (Date.now() - started)));
                const request: LogCaptureRequest = { ...input, durationMs, maxEntries: input.maxEntries ?? 2000, maxBytes: input.maxBytes ?? 4 * 1024 * 1024 };
                const result = await logs.capture(request, { signal: AbortSignal.any([lifetime, controller.signal]), timeoutMs: Math.min(120000, durationMs + 30000) });
                for (const entry of result.entries) await append(session, { ...entry, archiveSequence: session.nextSequence++ });
                if (result.reason === 'error') throw new FacetError('E_LOG_ARCHIVE_CAPTURE', result.warnings.join('; ') || 'Log collector failed');
              }
            } catch (caught) { if (!controller.signal.aborted && !lifetime.aborted) error = caught; }
            summary.state = error ? 'failed' : controller.signal.aborted || lifetime.aborted ? 'stopped' : 'completed'; summary.completedAt = new Date().toISOString(); if (error) summary.error = String(error); await persist(summary); active.delete(id);
          });
          void session.promise.catch(error => ctx.log(`persistent log ${id} failed: ${String(error)}`)); return structuredClone(summary);
        },
        async mark(id, label, data) {
          const session = active.get(safeId(id)); if (!session || session.summary.state !== 'running') throw new FacetError('E_LOG_ARCHIVE_STATE', 'Archive is not running');
          if (!label || label.length > 512 || data !== undefined && Buffer.byteLength(JSON.stringify(data)) > 65536) throw new FacetError('E_LOG_MARKER', 'Invalid marker');
          const marker: LogMarker = { type: 'marker', sequence: session.nextSequence++, timestamp: new Date().toISOString(), label, ...(data ? { data: structuredClone(data) } : {}) };
          await append(session, marker); await persist(session.summary); return marker;
        },
        async stop(id) { const session = active.get(safeId(id)); if (!session) return load(id); session.controller.abort(); await session.promise; await session.queue; return structuredClone(session.summary); },
        async list() { const ids = (await readdir(root, { withFileTypes: true })).filter(row => row.isDirectory() && /^[a-f0-9-]{36}$/.test(row.name)).map(row => row.name); const rows = await Promise.all(ids.map(id => load(id).catch(() => null))); return rows.filter((row): row is LogArchiveSummary => row !== null).sort((a, b) => b.startedAt.localeCompare(a.startedAt)); },
        async read(id, options = {}) {
          const summary = active.get(safeId(id))?.summary ?? await load(id); const after = options.after ?? 0; const limit = options.limit ?? 1000;
          if (!Number.isSafeInteger(after) || after < 0 || !Number.isSafeInteger(limit) || limit < 1 || limit > 5000) throw new FacetError('E_LOG_ARCHIVE_READ', 'Invalid cursor/limit');
          const entries: ArchivedLogEntry[] = [];
          for (let part = 0; part < summary.segments && entries.length < limit; part++) {
            const text = await readFile(join(root, id, `part-${String(part).padStart(4, '0')}.ndjson`), 'utf8').catch(() => '');
            for (const line of text.split('\n')) { if (!line || entries.length >= limit) continue; const row = JSON.parse(line) as ArchivedLogEntry; const cursor = row.type === 'marker' ? row.sequence : row.archiveSequence; if (cursor > after) entries.push(row); }
          }
          const cursor = entries.reduce((value, row) => Math.max(value, row.type === 'marker' ? row.sequence : row.archiveSequence), after); return { summary: structuredClone(summary), entries, cursor };
        },
        async export(id) {
          const summary = active.get(safeId(id))?.summary ?? await load(id); const files: Record<string, Uint8Array> = { 'manifest.json': new TextEncoder().encode(JSON.stringify(summary, null, 2)) };
          for (let part = 0; part < summary.segments; part++) { const name = `part-${String(part).padStart(4, '0')}.ndjson`; files[name] = new Uint8Array(await readFile(join(root, id, name))); }
          return zipAsync(files, { level: 6 });
        },
      });
    } }),
  };
}
