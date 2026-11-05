import type { ServiceRef } from '../runtime/contracts.js';
import type { ReadOptions, SdkIdentity } from './sdk.js';

export interface Rect { x: number; y: number; width: number; height: number }
export interface ObservedNode {
  ref: string;
  runtimeId: string | null;
  stablePath: string;
  source: string;
  hostRuntimeId: string | null;
  parent: string | null;
  children: string[];
  type: string;
  testId: string | null;
  text: string | null;
  label: string | null;
  frame: Rect | null;
  coordinateSpace: 'screen-logical';
  /** Facts only. Unknown is null; localHidden is not effective visibility or hit-testability. */
  state: { localHidden: boolean | null; enabled: boolean | null; clickable: boolean | null; editable: boolean | null; focused: boolean | null };
  /** All SDK node fields except its child array; no business-specific interpretation. */
  attributes: Record<string, unknown>;
}
export interface Observation {
  id: string;
  sessionId: string;
  target: { id: string; platform: string; appId: string; deviceId: string };
  startedAt: string;
  completedAt: string;
  mode: 'full' | 'minimal';
  readiness: 'ready' | 'warming' | 'empty' | 'unknown';
  screen: { width: number; height: number; scale: number; unit: 'pt' | 'dp' | 'vp' };
  identity: SdkIdentity;
  roots: string[];
  nodes: ObservedNode[];
  /** Original envelope except displayItems, including shared associated data and coverage. */
  metadata: Record<string, unknown>;
}
export type CaptureOptions = ReadOptions & { mode?: 'full' | 'minimal' };
export interface Observations {
  capture(options?: CaptureOptions): Promise<Observation>;
  get(id: string): Observation;
  list(): Array<{ id: string; sessionId: string; completedAt: string; nodes: number }>;
}
export const observations: ServiceRef<Observations> = { name: 'facet.observations' };
