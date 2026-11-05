import { window } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { Context } from '@kit.AbilityKit';
import { Facet } from '../Facet';

const MAX_FPS = 15;
const MIN_FPS = 1;

interface LiveViewStateData {
  sessionId: string;
  actualFps: number;
  reason: string;
  streamBackend: string;
  codec: string;
  captureError?: string;
}

interface LiveViewFrameData {
  sessionId: string;
  ts: number;
  seq: number;
  fmt: string;
  w: number;
  h: number;
  data: string;
}

export class JpegLiveViewSession {
  private context: Context;
  private fps: number;
  private quality: number;
  private maxSize: number;
  private timerId: number = -1;
  private framesSent: number = 0;
  private sessionId: string;
  private sendFrame: (eventName: string, data: Object) => void;

  constructor(
    context: Context,
    fps: number,
    quality: number,
    maxSize: number,
    sessionId: string,
    sendFrame: (eventName: string, data: Object) => void,
  ) {
    this.context = context;
    this.fps = Math.max(MIN_FPS, Math.min(MAX_FPS, fps));
    this.quality = Math.max(1, Math.min(100, quality));
    this.maxSize = maxSize;
    this.sessionId = sessionId;
    this.sendFrame = sendFrame;
  }

  start(): void {
    const interval = Math.floor(1000 / this.fps);
    this.timerId = setInterval(() => {
      this.captureAndSend();
    }, interval);

    const stateData: LiveViewStateData = {
      sessionId: this.sessionId,
      actualFps: this.fps,
      reason: 'started',
      streamBackend: 'window-snapshot',
      codec: 'jpeg',
    };
    this.sendFrame('liveViewState', stateData as Object);
  }

  stop(): number {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    return this.framesSent;
  }

  updateConfig(fps?: number, quality?: number, maxSize?: number): void {
    if (fps !== undefined) {
      this.fps = Math.max(MIN_FPS, Math.min(MAX_FPS, fps));
    }
    if (quality !== undefined) {
      this.quality = Math.max(1, Math.min(100, quality));
    }
    if (maxSize !== undefined) {
      this.maxSize = maxSize;
    }

    // Restart timer with new interval
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      const interval = Math.floor(1000 / this.fps);
      this.timerId = setInterval(() => {
        this.captureAndSend();
      }, interval);
    }
  }

  private async captureAndSend(): Promise<void> {
    try {
      const win = Facet.getMainWindow() ?? await window.getLastWindow(this.context);
      const pixelMap: image.PixelMap = await win.snapshot();
      const info = await pixelMap.getImageInfo();

      let width = info.size.width;
      let height = info.size.height;

      // Scale down if maxSize is set
      if (this.maxSize > 0 && (width > this.maxSize || height > this.maxSize)) {
        const scale = this.maxSize / Math.max(width, height);
        await pixelMap.scale(scale, scale);
        const scaledInfo = await pixelMap.getImageInfo();
        width = scaledInfo.size.width;
        height = scaledInfo.size.height;
      }

      const packer = image.createImagePacker();
      const buf = await packer.packing(pixelMap, {
        format: 'image/jpeg',
        quality: this.quality,
      });

      const base64 = JpegLiveViewSession.arrayBufferToBase64(buf);
      const frameData: LiveViewFrameData = {
        sessionId: this.sessionId,
        ts: Date.now(),
        seq: this.framesSent,
        fmt: 'jpeg',
        w: width,
        h: height,
        data: base64,
      };
      this.sendFrame('liveViewFrame', frameData as Object);

      this.framesSent++;
      pixelMap.release();
      packer.release();
    } catch (e) {
      const msg = (e instanceof Error) ? e.message : String(e);
      console.error(`FacetSDK: captureAndSend failed: ${msg}`);
      const errState: LiveViewStateData = {
        sessionId: this.sessionId,
        actualFps: 0,
        reason: 'capture-error',
        streamBackend: 'window-snapshot',
        codec: 'jpeg',
        captureError: msg,
      };
      this.sendFrame('liveViewState', errState as Object);
    }
  }

  private static arrayBufferToBase64(buffer: ArrayBuffer): string {
    const bytes = new Uint8Array(buffer);
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    let result = '';

    for (let i = 0; i < bytes.length; i += 3) {
      const b0 = bytes[i];
      const b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
      const b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;

      result += chars.charAt(b0 >> 2);
      result += chars.charAt(((b0 & 3) << 4) | (b1 >> 4));
      result += (i + 1 < bytes.length) ? chars.charAt(((b1 & 0xf) << 2) | (b2 >> 6)) : '=';
      result += (i + 2 < bytes.length) ? chars.charAt(b2 & 0x3f) : '=';
    }

    return result;
  }
}
