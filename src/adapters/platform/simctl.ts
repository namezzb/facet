/**
 * simctl inventory source. The Xcode tool path is cached after the first
 * successful lookup; transient lookup failures remain retryable. Recurring
 * inventory calls then execute the resolved binary directly without xcrun.
 */

import { execFile } from 'node:child_process';
import { constants } from 'node:fs';
import { access as fsAccess, realpath as fsRealpath } from 'node:fs/promises';

export interface BootedSimulator {
  udid: string;
  name: string;
  runtime: string;
  deviceTypeIdentifier?: string;
}

export interface SimctlListResult {
  runtimes: Array<{ isAvailable: boolean }>;
  devices?: Record<string, Array<{
    udid?: string;
    name?: string;
    state?: string;
    deviceTypeIdentifier?: string;
  }>>;
}

export type SimctlInventoryErrorCode =
  | 'SIMCTL_MISSING'
  | 'SIMCTL_LOOKUP_FAILED'
  | 'SIMCTL_TIMEOUT'
  | 'SIMCTL_NO_RUNTIMES'
  | 'SIMCTL_INVALID_JSON'
  | 'SIMCTL_NOT_EXECUTABLE';

export class SimctlInventoryError extends Error {
  readonly code: SimctlInventoryErrorCode;
  override readonly cause?: unknown;

  constructor(code: SimctlInventoryErrorCode, message: string, cause?: unknown) {
    super(message);
    this.name = 'SimctlInventoryError';
    this.code = code;
    this.cause = cause;
  }
}

export type SimctlCommandExecutor = (
  file: string,
  args: readonly string[],
  timeoutMs: number,
) => Promise<string>;

interface ResolveSimctlOptions {
  execute?: SimctlCommandExecutor;
  realpath?: (path: string) => Promise<string>;
  access?: (path: string) => Promise<void>;
}

interface SimctlInventorySourceOptions {
  execute?: SimctlCommandExecutor;
  resolveExecutable?: () => Promise<string>;
}

const SIMCTL_TIMEOUT_MS = 5000;

export async function resolveSimctlExecutable(
  options: ResolveSimctlOptions = {},
): Promise<string> {
  const execute = options.execute ?? execFileText;
  const realpath = options.realpath ?? fsRealpath;
  const access = options.access ?? (async (path: string) => fsAccess(path, constants.X_OK));

  let discoveredPath: string;
  try {
    discoveredPath = (await execute('xcrun', ['--find', 'simctl'], SIMCTL_TIMEOUT_MS)).trim();
  } catch (error) {
    if (isTimeoutError(error)) {
      throw new SimctlInventoryError(
        'SIMCTL_TIMEOUT',
        `xcrun simctl lookup timed out after ${SIMCTL_TIMEOUT_MS}ms`,
        error,
      );
    }
    if (isMissingToolError(error)) {
      throw new SimctlInventoryError(
        'SIMCTL_MISSING',
        `xcrun could not find simctl: ${errorMessage(error)}`,
        error,
      );
    }
    throw new SimctlInventoryError(
      'SIMCTL_LOOKUP_FAILED',
      `xcrun simctl lookup failed and will be retried: ${errorMessage(error)}`,
      error,
    );
  }
  if (!discoveredPath) {
    throw new SimctlInventoryError('SIMCTL_LOOKUP_FAILED', 'xcrun returned an empty simctl path');
  }

  let resolvedPath: string;
  try {
    resolvedPath = await realpath(discoveredPath);
  } catch (error) {
    const code = getErrorCode(error);
    throw new SimctlInventoryError(
      code === 'ENOENT' ? 'SIMCTL_MISSING' : 'SIMCTL_LOOKUP_FAILED',
      code === 'ENOENT'
        ? `resolved simctl path does not exist: ${discoveredPath}`
        : `could not resolve simctl realpath and will retry: ${discoveredPath}`,
      error,
    );
  }

  try {
    await access(resolvedPath);
  } catch (error) {
    const code = getErrorCode(error);
    throw new SimctlInventoryError(
      code === 'ENOENT'
        ? 'SIMCTL_MISSING'
        : (code === 'EACCES' || code === 'EPERM' ? 'SIMCTL_NOT_EXECUTABLE' : 'SIMCTL_LOOKUP_FAILED'),
      code === 'ENOENT'
        ? `resolved simctl path does not exist: ${resolvedPath}`
        : (code === 'EACCES' || code === 'EPERM'
          ? `resolved simctl path is not executable: ${resolvedPath}`
          : `could not validate simctl executable and will retry: ${resolvedPath}`),
      error,
    );
  }
  return resolvedPath;
}

