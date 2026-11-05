import { FacetError } from '../../contracts/errors.js';
import type { Observation, ObservedNode, Rect } from '../../contracts/observation.js';
import type { SdkIdentity } from '../../contracts/sdk.js';

export interface CaptureMetadata {
  id: string; sessionId: string; identity: SdkIdentity; startedAt: string; completedAt: string; mode: 'full' | 'minimal';
}
const record = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value);
const string = (value: unknown): string | null => typeof value === 'string' ? value : null;
const bool = (value: unknown): boolean | null => typeof value === 'boolean' ? value : null;
function frame(value: unknown, scale: number): Rect | null {
  if (!record(value) || !['x', 'y', 'width', 'height'].every(k => typeof value[k] === 'number' && Number.isFinite(value[k]))
    || (value.width as number) < 0 || (value.height as number) < 0) return null;
  return { x: (value.x as number) / scale, y: (value.y as number) / scale, width: (value.width as number) / scale, height: (value.height as number) / scale };
}

/** Native wire geometry: UIKit points, Android physical pixels, ArkUI vp. Raw fields remain unchanged. */
export function normalizeSdk(raw: unknown, capture: CaptureMetadata, maxNodes = 50000): Observation {
  const platform = capture.identity.deviceType;
  if (!['ios', 'android', 'harmonyos'].includes(platform)) throw new FacetError('E_PLATFORM', 'Unsupported SDK platform');
  const nativeSource = platform === 'ios' ? 'uikit' : platform === 'android' ? 'android-view' : 'arkui';
  const prefix = platform === 'harmonyos' ? 'harmony' : platform;
  const unit = platform === 'ios' ? 'pt' : platform === 'android' ? 'dp' : 'vp';
  const frameScale = platform === 'android' ? capture.identity.screenScale : 1;
  if (!Number.isFinite(frameScale) || frameScale <= 0) throw new FacetError('E_COORDINATE_SPACE', 'Invalid native coordinate scale');
  if (!record(raw) || !Array.isArray(raw.displayItems)) throw new FacetError('E_HIERARCHY_SCHEMA', 'Expected SDK displayItems');
  if (!Number.isSafeInteger(maxNodes) || maxNodes <= 0) throw new FacetError('E_CONFIG', 'maxNodes must be positive');
  const nodes: ObservedNode[] = [];
  const roots: string[] = [];
  type Item = { value: unknown; parent: ObservedNode | null; index: number; depth: number; nativeHost: string | null };
  const stack: Item[] = raw.displayItems.map((value, index) => ({ value, parent: null, index, depth: 0, nativeHost: null })).reverse();
  while (stack.length) {
    const item = stack.pop()!;
    const value = item.value;
    if (!record(value) || typeof value.cls !== 'string' || !Array.isArray(value.subitems)) throw new FacetError('E_NODE_SCHEMA', 'Each display item must contain cls and subitems');
    if (item.depth > 128 || nodes.length >= maxNodes) throw new FacetError('E_CAPTURE_LIMIT', 'Hierarchy exceeds node/depth budget');
    if (value.frameIsRelative === true) throw new FacetError('E_COORDINATE_SPACE', 'Relative-frame schema needs its own collector');
    const source = string(value.source) || nativeSource;
    const oid = Number.isSafeInteger(value.oid) ? String(value.oid) : null;
    const runtimeId = oid === null ? null : `@${prefix}${source === nativeSource ? '' : `-${source}`}-${oid}`;
    const attributes = { ...value }; delete attributes.subitems;
    const node: ObservedNode = {
      ref: `${capture.id}/n${nodes.length}`, runtimeId,
      stablePath: `${item.parent?.stablePath ?? ''}/${encodeURIComponent(value.cls)}[${item.index}]`,
      source, hostRuntimeId: source === nativeSource ? null : item.nativeHost,
      parent: item.parent?.ref ?? null, children: [], type: value.cls,
      testId: string(value.accessibilityIdentifier), text: string(value.text), label: string(value.accessibilityLabel),
      frame: frame(value.frame, frameScale), coordinateSpace: 'screen-logical',
      state: { localHidden: bool(value.isHidden), enabled: bool(value.enabled), clickable: bool(value.click), editable: bool(value.editable), focused: bool(value.focused) },
      attributes: structuredClone(attributes),
    };
    nodes.push(node);
    if (item.parent) item.parent.children.push(node.ref); else roots.push(node.ref);
    for (let index = value.subitems.length - 1; index >= 0; index--) {
      stack.push({ value: value.subitems[index], parent: node, index, depth: item.depth + 1, nativeHost: source === nativeSource ? runtimeId : item.nativeHost });
    }
  }
  const metadata = { ...raw }; delete metadata.displayItems;
  metadata.facetCoordinates = { nativeFrameScale: frameScale, unit, rawAttributesPreserved: true };
  const info = capture.identity;
  const readiness = ['ready', 'warming', 'empty'].includes(String(raw.treeReadiness)) ? raw.treeReadiness as Observation['readiness'] : 'unknown';
  return {
    id: capture.id, sessionId: capture.sessionId,
    target: { id: JSON.stringify([info.deviceType, info.stableDeviceId, info.appBundleId]), platform: info.deviceType, deviceId: info.stableDeviceId, appId: info.appBundleId },
    startedAt: capture.startedAt, completedAt: capture.completedAt, mode: capture.mode, readiness,
    screen: { width: info.screenWidth, height: info.screenHeight, scale: info.screenScale, unit },
    identity: structuredClone(info), roots, nodes, metadata: structuredClone(metadata),
  };
}
