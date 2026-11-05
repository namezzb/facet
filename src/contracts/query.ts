import type { Observation, ObservedNode } from './observation.js';
import type { ServiceRef } from '../runtime/contracts.js';

export type TextPattern = string | { kind: 'string'; value: string; exact: boolean; ignoreCase?: boolean } | { kind: 'regex'; source: string; flags?: string };
export type MatchField = 'ref' | 'runtimeId' | 'testId' | 'role' | 'label' | 'text' | 'type' | 'placeholder' | 'value' | 'source' | 'stablePath' | 'semantic' | 'accessibilityName';
export type StateField = 'localHidden' | 'enabled' | 'clickable' | 'editable' | 'focused' | 'selected' | 'checked' | 'scrollable' | 'longClickable' | 'visible' | 'occluded';
export type PickStrategy = 'first' | 'last' | 'largest' | 'smallest' | 'topmost' | 'leftmost' | 'bottommost' | 'rightmost';
export type Selector =
  | { op: 'all' }
  | { op: 'match'; by: MatchField; value: TextPattern }
  | { op: 'and' | 'or'; items: Selector[] }
  | { op: 'descendant'; parent: Selector; child: Selector }
  | { op: 'filter'; base: Selector; hasText?: TextPattern; hasNotText?: TextPattern; has?: Selector; hasNot?: Selector; state?: Partial<Record<StateField, boolean>> }
  | { op: 'index'; base: Selector; index: number }
  | { op: 'pick'; base: Selector; strategy: PickStrategy };
export interface Query {
  find(snapshot: Observation, selector: Selector, options?: { strict?: boolean; limit?: number }): { total: number; nodes: ObservedNode[] };
  detail(snapshot: Observation, ref: string): ObservedNode;
  /** Bounding-box candidates, not a claim about visibility, occlusion, paint order or input dispatch. */
  atPoint(snapshot: Observation, x: number, y: number): { basis: 'geometry-only'; candidates: ObservedNode[] };
}
export const query: ServiceRef<Query> = { name: 'facet.query' };
