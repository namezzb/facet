// Migrated from snapshot/review-screenshot.ts at cf21b70aca77c2fc8b5d1a461fbe3c9cce4e26e4.
/**
 * 315 D14 —— 把走查形状烧进截图。
 *
 * 为什么放服务端：带标注的图是设计师贴进 Bug 单的**主要载体**，而它要同时供
 * web、CLI、MCP 和外部插件取用。放前端就只有浏览器里那一条路能出图，插件想在
 * 提交流程里拿一张就得自己再实现一遍画法 —— 两份画法迟早画得不一样。
 *
 * SVG 生成与合成分开：生成是纯函数（坐标换算、转义、编号排布都在这里），
 * 出错的表现是"框画偏了几个像素"，只有单测盯得住。
 */
import type { ReviewRecord as Review, ReviewShape } from '../../contracts/reviews.js';

/** 与 web 端 `DEFAULT_SHAPE_COLOR` 同一个值；两边都是"没给颜色时的标注色"。 */
export const DEFAULT_REVIEW_SHAPE_COLOR = '#f28b82';

export interface ReviewOverlayOptions {
  /** 截图像素尺寸。 */
  imageWidth: number;
  imageHeight: number;
  /** 逻辑坐标 → 图片像素。 */
  scaleX: number;
  scaleY: number;
  /**
   * 截图左上角在逻辑坐标里的位置（缺省 0）。截图是整屏、而视图树根是 App 窗口时（Duo 兼容窗口、台前调度）两者不同，
   * 必须先减原点再缩放——见 service.ts 的 review-screenshot 导出。
   */
  originX?: number;
  originY?: number;
  /** 线宽（图片像素）。按图片宽度取，保证不同分辨率上看着一样粗。 */
  strokeWidth?: number;
}

function escapeXml(value: string): string {
  return value.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' }[c]!));
}

/** 形状在图片像素坐标下的编号落点；与 web 的 `shapeAnchorPoint` 同一口径。 */
function anchorOf(shape: ReviewShape): { x: number; y: number } {
  switch (shape.kind) {
    case 'pin':
    case 'text': return shape.point;
    case 'rect':
    case 'ellipse': return { x: shape.rect.x, y: shape.rect.y };
    case 'arrow': return shape.from;
    case 'freehand': return shape.points[0] ?? { x: 0, y: 0 };
  }
}

/**
 * 逻辑坐标 → 输出像素。整图时就是乘一个倍数；裁图时还要减掉裁剪框的原点。
 * `sx` / `sy` 是长度的倍数（宽、高、半径），与点的映射分开 —— 长度不减原点。
 */
interface PixelMap { x: (v: number) => number; y: (v: number) => number; sx: number; sy: number }

function shapeMarkup(shape: ReviewShape, color: string, stroke: number, map: PixelMap): string {
  const X = (v: number): string => map.x(v).toFixed(1);
  const Y = (v: number): string => map.y(v).toFixed(1);
  const L = (v: number): string => (v * map.sx).toFixed(1);
  const H = (v: number): string => (v * map.sy).toFixed(1);
  const common = `fill="none" stroke="${color}" stroke-width="${stroke}" stroke-linecap="round" stroke-linejoin="round"`;
  switch (shape.kind) {
    case 'pin':
      return '';
    case 'rect':
      return `<rect x="${X(shape.rect.x)}" y="${Y(shape.rect.y)}" width="${L(shape.rect.w)}" height="${H(shape.rect.h)}" rx="${stroke}" ${common}/>`;
    case 'ellipse':
      return `<ellipse cx="${X(shape.rect.x + shape.rect.w / 2)}" cy="${Y(shape.rect.y + shape.rect.h / 2)}" rx="${L(Math.max(shape.rect.w / 2, 0.5))}" ry="${H(Math.max(shape.rect.h / 2, 0.5))}" ${common}/>`;
    case 'arrow': {
      const fx = map.x(shape.from.x); const fy = map.y(shape.from.y);
      const tx = map.x(shape.to.x); const ty = map.y(shape.to.y);
      const len = Math.hypot(tx - fx, ty - fy) || 1;
      const head = Math.min(stroke * 9, Math.max(stroke * 3, len / 4));
      const ux = (tx - fx) / len; const uy = (ty - fy) / len;
      const bx = tx - ux * head; const by = ty - uy * head;
      const hw = head * 0.42;
      const tri = `${tx.toFixed(1)},${ty.toFixed(1)} ${(bx - uy * hw).toFixed(1)},${(by + ux * hw).toFixed(1)} ${(bx + uy * hw).toFixed(1)},${(by - ux * hw).toFixed(1)}`;
      return `<line x1="${fx.toFixed(1)}" y1="${fy.toFixed(1)}" x2="${bx.toFixed(1)}" y2="${by.toFixed(1)}" ${common}/>`
        + `<polygon points="${tri}" fill="${color}" stroke="${color}" stroke-width="${stroke}"/>`;
    }
    case 'freehand': {
      const d = shape.points.map((p, i) => `${i === 0 ? 'M' : 'L'}${X(p.x)} ${Y(p.y)}`).join(' ');
      return `<path d="${d}" ${common}/>`;
    }
    case 'text': {
      const size = Math.max(10, stroke * 6);
      return `<text x="${X(shape.point.x)}" y="${(map.y(shape.point.y) - size * 0.4).toFixed(1)}" fill="${color}" font-size="${size}" font-family="-apple-system, PingFang SC, sans-serif">${escapeXml(shape.text)}</text>`;
    }
  }
}

