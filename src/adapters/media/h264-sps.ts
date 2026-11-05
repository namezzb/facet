export interface H264SpsDimensions {
  width: number;
  height: number;
}

const HIGH_PROFILE_IDS = new Set([44, 83, 86, 100, 110, 118, 122, 128, 134, 135, 138, 139, 244]);

export function parseH264SpsDimensions(nal: Buffer): H264SpsDimensions | null {
  const payload = nalPayload(nal);
  if (!payload || payload.length < 4 || (payload[0]! & 0x1f) !== 7) return null;

  try {
    const rbsp = removeEmulationPreventionBytes(payload.subarray(1));
    const bits = new BitReader(rbsp);

    const profileIdc = bits.readBits(8);
    bits.readBits(8); // constraint flags + reserved bits
    bits.readBits(8); // level_idc
    bits.readUE(); // seq_parameter_set_id

    let chromaFormatIdc = 1;
    if (HIGH_PROFILE_IDS.has(profileIdc)) {
      chromaFormatIdc = bits.readUE();
      if (chromaFormatIdc === 3) bits.readBit(); // separate_colour_plane_flag
      bits.readUE(); // bit_depth_luma_minus8
      bits.readUE(); // bit_depth_chroma_minus8
      bits.readBit(); // qpprime_y_zero_transform_bypass_flag
      const scalingMatrixPresent = bits.readBit() === 1;
      if (scalingMatrixPresent) {
        const scalingListCount = chromaFormatIdc !== 3 ? 8 : 12;
        for (let i = 0; i < scalingListCount; i += 1) {
          if (bits.readBit() === 1) skipScalingList(bits, i < 6 ? 16 : 64);
        }
      }
    }

    bits.readUE(); // log2_max_frame_num_minus4
    const picOrderCntType = bits.readUE();
    if (picOrderCntType === 0) {
      bits.readUE(); // log2_max_pic_order_cnt_lsb_minus4
    } else if (picOrderCntType === 1) {
      bits.readBit(); // delta_pic_order_always_zero_flag
      bits.readSE(); // offset_for_non_ref_pic
      bits.readSE(); // offset_for_top_to_bottom_field
      const cycles = bits.readUE();
      for (let i = 0; i < cycles; i += 1) bits.readSE();
    }

    bits.readUE(); // max_num_ref_frames
    bits.readBit(); // gaps_in_frame_num_value_allowed_flag
    const picWidthInMbsMinus1 = bits.readUE();
    const picHeightInMapUnitsMinus1 = bits.readUE();
    const frameMbsOnlyFlag = bits.readBit();
    if (frameMbsOnlyFlag === 0) bits.readBit(); // mb_adaptive_frame_field_flag
    bits.readBit(); // direct_8x8_inference_flag

    let cropLeft = 0;
    let cropRight = 0;
    let cropTop = 0;
    let cropBottom = 0;
    if (bits.readBit() === 1) {
      cropLeft = bits.readUE();
      cropRight = bits.readUE();
      cropTop = bits.readUE();
      cropBottom = bits.readUE();
    }

    let width = (picWidthInMbsMinus1 + 1) * 16;
    let height = (2 - frameMbsOnlyFlag) * (picHeightInMapUnitsMinus1 + 1) * 16;
    const { cropUnitX, cropUnitY } = cropUnits(chromaFormatIdc, frameMbsOnlyFlag);
    width -= (cropLeft + cropRight) * cropUnitX;
    height -= (cropTop + cropBottom) * cropUnitY;

    if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) return null;
    return { width, height };
  } catch {
    return null;
  }
}

/**
 * 在含多个 NAL 的 Annex-B 流里找第一个 SPS（type 7）并解析其编码分辨率。
 * 找不到 SPS 或解析失败返回 null。
 */
