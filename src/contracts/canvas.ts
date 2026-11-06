import type { ServiceRef } from '../runtime/contracts.js';

export interface CanvasItem { id: string; order: string; evidenceId: string }
export interface CanvasLane {
  id: string;
  order: string;
  name?: string;
  deviceId: string | null;
  items: CanvasItem[];
}
export interface CanvasDocument {
  id: string;
  name: string;
  named: boolean;
  lanes: CanvasLane[];
  createdAt: string;
  updatedAt: string;
  revision: number;
  /** Recent operation ids make retries idempotent without retaining an unbounded tombstone log. */
  appliedOperationIds: string[];
}
export interface CanvasSummary {
  id: string;
  name: string;
  named: boolean;
  laneCount: number;
  deviceCount: number;
  evidenceCount: number;
  revision: number;
  updatedAt: string;
}
export type CanvasOperation =
  | { operationId: string; type: 'lane:add'; laneId: string; order: string; name?: string; deviceId?: string | null }
  | { operationId: string; type: 'lane:move'; laneId: string; order: string }
  | { operationId: string; type: 'lane:rename'; laneId: string; name: string | null }
  | { operationId: string; type: 'lane:set-device'; laneId: string; deviceId: string | null }
  | { operationId: string; type: 'lane:remove'; laneId: string }
  | { operationId: string; type: 'item:add'; itemId: string; laneId: string; order: string; evidenceId: string }
  | { operationId: string; type: 'item:move'; itemId: string; laneId: string; order: string }
  | { operationId: string; type: 'item:remove'; itemId: string }
  | { operationId: string; type: 'document:rename'; name: string };

export interface CanvasService {
  list(): Promise<CanvasSummary[]>;
  get(id: string): Promise<CanvasDocument>;
  create(input?: { name?: string; id?: string }): Promise<CanvasDocument>;
  apply(id: string, revision: number, operations: CanvasOperation[]): Promise<CanvasDocument>;
  remove(id: string, revision: number): Promise<void>;
}

export const canvases: ServiceRef<CanvasService> = { name: 'facet.canvases' };
