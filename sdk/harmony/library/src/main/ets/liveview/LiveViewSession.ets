// LiveViewSession — H.264 live view stub
//
// HarmonyOS does not expose a usable VideoEncoder API for screen-capture H.264.
// This stub always returns false from start(), causing WebSocketServer to fall
// back to JPEG mode via JpegLiveViewSession.

import { Context } from '@kit.AbilityKit';

const MAX_FPS = 30;

export class LiveViewSession {
  private context: Context;
  private fps: number;
  private bitrate: number;
  private maxSize: number;
  private keyframeInterval: number;
  private sessionId: string = '';
  private framesSent: number = 0;

  private sendBinary: (data: ArrayBuffer) => void;
  private sendState: (state: Object) => void;

  constructor(
    context: Context,
    fps: number,
    bitrate: number,
    maxSize: number,
    keyframeInterval: number,
    sendBinary: (data: ArrayBuffer) => void,
    sendState: (state: Object) => void,
  ) {
    this.context = context;
    this.fps = Math.max(1, Math.min(MAX_FPS, fps));
    this.bitrate = Math.max(125000, bitrate);
    this.maxSize = Math.max(0, maxSize);
    this.keyframeInterval = Math.max(1, keyframeInterval);
    this.sendBinary = sendBinary;
    this.sendState = sendState;
  }

  async start(sessionId: string): Promise<boolean> {
    this.sessionId = sessionId;
    this.framesSent = 0;
    // H.264 encoding is not available on HarmonyOS — always return false
    // so the caller falls back to JPEG mode.
    return false;
  }

  stop(): number {
    return this.framesSent;
  }

  update(fps: number | undefined, maxSize: number | undefined, bitrate: number | undefined): boolean {
    // Stub — no encoder to reconfigure
    return false;
  }

  requestKeyframe(): void {
    // Stub — no encoder
  }
}
