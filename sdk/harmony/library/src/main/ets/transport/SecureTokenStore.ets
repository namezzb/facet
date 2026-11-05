import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

const TOKEN_ALIAS = 'facet.remote.relayToken';

function bytes(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

export class SecureTokenStore {
  static async save(token: string): Promise<boolean> {
    if (token.length === 0) {
      await SecureTokenStore.clear();
      return true;
    }

    const attributes: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    attributes.set(asset.Tag.ALIAS, bytes(TOKEN_ALIAS));
    attributes.set(asset.Tag.SECRET, bytes(token));
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attributes.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    try {
      await asset.add(attributes);
      return true;
    } catch (_) {
      return false;
    }
  }

  static async load(): Promise<string | null> {
    const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, bytes(TOKEN_ALIAS));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    query.set(asset.Tag.RETURN_LIMIT, 1);
    try {
      const result = await asset.query(query);
      const secret = result.length > 0 ? result[0].get(asset.Tag.SECRET) : null;
      if (!(secret instanceof Uint8Array)) return null;
      return new util.TextDecoder().decodeToString(secret);
    } catch (_) {
      return null;
    }
  }

  static async clear(): Promise<void> {
    const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, bytes(TOKEN_ALIAS));
    try {
      await asset.remove(query);
    } catch (_) {
      // Missing assets and unavailable secure storage are both safe terminal states.
    }
  }
}
