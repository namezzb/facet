import type { ServiceRef } from '../runtime/contracts.js';
import type { Observation } from './observation.js';

export interface EvidenceAsset {
  name: string;
  mimeType: string;
  bytes: Uint8Array;
  /** Separate capture time: an SDK screenshot and tree are not an atomic observation. */
  capturedAt?: string;
  width?: number;
  height?: number;
}
export interface EvidenceSummary {
  id: string;
  snapshotId: string;
  storedAt: string;
  completedAt: string;
  target: Observation['target'];
  nodes: number;
  title: string;
  pinned: boolean;
  bytes: number;
  assets: Array<Omit<EvidenceAsset, 'bytes'> & { bytes: number; sha256: string }>;
}
export interface EvidenceRecord { summary: EvidenceSummary; snapshot: Observation; assets: EvidenceAsset[] }
export interface RetentionPolicy { maxBytes?: number; maxCount?: number; maxAgeMs?: number }
export interface Evidence {
  save(snapshot: Observation, assets?: EvidenceAsset[], options?: { title?: string; pinned?: boolean }): Promise<EvidenceSummary>;
  list(): Promise<EvidenceSummary[]>;
  load(id: string): Promise<EvidenceRecord>;
  pin(id: string, pinned: boolean): Promise<void>;
  remove(id: string): Promise<void>;
  export(id: string): Promise<Uint8Array>;
  import(bytes: Uint8Array): Promise<EvidenceSummary>;
  /** Explicit retention; pinned and newest evidence survive. Returns actual remaining usage. */
  prune(policy: RetentionPolicy): Promise<{ removed: string[]; bytes: number; count: number; overLimit: boolean }>;
}
export const evidence: ServiceRef<Evidence> = { name: 'facet.evidence' };