/**
 * 生成覆盖整张截图的 SVG。
 *
 * 没有形状的走查也画编号：一条只绑了节点的走查在图上必须看得见，
 * 否则"问题 3"在图里根本找不到，读图的人以为漏了一条。
 */
export function buildReviewOverlaySvg(reviews: readonly Review[], options: ReviewOverlayOptions): string {
  const { imageWidth, imageHeight, scaleX, scaleY } = options;
  const originX = options.originX ?? 0;
  const originY = options.originY ?? 0;
  const stroke = options.strokeWidth ?? Math.max(2, Math.round(imageWidth / 500));
  const radius = Math.max(9, stroke * 5);
  const parts: string[] = [];
  // 354 —— 编号与任务栏同一个数（本机库的 ordinal）。只要有一条没有（Hub 分区的、旧 sidecar），
  // 整张图都按顺序标：混着标会出现两个「2」。
  const useOrdinals = reviews.every((r) => Number.isInteger(r.ordinal) && r.ordinal! > 0);

  reviews.forEach((review, index) => {
    const color = review.style?.color ?? DEFAULT_REVIEW_SHAPE_COLOR;
    const shape = review.shape;
    if (shape) parts.push(shapeMarkup(shape, color, review.style?.strokeWidth !== undefined ? review.style.strokeWidth * Math.max(scaleX, scaleY) : stroke, { x: (v) => (v - originX) * scaleX, y: (v) => (v - originY) * scaleY, sx: scaleX, sy: scaleY }));

    const anchorLogical = shape ? anchorOf(shape) : null;
    if (!anchorLogical) return;
    const cx = (anchorLogical.x - originX) * scaleX;
    const cy = (anchorLogical.y - originY) * scaleY;
    const label = String(useOrdinals ? review.ordinal : index + 1);
    parts.push(
      `<circle cx="${cx.toFixed(1)}" cy="${cy.toFixed(1)}" r="${radius}" fill="${color}" stroke="#ffffff" stroke-width="${Math.max(1, stroke / 2)}"/>`
      + `<text x="${cx.toFixed(1)}" y="${(cy + radius * 0.36).toFixed(1)}" fill="#ffffff" font-size="${(radius * 1.1).toFixed(1)}" font-weight="700" text-anchor="middle" font-family="-apple-system, PingFang SC, sans-serif">${escapeXml(label)}</text>`,
    );
  });

  return `<svg xmlns="http://www.w3.org/2000/svg" width="${imageWidth}" height="${imageHeight}" viewBox="0 0 ${imageWidth} ${imageHeight}">${parts.join('')}</svg>`;
}

/** 裁图里要框出来的一个绑定节点（逻辑坐标）。`subject` 是要改的，`reference` 是参照。 */
export interface ReviewCropNode {
  rect: { x: number; y: number; w: number; h: number };
  role: 'subject' | 'reference';
}

/**
 * 2026-09-24 —— 标注列表裁图的叠加层：绑定的节点框 + 形状 + 落点，一次画齐。
 *
 * 此前只画形状，落点由前端按「自己算的裁剪框」叠上去 —— 服务端在右 / 下边界、app 窗口原点处
 * 裁的与前端算的不一样时，点就落偏、预览框的比例也跟着错（用户截图：悬浮大图被拉扁）。
 * 现在全部在服务端按实际裁到的那块画，前端只按图片本身的宽高显示。
 *
 * 多个「要改」节点各画一个实线框、参照节点画虚线框：此前只看得到主目标一个。
 */
export function buildReviewCropOverlaySvg(input: {
  shape?: ReviewShape | undefined;
  color?: string | undefined;
  nodes?: readonly ReviewCropNode[] | undefined;
  point?: { x: number; y: number } | undefined;
}, options: {
  width: number;
  height: number;
  cropX: number;
  cropY: number;
  scaleX: number;
  scaleY: number;
}): string {
  const { width, height, cropX, cropY, scaleX, scaleY } = options;
  const color = input.color ?? DEFAULT_REVIEW_SHAPE_COLOR;
  const stroke = Math.max(2, Math.round(Math.max(width, height) / 90));
  const map = { x: (v: number) => (v - cropX) * scaleX, y: (v: number) => (v - cropY) * scaleY, sx: scaleX, sy: scaleY };
  const parts: string[] = [];
  for (const node of input.nodes ?? []) {
    const x = map.x(node.rect.x);
    const y = map.y(node.rect.y);
    const w = node.rect.w * scaleX;
    const h = node.rect.h * scaleY;
    const dash = node.role === 'reference' ? ` stroke-dasharray="${stroke * 2} ${stroke * 1.5}"` : '';
    const nodeColor = node.role === 'reference' ? '#9aa4b2' : color;
    parts.push(`<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${w.toFixed(1)}" height="${h.toFixed(1)}" rx="2" fill="none" stroke="${nodeColor}" stroke-width="${Math.max(1.5, stroke * 0.75)}"${dash}/>`);
  }
  if (input.shape && input.shape.kind !== 'pin' && input.shape.kind !== 'text') parts.push(shapeMarkup(input.shape, color, stroke, map));
  if (input.point) {
    const r = Math.max(4, Math.round(Math.max(width, height) / 40));
    parts.push(`<circle cx="${map.x(input.point.x).toFixed(1)}" cy="${map.y(input.point.y).toFixed(1)}" r="${r}" fill="rgba(107,140,255,0.35)" stroke="#6b8cff" stroke-width="${Math.max(1.5, r / 3)}"/>`);
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}">${parts.join('')}</svg>`;
}
