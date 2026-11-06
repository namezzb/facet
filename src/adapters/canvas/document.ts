import { randomUUID } from 'node:crypto';
import type { CanvasDocument, CanvasLane, CanvasOperation, CanvasSummary } from '../../contracts/canvas.js';
import { FacetError } from '../../contracts/errors.js';

const DIGITS = '0123456789abcdefghijklmnopqrstuvwxyz';
const ORDER = /^[0-9a-z]*[1-9a-z]$/;
const byOrder = <T extends { order: string; id: string }>(a: T, b: T) => a.order.localeCompare(b.order) || a.id.localeCompare(b.id);

export function orderBetween(lower?: string | null, upper?: string | null): string {
  const lo = lower ?? ''; const hi = upper ?? '';
  if (hi && lo >= hi) throw new FacetError('E_CANVAS_ORDER', `No order between ${lo} and ${hi}`);
  let prefix = ''; let open = !hi;
  for (let index = 0; index <= lo.length + hi.length + 2; index++) {
    const a = index < lo.length ? DIGITS.indexOf(lo[index]!) : 0;
    const b = open ? DIGITS.length : index < hi.length ? DIGITS.indexOf(hi[index]!) : 0;
    if (a < 0 || b < 0) throw new FacetError('E_CANVAS_ORDER', 'Invalid order key');
    if (a === b) { prefix += DIGITS[a]!; continue; }
    const middle = Math.floor((a + b) / 2);
    if (middle > a) return prefix + DIGITS[middle]!;
    prefix += DIGITS[a]!; open = true;
  }
  throw new FacetError('E_CANVAS_ORDER', `No order between ${lo} and ${hi}`);
}

export function emptyCanvas(name = '未命名画布', id: string = randomUUID(), now = new Date().toISOString()): CanvasDocument {
  return { id, name: name.trim() || '未命名画布', named: Boolean(name.trim()), lanes: [], createdAt: now, updatedAt: now, revision: 1, appliedOperationIds: [] };
}

export function summarizeCanvas(document: CanvasDocument): CanvasSummary {
  return {
    id: document.id, name: document.name, named: document.named, laneCount: document.lanes.length,
    deviceCount: document.lanes.filter(lane => lane.deviceId).length,
    evidenceCount: document.lanes.reduce((count, lane) => count + lane.items.length, 0),
    revision: document.revision, updatedAt: document.updatedAt,
  };
}

export function applyCanvasOperations(document: CanvasDocument, operations: readonly CanvasOperation[], now = new Date().toISOString()): CanvasDocument {
  if (!operations.length || operations.length > 200) throw new FacetError('E_CANVAS_INPUT', 'Expected 1..200 canvas operations');
  const duplicate = new Set(document.appliedOperationIds);
  const fresh = operations.filter(operation => !duplicate.has(operation.operationId));
  if (!fresh.length) return structuredClone(document);
  if (new Set(fresh.map(operation => operation.operationId)).size !== fresh.length) throw new FacetError('E_CANVAS_INPUT', 'Duplicate operationId in batch');
  const lanes = structuredClone(document.lanes);
  let name = document.name; let named = document.named;
  const lane = (id: string): CanvasLane => {
    const found = lanes.find(value => value.id === id);
    if (!found) throw new FacetError('E_CANVAS_TARGET', `Lane not found: ${id}`);
    return found;
  };
  const item = (id: string): { lane: CanvasLane; index: number } => {
    for (const parent of lanes) { const index = parent.items.findIndex(value => value.id === id); if (index >= 0) return { lane: parent, index }; }
    throw new FacetError('E_CANVAS_TARGET', `Item not found: ${id}`);
  };
  for (const operation of fresh) {
    if (!/^[a-zA-Z0-9_-]{1,128}$/.test(operation.operationId)) throw new FacetError('E_CANVAS_INPUT', 'Invalid operationId');
    if ('order' in operation && !ORDER.test(operation.order)) throw new FacetError('E_CANVAS_ORDER', `Invalid order: ${operation.order}`);
    switch (operation.type) {
      case 'lane:add':
        if (lanes.some(value => value.id === operation.laneId)) throw new FacetError('E_CANVAS_CONFLICT', `Lane exists: ${operation.laneId}`);
        lanes.push({ id: operation.laneId, order: operation.order, ...(operation.name?.trim() ? { name: operation.name.trim() } : {}), deviceId: operation.deviceId || null, items: [] }); break;
      case 'lane:move': lane(operation.laneId).order = operation.order; break;
      case 'lane:rename': { const target = lane(operation.laneId); if (operation.name?.trim()) target.name = operation.name.trim(); else delete target.name; break; }
      case 'lane:set-device': lane(operation.laneId).deviceId = operation.deviceId || null; break;
      case 'lane:remove': { const index = lanes.findIndex(value => value.id === operation.laneId); if (index < 0) lane(operation.laneId); lanes.splice(index, 1); break; }
      case 'item:add':
        if (lanes.some(value => value.items.some(entry => entry.id === operation.itemId || entry.evidenceId === operation.evidenceId))) throw new FacetError('E_CANVAS_CONFLICT', 'Item or evidence already exists on canvas');
        lane(operation.laneId).items.push({ id: operation.itemId, order: operation.order, evidenceId: operation.evidenceId }); break;
      case 'item:move': { const found = item(operation.itemId); const [entry] = found.lane.items.splice(found.index, 1); lane(operation.laneId).items.push({ ...entry!, order: operation.order }); break; }
      case 'item:remove': { const found = item(operation.itemId); found.lane.items.splice(found.index, 1); break; }
      case 'document:rename': if (!(name = operation.name.trim())) throw new FacetError('E_CANVAS_INPUT', 'Canvas name must not be empty'); else named = true; break;
    }
  }
  const kept = lanes.filter(value => value.deviceId || value.items.length).sort(byOrder).map(value => ({ ...value, items: value.items.sort(byOrder) }));
  return { ...document, name, named, lanes: kept, revision: document.revision + 1, updatedAt: now, appliedOperationIds: [...document.appliedOperationIds, ...fresh.map(value => value.operationId)].slice(-1000) };
}

export function validateCanvasDocument(value: unknown): CanvasDocument {
  if (!value || typeof value !== 'object') throw new FacetError('E_CANVAS_STORE', 'Canvas document must be an object');
  const document = value as Partial<CanvasDocument>;
  if (typeof document.id !== 'string' || typeof document.name !== 'string' || !Number.isSafeInteger(document.revision) || !Array.isArray(document.lanes)
    || !Array.isArray(document.appliedOperationIds) || document.lanes.some(lane => !lane || typeof lane.id !== 'string' || !ORDER.test(lane.order)
      || !Array.isArray(lane.items) || lane.items.some(entry => !entry || typeof entry.id !== 'string' || !ORDER.test(entry.order) || typeof entry.evidenceId !== 'string'))) {
    throw new FacetError('E_CANVAS_STORE', 'Invalid canvas document on disk');
  }
  return structuredClone(value) as CanvasDocument;
}
