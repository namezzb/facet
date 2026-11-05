import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { Context } from '@kit.AbilityKit';

const PREF_NAME = 'facet_device';
const KEY = 'stableDeviceId';

let cachedId: string | null = null;

export class StableDeviceId {
  static async get(context: Context): Promise<string> {
    if (cachedId) {
      return cachedId;
    }
    const store = await preferences.getPreferences(context, PREF_NAME);
    const existing = await store.get(KEY, '') as string;
    if (existing) {
      cachedId = existing;
      return existing;
    }
    const newId = `facet-${util.generateRandomUUID()}`;
    await store.put(KEY, newId);
    await store.flush();
    cachedId = newId;
    return newId;
  }

  static getCached(): string {
    return cachedId ?? '';
  }
}
