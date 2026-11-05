import { RectPayload } from '../transport/MessageTypes';

function known(value: Object | null): Record<string, Object | null> {
  const out: Record<string, Object | null> = {}; out['state'] = 'known'; out['value'] = value; return out;
}
function unknown(reason: string): Record<string, Object> {
  const out: Record<string, Object> = {}; out['state'] = 'unknown'; out['reason'] = reason; return out;
}
function empty(value: Object | undefined): boolean {
  return value !== undefined && value !== null && typeof value === 'object' && !Array.isArray(value) && Object.keys(value).length === 0;
}
function scalar(value: Object | undefined): number | undefined {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string' && /^[-+]?(?:\d+(?:\.\d+)?|\.\d+)(?:vp|px)?$/.test(value)) return Number.parseFloat(value);
  return undefined;
}
function length(value: Object | undefined, density: number): number | undefined {
  if (typeof value !== 'string' || !/^(?:\d+(?:\.\d+)?|\.\d+)(?:vp|px)$/.test(value)) return undefined;
  return Number.parseFloat(value) / (value.endsWith('px') ? density : 1);
}
function bool(value: Object | undefined): boolean | undefined {
  return value === true || value === 'true' ? true : value === false || value === 'false' ? false : undefined;
}
function rect(frame: RectPayload): Record<string, Object> {
  const out: Record<string, Object> = {}; out['x'] = 0; out['y'] = 0; out['w'] = frame.width; out['h'] = frame.height; return out;
}
function normalEffects(attrs: Record<string, Object>): boolean {
  for (const key of ['transform', 'rotate', 'scale', 'translate', 'mask', 'sweepGradient', 'radialGradient']) if (!empty(attrs[key])) return false;
  for (const key of ['blur', 'backdropBlur', 'sphericalEffect', 'lightUpEffect', 'grayscale', 'sepia', 'hueRotate', 'blendMode']) if (scalar(attrs[key]) !== 0) return false;
  for (const key of ['brightness', 'saturate', 'contrast', 'dynamicDimming']) if (scalar(attrs[key]) !== 1) return false;
  if (attrs['colorBlend'] !== '' || attrs['backgroundImage'] !== 'NONE' || attrs['renderFit'] !== 'RenderFit.TOP_LEFT' || bool(attrs['useEffect']) !== false) return false;
  const foreground = attrs['foregroundEffect'] as Record<string, Object> | undefined;
  const stretch = attrs['pixelStretchEffect'] as Record<string, Object> | undefined;
  const background = attrs['backgroundEffect'] as Record<string, Object> | undefined;
  const options = background?.['options'] as Record<string, Object> | undefined;
  const blur = attrs['backgroundBlurStyle'] as Record<string, Object> | undefined;
  if (!foreground || scalar(foreground['radius']) !== 0 || !stretch || !options || scalar(options['radius']) !== 0 || !blur || blur['value'] !== 'BlurStyle.NONE') return false;
  for (const key of ['left', 'right', 'top', 'bottom']) if (scalar(stretch[key]) !== 0) return false;
  const opacity = scalar(attrs['opacity']); if (opacity === undefined || opacity < 0 || opacity > 1) return false;
  return bool(attrs['isRenderDirtyMarked']) === false && bool(attrs['hasPendingRequest']) === false;
}
/**
 * Initial standard ArkUI background proof. Unknowns are explicit observations.
 *
 * `reaches` false means neither this node nor anything under it overlaps the
 * window surface, so its fills cannot appear on screen and are not read. What
 * stays is the structural set — compositing, mapping, clip and child order —
 * because a consumer uses those to decide that an *ancestor's* on-screen area
 * is fully accounted for; dropping them would turn this subtree into a paint
 * gap covering the ancestor's clip, and points that are on screen would go
 * from answered to uncertain. Saving bytes must not cost answers.
 */
