import { FacetError } from '../contracts/errors.js';
import type { Observation, ObservedNode } from '../contracts/observation.js';
import { indexObservation } from '../contracts/observation-validation.js';
import { normalizePaintEvidence } from '../contracts/visual/paint-evidence.js';
import type { AssociatedDataCategory, Snapshot, ViewNode } from '../contracts/visual/types.js';

export const object = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value);
export function categories(value: unknown): AssociatedDataCategory[] {
  if (!Array.isArray(value)) return [];
  return value.filter((v): v is AssociatedDataCategory => object(v) && typeof v.name === 'string' && (v.fields === undefined || object(v.fields)) && (v.ref === undefined || typeof v.ref === 'string'));
}
export function projectNode(node: ObservedNode, coordinateScale = 1): ViewNode {
  if (!node.frame) throw new FacetError('E_GEOMETRY_UNKNOWN', `No observed geometry for ${node.ref}`);
  const a = node.attributes;
  const result: ViewNode = {
    identity: { runtimeId: node.runtimeId ?? node.ref, stablePath: node.stablePath }, className: node.type,
    frame: { x: node.frame.x, y: node.frame.y, w: node.frame.width, h: node.frame.height },
    // False is proved by local hiding; absence does not assert effective visibility.
    state: node.state.localHidden === true ? { visible: false } : {},
    style: {}, children: [], associatedData: categories(a.associatedData),
    ...(node.text !== null ? { text: node.text } : {}),
    ...(a.associatedDataScope === 'subtree' || a.associatedDataScope === 'self' ? { associatedDataScope: a.associatedDataScope } : {}),
    ...(a.parentRelation === 'grafted' ? { parentRelation: 'grafted' } : {}),
  };
  if (typeof a.backgroundColor === 'string' || Array.isArray(a.backgroundColor) && a.backgroundColor.every(n => typeof n === 'number')) result.style.backgroundColor = a.backgroundColor as string | number[];
  if (typeof a.alpha === 'number' && Number.isFinite(a.alpha)) result.style.opacity = a.alpha;
  if (typeof a.cornerRadius === 'number' && Number.isFinite(a.cornerRadius)) result.style.cornerRadius = a.cornerRadius;
  if (typeof a.borderWidth === 'number' || typeof a.borderColor === 'string') result.style.border = { ...(typeof a.borderWidth === 'number' ? { width: a.borderWidth } : {}), ...(typeof a.borderColor === 'string' ? { color: a.borderColor } : {}) };
  result.textStyle = {};
  for (const [source, dest] of [['textSize', 'fontSize'], ['lineHeight', 'lineHeight']] as const) if (typeof a[source] === 'number' && Number.isFinite(a[source])) result.textStyle[dest] = a[source];
  if (typeof a.textWeight === 'number' || typeof a.textWeight === 'string') result.textStyle.fontWeight = String(a.textWeight);
  if (typeof a.textColor === 'string') result.textStyle.textColor = a.textColor;
  const paint = normalizePaintEvidence(a.paintEvidence, node.children.length, coordinateScale);
  if (paint) result.paintEvidence = paint;
  result.debug = { source: node.source };
  for (const key of ['resourceId', 'qualifiedClassName', 'hostViewController', 'qualifiedHostViewController'] as const) if (typeof a[key] === 'string') result.debug[key] = a[key];
  for (const key of ['classChain', 'qualifiedClassChain'] as const) if (Array.isArray(a[key]) && a[key].every(s => typeof s === 'string')) result.debug[key] = a[key];
  if (Array.isArray(a.ivarTraces)) result.debug.ivarTraces = a.ivarTraces.filter((v): v is NonNullable<NonNullable<ViewNode['debug']>['ivarTraces']>[number] => object(v) && typeof v.hostClassName === 'string' && typeof v.ivarName === 'string');
  if (typeof a.synthetic === 'boolean') result.synthetic = a.synthetic;
  if (typeof a.contentUnavailable === 'boolean') result.contentUnavailable = a.contentUnavailable;
  return result;
}
export function projectTree(snapshot: Observation) {
  indexObservation(snapshot);
  const nodes = new Map(snapshot.nodes.map(n => [n.ref, projectNode(n, snapshot.target.platform === 'android' ? snapshot.screen.scale : 1)]));
  for (const node of snapshot.nodes) nodes.get(node.ref)!.children = node.children.map(ref => nodes.get(ref)!);
  return { nodes, roots: snapshot.roots.map(ref => nodes.get(ref)!) };
}
export function projectSnapshot(snapshot: Observation): Snapshot[] {
  const { roots } = projectTree(snapshot);
  const shared = object(snapshot.metadata.sharedAssociatedData) ? Object.fromEntries(Object.entries(snapshot.metadata.sharedAssociatedData).filter((entry): entry is [string, Record<string, unknown>] => object(entry[1]))) : {};
  // Each real root is evaluated separately; do not invent a window or merge ownership scopes.
  return roots.map(rootView => ({ device: { platform: snapshot.target.platform }, rootView, sharedAssociatedData: shared, metadata: { coordinateUnit: 'logicalPx', screenScale: snapshot.screen.scale } }));
}
