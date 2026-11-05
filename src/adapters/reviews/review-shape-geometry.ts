// Migrated from protocol at cf21b70aca77c2fc8b5d1a461fbe3c9cce4e26e4.
/**
 * 344 —— 标注形状的几何：marker 画在哪、拿哪个点去命中、外包框。
 *
 * 从 web 的 `annotationDraw.ts` 下沉：Agent 经 MCP 建的标注与人在 Web 上画的，编号位置与命中节点
 * 必须一致，否则同一种形状两条路建出来长得不一样。
 */
import type { Point, Rect, ReviewShape } from '../../contracts/reviews.js';

export function normalizeRect(a: Point, b: Point): Rect {
  return { x: Math.min(a.x, b.x), y: Math.min(a.y, b.y), w: Math.abs(b.x - a.x), h: Math.abs(b.y - a.y) };
}

/**
 * marker 编号圆点画在哪。
 *
 * 框与圈取左上角而不是中心：编号压在内容正中间会挡住要看的东西，而设计师圈出来的
 * 恰恰是要看的那块。箭头取起点（手落笔的地方），自由笔取第一个点。
 */
export function shapeAnchorPoint(shape: ReviewShape): Point {
  switch (shape.kind) {
    case 'pin': return shape.point;
    case 'text': return shape.point;
    case 'rect':
    case 'ellipse': return { x: shape.rect.x, y: shape.rect.y };
    case 'arrow': return shape.from;
    case 'freehand': return shape.points[0] ?? { x: 0, y: 0 };
  }
}

/**
 * 拿这个形状去做命中测试时该用哪个点（315 D27 的吸附建议）。
 *
 * 与 `shapeAnchorPoint`（marker 画在哪）**不是同一个点**：框和圈的编号画在左上角免得挡住内容，
 * 但"圈的是什么"要问圈的中心；箭头的编号在起点（落笔处），指的却是箭头**尖端**那个东西。
 */
export function shapeHitPoint(shape: ReviewShape): Point {
  switch (shape.kind) {
    case 'pin':
    case 'text': return shape.point;
    case 'arrow': return shape.to;
    case 'rect':
    case 'ellipse':
    case 'freehand': {
      const r = shapeBoundingRect(shape);
      return { x: r.x + r.w / 2, y: r.y + r.h / 2 };
    }
  }
}

/** 形状的外包框。用于裁图与"这一圈里命中了哪个节点"的吸附建议。 */
export function shapeBoundingRect(shape: ReviewShape): Rect {
  switch (shape.kind) {
    case 'pin':
    case 'text': return { x: shape.point.x, y: shape.point.y, w: 0, h: 0 };
    case 'rect':
    case 'ellipse': return shape.rect;
    case 'arrow': return normalizeRect(shape.from, shape.to);
    case 'freehand': {
      const xs = shape.points.map((p) => p.x);
      const ys = shape.points.map((p) => p.y);
      const x = Math.min(...xs); const y = Math.min(...ys);
      return { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y };
    }
  }
}