export function arkuiPaintEvidence(attrs: Record<string, Object>, type: string, frame: RectPayload, density: number, children: number, orderKnown: boolean, geometryKnown: boolean, reaches: boolean = true, contentCollectedElsewhere: boolean = false): Record<string, Object> {
  const result: Record<string, Object> = {}; result['collector'] = 'arkui';
  result['background'] = unknown('arkui-background-unobserved'); result['foreground'] = known([]);
  // foreground known([]) and Button's known([]) cost nothing to state and stay
  // true off screen, so only the attribute-derived background is given up.
  if (!reaches) result['background'] = unknown('arkui-outside-window');
  const order: number[] = []; for (let i = 0; i < children; i++) order.push(i);
  result['childOrder'] = orderKnown ? known(order) : unknown('arkui-child-order-unobserved');
  // 这份白名单问的是「这个组件自己画的东西看不看得懂」。内容已由别的采集器独立采走
  // （Web → DOM 场景）时这个问题已经有答案，剩下的合成检查 normalEffects 照跑不误。
  const supported = contentCollectedElsewhere || ['Column', 'Row', 'Stack', 'Flex', 'Text', 'Blank', 'Button'].includes(type);
  const effects = geometryKnown && [frame.x, frame.y, frame.width, frame.height].every((n: number): boolean => Number.isFinite(n)) && frame.width >= 0 && frame.height >= 0 && supported && normalEffects(attrs);
  result['compositing'] = effects ? known('source-over') : unknown('arkui-effects-or-painter-unobserved');
  const matrix: number[] = [1, 0, 0, 1, frame.x, frame.y];
  result['localToScreen'] = effects ? known(matrix) : unknown('arkui-transform-unobserved');
  result['childClipBounds'] = known(null);
  const radii: number[] = [];
  const value = attrs['borderRadius'];
  const corners = ['topLeft', 'topRight', 'bottomRight', 'bottomLeft'];
  let radiusKnown = density > 0;
  for (const key of corners) {
    const corner = typeof value === 'object' && value !== null ? (value as Record<string, Object>)[key] : value;
    const n = length(corner, density); if (n === undefined || !Number.isFinite(n) || n < 0) radiusKnown = false;
    radii.push(n ?? 0, n ?? 0);
  }
  if (radiusKnown) {
    const factor = Math.min(1, radii[0] + radii[2] > 0 ? frame.width / (radii[0] + radii[2]) : 1, radii[6] + radii[4] > 0 ? frame.width / (radii[6] + radii[4]) : 1, radii[1] + radii[7] > 0 ? frame.height / (radii[1] + radii[7]) : 1, radii[3] + radii[5] > 0 ? frame.height / (radii[3] + radii[5]) : 1);
    for (let i = 0; i < radii.length; i++) radii[i] *= factor;
  }
  const clip = bool(attrs['clip']);
  result['clipBounds'] = clip === false ? known(null) : clip === true && radiusKnown ? known(rect(frame)) : unknown('arkui-clip-shape-unobserved');
  result['clipRadii'] = clip === true && radiusKnown ? known(radii) : clip === false ? known(null) : unknown('arkui-clip-shape-unobserved');
  // Button's intrinsic capsule is not represented by borderRadius=0.
  if (type === 'Button') { result['background'] = known([]); if (children > 0) result['childClipBounds'] = unknown('arkui-intrinsic-button-clip-unobserved'); return result; }
  if (!radiusKnown || !reaches) return result;
  const colors: string[] = [];
  let kind = 'solid';
  const gradient = attrs['linearGradient'];
  if (!empty(gradient)) {
    if (gradient === undefined || gradient === null || typeof gradient !== 'object') return result;
    const stops = (gradient as Record<string, Object>)['colors'];
    if (!Array.isArray(stops) || stops.length < 2 || stops.length > 64) return result;
    let previous = -1;
    for (const stop of stops as Object[]) {
      if (!Array.isArray(stop) || stop.length !== 2 || typeof stop[0] !== 'string' || !/^#[0-9a-fA-F]{8}$/.test(stop[0])) return result;
      const at = scalar(stop[1]); if (at === undefined || at < previous || at < 0 || at > 1) return result;
      previous = at; colors.push((stop[0] as string).toUpperCase());
    }
    kind = 'linear-gradient';
  } else {
    const color = attrs['backgroundColor']; if (typeof color !== 'string' || !/^#[0-9a-fA-F]{8}$/.test(color)) return result;
    colors.push(color.toUpperCase());
  }
  if (colors.some((color: string): boolean => color.slice(1, 3) !== 'FF')) { result['background'] = known([]); return result; }
  const fill: Record<string, Object> = {}; fill['frame'] = rect(frame); fill['radii'] = radii; fill['kind'] = kind; fill['colors'] = colors; fill['alpha'] = 1;
  result['background'] = known([fill]); return result;
}
/** Structural root of one observed Window's UIContext, not inter-window order. */
export function arkuiWindowPaintEvidence(frame: RectPayload, children: number, rectangular: boolean, orderKnown: boolean): Record<string, Object> {
  const result: Record<string, Object> = {}; result['collector'] = 'arkui'; result['background'] = known([]); result['foreground'] = known([]);
  const order: number[] = []; for (let i = 0; i < children; i++) order.push(i);
  result['childOrder'] = orderKnown ? known(order) : unknown('arkui-window-child-order-unobserved'); result['compositing'] = known('source-over'); result['localToScreen'] = known([1, 0, 0, 1, frame.x, frame.y]);
  result['clipBounds'] = rectangular ? known(rect(frame)) : unknown('arkui-window-clip-unobserved'); result['childClipBounds'] = known(null);
  return result;
}
