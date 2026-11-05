/**
 * 设备音频帧（planning/241）。目前只有 Android scrcpy 一个来源，编码恒为 Opus。
 *
 * `config` 帧是 Opus 的 `OpusHead`（声道数 / 采样率 / pre-skip），解码器要先拿到它才能解后面的包；
 * 它不进播放时间轴。其余每帧是一个 Opus 包（scrcpy 是 20ms 一包）。
 */
export interface AudioStreamFrame {
  seq: number;
  /** 设备端时间戳（µs）。config 帧恒为 0。 */
  pts: number;
  config: boolean;
  data: Buffer;
}

/**
 * gateway → core 的音频帧标记。视频帧首字节只用低 2 位（`parseVideoStreamFramePayload`
 * 要求 `(b0 & ~0x03) === 0`），所以置最高位的帧旧解析器天然拒收，不会被当成 H.264。
 */
const AUDIO_FRAME_MARKER = 0x80;
const AUDIO_FLAG_CONFIG = 0x01;
const AUDIO_HEADER_BYTES = 13;

export function isAudioStreamFramePayload(payload: Buffer): boolean {
  return payload.length > AUDIO_HEADER_BYTES && (payload[0]! & ~AUDIO_FLAG_CONFIG) === AUDIO_FRAME_MARKER;
}

/** 13B 头：marker|flags(1) + pts(8 BE) + seq(4 BE)，后接 Opus 包。 */
export function encodeAudioStreamFramePayload(frame: AudioStreamFrame): Buffer {
  const out = Buffer.alloc(AUDIO_HEADER_BYTES + frame.data.length);
  out[0] = AUDIO_FRAME_MARKER | (frame.config ? AUDIO_FLAG_CONFIG : 0);
  out.writeUInt32BE(Math.floor(frame.pts / 0x1_0000_0000), 1);
  out.writeUInt32BE(frame.pts >>> 0, 5);
  out.writeUInt32BE(frame.seq >>> 0, 9);
  frame.data.copy(out, AUDIO_HEADER_BYTES);
  return out;
}

export function parseAudioStreamFramePayload(payload: Buffer): AudioStreamFrame | null {
  if (!isAudioStreamFramePayload(payload)) return null;
  return {
    config: (payload[0]! & AUDIO_FLAG_CONFIG) !== 0,
    pts: payload.readUInt32BE(1) * 0x1_0000_0000 + payload.readUInt32BE(5),
    seq: payload.readUInt32BE(9),
    data: payload.subarray(AUDIO_HEADER_BYTES),
  };
}
