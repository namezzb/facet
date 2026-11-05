import type { ServiceRef } from '../runtime/contracts.js';
import type { Observation } from './observation.js';
export interface Inspection {
  spacing(snapshot: Observation, ref: string): unknown;
  associated(snapshot: Observation, ref: string): unknown;
  diff(before: Observation, after: Observation): unknown;
  visual(snapshot: Observation, ref: string): unknown;
}
export const inspection: ServiceRef<Inspection> = { name: 'facet.inspection' };
export interface DesignTokens {
  evaluate(snapshot: Observation, catalog: unknown, options?: { axes?: Record<string, string>; windowWidthDp?: number; references?: Record<string, string[]>; facts?: unknown[] }): unknown;
}
export const designTokens: ServiceRef<DesignTokens> = { name: 'facet.design-tokens' };
