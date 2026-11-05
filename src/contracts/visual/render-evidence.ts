import { normalizePaintEvidence, type PaintObservation, type ViewPaintEvidence } from './paint-evidence.js';
import type { Rect } from './types.js';

type Matrix = [number, number, number, number, number, number];
export interface RenderEvidenceNode {
  id: number;
  renderType: string;
  ownerRuntimeIds: string[];
  children: number[];
  frame?: Rect;
  opacity: number;
  hidden: boolean;
  paint: number;
  localToRoot: PaintObservation<Matrix>;
}
/** Render-object coordinates stay in this view's logical space; only the host mapping is native. */
export interface RenderEvidenceScene {
  collector: 'flutter-render';
  epoch: string;
  generation: number;
  viewId: number;
  viewport: Rect;
  rootId: number;
  nodes: RenderEvidenceNode[];
  paintTemplates: ViewPaintEvidence[];
  localToScreen: PaintObservation<Matrix>;
  truncated: boolean;
  framePhase: string;
  pendingRenderWork: boolean | null;
  hasScheduledFrame: boolean;
  frameTimeMicros: number | null;
  frameSequence: number | null;
}
export type ViewRenderEvidence = { state: 'known'; value: RenderEvidenceScene }
  | { state: 'unknown'; collector: 'flutter-render'; reason: string };

const object = (v: unknown): Record<string, unknown> | undefined => v !== null && typeof v === 'object' && !Array.isArray(v) ? v as Record<string, unknown> : undefined;
const integer = (v: unknown): v is number => typeof v === 'number' && Number.isSafeInteger(v) && v >= 0;
const finite = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);
function rect(v: unknown): Rect | undefined {
  const r = object(v);
  return r && [r.x, r.y, r.w, r.h].every(finite) && (r.w as number) >= 0 && (r.h as number) >= 0
    ? { x: r.x as number, y: r.y as number, w: r.w as number, h: r.h as number } : undefined;
}
function matrix(v: unknown, screenScale = 1): PaintObservation<Matrix> {
  const r = object(v), a = r?.value;
  if (r?.state === 'known' && Array.isArray(a) && a.length === 6 && a.every(finite)) {
    const value = a.map(n => n / screenScale) as Matrix;
    const determinant = value[0] * value[3] - value[1] * value[2];
    if (value.every(Number.isFinite) && Number.isFinite(determinant) && determinant !== 0) return { state: 'known', value };
  }
  return { state: 'unknown', reason: typeof r?.reason === 'string' ? r.reason.slice(0, 512) : 'render-mapping-unobserved' };
}

