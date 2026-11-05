// 21-byte binary frame header for H.264 LiveView — matches iOS/Android format
//
// Layout:
//   [0]      flags: 0x01 = keyframe, 0x00 = delta
//   [1..8]   PTS in microseconds (big-endian uint64)
//   [9..12]  frame sequence number (big-endian uint32)
//   [13..20] capture wall-clock timestamp in microseconds (big-endian uint64)
//   [21..]   H.264 Annex-B NAL data (SPS/PPS prepended on keyframes)

const HEADER_SIZE = 21;

export class BinaryFrameCodec {
  static encode(
    isKeyframe: boolean,
    ptsUs: number,
    seq: number,
    wallTsUs: number,
    nalData: ArrayBuffer,
  ): ArrayBuffer {
    const frame = new ArrayBuffer(HEADER_SIZE + nalData.byteLength);
    const view = new DataView(frame);

    view.setUint8(0, isKeyframe ? 0x01 : 0x00);

    // PTS as uint64 big-endian (upper 32 + lower 32)
    view.setUint32(1, Math.floor(ptsUs / 0x100000000));
    view.setUint32(5, ptsUs >>> 0);

    // Sequence number
    view.setUint32(9, seq);

    // Wall-clock timestamp as uint64 big-endian
    view.setUint32(13, Math.floor(wallTsUs / 0x100000000));
    view.setUint32(17, wallTsUs >>> 0);

    // NAL data
    const dst = new Uint8Array(frame, HEADER_SIZE);
    dst.set(new Uint8Array(nalData));

    return frame;
  }
}