export function findFirstSpsDimensions(stream: Buffer): H264SpsDimensions | null {
  let offset = 0;
  while (offset + 4 <= stream.length) {
    if (stream[offset] !== 0 || stream[offset + 1] !== 0) {
      offset += 1;
      continue;
    }
    let startLen = 0;
    if (stream[offset + 2] === 1) startLen = 3;
    else if (stream[offset + 2] === 0 && stream[offset + 3] === 1) startLen = 4;
    if (startLen === 0) {
      offset += 1;
      continue;
    }
    const headerOffset = offset + startLen;
    if ((stream[headerOffset]! & 0x1f) === 7) {
      // 裁到下一个 start code（或流尾），避免把后续 IDR 负载拖进 emulation-prevention 扫描。
      let end = stream.length;
      for (let i = headerOffset + 1; i + 2 < stream.length; i += 1) {
        if (stream[i] === 0 && stream[i + 1] === 0
            && (stream[i + 2] === 1 || (stream[i + 2] === 0 && i + 3 < stream.length && stream[i + 3] === 1))) {
          end = i;
          break;
        }
      }
      return parseH264SpsDimensions(stream.subarray(offset, end));
    }
    offset = headerOffset + 1;
  }
  return null;
}

function nalPayload(nal: Buffer): Buffer | null {
  const startLen = startCodeLengthAt(nal, 0);
  if (startLen > 0) return startLen < nal.length ? nal.subarray(startLen) : null;
  return nal.length > 0 ? nal : null;
}

function startCodeLengthAt(buf: Buffer, offset: number): number {
  if (offset + 3 > buf.length) return 0;
  if (buf[offset] !== 0 || buf[offset + 1] !== 0) return 0;
  if (buf[offset + 2] === 1) return 3;
  if (offset + 4 <= buf.length && buf[offset + 2] === 0 && buf[offset + 3] === 1) return 4;
  return 0;
}

function removeEmulationPreventionBytes(data: Buffer): Buffer {
  const out: number[] = [];
  for (let i = 0; i < data.length; i += 1) {
    if (i >= 2 && data[i] === 0x03 && data[i - 1] === 0x00 && data[i - 2] === 0x00) continue;
    out.push(data[i]!);
  }
  return Buffer.from(out);
}

function cropUnits(chromaFormatIdc: number, frameMbsOnlyFlag: number): { cropUnitX: number; cropUnitY: number } {
  if (chromaFormatIdc === 0) {
    return { cropUnitX: 1, cropUnitY: 2 - frameMbsOnlyFlag };
  }
  const subWidthC = chromaFormatIdc === 3 ? 1 : 2;
  const subHeightC = chromaFormatIdc === 1 ? 2 : 1;
  return {
    cropUnitX: subWidthC,
    cropUnitY: subHeightC * (2 - frameMbsOnlyFlag),
  };
}

function skipScalingList(bits: BitReader, size: number): void {
  let lastScale = 8;
  let nextScale = 8;
  for (let i = 0; i < size; i += 1) {
    if (nextScale !== 0) {
      const deltaScale = bits.readSE();
      nextScale = (lastScale + deltaScale + 256) % 256;
    }
    lastScale = nextScale === 0 ? lastScale : nextScale;
  }
}

class BitReader {
  private bitOffset = 0;

  constructor(private readonly data: Buffer) {}

  readBit(): number {
    return this.readBits(1);
  }

  readBits(count: number): number {
    if (count < 0 || count > 32) throw new Error(`invalid bit count: ${count}`);
    let value = 0;
    for (let i = 0; i < count; i += 1) {
      if (this.bitOffset >= this.data.length * 8) throw new Error('SPS ended early');
      const byte = this.data[this.bitOffset >> 3]!;
      const bit = (byte >> (7 - (this.bitOffset & 7))) & 1;
      this.bitOffset += 1;
      value = (value << 1) | bit;
    }
    return value;
  }

  readUE(): number {
    let leadingZeroBits = 0;
    while (this.readBit() === 0) {
      leadingZeroBits += 1;
      if (leadingZeroBits > 31) throw new Error('Exp-Golomb value too large');
    }
    if (leadingZeroBits === 0) return 0;
    return (2 ** leadingZeroBits - 1) + this.readBits(leadingZeroBits);
  }

  readSE(): number {
    const codeNum = this.readUE();
    const sign = codeNum % 2 === 0 ? -1 : 1;
    return sign * Math.ceil(codeNum / 2);
  }
}
