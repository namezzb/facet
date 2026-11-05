import { preferences } from '@kit.ArkData';
import { Context } from '@kit.AbilityKit';

export interface PopupShieldConfig {
  pasteboard: boolean;
  permissionPrompts: boolean;
}

export interface PopupShieldResponse {
  ok: boolean;
  config: PopupShieldConfig;
}

const PREF_NAME = 'facet_popup_shield';
const KEY_PASTEBOARD = 'pasteboard';
const KEY_PERMISSION = 'permissionPrompts';

export class PopupShieldStore {
  private static store: preferences.Preferences | null = null;

  static async init(context: Context): Promise<void> {
    PopupShieldStore.store = await preferences.getPreferences(context, PREF_NAME);
  }

  static async get(): Promise<PopupShieldConfig> {
    const s = PopupShieldStore.store;
    if (!s) {
      return { pasteboard: true, permissionPrompts: true };
    }
    return {
      pasteboard: await s.get(KEY_PASTEBOARD, true) as boolean,
      permissionPrompts: await s.get(KEY_PERMISSION, true) as boolean,
    };
  }

  static async set(partial: Record<string, Object>): Promise<PopupShieldConfig> {
    const s = PopupShieldStore.store;
    if (s) {
      if (partial[KEY_PASTEBOARD] !== undefined) {
        await s.put(KEY_PASTEBOARD, partial[KEY_PASTEBOARD] as boolean);
      }
      if (partial[KEY_PERMISSION] !== undefined) {
        await s.put(KEY_PERMISSION, partial[KEY_PERMISSION] as boolean);
      }
      await s.flush();
    }
    return PopupShieldStore.get();
  }
}
