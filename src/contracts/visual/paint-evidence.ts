import type { Rect } from './types.js';

/** A value observed during this capture; absence is never an empty value. */
export type PaintObservation<T> =
  | { state: 'known'; value: T }
  | { state: 'estimated'; value: T; reason: string }
  | { state: 'unknown'; reason: string };

/** Coordinates are node-local, in the same logical units as ViewNode.frame. */
export interface PaintFill {
  frame: Rect;
  /** top-left x/y, top-right x/y, bottom-right x/y, bottom-left x/y */
  radii: [number, number, number, number, number, number, number, number];
  kind: 'solid' | 'linear-gradient' | 'radial-gradient' | 'sweep-gradient';
  /** Canonical #AARRGGBB, in gradient order; solid has exactly one color. */
  colors: string[];
  alpha: number;
}

/**
 * Raw paint facts, NOT a claim that the final composed node is opaque.
 * Fill geometry/alpha, compositing and ordering must all be established before
 * consumers can use this for occlusion. A complete empty fill is known([]).
 */
export interface ViewPaintEvidence {
  collector: 'android-view' | 'uikit' | 'arkui' | 'flutter-render' | 'dom';
  background: PaintObservation<PaintFill[]>;
  foreground: PaintObservation<PaintFill[]>;
  /** Complete back-to-front permutation of this node's children, not ref order. */
  childOrder: PaintObservation<number[]>;
  /** Includes masks, filters and blending affecting this paint group. */
  compositing: PaintObservation<'source-over'>;
  /** Independent checks; unobserved is distinct from an observed unsupported modifier. */
  compositingChecks?: readonly PaintCompositingCheck[];
  /** Affine [a,b,c,d,tx,ty]: node-local paint coordinates to snapshot coordinates. */
  localToScreen?: PaintObservation<[number, number, number, number, number, number]>;
  /** Explicit node-local clip; known(null) proves no additional clipping. */
  clipBounds?: PaintObservation<Rect | null>;
  /** Optional rounded-rectangle mask for clipBounds; absent means the declared rect. */
  clipRadii?: PaintObservation<PaintFill['radii'] | null>;
  /** Additional child clipping (for example clipToPadding), beyond clipChildren. */
  childClipBounds?: PaintObservation<Rect | null>;
}

export interface PaintCompositingCheck {
  name: string;
  state: 'passed' | 'unobserved' | 'unsupported';
  reason?: string;
}

function compositingChecks(value: unknown): PaintCompositingCheck[] | undefined {
  if (value === undefined) return undefined;
  const invalid = (): PaintCompositingCheck[] => [{ name: 'validation', state: 'unsupported', reason: 'invalid-compositing-checks' }];
  if (!Array.isArray(value) || !value.length || value.length > 64) return invalid();
  const result: PaintCompositingCheck[] = [], names = new Set<string>();
  for (const raw of value) {
    const v = record(raw);
    if (!v || typeof v.name !== 'string' || !v.name.length || v.name.length > 128 || names.has(v.name)
      || !['passed', 'unobserved', 'unsupported'].includes(String(v.state))
      || (v.state !== 'passed' && (typeof v.reason !== 'string' || !v.reason.length || v.reason.length > 512))) return invalid();
    names.add(v.name);
    result.push({ name: v.name, state: v.state as PaintCompositingCheck['state'], ...(v.state !== 'passed' ? { reason: v.reason as string } : {}) });
  }
  return result;
}

const collectors = new Set(['android-view', 'uikit', 'arkui', 'flutter-render', 'dom']);
const kinds = new Set(['solid', 'linear-gradient', 'radial-gradient', 'sweep-gradient']);
const unknown = (reason: string): PaintObservation<never> => ({ state: 'unknown', reason });
function record(value: unknown): Record<string, unknown> | undefined {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : undefined;
}
function finite(value: unknown): value is number { return typeof value === 'number' && Number.isFinite(value); }

function observation<T>(input: unknown, parse: (value: unknown) => T | undefined): PaintObservation<T> {
  const v = record(input);
  if (!v) return unknown('not-reported');
  if (v.state === 'unknown') {
    return unknown(typeof v.reason === 'string' && v.reason.length > 0 && v.reason.length <= 512 ? v.reason : 'invalid-unknown-reason');
  }
  if (v.state !== 'known' && v.state !== 'estimated') return unknown('invalid-observation-state');
  const value = parse(v.value);
  if (value === undefined) return unknown('invalid-observation-value');
  if (v.state === 'known') return { state: 'known', value };
  return typeof v.reason === 'string' && v.reason.length > 0 && v.reason.length <= 512
    ? { state: 'estimated', value, reason: v.reason } : unknown('invalid-estimate-reason');
}

