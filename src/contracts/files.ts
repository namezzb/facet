import type { ServiceRef } from '../runtime/contracts.js';
import type { DeviceTarget } from './device-management.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';

export type FilePlatform = 'android' | 'harmony' | 'ios-usb';
export type FileScope = 'app-data' | 'app-private' | 'external';
export interface FileEntry { name: string; isDirectory?: boolean }
export interface FileLocation { target: DeviceTarget; scope: FileScope; path: string; bundleId?: string }
export type FileOperation = { kind: 'pull' } | { kind: 'remove' } | { kind: 'push'; source: { kind: 'bytes'; bytes: Uint8Array } | { kind: 'local'; path: string }; sha256?: string };
export interface FileRequest { task: TaskProof; lease: LeaseGrant; location: FileLocation; operation: FileOperation }
export interface FileReceipt {
  state: 'acknowledged' | 'not-dispatched' | 'unknown'; operation: FileOperation['kind']; location: FileLocation; startedAt: string; completedAt: string;
  bytes?: Uint8Array; sha256?: string; transferredBytes?: number; remotePath?: string;
  error?: { code: string; message: string }; warnings: string[];
}
export interface DeviceFiles {
  scopes(): { platform: FilePlatform; scopes: Array<{ scope: FileScope; available: boolean; reason?: string }>; operations: { list: boolean; pull: boolean; push: boolean; remove: boolean }; maxBytes: number; isolation: 'logical-scope-and-platform-permissions' };
  list(location: FileLocation, options?: ReadOptions & { limit?: number }): Promise<{ location: FileLocation; entries: FileEntry[]; truncated: boolean }>;
  transfer(request: FileRequest, options?: ReadOptions): Promise<FileReceipt>;
}
export const deviceFiles: Record<FilePlatform, ServiceRef<DeviceFiles>> = {
  android: { name: 'facet.files.android' }, harmony: { name: 'facet.files.harmony' }, 'ios-usb': { name: 'facet.files.ios-usb' },
};
