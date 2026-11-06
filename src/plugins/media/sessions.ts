import { randomUUID } from 'node:crypto';
import { mediaSessions, type MediaSessionSummary } from '../../contracts/media-sessions.js';
import type { CapturedMediaFrame } from '../../contracts/media.js';
import { sdkEvents, sdkMedia, type SdkMessage } from '../../contracts/streams.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

interface Row { cursor: number; frame?: CapturedMediaFrame; event?: { cursor: number; receivedAt: string; name: string; data: unknown } }
interface Session { summary: MediaSessionSummary; rows: Row[]; controller: AbortController; promise: Promise<void>; maxFrames: number; maxBytes: number }
const object = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value);
const idOf = (id: string) => { if (!/^[a-f0-9-]{36}$/.test(id)) throw new FacetError('E_MEDIA_SESSION_ID', 'Invalid media session id'); return id; };

export function mediaSessionsPlugin(): PluginDefinition {
  return { id: 'builtin.media-sessions', title: '轮询媒体会话', description: '把 SDK 流转换为有界轮询缓冲，供轻量 Web/CLI 预览音视频与触点事件。', provides: [mediaSessions], requires: [sdkMedia, sdkEvents],
    load: async () => {
      const [video, audio, sps] = await Promise.all([import('../../adapters/media/video-frame.js'), import('../../adapters/media/audio-frame.js'), import('../../adapters/media/h264-sps.js')]);
      return { activate(ctx) {
        const media = ctx.use(sdkMedia); const events = ctx.use(sdkEvents); const sessions = new Map<string, Session>();
        const prune = () => { const completed = [...sessions.values()].filter(row => row.summary.state !== 'running').sort((a, b) => (b.summary.completedAt ?? '').localeCompare(a.summary.completedAt ?? '')); for (const row of completed.slice(8)) sessions.delete(row.summary.id); };
        const add = (session: Session, row: Omit<Row, 'cursor'>) => {
          const cursor = ++session.summary.cursor; const value = { cursor, ...row }; session.rows.push(value);
          if (value.frame) { session.summary.retainedFrames++; session.summary.retainedBytes += value.frame.bytes.byteLength; }
          while (session.summary.retainedFrames > session.maxFrames || session.summary.retainedBytes > session.maxBytes) {
            const removed = session.rows.findIndex(item => item.frame !== undefined); if (removed < 0) break; const [old] = session.rows.splice(removed, 1); session.summary.retainedFrames--; session.summary.retainedBytes -= old!.frame!.bytes.byteLength; session.summary.dropped++;
          }
          if (session.rows.length > session.maxFrames + 256) session.rows.splice(0, session.rows.length - session.maxFrames - 256);
        };
        const parse = (message: SdkMessage): CapturedMediaFrame | null => {
          if (message.kind === 'binary') {
            const payload = Buffer.from(message.bytes); const sound = audio.parseAudioStreamFramePayload(payload);
            if (sound) return { codec: 'opus', sequence: sound.seq, ptsUs: sound.pts, config: sound.config, bytes: Uint8Array.from(sound.data), receivedAt: message.receivedAt };
            const frame = video.parseVideoStreamFramePayload(payload); if (!frame) return null; const dimensions = sps.parseH264SpsDimensions(frame.nal);
            return { codec: 'h264', sequence: frame.seq, ptsUs: frame.pts, keyframe: frame.keyframe, bytes: Uint8Array.from(frame.nal), receivedAt: message.receivedAt, ...(frame.captureWallTsUs !== undefined ? { captureWallTsUs: frame.captureWallTsUs } : {}), ...(dimensions ?? {}) };
          }
          if (message.kind !== 'event' || message.name !== 'liveViewFrame' || !object(message.data)) return null; const data = message.data;
          if (data.fmt !== 'jpeg' || typeof data.data !== 'string' || !Number.isSafeInteger(data.seq) || !Number.isSafeInteger(data.w) || !Number.isSafeInteger(data.h)) return null;
          const bytes = Buffer.from(data.data, 'base64'); if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
          return { codec: 'jpeg', sequence: data.seq as number, width: data.w as number, height: data.h as number, bytes, receivedAt: message.receivedAt };
        };
        ctx.provide(mediaSessions, {
          async start(input) {
            prune(); if ([...sessions.values()].some(row => row.summary.state === 'running')) throw new FacetError('E_MEDIA_BUSY', 'One live media session per SDK connection');
            const maxFrames = input.maxFrames ?? 120; const maxBytes = input.maxBytes ?? 32 * 1024 * 1024;
            if (!Number.isSafeInteger(maxFrames) || maxFrames < 1 || maxFrames > 240 || !Number.isSafeInteger(maxBytes) || maxBytes < 1 || maxBytes > 64 * 1024 * 1024) throw new FacetError('E_MEDIA_BUDGET', 'maxFrames 1..240 and maxBytes <=64 MiB');
            const id = randomUUID(); const controller = new AbortController(); const summary: MediaSessionSummary = { id, state: 'running', sessionId: input.sessionId, startedAt: new Date().toISOString(), cursor: 0, retainedFrames: 0, retainedBytes: 0, dropped: 0, invalid: 0, events: 0 };
            const session: Session = { summary, rows: [], controller, promise: Promise.resolve(), maxFrames, maxBytes }; sessions.set(id, session);
            session.promise = ctx.task(`media session ${id}`, async lifetime => {
              const signal = AbortSignal.any([lifetime, controller.signal]); const eventLifetime = new AbortController();
              events.listen(message => { if (message.kind === 'event' && ['userInteraction', 'touchVisualizerState', 'touchVisualizer'].includes(message.name)) { summary.events++; add(session, { event: { cursor: summary.cursor + 1, receivedAt: message.receivedAt, name: message.name, data: structuredClone(message.data) } }); } }, eventLifetime.signal, { names: ['userInteraction', 'touchVisualizerState', 'touchVisualizer'] });
              try {
                summary.result = await media.capture(input, message => { try { const frame = parse(message); if (frame) add(session, { frame }); else if (message.kind === 'binary' || message.kind === 'event' && message.name === 'liveViewFrame') summary.invalid++; } catch { summary.invalid++; } }, { signal, timeoutMs: Math.min(120000, input.durationMs + 15000) });
                summary.state = signal.aborted ? 'stopped' : summary.result.state === 'completed' ? 'completed' : 'failed';
              } catch (error) { summary.state = signal.aborted ? 'stopped' : 'failed'; if (!signal.aborted) summary.error = String(error); }
              finally { eventLifetime.abort(); summary.completedAt = new Date().toISOString(); prune(); }
            });
            void session.promise.catch(error => ctx.log(`media session ${id} failed: ${String(error)}`)); return structuredClone(summary);
          },
          async poll(id, options = {}) {
            const session = sessions.get(idOf(id)); if (!session) throw new FacetError('E_MEDIA_SESSION_NOT_FOUND', 'Media session is not retained'); const after = options.after ?? 0; const limit = options.limit ?? 30;
            if (!Number.isSafeInteger(after) || after < 0 || !Number.isSafeInteger(limit) || limit < 1 || limit > 120) throw new FacetError('E_MEDIA_SESSION_READ', 'Invalid cursor/limit');
            let responseBytes = 0; const frames: Array<Omit<CapturedMediaFrame, 'bytes'> & { cursor: number; bytes: number; base64?: string }> = []; const outEvents: Array<{ cursor: number; receivedAt: string; name: string; data: unknown }> = [];
            for (const row of session.rows) { if (row.cursor <= after || frames.length + outEvents.length >= limit) continue; if (row.frame) { const { bytes, ...metadata } = row.frame; const encoded = options.includeData ? Buffer.from(bytes).toString('base64') : undefined; const base64 = encoded && responseBytes + encoded.length <= 8 * 1024 * 1024 ? encoded : undefined; responseBytes += base64?.length ?? 0; frames.push({ ...metadata, bytes: bytes.byteLength, cursor: row.cursor, ...(base64 ? { base64 } : {}) }); } else if (row.event) outEvents.push(structuredClone(row.event)); }
            return { summary: structuredClone(session.summary), cursor: Math.max(after, ...frames.map(row => row.cursor), ...outEvents.map(row => row.cursor)), frames, events: outEvents };
          },
          async stop(id) { const session = sessions.get(idOf(id)); if (!session) throw new FacetError('E_MEDIA_SESSION_NOT_FOUND', 'Media session is not retained'); session.controller.abort(); await session.promise; return structuredClone(session.summary); },
          list: () => [...sessions.values()].map(row => structuredClone(row.summary)),
        });
      } };
    },
  };
}
