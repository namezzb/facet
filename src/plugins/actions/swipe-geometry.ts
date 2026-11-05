/**
 * Anchor swipe geometry shared by automation actions and the MCP adapter.
 *
 * The input layer only accepts concrete coordinates. Keeping this conversion in
 * automation prevents one transport from silently forwarding an unexpanded
 * gesture while another happens to work.
 */
// Migrated algorithm; local geometry types keep this plugin independent of the old server.
interface Rect { x: number; y: number; w: number; h: number }
type SwipeDirection = 'up' | 'down' | 'left' | 'right';

export class SwipeGeometryError extends Error {
  constructor(public readonly code: 'E_SWIPE_BAD_DISTANCE', message: string) {
    super(message);
  }
}

/** Parse a distance expression into the anchor frame's coordinate unit. */
export function parseSwipeDistance(expr: string, anchorDim: number, screenDim: number): number {
  if (typeof expr !== 'string' || expr.length === 0) {
    throw new SwipeGeometryError('E_SWIPE_BAD_DISTANCE', `invalid distance: ${expr}`);
  }
  const trimmed = expr.trim();
  let match: RegExpMatchArray | null;
  if ((match = trimmed.match(/^screen:(\d+(?:\.\d+)?)%$/))) {
    return screenDim * (Number(match[1]) / 100);
  }
  if ((match = trimmed.match(/^(\d+(?:\.\d+)?)%$/))) {
    return anchorDim * (Number(match[1]) / 100);
  }
  if ((match = trimmed.match(/^(\d+(?:\.\d+)?)(?:pt)?$/))) {
    return Number(match[1]);
  }
  throw new SwipeGeometryError('E_SWIPE_BAD_DISTANCE', `invalid distance: ${expr}`);
}

export interface ResolvedSwipe {
  fromX: number;
  fromY: number;
  toX: number;
  toY: number;
  distancePt: number;
  clamped: boolean;
}

/** Resolve an anchor + direction + distance to an input-ready swipe. */
export function computeSwipeFromAnchor(
  anchor: Rect,
  direction: SwipeDirection,
  distance: string,
  screen: { w: number; h: number },
): ResolvedSwipe {
  const center = { x: anchor.x + anchor.w / 2, y: anchor.y + anchor.h / 2 };
  const vertical = direction === 'up' || direction === 'down';
  const delta = parseSwipeDistance(distance, vertical ? anchor.h : anchor.w, vertical ? screen.h : screen.w);
  const rawTo = {
    x: center.x + (direction === 'left' ? -delta : direction === 'right' ? delta : 0),
    y: center.y + (direction === 'up' ? -delta : direction === 'down' ? delta : 0),
  };
  const to = {
    x: Math.max(0, Math.min(screen.w - 0.01, rawTo.x)),
    y: Math.max(0, Math.min(screen.h - 0.01, rawTo.y)),
  };
  return {
    fromX: center.x,
    fromY: center.y,
    toX: to.x,
    toY: to.y,
    distancePt: delta,
    clamped: to.x !== rawTo.x || to.y !== rawTo.y,
  };
}