export class SimctlInventorySource {
  private readonly execute: SimctlCommandExecutor;
  private readonly resolveExecutable: () => Promise<string>;
  private executablePath: string | null = null;
  private executableLookupPromise: Promise<string> | null = null;

  constructor(options: SimctlInventorySourceOptions = {}) {
    this.execute = options.execute ?? execFileText;
    this.resolveExecutable = options.resolveExecutable
      ?? (() => resolveSimctlExecutable({ execute: this.execute }));
  }

  async initialize(): Promise<void> {
    await this.getExecutable();
  }

  async listBooted(): Promise<BootedSimulator[]> {
    const executable = await this.getExecutable();
    let stdout: string;
    try {
      stdout = await this.execute(
        executable,
        ['list', '-j'],
        SIMCTL_TIMEOUT_MS,
      );
    } catch (error) {
      if (isTimeoutError(error)) {
        throw new SimctlInventoryError(
          'SIMCTL_TIMEOUT',
          `simctl inventory timed out after ${SIMCTL_TIMEOUT_MS}ms`,
          error,
        );
      }
      throw error;
    }

    let parsed: SimctlListResult;
    try {
      parsed = JSON.parse(stdout) as SimctlListResult;
      if (!parsed || !Array.isArray(parsed.runtimes)
        || parsed.runtimes.some((runtime) => !runtime || typeof runtime.isAvailable !== 'boolean')
        || !parsed.devices || typeof parsed.devices !== 'object' || Array.isArray(parsed.devices)
        || Object.values(parsed.devices).some((devices) => !Array.isArray(devices))) {
        throw new Error('missing or malformed runtimes/devices');
      }
    } catch (error) {
      throw new SimctlInventoryError(
        'SIMCTL_INVALID_JSON',
        'simctl inventory returned invalid runtime/device JSON',
        error,
      );
    }
    // An empty booted list alone cannot distinguish an idle Mac from a broken
    // runtime installation. Read both in one process, including exit-0 failures.
    if (!parsed.runtimes.some((runtime) => runtime.isAvailable)) {
      throw new SimctlInventoryError('SIMCTL_NO_RUNTIMES', 'simctl has no available Simulator runtimes');
    }
    return parseBootedSimulators(parsed);
  }

  private getExecutable(): Promise<string> {
    if (this.executablePath) return Promise.resolve(this.executablePath);
    if (this.executableLookupPromise) return this.executableLookupPromise;

    const lookup = this.resolveExecutable()
      .then((path) => {
        this.executablePath = path;
        return path;
      })
      .finally(() => {
        if (this.executableLookupPromise === lookup) this.executableLookupPromise = null;
      });
    this.executableLookupPromise = lookup;
    return lookup;
  }
}

function parseBootedSimulators(parsed: SimctlListResult): BootedSimulator[] {
  const result: BootedSimulator[] = [];
  for (const [runtime, devices] of Object.entries(parsed.devices ?? {})) {
    for (const device of devices) {
      if (device.state === 'Booted' && device.udid && device.name) {
        result.push({ udid: device.udid, name: device.name, runtime,
          ...(device.deviceTypeIdentifier ? { deviceTypeIdentifier: device.deviceTypeIdentifier } : {}),
        });
      }
    }
  }
  return result;
}

function execFileText(file: string, args: readonly string[], timeoutMs: number): Promise<string> {
  return new Promise((resolve, reject) => {
    execFile(file, [...args], { windowsHide: true,
      timeout: timeoutMs,
      killSignal: 'SIGKILL',
      maxBuffer: 4 * 1024 * 1024,
    }, (error, stdout, stderr) => {
      if (/Unable to discover any Simulator runtimes/i.test(stderr.toString())) {
        reject(new SimctlInventoryError('SIMCTL_NO_RUNTIMES', stderr.toString().trim(), error));
        return;
      }
      if (error) reject(error);
      else resolve(stdout.toString());
    });
  });
}

function isTimeoutError(error: unknown): boolean {
  if (!error || typeof error !== 'object') return false;
  const details = error as { code?: string; killed?: boolean; signal?: string };
  return details.code === 'ETIMEDOUT' || details.killed === true || details.signal === 'SIGTERM';
}

function isMissingToolError(error: unknown): boolean {
  if (getErrorCode(error) === 'ENOENT') return true;
  return /unable to find utility ['"]?simctl|command not found|spawn xcrun ENOENT/i.test(errorMessage(error));
}

function getErrorCode(error: unknown): string | undefined {
  if (!error || typeof error !== 'object') return undefined;
  const code = (error as { code?: unknown }).code;
  return typeof code === 'string' ? code : undefined;
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}