/** Validate the independent graph before it can exclude any semantic owner. */
export function normalizeRenderEvidence(input: unknown, screenScale = 1): ViewRenderEvidence | undefined {
  if (input == null) return undefined;
  const unknown = (reason: string): ViewRenderEvidence => ({ state: 'unknown', collector: 'flutter-render', reason });
  const envelope = object(input), v = object(envelope?.value);
  if (envelope?.state === 'unknown') return unknown(typeof envelope.reason === 'string' ? envelope.reason.slice(0, 512) : 'render-evidence-unavailable');
  if (!v || v.collector !== 'flutter-render' || envelope?.state !== 'known') return unknown('invalid-render-evidence');
  if (!finite(screenScale) || screenScale <= 0) return unknown('invalid-render-screen-scale');
  const viewport = rect(v.viewport);
  if (!viewport || typeof v.epoch !== 'string' || v.epoch.length === 0 || v.epoch.length > 128
    || !integer(v.generation) || !integer(v.viewId) || !integer(v.rootId)
    || !Array.isArray(v.nodes) || !v.nodes.length || v.nodes.length > 4096
    || !Array.isArray(v.paintTemplates) || v.paintTemplates.length > 4096
    || typeof v.truncated !== 'boolean' || typeof v.framePhase !== 'string' || v.framePhase.length > 64
    || (v.pendingRenderWork !== null && typeof v.pendingRenderWork !== 'boolean')
    || typeof v.hasScheduledFrame !== 'boolean' || (v.frameTimeMicros !== null && !integer(v.frameTimeMicros))
    || (v.frameSequence !== null && !integer(v.frameSequence))) return unknown('invalid-render-scene');
  const paintTemplates: ViewPaintEvidence[] = [];
  let fillCount = 0, colorCount = 0, orderCount = 0;
  for (const raw of v.paintTemplates) {
    const template = object(raw), order = object(template?.childOrder);
    const count = Array.isArray(order?.value) ? order.value.length : 0;
    orderCount += count;
    if (count > 4096 || orderCount > 20_000) return unknown('render-complexity-budget-exceeded');
    for (const phase of ['background', 'foreground']) {
      const fills = object(template?.[phase])?.value;
      if (!Array.isArray(fills)) continue;
      fillCount += fills.length;
      if (fills.length > 32 || fillCount > 20_000) return unknown('render-complexity-budget-exceeded');
      for (const fill of fills) {
        const colors = object(fill)?.colors;
        if (Array.isArray(colors)) colorCount += colors.length;
        if (colorCount > 64_000) return unknown('render-complexity-budget-exceeded');
      }
    }
    const paint = normalizePaintEvidence(raw, count);
    if (!paint || paint.collector !== 'flutter-render') return unknown('invalid-render-template');
    paintTemplates.push(paint);
  }
  const nodes: RenderEvidenceNode[] = [], byId = new Map<number, RenderEvidenceNode>();
  const owners = new Set<string>(); let ownerCount = 0;
  for (const raw of v.nodes) {
    const n = object(raw);
    if (!n || !integer(n.id) || byId.has(n.id) || !integer(n.paint) || n.paint >= paintTemplates.length
      || typeof n.renderType !== 'string' || n.renderType.length === 0 || n.renderType.length > 256 || !Array.isArray(n.children) || n.children.length > 4096
      || !n.children.every(integer) || new Set(n.children).size !== n.children.length
      || !Array.isArray(n.ownerRuntimeIds) || n.ownerRuntimeIds.length > 20_000 || !n.ownerRuntimeIds.every(id => typeof id === 'string' && id.length > 0 && id.length <= 512)
      || !finite(n.opacity) || n.opacity < 0 || n.opacity > 1 || typeof n.hidden !== 'boolean') return unknown('invalid-render-node');
    for (const id of n.ownerRuntimeIds as string[]) {
      if (owners.has(id) || ++ownerCount > 20_000) return unknown('ambiguous-render-owner');
      owners.add(id);
    }
    const order = paintTemplates[n.paint]!.childOrder;
    if (order.state !== 'unknown' && order.value.length !== n.children.length && !v.truncated) return unknown('incomplete-render-child-order');
    const frame = rect(n.frame);
    const node: RenderEvidenceNode = { id: n.id, renderType: n.renderType, ownerRuntimeIds: [...n.ownerRuntimeIds] as string[],
      children: [...n.children] as number[], ...(frame ? { frame } : {}), opacity: n.opacity, hidden: n.hidden, paint: n.paint,
      localToRoot: matrix(n.localToRoot) };
    nodes.push(node); byId.set(node.id, node);
  }
  const visited = new Set<number>();
  function visit(id: number, depth: number): boolean {
    const node = byId.get(id);
    if (!node || visited.has(id) || depth > 128) return false;
    visited.add(id);
    return node.children.every(child => visit(child, depth + 1));
  }
  if (!visit(v.rootId, 0) || visited.size !== nodes.length) return unknown('invalid-render-graph');
  return { state: 'known', value: { collector: 'flutter-render', epoch: v.epoch, generation: v.generation, viewId: v.viewId,
    viewport, rootId: v.rootId, nodes, paintTemplates, localToScreen: matrix(v.localToScreen, screenScale),
    truncated: v.truncated, framePhase: v.framePhase, pendingRenderWork: v.pendingRenderWork, hasScheduledFrame: v.hasScheduledFrame,
    frameTimeMicros: v.frameTimeMicros, frameSequence: v.frameSequence } };
}
