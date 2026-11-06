import type { ServiceRef } from '../runtime/contracts.js';

export type PackagePlatform = 'android' | 'harmony' | 'ios-usb';
export interface PackageArtifact {
  sha256: string;
  path: string;
  bytes: number;
  platform: PackagePlatform;
  sourceUrl: string;
  fetchedAt: string;
}
export interface PackageSources {
  fetch(request: { url: string; sha256: string; platform: PackagePlatform; maxBytes?: number }, signal?: AbortSignal): Promise<PackageArtifact>;
  list(): Promise<PackageArtifact[]>;
  prune(options?: { maxAgeMs?: number; maxBytes?: number }): Promise<{ removed: string[]; retainedBytes: number }>;
}
export const packageSources: ServiceRef<PackageSources> = { name: 'facet.package-sources' };
