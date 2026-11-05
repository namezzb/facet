/**
 * Application window order, observed twice around the hierarchy read.
 *
 * `window.getWindowsByCoordinate` answers with this application's *visible*
 * windows from high to low. It never lists system windows or other applications,
 * so the leading entry is only the application's own top window. A window that
 * resolved from `showWindow()` can still be missing from the very next query
 * while it is already on screen, which is why both observations must agree and
 * must also match the windows whose trees were actually collected.
 */

function unknown(reason: string): Record<string, Object> {
  const result: Record<string, Object> = {};
  result['collector'] = 'harmony-window-manager';
  result['state'] = 'unknown';
  result['reason'] = reason;
  return result;
}

/** One window's observed identity and bounds; window rects stay in physical px. */
export function windowOrderEntry(id: number, left: number, top: number, width: number, height: number,
  touchable: boolean): Record<string, Object> | null {
  if (typeof id !== 'number' || !Number.isSafeInteger(id) || id <= 0) return null;
  const values: number[] = [left, top, width, height];
  for (const value of values) if (typeof value !== 'number' || !Number.isFinite(value)) return null;
  if (width < 0 || height < 0) return null;
  const entry: Record<string, Object> = {};
  entry['windowId'] = id;
  entry['leftPx'] = left;
  entry['topPx'] = top;
  entry['widthPx'] = width;
  entry['heightPx'] = height;
  if (typeof touchable === 'boolean') entry['touchable'] = touchable;
  return entry;
}

/** Front-to-back window ids of one observation; null when any entry is unusable. */
export function windowOrderIds(entries: (Record<string, Object> | null)[]): number[] | null {
  const ids: number[] = [];
  for (const entry of entries) {
    if (!entry) return null;
    const id = entry['windowId'] as number;
    if (ids.includes(id)) return null;
    ids.push(id);
  }
  return ids;
}

/**
 * Bracket-matched evidence, or an explicit reason. `collected` are the window ids
 * whose trees this capture actually produced: an observation that disagrees with
 * them describes a different screen than the tree does, so it is not used.
 */
export function windowOrderEvidence(before: (Record<string, Object> | null)[] | null,
  after: (Record<string, Object> | null)[] | null, collected: number[],
  displayId: number, elapsedMs: number): Record<string, Object> {
  if (!before || !after) return unknown('harmony-window-order-unavailable');
  const first = windowOrderIds(before);
  const last = windowOrderIds(after);
  if (!first || !last) return unknown('harmony-window-order-entry-unreadable');
  if (first.length !== last.length || first.some((id: number, i: number): boolean => id !== last[i])) {
    return unknown('harmony-window-order-changed-during-capture');
  }
  if (first.length === 0 || first.length > 256) return unknown('harmony-window-order-empty-or-oversized');
  if (collected.length !== first.length || collected.some((id: number): boolean => !first.includes(id))) {
    return unknown('harmony-window-order-set-mismatch');
  }
  const windows: Record<string, Object>[] = [];
  for (const entry of before) windows.push(entry!);
  const result: Record<string, Object> = {};
  result['collector'] = 'harmony-window-manager';
  result['state'] = 'known';
  result['consistency'] = 'bracket-matched';
  result['scope'] = 'application-visible';
  result['displayId'] = displayId;
  result['elapsedMs'] = elapsedMs;
  result['windows'] = windows;
  return result;
}

/** Bottom-to-top level for a window id, or -1 when the order is not established. */
export function windowOrderLevel(evidence: Record<string, Object>, windowId: number): number {
  if (evidence['state'] !== 'known') return -1;
  const windows = evidence['windows'] as Record<string, Object>[];
  for (let i = 0; i < windows.length; i++) {
    if (windows[i]['windowId'] === windowId) return windows.length - 1 - i;
  }
  return -1;
}
