import { constants } from 'node:fs';
import { access, realpath } from 'node:fs/promises';
import { delimiter, join } from 'node:path';
import { FacetError } from '../../contracts/errors.js';

export async function findGoIosBinary(): Promise<string> {
  const configured = process.env.FACET_GO_IOS_BIN;
  const candidates = configured ? [configured] : (process.env.PATH ?? '').split(delimiter).filter(Boolean).map(dir => join(dir, process.platform === 'win32' ? 'ios.exe' : 'ios'));
  for (const candidate of candidates) try { const file = await realpath(candidate); await access(file, constants.X_OK); return file; } catch (error) {
    if (configured) throw new FacetError('E_GO_IOS_BINARY', `FACET_GO_IOS_BIN is not executable: ${String(error)}`);
  }
  throw new FacetError('E_GO_IOS_MISSING', 'Install go-ios on PATH or set FACET_GO_IOS_BIN');
}

/** Migrated deviceList envelope. Malformed output is a diagnostic, never an empty inventory. */
export function parseGoIosDeviceList(output: string): string[] {
  const start = output.indexOf('{'); const end = output.lastIndexOf('}');
  try {
    const data: unknown = JSON.parse(output.slice(start, end + 1));
    if (start < 0 || !data || typeof data !== 'object' || !('deviceList' in data) || !Array.isArray(data.deviceList)
      || data.deviceList.some(id => typeof id !== 'string' || !/^(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16})$/.test(id))) throw new Error('Invalid deviceList');
    return [...new Set(data.deviceList as string[])];
  } catch { throw new FacetError('E_GO_IOS_INVENTORY', 'go-ios did not return a valid deviceList'); }
}

export function tunnelArguments(port?: number): string[] {
  if (port === undefined) return [];
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new FacetError('E_TUNNEL_PORT', 'tunnelInfoPort must be 1..65535');
  return [`--tunnel-info-port=${port}`];
}
