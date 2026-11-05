import { mediaCapture, type CapturedMediaFrame } from '../../contracts/media.js';
import { sdkMedia } from '../../contracts/streams.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const record = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value);
export function mediaPlugin(): PluginDefinition {
  return {
    id: 'builtin.media', title: '媒体采集', description: '复用原生 JPEG/H.264/音频帧协议，按时长/帧数/字节预算采集。', provides: [mediaCapture], requires: [sdkMedia],
    load: async () => {
      const [video, audio, sps] = await Promise.all([import('../../adapters/media/video-frame.js'), import('../../adapters/media/audio-frame.js'), import('../../adapters/media/h264-sps.js')]);
      return { activate(ctx) {
        const source = ctx.use(sdkMedia); const pending = new Set<Promise<unknown>>();
        ctx.effect('media captures', () => async () => { await Promise.allSettled([...pending]); });
        ctx.provide(mediaCapture, { capture(request, options = {}) {
          const maxFrames = request.maxFrames ?? 30; const maxBytes = request.maxBytes ?? 8 * 1024 * 1024;
          if (!Number.isInteger(maxFrames) || maxFrames < 1 || maxFrames > 30 || !Number.isInteger(maxBytes) || maxBytes < 1 || maxBytes > 16 * 1024 * 1024) throw new FacetError('E_MEDIA_BUDGET', 'maxFrames 1..30; maxBytes 1..16 MiB');
          const work = (async () => {
            const frames: CapturedMediaFrame[] = []; let bytes = 0; let dropped = 0; let invalid = 0; let truncated = false; let lastState: Record<string, unknown> | undefined;
            const signal = AbortSignal.any([ctx.signal, ...(options.signal ? [options.signal] : [])]);
            const run = await source.capture(request, message => {
              try {
                if (message.kind === 'event' && message.name === 'liveViewState' && record(message.data)) {
                  if (Buffer.byteLength(JSON.stringify(message.data)) <= 256 * 1024) lastState = structuredClone(message.data);
                  else invalid++;
                  return;
                }
                if (truncated) { dropped++; return; }
                let frame: CapturedMediaFrame | undefined;
                if (message.kind === 'binary') {
                  const payload = Buffer.from(message.bytes);
                  const sound = audio.parseAudioStreamFramePayload(payload);
                  if (sound) frame = { codec: 'opus', sequence: sound.seq, ptsUs: sound.pts, config: sound.config, bytes: sound.data, receivedAt: message.receivedAt };
                  else {
                    const parsed = video.parseVideoStreamFramePayload(payload);
                    if (parsed) {
                      const dimensions = sps.parseH264SpsDimensions(parsed.nal);
                      frame = { codec: 'h264', sequence: parsed.seq, ptsUs: parsed.pts, keyframe: parsed.keyframe, bytes: parsed.nal, receivedAt: message.receivedAt,
                        ...(parsed.captureWallTsUs !== undefined ? { captureWallTsUs: parsed.captureWallTsUs } : {}), ...(dimensions ?? {}) };
                    }
                  }
                } else if (message.kind === 'event' && message.name === 'liveViewFrame' && record(message.data)) {
                  const data = message.data;
                  if (data.fmt !== 'jpeg' || typeof data.data !== 'string' || !Number.isSafeInteger(data.seq) || ![data.w, data.h].every(n => typeof n === 'number' && Number.isSafeInteger(n) && n > 0 && n <= 16384)) { invalid++; return; }
                  if (data.data.length > Math.ceil(maxBytes * 4 / 3) + 4) { truncated = true; dropped++; return; }
                  const image = Buffer.from(data.data, 'base64');
                  if (image.length < 4 || image[0] !== 0xff || image[1] !== 0xd8 || image[image.length - 2] !== 0xff || image[image.length - 1] !== 0xd9) { invalid++; return; }
                  frame = { codec: 'jpeg', sequence: data.seq as number, bytes: image, receivedAt: message.receivedAt, width: data.w as number, height: data.h as number };
                } else return;
                if (!frame || !Number.isSafeInteger(frame.sequence) || frame.sequence < 0 || (frame.ptsUs !== undefined && (!Number.isSafeInteger(frame.ptsUs) || frame.ptsUs < 0))) { invalid++; return; }
                if (frames.length >= maxFrames || bytes + frame.bytes.byteLength > maxBytes) { truncated = true; dropped++; return; }
                // Retain the beginning of the stream; explicitly report truncation, never present it as a lossless recording.
                frames.push({ ...frame, bytes: Uint8Array.from(frame.bytes) }); bytes += frame.bytes.byteLength;
              } catch { invalid++; }
            }, { ...options, signal });
            return { run, frames, bytes, dropped, invalid, ...(lastState ? { lastState } : {}), format: 'native-frames' as const };
          })();
          pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work;
        } });
      } };
    },
  };
}
