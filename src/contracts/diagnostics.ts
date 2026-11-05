import type { ServiceRef } from '../runtime/contracts.js';
import type { DeviceTarget } from './device-management.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';

export type IosDiagnosticOptions = ReadOptions & { tunnelInfoPort?: number };
export interface IosDiagnostics {
  target(target: DeviceTarget): { target: DeviceTarget; authorityTarget: string; scope: 'platform-serial' };
  processes(target: DeviceTarget, options?: IosDiagnosticOptions): Promise<{ target: DeviceTarget; observedAt: string; rows: unknown[] | null; raw?: string }>;
  crashes(target: DeviceTarget, options?: IosDiagnosticOptions): Promise<{ target: DeviceTarget; observedAt: string; rows: unknown[] | null; raw?: string }>;
  readCrash(request: { target: DeviceTarget; name: string; task: TaskProof; lease: LeaseGrant }, options?: IosDiagnosticOptions): Promise<{ name: string; bytes: Uint8Array; sha256: string; observedAt: string; warnings?: string[] }>;
}
export const iosDiagnostics: ServiceRef<IosDiagnostics> = { name: 'facet.diagnostics.ios-usb' };
