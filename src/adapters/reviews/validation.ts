import { FacetError } from '../../contracts/errors.js';
import type { Observation } from '../../contracts/observation.js';
import type { Point, ReviewActor, ReviewDraft, ReviewMeasurement, ReviewMeasurementAnchor, ReviewRecord, ReviewShape, ReviewShapeStyle, ReviewVerification } from '../../contracts/reviews.js';
import { REVIEW_STATUSES } from './status.js';
import { resolveReviewShapeTargets } from './review-target-nodes.js';

export const MAX_STORE_BYTES = 8 * 1024 * 1024;
export const MAX_RECORD_BYTES = 256 * 1024;
export const object = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === 'object' && !Array.isArray(v);
export function fail(message: string, code = 'E_REVIEW_INPUT'): never { throw new FacetError(code, message); }
export function string(v: unknown, max = 8192, empty = false): asserts v is string {
  if (typeof v !== 'string' || (!empty && !v.trim()) || v.length > max) fail(`Expected ${empty ? '' : 'nonempty '}string <= ${max}`);
}
export function uuid(v: unknown): asserts v is string { if (typeof v !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v)) fail('Expected UUID'); }
export function integer(v: unknown, max = Number.MAX_SAFE_INTEGER): asserts v is number { if (!Number.isSafeInteger(v) || (v as number) < 1 || (v as number) > max) fail('Expected positive bounded integer'); }
const number = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v) && Math.abs(v) <= 1e7;
function point(v: unknown): asserts v is Point { if (!object(v) || !number(v.x) || !number(v.y)) fail('Invalid logical point'); }
export function shape(v: unknown): asserts v is ReviewShape {
  if (!object(v)) fail('Expected annotation shape');
  switch (v.kind) {
    case 'pin': case 'text': point(v.point); if (v.kind === 'text') string(v.text, 2048); break;
    case 'arrow': point(v.from); point(v.to); break;
    case 'rect': case 'ellipse':
      if (!object(v.rect) || !['x', 'y', 'w', 'h'].every(key => number((v.rect as Record<string, unknown>)[key])) || (v.rect.w as number) <= 0 || (v.rect.h as number) <= 0) fail('Invalid annotation rect'); break;
    case 'freehand': if (!Array.isArray(v.points) || !v.points.length || v.points.length > 512) fail('Expected 1..512 freehand points'); v.points.forEach(point); break;
    default: fail('Unknown annotation shape');
  }
}
export function style(v: unknown): asserts v is ReviewShapeStyle {
  if (!object(v) || Object.keys(v).some(k => !['color', 'strokeWidth'].includes(k)) || (v.color !== undefined && (typeof v.color !== 'string' || !/^#[0-9a-fA-F]{6}$/.test(v.color))) || (v.strokeWidth !== undefined && (!number(v.strokeWidth) || v.strokeWidth <= 0 || v.strokeWidth > 100))) fail('Invalid shape style');
}
export function actor(v: unknown): asserts v is ReviewActor { if (v !== 'agent' && v !== 'user') fail('Entry plugin must supply a trusted actor'); }
export function verification(v: unknown): asserts v is ReviewVerification {
  if (!object(v) || !['passed', 'failed', 'inconclusive'].includes(String(v.outcome)) || !['agent-observed', 'user-confirmed', 'test-run', 'manual'].includes(String(v.method))) fail('Invalid verification');
  uuid(v.evidenceId); string(v.note);
}
function anchor(v: unknown): asserts v is ReviewMeasurementAnchor {
  if (!object(v)) fail('Invalid measurement anchor');
  if (v.kind === 'point') point(v);
  else if (v.kind === 'node-edge') { string(v.ref, 512); if (!['left', 'right', 'top', 'bottom', 'centerX', 'centerY'].includes(String(v.edge))) fail('Invalid node edge'); }
  else fail('Unknown measurement anchor');
}
export function measurements(input: ReviewDraft['measurements'], snapshot: Observation): ReviewMeasurement[] {
  if (!Array.isArray(input) || input.length > 100) fail('Expected <= 100 measurements');
  const byRef = new Map(snapshot.nodes.map(n => [n.ref, n]));
  const coordinate = (a: ReviewMeasurementAnchor, axis: 'x' | 'y') => {
    anchor(a);
    if (a.kind === 'point') return a[axis];
    const frame = byRef.get(a.ref)?.frame;
    if (!frame) fail(`No observed frame for measurement ${a.ref}`);
    const positions = { left: frame.x, right: frame.x + frame.width, centerX: frame.x + frame.width / 2, top: frame.y, bottom: frame.y + frame.height, centerY: frame.y + frame.height / 2 };
    if (!(axis === 'x' ? ['left', 'right', 'centerX'] : ['top', 'bottom', 'centerY']).includes(a.edge)) fail('Measurement edge and axis disagree');
    return positions[a.edge];
  };
  const ids = new Set<string>();
  return input.map(item => {
    if (!object(item) || !['x', 'y'].includes(item.axis)) fail('Invalid measurement');
    string(item.id, 128); if (ids.has(item.id)) fail('Duplicate measurement id'); ids.add(item.id);
    return { ...item, valueLogical: Math.abs(coordinate(item.to, item.axis) - coordinate(item.from, item.axis)) };
  });
}
export function bind(input: Pick<ReviewDraft, 'shape' | 'nodes' | 'scope'>, snapshot: Observation): ReviewRecord['bindings'] {
  shape(input.shape);
  if (input.scope !== undefined && !['node', 'area'].includes(input.scope)) fail('Invalid target scope');
  const observed = new Map(snapshot.nodes.map(n => [n.ref, n]));
  const depths = new Map<string, number>();
  const depth = (ref: string): number => {
    const cached = depths.get(ref); if (cached !== undefined) return cached;
    const parent = observed.get(ref)?.parent; const result = parent ? depth(parent) + 1 : 0;
    depths.set(ref, result); return result;
  };
  const candidates = snapshot.nodes.flatMap(n => n.frame ? [{ ref: n.ref, frame: { x: n.frame.x, y: n.frame.y, w: n.frame.width, h: n.frame.height }, ...(n.parent ? { parentRef: n.parent } : {}), depth: depth(n.ref), paintOp: n.attributes.paintOp === true || object(n.attributes.paintOp) }] : []);
  const resolved = input.nodes !== undefined ? { nodes: input.nodes, scope: input.scope ?? 'node' as const } : resolveReviewShapeTargets(input.shape, candidates);
  if (!Array.isArray(resolved.nodes) || resolved.nodes.length > 16 || new Set(resolved.nodes.map(n => n.ref)).size !== resolved.nodes.length) fail('Expected <= 16 unique target refs');
  const byRef = new Map(snapshot.nodes.map(n => [n.ref, n]));
  return { source: input.nodes !== undefined ? 'manual-override' : 'snapshot-geometry', scope: resolved.scope,
    nodes: resolved.nodes.map(n => {
      if (!object(n) || !['subject', 'reference'].includes(n.role)) fail('Invalid target role');
      const node = byRef.get(n.ref); if (!node) fail(`Target ref is not in this evidence: ${n.ref}`);
      return { ref: node.ref, role: n.role, stablePath: node.stablePath, testId: node.testId, type: node.type, text: node.text, frame: node.frame ? { x: node.frame.x, y: node.frame.y, w: node.frame.width, h: node.frame.height } : null };
    }) };
}
export function record(value: unknown): asserts value is ReviewRecord {
  if (!object(value) || Buffer.byteLength(JSON.stringify(value)) > MAX_RECORD_BYTES) fail('Invalid or oversized review record');
  uuid(value.id); uuid(value.evidenceId); string(value.snapshotId, 512); integer(value.revision); integer(value.ordinal, Number.MAX_SAFE_INTEGER - 1);
  if (!object(value.origin)) fail('Invalid review origin'); uuid(value.origin.storeId); uuid(value.origin.id);
  string(value.requestId, 128); if (typeof value.inputHash !== 'string' || !/^[a-f0-9]{64}$/.test(value.inputHash)) fail('Invalid review input hash');
  if (!['local', 'imported'].includes(String(value.provenance)) || !['bug', 'change_request', 'question', 'note'].includes(String(value.type)) || !REVIEW_STATUSES.includes(value.status as never) || !['idle', 'submitted', 'failed'].includes(String(value.execution)) || typeof value.stale !== 'boolean') fail('Invalid review states');
  actor(value.createdBy); string(value.text); shape(value.shape); if (value.style !== undefined) style(value.style);
  if (!['pt', 'dp', 'vp'].includes(String(value.coordinateUnit)) || !object(value.target) || !['id', 'platform', 'appId', 'deviceId'].every(k => typeof (value.target as Record<string, unknown>)[k] === 'string')) fail('Invalid review target');
  for (const at of [value.createdAt, value.updatedAt]) if (typeof at !== 'string' || !Number.isFinite(Date.parse(at))) fail('Invalid review time');
  if (!object(value.bindings) || !['node', 'area'].includes(String(value.bindings.scope)) || !['snapshot-geometry', 'manual-override'].includes(String(value.bindings.source)) || !Array.isArray(value.bindings.nodes) || value.bindings.nodes.length > 16) fail('Invalid bindings');
  for (const node of value.bindings.nodes) {
    if (!object(node) || !['subject', 'reference'].includes(String(node.role))) fail('Invalid bound node');
    string(node.ref, 512); string(node.stablePath, 4096, true); string(node.type, 512, true);
    if (node.text !== null) string(node.text, 65536, true); if (node.testId !== null) string(node.testId, 4096, true);
    if (node.frame !== null) { if (!object(node.frame) || !['x', 'y', 'w', 'h'].every(k => number((node.frame as Record<string, unknown>)[k]))) fail('Invalid bound frame'); }
  }
  if (!Array.isArray(value.measurements) || value.measurements.length > 100) fail('Invalid measurements');
  for (const m of value.measurements) { if (!object(m) || !['x', 'y'].includes(String(m.axis)) || !number(m.valueLogical) || m.valueLogical < 0) fail('Invalid stored measurement'); string(m.id, 128); anchor(m.from); anchor(m.to); }
  if (!Array.isArray(value.comments) || value.comments.length > 200 || !Array.isArray(value.history) || value.history.length > 200 || !Array.isArray(value.verifications) || value.verifications.length > 100) fail('Review history capacity reached');
  for (const c of value.comments) { if (!object(c)) fail('Invalid comment'); uuid(c.id); actor(c.actor); string(c.text); if (!Number.isFinite(Date.parse(String(c.at)))) fail('Invalid comment time'); }
  for (const h of value.history) { if (!object(h) || !REVIEW_STATUSES.includes(h.from as never) || !REVIEW_STATUSES.includes(h.to as never)) fail('Invalid history'); actor(h.actor); string(h.note, 8192, true); if (!Number.isFinite(Date.parse(String(h.at)))) fail('Invalid history time'); }
  for (const v of value.verifications) { if (!object(v)) fail('Invalid verification entry'); verification(v); actor(v.actor); if (!Number.isFinite(Date.parse(String(v.at)))) fail('Invalid verification time'); }
  if (!object(value.ext) || Object.keys(value.ext).length > 32 || Object.values(value.ext).some(v => !object(v))) fail('Invalid extension namespaces');
}
