import { constants } from 'node:fs';
import { access, realpath } from 'node:fs/promises';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';

import type { PlatformExec } from './process.js';

export interface AdbDevice {
  serial: string;
  state: 'device' | 'offline' | 'unauthorized' | 'unknown';
  model?: string | undefined;
  product?: string | undefined;
  device?: string | undefined;
}

export interface AdbDisplayInfo {
  width: number;
  height: number;
  scale: number;
  physicalWidth: number;
  physicalHeight: number;
}

export interface AdbForwardMapping {
  serial: string;
  localEndpoint: string;
  remoteEndpoint: string;
  localPort?: number;
  devicePort?: number;
}

export class AdbBinaryError extends Error {
  constructor(
    readonly code: 'ADB_MISSING' | 'ADB_NOT_EXECUTABLE' | 'ADB_LOOKUP_FAILED',
    message: string,
    readonly retryable: boolean,
    options?: ErrorOptions,
  ) {
    super(message, options);
    this.name = 'AdbBinaryError';
  }
}

async function resolveExecutable(path: string): Promise<string> {
  try {
    const resolved = await realpath(path);
    await access(resolved, constants.X_OK);
    return resolved;
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    if (code === 'EACCES') {
      throw new AdbBinaryError('ADB_NOT_EXECUTABLE', `adb binary is not executable: ${path}`, false, { cause: error });
    }
    throw error;
  }
}

export async function findAdbBinary(): Promise<string> {
  // Windows 可执行文件带 .exe 后缀，只拼 `adb` 会逐个 ENOENT，最后整体
  // ADB_MISSING、设备列表为空。两个候选一起给；POSIX 上第二个是唯一的。
  const exeNames = process.platform === 'win32' ? ['adb.exe', 'adb'] : ['adb'];
  const pathCandidates = (process.env.PATH ?? '')
    .split(delimiter)
    .filter(Boolean)
    .flatMap((directory) => exeNames.map((name) => join(directory, name)));
  const candidates = [...new Set([
    ...pathCandidates,
    '/usr/local/bin/adb',
    join(homedir(), 'Library/Android/sdk/platform-tools/adb'),
  ])];

  const androidHome = process.env.ANDROID_HOME ?? process.env.ANDROID_SDK_ROOT;
  if (androidHome) {
    candidates.push(join(androidHome, process.platform === 'win32' ? 'platform-tools/adb.exe' : 'platform-tools/adb'));
  }

  let nonExecutable: AdbBinaryError | null = null;
  for (const candidate of candidates) {
    try {
      return await resolveExecutable(candidate);
    } catch (error) {
      if (error instanceof AdbBinaryError && error.code === 'ADB_NOT_EXECUTABLE') {
        nonExecutable = error;
        continue;
      }
      const code = (error as NodeJS.ErrnoException).code;
      if (code === 'ENOENT' || code === 'ENOTDIR') continue;
      throw new AdbBinaryError('ADB_LOOKUP_FAILED', `failed to inspect adb candidate ${candidate}: ${(error as Error).message}`, true, { cause: error });
    }
  }

  if (nonExecutable) throw nonExecutable;
  throw new AdbBinaryError('ADB_MISSING', 'adb binary not found. Install Android SDK or set ANDROID_HOME.', false);
}

export async function listAdbDevices(adbBin: string, execute: PlatformExec): Promise<AdbDevice[]> {
  const output = await execute(adbBin, ['devices', '-l'], 10_000);
  const lines = output.split('\n').slice(1);
  const devices: AdbDevice[] = [];

  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('*')) continue;

    const parts = trimmed.split(/\s+/);
    if (parts.length < 2) continue;

    const serial = parts[0]!;
    const rawState = parts[1]!;
    const state = rawState === 'device' ? 'device'
      : rawState === 'offline' ? 'offline'
      : rawState === 'unauthorized' ? 'unauthorized'
      : 'unknown';

    const props: Record<string, string> = {};
    for (let i = 2; i < parts.length; i++) {
      const kv = parts[i]!.split(':');
      if (kv.length === 2) props[kv[0]!] = kv[1]!;
    }

    devices.push({
      serial,
      state,
      model: props['model'],
      product: props['product'],
      device: props['device'],
    });
  }

  return devices;
}

