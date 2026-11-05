// Migrated from protocol at cf21b70aca77c2fc8b5d1a461fbe3c9cce4e26e4.
// 317 §10.32 —— 走查形状 → 绑定的节点集合。
//
// 标注要让 AI 知道「改哪些节点」：像素形状只说明「这里有问题」，能落到源码的只有节点。
// 此前每种形状都只拿一个点去命中（框取中心、箭头取尖端），框住三张卡片时中心常落在缝里，
// 命中的是外层容器。这里按形状的语义解析：
//
// - 框 / 圈 / 自由笔（按外接框）：与某个节点贴合就**吸附**成它；否则取**框内最外层**的节点；
//   都没有（画在空白处）或多到说明不了问题时，绑**最小包含容器**并标成 `area`。
// - 箭头：尖端是要改的（subject），起点是参照（reference）。
// - 钉 / 文字：落点下最小的那个节点。
//
// **只看平铺的 refEntries**（frame + parentRef）：web 在拖的时候就要实时高亮将要绑定的节点，
// 而世界画布上每块板只有平铺的 refEntries，没有树 —— 祖先关系沿 parentRef 读（331 §3.4），
// 候选集里没有任何父指针才退回几何。
// server 在请求没带节点时也用同一个函数兜底，两边才不会「画的时候亮的是 A，存下来的是 B」。

import { refAncestryOf } from './ref-ancestry.js';
import type { Point, Rect, ReviewShape, ReviewTargetRole, ReviewTargetScope } from '../../contracts/reviews.js';

export interface ReviewTargetCandidate {
  ref: string;
  frame: Rect;
  /** 祖先类名链，只用来比深度：同一块 frame 有外壳与内容两层时取更深的那个。 */
  classChain?: readonly string[];
  /** Facet normalized trees provide depth without copying full ancestor-name arrays. */
  depth?: number;
  /**
   * 最近被收录的树上祖先（331 §3.4）。有它就按树判「谁是谁的后代」：绘制节点（`_DrawBitmap` 之类）
   * 常比父控件宽出几个点，只看几何会把它当成框里另一个独立的最外层（2026-09-23 MI 8 实测：框三张卡片绑出六个）。
   */
  parentRef?: string;
  /** 自绘 View 的一笔绘制（`SnapshotRefEntry.paintOp`）：绑定时换成画它的那个 View。 */
  paintOp?: boolean;
}

export interface ResolvedReviewTargets {
  nodes: Array<{ ref: string; role: ReviewTargetRole }>;
  scope: ReviewTargetScope;
}

/** 与某节点的交并比达到这个值就吸附成它 —— 人画框不会严丝合缝，但八成重合已是「就是它」。 */
export const REVIEW_TARGET_SNAP_IOU = 0.75;
/** 节点面积有这么多落在框里，算「框住了」。 */
export const REVIEW_TARGET_INSIDE_RATIO = 0.85;
/** 框内最外层超过这么多个，说明框的是一片区域而不是几个控件，改绑容器。 */
export const REVIEW_TARGET_MAX_NODES = 8;
/** 占屏幕这么大的节点（根布局、页面容器）不参与吸附与框选。 */
const FULL_SCREEN_RATIO = 0.85;

const area = (r: Rect): number => Math.max(0, r.w) * Math.max(0, r.h);

function intersection(a: Rect, b: Rect): number {
  const w = Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x);
  const h = Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y);
  return w > 0 && h > 0 ? w * h : 0;
}

function iou(a: Rect, b: Rect): number {
  const inter = intersection(a, b);
  const union = area(a) + area(b) - inter;
  return union > 0 ? inter / union : 0;
}

const containsPoint = (r: Rect, p: Point): boolean => p.x >= r.x && p.x <= r.x + r.w && p.y >= r.y && p.y <= r.y + r.h;
const depth = (c: ReviewTargetCandidate): number => c.depth ?? c.classChain?.length ?? 0;

/** 所有节点的外接框，当作屏幕。 */
function screenArea(candidates: readonly ReviewTargetCandidate[]): number {
  if (candidates.length === 0) return 0;
  let x0 = Infinity; let y0 = Infinity; let x1 = -Infinity; let y1 = -Infinity;
  for (const c of candidates) {
    x0 = Math.min(x0, c.frame.x); y0 = Math.min(y0, c.frame.y);
    x1 = Math.max(x1, c.frame.x + c.frame.w); y1 = Math.max(y1, c.frame.y + c.frame.h);
  }
  return (x1 - x0) * (y1 - y0);
}