function fills(value: unknown, scale: number): PaintFill[] | undefined {
  if (!Array.isArray(value) || value.length > 32) return undefined;
  const result: PaintFill[] = [];
  for (const raw of value) {
    const v = record(raw), r = record(v?.frame);
    if (!v || !r || ![r.x, r.y, r.w, r.h].every(finite) || (r.w as number) < 0 || (r.h as number) < 0) return undefined;
    if (!Array.isArray(v.radii) || v.radii.length !== 8 || !v.radii.every(n => finite(n) && n >= 0)) return undefined;
    if (typeof v.kind !== 'string' || !kinds.has(v.kind) || !finite(v.alpha) || v.alpha < 0 || v.alpha > 1) return undefined;
    if (!Array.isArray(v.colors) || v.colors.length < 1 || v.colors.length > 64 || !v.colors.every(c => typeof c === 'string' && /^#[\da-f]{8}$/i.test(c))) return undefined;
    if ((v.kind === 'solid' && v.colors.length !== 1) || (v.kind !== 'solid' && v.colors.length < 2)) return undefined;
    if (![r.x, r.y, r.w, r.h, ...v.radii].every(n => Number.isFinite((n as number) / scale))) return undefined;
    result.push({ frame: { x: (r.x as number) / scale, y: (r.y as number) / scale, w: (r.w as number) / scale, h: (r.h as number) / scale },
      radii: v.radii.map(n => n / scale) as PaintFill['radii'], kind: v.kind as PaintFill['kind'],
      colors: v.colors.map(c => c.toUpperCase()), alpha: v.alpha });
  }
  return result;
}

function clipRect(value: unknown, scale: number): Rect | null | undefined {
  if (value === null) return null;
  const r = record(value);
  if (!r || ![r.x, r.y, r.w, r.h].every(finite) || (r.w as number) < 0 || (r.h as number) < 0) return undefined;
  const result = { x: (r.x as number) / scale, y: (r.y as number) / scale, w: (r.w as number) / scale, h: (r.h as number) / scale };
  return Object.values(result).every(Number.isFinite) ? result : undefined;
}

/** Validate at the wire boundary; malformed facts stay unknown rather than becoming a proof. */
export function normalizePaintEvidence(input: unknown, childCount: number, coordinateScale = 1): ViewPaintEvidence | undefined {
  if (input === undefined || input === null) return undefined;
  const v = record(input);
  if (!v || typeof v.collector !== 'string' || !collectors.has(v.collector)) return undefined;
  const scaleValid = finite(coordinateScale) && coordinateScale > 0;
  return {
    collector: v.collector as ViewPaintEvidence['collector'],
    background: scaleValid ? observation(v.background, value => fills(value, coordinateScale)) : unknown('invalid-coordinate-scale'),
    foreground: scaleValid ? observation(v.foreground, value => fills(value, coordinateScale)) : unknown('invalid-coordinate-scale'),
    childOrder: observation(v.childOrder, value => {
      if (!Number.isInteger(childCount) || childCount < 0 || !Array.isArray(value) || value.length !== childCount || value.length > 20_000) return undefined;
      if (!value.every(n => Number.isInteger(n) && n >= 0 && n < childCount) || new Set(value).size !== childCount) return undefined;
      return [...value];
    }),
    compositing: observation(v.compositing, value => value === 'source-over' ? value : undefined),
    ...(v.compositingChecks !== undefined ? { compositingChecks: compositingChecks(v.compositingChecks)! } : {}),
    localToScreen: scaleValid ? observation(v.localToScreen, value => {
      if (!Array.isArray(value) || value.length !== 6 || !value.every(finite)) return undefined;
      const [a, b, c, d, tx, ty] = value as number[];
      const determinant = a! * d! - b! * c!;
      if (!Number.isFinite(determinant) || determinant === 0) return undefined;
      const matrix = [a!, b!, c!, d!, tx! / coordinateScale, ty! / coordinateScale];
      return matrix.every(Number.isFinite) ? matrix as [number, number, number, number, number, number] : undefined;
    }) : unknown('invalid-coordinate-scale'),
    clipBounds: scaleValid ? observation(v.clipBounds, value => clipRect(value, coordinateScale)) : unknown('invalid-coordinate-scale'),
    ...(v.clipRadii !== undefined ? { clipRadii: scaleValid ? observation(v.clipRadii, value => {
      if (value === null) return null;
      return Array.isArray(value) && value.length === 8 && value.every(n => finite(n) && n >= 0 && Number.isFinite(n / coordinateScale))
        ? value.map(n => n / coordinateScale) as PaintFill['radii'] : undefined;
    }) : unknown('invalid-coordinate-scale') } : {}),
    childClipBounds: scaleValid ? observation(v.childClipBounds, value => clipRect(value, coordinateScale)) : unknown('invalid-coordinate-scale'),
  };
}
