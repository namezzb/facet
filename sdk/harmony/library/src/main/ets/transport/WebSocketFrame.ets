import { util } from '@kit.ArkTS';

// RFC 6455 WebSocket frame codec — ported from Android WebSocketFrame.kt

export const OPCODE_TEXT = 0x1;
export const OPCODE_BINARY = 0x2;
export const OPCODE_CLOSE = 0x8;
export const OPCODE_PING = 0x9;
export const OPCODE_PONG = 0xA;

export interface WebSocketFrame {
  opcode: number;
  payload: ArrayBuffer;
}

export class WebSocketFrameReadResult {
  frame: WebSocketFrame;
  bytesConsumed: number;

  constructor(frame: WebSocketFrame, bytesConsumed: number) {
    this.frame = frame;
    this.bytesConsumed = bytesConsumed;
  }
}

export class WebSocketFrameCodec {
  static readFrame(buffer: ArrayBuffer, offset: number): WebSocketFrameReadResult | null {
    const view = new DataView(buffer);
    const total = buffer.byteLength - offset;
    if (total < 2) {
      return null;
    }

    const first = view.getUint8(offset);
    const second = view.getUint8(offset + 1);
    const opcode = first & 0x0f;
    const masked = (second & 0x80) !== 0;
    let payloadLength = second & 0x7f;
    let headerSize = 2;

    if (payloadLength === 126) {
      if (total < 4) return null;
      payloadLength = view.getUint16(offset + 2);
      headerSize = 4;
    } else if (payloadLength === 127) {
      if (total < 10) return null;
      // For simplicity, read lower 32 bits only (payloads > 4GB not expected)
      payloadLength = view.getUint32(offset + 6);
      headerSize = 10;
    }

    const maskSize = masked ? 4 : 0;
    const frameSize = headerSize + maskSize + payloadLength;
    if (total < frameSize) {
      return null;
    }

    let maskKey: Uint8Array | null = null;
    if (masked) {
      maskKey = new Uint8Array(buffer, offset + headerSize, 4);
    }

    const payloadStart = offset + headerSize + maskSize;
    const payload = new ArrayBuffer(payloadLength);
    const src = new Uint8Array(buffer, payloadStart, payloadLength);
    const dst = new Uint8Array(payload);

    if (maskKey) {
      for (let i = 0; i < payloadLength; i++) {
        dst[i] = src[i] ^ maskKey[i % 4];
      }
    } else {
      dst.set(src);
    }

    const frame: WebSocketFrame = { opcode: opcode, payload: payload };
    return new WebSocketFrameReadResult(frame, frameSize);
  }

  static encodeText(message: string): ArrayBuffer {
    const encoder = new util.TextEncoder();
    const payload = encoder.encodeInto(message);
    return WebSocketFrameCodec.encode(OPCODE_TEXT, payload.buffer as ArrayBuffer);
  }

  static encodeBinary(payload: ArrayBuffer): ArrayBuffer {
    return WebSocketFrameCodec.encode(OPCODE_BINARY, payload);
  }

  /** 保活 ping。对端（`ws`）会自动回 pong，于是「对端还在不在」变成可观测的。 */
  static encodePing(payload: ArrayBuffer): ArrayBuffer {
    return WebSocketFrameCodec.encode(OPCODE_PING, payload);
  }

  static encodePong(payload: ArrayBuffer): ArrayBuffer {
    return WebSocketFrameCodec.encode(OPCODE_PONG, payload);
  }

  static encodeClose(code: number): ArrayBuffer {
    const payload = new ArrayBuffer(2);
    const view = new DataView(payload);
    view.setUint16(0, code);
    return WebSocketFrameCodec.encode(OPCODE_CLOSE, payload);
  }

  private static encode(opcode: number, payload: ArrayBuffer): ArrayBuffer {
    const payloadSize = payload.byteLength;
    let headerSize: number;

    if (payloadSize < 126) {
      headerSize = 2;
    } else if (payloadSize <= 0xffff) {
      headerSize = 4;
    } else {
      headerSize = 10;
    }

    const frame = new ArrayBuffer(headerSize + payloadSize);
    const view = new DataView(frame);

    view.setUint8(0, 0x80 | opcode); // FIN + opcode

    if (payloadSize < 126) {
      view.setUint8(1, payloadSize);
    } else if (payloadSize <= 0xffff) {
      view.setUint8(1, 126);
      view.setUint16(2, payloadSize);
    } else {
      view.setUint8(1, 127);
      // Upper 32 bits = 0
      view.setUint32(2, 0);
      view.setUint32(6, payloadSize);
    }

    const dst = new Uint8Array(frame, headerSize);
    dst.set(new Uint8Array(payload));
    return frame;
  }

  static frameText(frame: WebSocketFrame): string {
    const decoder = new util.TextDecoder();
    return decoder.decodeToString(new Uint8Array(frame.payload));
  }

  static closeCode(frame: WebSocketFrame): number {
    if (frame.opcode === OPCODE_CLOSE && frame.payload.byteLength >= 2) {
      const view = new DataView(frame.payload);
      return view.getUint16(0);
    }
    return -1;
  }
}
