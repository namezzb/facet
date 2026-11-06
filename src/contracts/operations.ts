import type { ServiceRef } from '../runtime/contracts.js';

export interface BuiltinGuideSummary { id: string; title: string; description: string; files: Array<{ path: string; mediaType: string; bytes: number; sha256: string }> }
export interface BuiltinGuides {
  list(): Promise<{ version: string; guides: BuiltinGuideSummary[] }>;
  read(id: string, path?: string): Promise<{ version: string; guideId: string; path: string; content: string; mediaType: string; sha256: string }>;
}
export const builtinGuides: ServiceRef<BuiltinGuides> = { name: 'facet.builtin-guides' };

export interface Maintenance {
  backup(): Promise<{ bytes: Uint8Array; files: number; expandedBytes: number; createdAt: string }>;
  stageRestore(bytes: Uint8Array): Promise<{ stagingDirectory: string; files: number; expandedBytes: number; createdAt: string; requiresRestart: true }>;
}
export const maintenance: ServiceRef<Maintenance> = { name: 'facet.maintenance' };