const usable = (c: ReviewTargetCandidate): boolean => c.frame.w > 1 && c.frame.h > 1;

/** 几何上 `d` 包住 `c`：候选集没有父指针时的退路。 */
function geometricallyContains(d: ReviewTargetCandidate, c: ReviewTargetCandidate): boolean {
  return d !== c && area(d.frame) > area(c.frame) * 1.02 && intersection(d.frame, c.frame) >= area(c.frame) * 0.98;
}

/** 「`c` 有没有祖先落在 `set` 里」：有父指针沿树走（O(depth)），没有退回几何两两比。 */
function hasAncestorAmong(
  candidates: readonly ReviewTargetCandidate[],
  c: ReviewTargetCandidate,
  set: ReadonlySet<ReviewTargetCandidate>,
): boolean {
  const ancestry = refAncestryOf(candidates);
  if (ancestry.hasTreeRelations()) return ancestry.hasAncestorIn(c, set);
  for (const d of set) if (geometricallyContains(d, c)) return true;
  return false;
}

/** 小的优先；一样大时深的优先（外壳与内容同框时，内容才是要改的那个）。 */
function bySmallestThenDeepest(a: ReviewTargetCandidate, b: ReviewTargetCandidate): number {
  return area(a.frame) - area(b.frame) || depth(b) - depth(a);
}

/** 落点下最小的节点。`excludeFullScreen` 用于参照端：参照整页等于没参照。 */
export function smallestReviewTargetAt(
  candidates: readonly ReviewTargetCandidate[],
  point: Point,
  excludeFullScreen = false,
): ReviewTargetCandidate | undefined {
  const screen = screenArea(candidates);
  return candidates
    .filter((c) => usable(c) && containsPoint(c.frame, point))
    .filter((c) => !excludeFullScreen || area(c.frame) < screen * FULL_SCREEN_RATIO)
    .sort(bySmallestThenDeepest)[0];
}

/** 严格包含它的最小节点 —— 气泡里「换成外层」用。 */
export function reviewTargetParent(
  candidates: readonly ReviewTargetCandidate[],
  ref: string,
): ReviewTargetCandidate | undefined {
  const self = candidates.find((c) => c.ref === ref);
  if (!self) return undefined;
  const own = area(self.frame);
  // 换成外层要真的「大一圈」：与自己同框的祖先（纯包装层）跳过，否则点一下画面上什么都没变。
  return candidates
    .filter((c) => c.ref !== ref && usable(c) && hasAncestorAmong(candidates, self, new Set([c])) && area(c.frame) > own * 1.02)
    .sort(bySmallestThenDeepest)[0];
}

function boundsOf(shape: ReviewShape): Rect | null {
  switch (shape.kind) {
    case 'rect':
    case 'ellipse':
      return shape.rect;
    case 'freehand': {
      if (shape.points.length === 0) return null;
      const xs = shape.points.map((p) => p.x);
      const ys = shape.points.map((p) => p.y);
      const x = Math.min(...xs); const y = Math.min(...ys);
      return { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y };
    }
    default:
      return null;
  }
}

function containerFor(candidates: readonly ReviewTargetCandidate[], box: Rect): ResolvedReviewTargets {
  const own = area(box);
  const around = candidates
    .filter((c) => usable(c) && intersection(c.frame, box) >= own * 0.95)
    .sort(bySmallestThenDeepest)[0]
    ?? smallestReviewTargetAt(candidates, { x: box.x + box.w / 2, y: box.y + box.h / 2 });
  return { nodes: around ? [{ ref: around.ref, role: 'subject' }] : [], scope: 'area' };
}

