import { UIContext } from '@kit.ArkUI';
import { FrameNode } from '@ohos.arkui.node';
import { RectPayload } from '../transport/MessageTypes';
function empty(value: Object | undefined): boolean {
  return value !== undefined && value !== null && typeof value === 'object' && !Array.isArray(value) && Object.keys(value).length === 0;
}
function zero(value: Object | undefined): boolean {
  return typeof value === 'number' ? value === 0 : typeof value === 'string' && /^[-+]?0(?:\.0+)?(?:vp|px|%)?$/.test(value);
}
function identityAttributes(attrs: Record<string, Object>): boolean {
  if (!empty(attrs['transform'])) return false;
  if (!zero(attrs['blur']) || !zero(attrs['backdropBlur']) || !zero(attrs['sphericalEffect'])) return false;
  const effect = attrs['foregroundEffect'] as Record<string, Object> | undefined;
  if (!effect || !zero(effect['radius'])) return false;
  const stretch = attrs['pixelStretchEffect'] as Record<string, Object> | undefined;
  if (!stretch || !zero(stretch['left']) || !zero(stretch['right']) || !zero(stretch['top']) || !zero(stretch['bottom'])) return false;
  if (attrs['renderFit'] !== 'RenderFit.TOP_LEFT' || (attrs['useEffect'] !== false && attrs['useEffect'] !== 'false')) return false;
  const rotation = attrs['rotate'] as Record<string, Object> | undefined;
  if (!empty(rotation) && (!rotation || !zero(rotation['angle']))) return false;
  const scale = attrs['scale'] as Record<string, Object> | undefined;
  if (!empty(scale) && (!scale || Number(scale['x']) !== 1 || Number(scale['y']) !== 1 || (scale['z'] !== undefined && Number(scale['z']) !== 1))) return false;
  const translation = attrs['translate'] as Record<string, Object> | undefined;
  if (!empty(translation) && (!translation || !zero(translation['x']) || !zero(translation['y']) || (translation['z'] !== undefined && !zero(translation['z'])))) return false;
  return true;
}
/** Read-only default-transform proof for a registered declarative ArkWeb host. */
export function arkWebHostMapping(context: UIContext | undefined, id: string, host: RectPayload, density: number, cssScale: number): Record<string, Object> {
  const result: Record<string, Object> = {};
  result['state'] = 'unknown'; result['reason'] = 'arkweb-native-transform-unobserved';
  if (!context || !Number.isFinite(cssScale) || cssScale <= 0 || density <= 0) return result;
  try {
    const frame = context.getFrameNodeById(id);
    if (!frame || frame.getNodeType() !== 'Web' || !frame.isAttached()) return result;
    const size = frame.getMeasuredSize(), position = frame.getPositionToScreen();
    if (![size.width, size.height, position.x, position.y].every((n: number) => Number.isFinite(n))
      || Math.abs(size.width / density - host.width) > 0.1 || Math.abs(size.height / density - host.height) > 0.1) {
      result['reason'] = 'arkweb-native-viewport-mismatch'; return result;
    }
    let node: FrameNode | null = frame;
    let count = 0;
    while (node) {
      if (++count > 64) { result['reason'] = 'arkweb-native-ancestor-budget'; return result; }
      const info = node.getInspectorInfo() as Record<string, Object>;
      const attrs = info['$attrs'] as Record<string, Object> | undefined;
      if (!attrs || !identityAttributes(attrs)) { result['reason'] = 'arkweb-native-transform-nonidentity:' + node.getNodeType(); return result; }
      if (typeof node.getNodePropertyValue !== 'function') { result['reason'] = 'arkweb-runtime-transform-unavailable'; return result; }
      const scale = node.getNodePropertyValue(AnimationPropertyType.SCALE);
      const rotation = node.getNodePropertyValue(AnimationPropertyType.ROTATION);
      const translation = node.getNodePropertyValue(AnimationPropertyType.TRANSLATION);
      if (scale.length !== 2 || scale.some((n: number) => n !== 1) || rotation.length !== 3 || rotation.some((n: number) => n !== 0)
        || translation.length !== 2 || translation.some((n: number) => n !== 0)) {
        result['reason'] = 'arkweb-runtime-transform-nonidentity:' + node.getNodeType(); return result;
      }
      node = node.getParent();
    }
    const known: Record<string, Object> = {};
    known['state'] = 'known'; known['value'] = [cssScale, 0, 0, cssScale, position.x, position.y];
    return known;
  } catch (error) { result['reason'] = 'arkweb-native-transform-read-failed'; }
  return result;
}
