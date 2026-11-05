import type { ServiceRef } from '../runtime/contracts.js';
import type { ReadOptions } from './sdk.js';
import type { MediaRequest, MediaRunResult } from './streams.js';
export interface CapturedMediaFrame {
  codec: 'jpeg' | 'h264' | 'opus';
  sequence: number;
  receivedAt: string;
  bytes: Uint8Array;
  ptsUs?: number;
  captureWallTsUs?: number;
  width?: number;
  height?: number;
  keyframe?: boolean;
  config?: boolean;
}
export interface MediaCaptureResult {
  run: MediaRunResult;
  frames: CapturedMediaFrame[];
  bytes: number;
  dropped: number;
  invalid: number;
  lastState?: Record<string, unknown>;
  /** Raw frames retain native codec/clock semantics; no decoding or muxing is claimed. */
  format: 'native-frames';
}
export interface MediaCapture {
  capture(request: MediaRequest & { maxFrames?: number; maxBytes?: number }, options?: ReadOptions): Promise<MediaCaptureResult>;
}
export const mediaCapture: ServiceRef<MediaCapture> = { name: 'facet.media.capture' };