function resolveBox(candidates: readonly ReviewTargetCandidate[], box: Rect): ResolvedReviewTargets {
  const screen = screenArea(candidates);
  const pool = candidates.filter((c) => usable(c) && area(c.frame) < screen * FULL_SCREEN_RATIO);

  // 1. 吸附：与框最贴合的那个。
  let snap: ReviewTargetCandidate | undefined;
  let best = 0;
  for (const c of pool) {
    const score = iou(c.frame, box);
    if (score > best + 1e-6 || (Math.abs(score - best) <= 1e-6 && snap && depth(c) > depth(snap))) {
      best = score; snap = c;
    }
  }
  if (snap && best >= REVIEW_TARGET_SNAP_IOU) return { nodes: [{ ref: snap.ref, role: 'subject' }], scope: 'node' };

  // 2. 框内最外层：被框住的节点里，去掉「被另一个被框住的节点包着」的那些。
  const inside = pool.filter((c) => intersection(c.frame, box) >= area(c.frame) * REVIEW_TARGET_INSIDE_RATIO);
  const insideSet = new Set(inside);
  const outer = inside.filter((c) => !hasAncestorAmong(candidates, c, insideSet));
  // 同一块 frame 的外壳与内容只留一个（深的那个）。
  const unique: ReviewTargetCandidate[] = [];
  for (const c of [...outer].sort((a, b) => depth(b) - depth(a))) {
    if (!unique.some((u) => iou(u.frame, c.frame) >= 0.98)) unique.push(c);
  }
  if (unique.length > 0 && unique.length <= REVIEW_TARGET_MAX_NODES) {
    // 阅读顺序：上到下、左到右 —— 气泡里的标签与 AI 看到的列表顺序一致。
    unique.sort((a, b) => a.frame.y - b.frame.y || a.frame.x - b.frame.x);
    return { nodes: unique.map((c) => ({ ref: c.ref, role: 'subject' as const })), scope: 'node' };
  }

  // 3. 空白处 / 一整片：绑最小包含容器，标成区域问题。
  return containerFor(candidates, box);
}

/**
 * 绘制节点（`paintOp`）换成画它的 View：沿 `parentRef` 上溯到第一个不是绘制节点的候选。
 * 绘制节点常比宿主宽出几个点，落点 / 框落在那条边上时只命中得到它，而它的类名（`_DrawBitmap`）源码里没有。
 */
export function reviewTargetOwner(
  candidates: readonly ReviewTargetCandidate[],
  ref: string,
): string {
  const byRef = new Map(candidates.map((c) => [c.ref, c]));
  let current = byRef.get(ref);
  for (let hops = 0; current?.paintOp && current.parentRef && hops < 8; hops++) {
    const parent = byRef.get(current.parentRef);
    if (!parent) break;
    current = parent;
  }
  return current && !current.paintOp ? current.ref : ref;
}

export function resolveReviewShapeTargets(
  shape: ReviewShape,
  candidates: readonly ReviewTargetCandidate[],
): ResolvedReviewTargets {
  const resolved = resolveShapeTargets(shape, candidates);
  if (!candidates.some((c) => c.paintOp)) return resolved;
  // 换成宿主后可能撞到同一个 View（框住了它的两笔绘制）：按首次出现去重，subject 优先于 reference。
  const nodes: ResolvedReviewTargets['nodes'] = [];
  for (const node of resolved.nodes) {
    const ref = reviewTargetOwner(candidates, node.ref);
    const existing = nodes.find((n) => n.ref === ref);
    if (!existing) nodes.push({ ref, role: node.role });
    else if (node.role === 'subject') existing.role = 'subject';
  }
  return { nodes, scope: resolved.scope };
}

function resolveShapeTargets(
  shape: ReviewShape,
  candidates: readonly ReviewTargetCandidate[],
): ResolvedReviewTargets {
  switch (shape.kind) {
    case 'pin':
    case 'text': {
      const hit = smallestReviewTargetAt(candidates, shape.point);
      return hit ? { nodes: [{ ref: hit.ref, role: 'subject' }], scope: 'node' } : { nodes: [], scope: 'area' };
    }
    case 'arrow': {
      const subject = smallestReviewTargetAt(candidates, shape.to);
      const reference = smallestReviewTargetAt(candidates, shape.from, true);
      if (!subject) return { nodes: [], scope: 'area' };
      const nodes: ResolvedReviewTargets['nodes'] = [{ ref: subject.ref, role: 'subject' }];
      if (reference && reference.ref !== subject.ref) nodes.push({ ref: reference.ref, role: 'reference' });
      return { nodes, scope: 'node' };
    }
    default: {
      const box = boundsOf(shape);
      return box ? resolveBox(candidates, box) : { nodes: [], scope: 'area' };
    }
  }
}
