import type { EvidenceAsset, EvidenceRecord } from '../../contracts/evidence.js';
import { FacetError } from '../../contracts/errors.js';
import type { ReviewRecord, ReviewShape } from '../../contracts/reviews.js';

/**
 * P18 截图合成/裁剪：把走查 SVG 标注层烧录进证据截图（sharp 光栅化 + 合成），或按走查
 * 形状裁出局部。烧录产物是新证据（复用原快照保持自包含），原图不动。
 */

const DENSITY_BASE = 72;

export interface BurnInput {
  screenshot: { bytes: Uint8Array; mimeType: string; width?: number; height?: number };
  svg: string;
  screen: { width: number; height: number };
}

/** 逻辑坐标 → 物理像素的比例；宽高比不一致（>0.5%）拒绝，不发明坐标映射。 */
export function overlayScale(screenshot: BurnInput['screenshot'], screen: BurnInput['screen']): number {
  if (!(screenshot.width! > 0) || !(screenshot.height! > 0)) throw new FacetError('E_BURN_SHAPE', 'Screenshot pixel dimensions are required');
  const scaleX = screenshot.width! / screen.width;
  const scaleY = screenshot.height! / screen.height;
  if (Math.abs(scaleX - scaleY) / Math.max(scaleX, scaleY) > 0.005) throw new FacetError('E_BURN_RATIO', 'Screenshot aspect ratio does not match the snapshot; refusing to invent a mapping');
  return scaleX;
}

export async function burnOverlay(input: BurnInput): Promise<Uint8Array> {
  const { default: sharp } = await import('sharp');
  const scale = overlayScale(input.screenshot, input.screen);
  // SVG 以 viewBox 逻辑尺寸声明；density 72*scale 使光栅化精确对齐物理像素。
  const overlay = await sharp(Buffer.from(input.svg), { density: DENSITY_BASE * scale }).png().toBuffer();
  const overlayMeta = await sharp(overlay).metadata();
  if (overlayMeta.width !== input.screenshot.width || overlayMeta.height !== input.screenshot.height) {
    throw new FacetError('E_BURN_ALIGN', `Rasterized overlay is ${overlayMeta.width}x${overlayMeta.height}, screenshot is ${input.screenshot.width}x${input.screenshot.height}`);
  }
  const burned = await sharp(Buffer.from(input.screenshot.bytes)).composite([{ input: overlay, top: 0, left: 0 }]).png({ compressionLevel: 6 }).toBuffer();
  return new Uint8Array(burned);
}

/** 走查形状的逻辑外接框（pin 取点，arrow 取两端，freehand 取点集）。 */
export function shapeBounds(shape: ReviewShape): { x: number; y: number; w: number; h: number } {
  switch (shape.kind) {
    case 'pin': return { x: shape.point.x, y: shape.point.y, w: 0, h: 0 };
    case 'text': return { x: shape.point.x, y: shape.point.y, w: 0, h: 0 };
    case 'rect': case 'ellipse': return shape.rect;
    case 'arrow': {
      const x = Math.min(shape.from.x, shape.to.x); const y = Math.min(shape.from.y, shape.to.y);
      return { x, y, w: Math.abs(shape.to.x - shape.from.x), h: Math.abs(shape.to.y - shape.from.y) };
    }
    case 'freehand': {
      const xs = shape.points.map(p => p.x); const ys = shape.points.map(p => p.y);
      const x = Math.min(...xs); const y = Math.min(...ys);
      return { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y };
    }
  }
}

export interface CropInput {
  screenshot: { bytes: Uint8Array; mimeType: string; width?: number; height?: number };
  screen: { width: number; height: number };
  review: Pick<ReviewRecord, 'shape'>;
  paddingLogical?: number;
}

/** 按走查形状裁剪：逻辑外接框 + padding，钳制到截图边界，物理像素整数化。 */
export async function cropAroundReview(input: CropInput): Promise<{ bytes: Uint8Array; left: number; top: number; width: number; height: number }> {
  const { default: sharp } = await import('sharp');
  const scale = overlayScale(input.screenshot, input.screen);
  const padding = input.paddingLogical ?? 40;
  if (!(padding >= 0 && padding <= 512)) throw new FacetError('E_CROP_ARGS', 'paddingLogical must be 0..512');
  const bounds = shapeBounds(input.review.shape);
  const left = Math.max(0, Math.round((bounds.x - padding) * scale));
  const top = Math.max(0, Math.round((bounds.y - padding) * scale));
  const right = Math.min(input.screenshot.width!, Math.round((bounds.x + bounds.w + padding) * scale));
  const bottom = Math.min(input.screenshot.height!, Math.round((bounds.y + bounds.h + padding) * scale));
  const width = right - left; const height = bottom - top;
  if (width < 1 || height < 1) throw new FacetError('E_CROP_EMPTY', 'Crop rectangle is empty');
  const cropped = await sharp(Buffer.from(input.screenshot.bytes)).extract({ left, top, width, height }).png({ compressionLevel: 6 }).toBuffer();
  return { bytes: new Uint8Array(cropped), left, top, width, height };
}

/** 找证据里第一张位图资产（截图采集独立于树）。 */
export function screenshotAsset(record: EvidenceRecord): EvidenceAsset {
  const asset = record.assets.find(item => ['image/png', 'image/jpeg'].includes(item.mimeType));
  if (!asset) throw new FacetError('E_BURN_SCREENSHOT', 'Evidence has no screenshot asset to burn');
  if (!(asset.width! > 0) || !(asset.height! > 0)) throw new FacetError('E_BURN_SHAPE', 'Screenshot asset lacks pixel dimensions');
  return asset;
}
