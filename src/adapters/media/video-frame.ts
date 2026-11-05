interface VideoStreamFramePayload { seq: number; pts: number; data: string; keyframe?: boolean; captureWallTsUs?: number }

const HEADER_BYTES_V1 = 13;
const HEADER_BYTES_V2 = 21;

export interface VideoStreamFrame {
  seq: number;
  pts: number;
  keyframe: boolean;
  nal: Buffer;
  captureWallTsUs?: number;
  /** 当前 H.264 视频流尺寸；scrcpy/hoscrcpy 转屏时随 session meta 更新（main 旋转链路）。 */
  width?: number;
  height?: number;
}

export function parseVideoStreamFramePayload(payload: Buffer): VideoStreamFrame | null {
  if (payload.length === 0) return null;
  if (payload.length > HEADER_BYTES_V1 && (payload[0]! & ~0x03) === 0) {
    const flags = payload[0]!;
    const keyframe = (flags & 0x01) !== 0;
    const ptsHigh = payload.readUInt32BE(1);
    const ptsLow = payload.readUInt32BE(5);
    const pts = ptsHigh * 0x1_0000_0000 + ptsLow;
    const seq = payload.readUInt32BE(9);

    if (payload.length > HEADER_BYTES_V2 && isNalStartAt(payload, HEADER_BYTES_V2)) {
      const wallHigh = payload.readUInt32BE(13);
      const wallLow = payload.readUInt32BE(17);
      const captureWallTsUs = wallHigh * 0x1_0000_0000 + wallLow;
      const nal = payload.subarray(HEADER_BYTES_V2);
      if (nal.length > 0) {
        return { seq, pts, keyframe, nal, captureWallTsUs };
      }
    }
    const nal = payload.subarray(HEADER_BYTES_V1);
    if (nal.length > 0 && isNalStartAt(nal, 0)) {
      return { seq, pts, keyframe, nal };
    }
  }
  try {
    const obj = JSON.parse(payload.toString('utf8')) as VideoStreamFramePayload;
    if (typeof obj.seq !== 'number' || typeof obj.pts !== 'number' || typeof obj.data !== 'string') {
      return null;
    }
    const wrapped = Buffer.from(obj.data, 'base64');
    if (wrapped.length <= HEADER_BYTES_V1) return null;
    if (wrapped.length > HEADER_BYTES_V2 && isNalStartAt(wrapped, HEADER_BYTES_V2)) {
      const wallHigh = wrapped.readUInt32BE(13);
      const wallLow = wrapped.readUInt32BE(17);
      return {
        seq: obj.seq,
        pts: obj.pts,
        keyframe: !!obj.keyframe,
        nal: wrapped.subarray(HEADER_BYTES_V2),
        captureWallTsUs: wallHigh * 0x1_0000_0000 + wallLow
      };
    }
    const out: VideoStreamFrame = {
      seq: obj.seq,
      pts: obj.pts,
      keyframe: !!obj.keyframe,
      nal: wrapped.subarray(HEADER_BYTES_V1)
    };
    if (typeof obj.captureWallTsUs === 'number') {
      out.captureWallTsUs = obj.captureWallTsUs;
    }
    return out;
  } catch {
    return null;
  }
}

function isNalStartAt(buf: Buffer | Uint8Array, offset: number): boolean {
  if (offset + 3 >= buf.length) return false;
  if (buf[offset] === 0x00 && buf[offset + 1] === 0x00) {
    if (buf[offset + 2] === 0x00 && buf[offset + 3] === 0x01) return true;
    if (buf[offset + 2] === 0x01) return true;
  }
  return false;
}

/**
 * 把内部 VideoStreamFrame 编码成 binary wire payload，供 gateway 把本地 scrcpy/hoscrcpy
 * 视频流隧道转发给下游 core 用（core 侧用 parseVideoStreamFramePayload 解回）。
 *
 * 与 server 的 encodeVideoFrameBinary 同构：
 *   有 captureWallTsUs → 21B 头(flags+pts(8)+seq(4)+captureWallTsUs(8)) + Annex-B NAL
 *   否则               → 13B 头(flags+pts(8)+seq(4)) + Annex-B NAL
 * width/height 不进 wire（解码端从 SPS / liveViewState 拿尺寸），与本地 SSE/WS 口径一致。
 */
export function encodeVideoStreamFramePayload(frame: VideoStreamFrame): Buffer {
  const ptsHigh = Math.floor(frame.pts / 0x1_0000_0000);
  const ptsLow = frame.pts >>> 0;
  if (frame.captureWallTsUs != null) {
    const out = Buffer.alloc(HEADER_BYTES_V2 + frame.nal.length);
    out[0] = frame.keyframe ? 0x01 : 0x00;
    out.writeUInt32BE(ptsHigh, 1);
    out.writeUInt32BE(ptsLow, 5);
    out.writeUInt32BE(frame.seq >>> 0, 9);
    out.writeUInt32BE(Math.floor(frame.captureWallTsUs / 0x1_0000_0000), 13);
    out.writeUInt32BE(frame.captureWallTsUs >>> 0, 17);
    frame.nal.copy(out, HEADER_BYTES_V2);
    return out;
  }
  const out = Buffer.alloc(HEADER_BYTES_V1 + frame.nal.length);
  out[0] = frame.keyframe ? 0x01 : 0x00;
  out.writeUInt32BE(ptsHigh, 1);
  out.writeUInt32BE(ptsLow, 5);
  out.writeUInt32BE(frame.seq >>> 0, 9);
  frame.nal.copy(out, HEADER_BYTES_V1);
  return out;
}
