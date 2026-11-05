import type { ServiceRef } from '../runtime/contracts.js';
import type { Observation } from './observation.js';

export interface Point { x: number; y: number }
/** Original annotation wire geometry; observation frames use width/height instead. */
export interface Rect { x: number; y: number; w: number; h: number }
export type ReviewShape =
  | { kind: 'pin'; point: Point } | { kind: 'text'; point: Point; text: string }
  | { kind: 'rect' | 'ellipse'; rect: Rect } | { kind: 'arrow'; from: Point; to: Point }
  | { kind: 'freehand'; points: Point[] };
export interface ReviewShapeStyle { color?: string; strokeWidth?: number }
export type ReviewStatus = 'open' | 'fixed-pending-review' | 'verified' | 'closed' | 'rejected';
export type ReviewExecution = 'idle' | 'submitted' | 'failed';
export type ReviewActor = 'agent' | 'user';
export type ReviewTargetRole = 'subject' | 'reference';
export type ReviewTargetScope = 'node' | 'area';
export interface ReviewBinding { ref: string; role: ReviewTargetRole; stablePath: string; testId: string | null; type: string; text: string | null; frame: Rect | null }
export type ReviewMeasurementAnchor =
  | { kind: 'node-edge'; ref: string; edge: 'left' | 'right' | 'top' | 'bottom' | 'centerX' | 'centerY' }
  | { kind: 'point'; x: number; y: number };
export interface ReviewMeasurement { id: string; axis: 'x' | 'y'; from: ReviewMeasurementAnchor; to: ReviewMeasurementAnchor; valueLogical: number }
export interface ReviewVerification {
  evidenceId: string;
  outcome: 'passed' | 'failed' | 'inconclusive';
  method: 'agent-observed' | 'user-confirmed' | 'test-run' | 'manual';
  note: string;
}
export interface ReviewRecord {
  id: string;
  origin: { storeId: string; id: string };
  provenance: 'local' | 'imported';
  requestId: string;
  inputHash: string;
  revision: number;
  ordinal: number;
  evidenceId: string;
  snapshotId: string;
  target: Observation['target'];
  coordinateUnit: Observation['screen']['unit'];
  type: 'bug' | 'change_request' | 'question' | 'note';
  text: string;
  shape: ReviewShape;
  style?: ReviewShapeStyle;
  bindings: { source: 'snapshot-geometry' | 'manual-override'; scope: ReviewTargetScope; nodes: ReviewBinding[] };
  measurements: ReviewMeasurement[];
  status: ReviewStatus;
  execution: ReviewExecution;
  stale: boolean;
  createdBy: ReviewActor;
  createdAt: string;
  updatedAt: string;
  comments: Array<{ id: string; at: string; actor: ReviewActor; text: string }>;
  history: Array<{ from: ReviewStatus; to: ReviewStatus; at: string; actor: ReviewActor; note: string }>;
  verifications: Array<ReviewVerification & { at: string; actor: ReviewActor }>;
  ext: Record<string, Record<string, unknown>>;
}
export interface ReviewDraft {
  requestId: string;
  evidenceId: string;
  text: string;
  type?: ReviewRecord['type'];
  shape: ReviewShape;
  style?: ReviewShapeStyle;
  nodes?: Array<{ ref: string; role: ReviewTargetRole }>;
  scope?: ReviewTargetScope;
  measurements?: Array<Omit<ReviewMeasurement, 'valueLogical'>>;
}
export type ReviewChange =
  | { kind: 'edit'; text?: string; shape?: ReviewShape; style?: ReviewShapeStyle; nodes?: Array<{ ref: string; role: ReviewTargetRole }>; scope?: ReviewTargetScope; measurements?: Array<Omit<ReviewMeasurement, 'valueLogical'>> }
  | { kind: 'comment'; text: string }
  | { kind: 'status'; status?: ReviewStatus; execution?: ReviewExecution; stale?: boolean; note?: string; verification?: ReviewVerification };
export interface Reviews {
  list(filter?: { evidenceId?: string; status?: ReviewStatus[] }): Promise<Array<ReviewRecord & { evidenceMissing: boolean }>>;
  get(id: string): Promise<ReviewRecord>;
  /** Actor is supplied by a trusted entry plugin. CLI/MCP always use agent; it is not an input field. */
  create(input: ReviewDraft, actor: ReviewActor): Promise<ReviewRecord>;
  change(id: string, revision: number, change: ReviewChange, actor: ReviewActor): Promise<ReviewRecord>;
  remove(id: string, revision: number): Promise<void>;
  /** Trusted plugin API only; tools cannot supply arbitrary extension namespaces. Replaces one slot. */
  setExtension(id: string, revision: number, pluginId: string, value: Record<string, unknown> | null): Promise<ReviewRecord>;
  overlay(evidenceId: string): Promise<{ mimeType: 'image/svg+xml'; svg: string; coordinateSpace: 'screen-logical'; unit: Observation['screen']['unit'] }>;
  export(ids: string[]): Promise<Uint8Array>;
  import(bytes: Uint8Array): Promise<{ imported: ReviewRecord[]; skipped: string[] }>;
}
export const reviews: ServiceRef<Reviews> = { name: 'facet.reviews' };
