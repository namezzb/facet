import { access } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';

import type { PlatformExec } from './process.js';
import { FacetError } from '../../contracts/errors.js';

export interface HdcDevice {
  serial: string;
  state: 'device' | 'offline' | 'unknown';
}

/** hdc 通道级可用性（planning/195）。与 android 侧 `adbState` 同构。 */
export type HdcChannelState = 'device' | 'unauthorized' | 'unknown';
/** 已有 serial 的定点在线确认；与可能瞬时漏报的 list targets 分开。 */
export type HdcTargetPresence = 'online' | 'offline' | 'unknown';

export interface HdcDisplayInfo {
  width: number;
  height: number;
  scale: number;
  physicalWidth: number;
  physicalHeight: number;
}

async function fileExists(path: string): Promise<boolean> {
  try {
    await access(path);
    return true;
  } catch {
    return false;
  }
}

export async function findHdcBinary(execute: PlatformExec): Promise<string> {
  const candidates: string[] = [];
  const hdcPath = process.env.FACET_HDC_BIN ?? process.env.HDC_BIN ?? process.env.HDC_PATH;
  if (hdcPath) {
    candidates.push(hdcPath);
    candidates.push(join(hdcPath, 'hdc'));
  }

  candidates.push(
    'hdc',
    '/usr/local/bin/hdc',
    join(homedir(), 'Library/Huawei/Sdk/hmscore/toolchains/hdc'),
    join(homedir(), 'Library/OpenHarmony/Sdk/toolchains/hdc'),
  );

  const harmonyHome = process.env.HOS_SDK_HOME ?? process.env.OHOS_SDK_HOME ?? process.env.DEVECO_SDK_HOME;
  if (harmonyHome) {
    candidates.push(join(harmonyHome, 'toolchains/hdc'));
    candidates.push(join(harmonyHome, 'hmscore/toolchains/hdc'));
  }

  const devEcoPath = process.env.DEVECO_HOME;
  if (devEcoPath) {
    candidates.push(join(devEcoPath, 'sdk/default/openharmony/toolchains/hdc'));
  }

  // DevEco Studio default installation paths
  candidates.push('/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc');
  candidates.push('/Applications/DevEco Studio.app/Contents/sdk/default/openharmony/toolchains/hdc');
  candidates.push(join(homedir(), 'Library/DevEco Studio/sdk/default/openharmony/toolchains/hdc'));
  candidates.push(join(homedir(), 'AppData/Local/DevEco Studio/sdk/default/openharmony/toolchains/hdc'));

  for (const candidate of candidates) {
    if (candidate === 'hdc') {
      try {
        await execute('which', ['hdc'], 3000);
        return 'hdc';
      } catch {
        continue;
      }
    }
    if (await fileExists(candidate)) {
      return candidate;
    }
  }

  throw new Error('E_HDC_NOT_FOUND: hdc binary not found. Install HarmonyOS SDK or set FACET_HDC_BIN/HDC_BIN/HDC_PATH/HOS_SDK_HOME.');
}

export async function listHdcDevices(hdcBin: string, execute: PlatformExec): Promise<HdcDevice[]> {
  // 用普通 `list targets`：拔线后它立即变 [Empty]（设备秒级消失）。不要用 `-v`——`-v` 拔线后会先
  // 显示 stale 的 Connected、约 15s 后才标 Offline，反而拖慢 detach。
  const output = await execute(hdcBin, ['list', 'targets'], 5_000);
  if (/^\s*\[(?:Fail|Error)\]|failed|permission denied/im.test(output)) {
    throw new FacetError('E_HDC_INVENTORY', output.trim().slice(0, 4096));
  }
  const lines = output.split('\n');
  const devices: HdcDevice[] = [];

  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.includes('Empty') || trimmed.includes('failed') || trimmed.startsWith('[')) continue;

    const serial = trimmed.split(/\s+/)[0]!;
    if (!serial) continue;

    devices.push({ serial, state: 'device' });
  }

  return devices;
}

