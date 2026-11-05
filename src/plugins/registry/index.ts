import { mkdir, readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { dirname, join } from 'node:path';
import { pluginRegistry, type PluginRegistry, type PluginRegistryEntry } from '../../contracts/plugin-registry.js';
import { FacetError } from '../../contracts/errors.js';
import { DirectoryLock } from '../../shared/directory-lock.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const ID_PATTERN = /^external\.[a-z][a-z0-9-]{0,63}$/;
const VERSION_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$/;

interface CatalogFile { schemaVersion: 1; plugins: Record<string, PluginRegistryEntry> }

/**
 * 外部插件登记目录（原 PluginCatalog/PluginGrantStore 的登记与审批语义合并）。
 * catalog.json 原子写（tmp+rename）并经目录锁串行化；损坏的 catalog 明确失败，不清空重建。
 * 只登记不装载：没有任何外部代码会被读取或执行。
 */
export function pluginRegistryPlugin(directory: string): PluginDefinition {
  return {
    id: 'builtin.plugin-registry', title: '外部插件登记', description: '本地插件目录的登记/审批/启用/回滚状态机；只登记不装载。',
    provides: [pluginRegistry], requires: [],
    load: async () => ({ activate(ctx) {
      const catalogPath = join(directory, 'catalog.json');
      const lock = new DirectoryLock(directory);
      ctx.effect('plugin registry catalog lock', () => () => { void lock.release().catch(() => {}); });
      const instanceId = randomUUID();
      const validId = (id: unknown): string => {
        if (typeof id !== 'string' || !ID_PATTERN.test(id)) throw new FacetError('E_PLUGIN_ID', `Plugin id must match ${ID_PATTERN}`);
        return id;
      };
      const read = async (): Promise<CatalogFile> => {
        let raw: string;
        try { raw = (await readFile(catalogPath, 'utf8')).trim(); } catch (error) {
          if ((error as NodeJS.ErrnoException).code === 'ENOENT') return { schemaVersion: 1, plugins: {} };
          throw error;
        }
        if (!raw) throw new FacetError('E_PLUGIN_CATALOG', 'catalog.json is empty');
        let parsed: unknown;
        try { parsed = JSON.parse(raw); } catch { throw new FacetError('E_PLUGIN_CATALOG', 'catalog.json is not valid JSON'); }
        const file = parsed as CatalogFile;
        if (!file || typeof file !== 'object' || file.schemaVersion !== 1 || !file.plugins || typeof file.plugins !== 'object' || Array.isArray(file.plugins)) {
          throw new FacetError('E_PLUGIN_CATALOG', 'Expected schemaVersion 1 with a plugins dictionary');
        }
        for (const [id, entry] of Object.entries(file.plugins)) {
          if (id !== entry?.id || !Array.isArray(entry.history) || typeof entry.installedAt !== 'string' || typeof entry.updatedAt !== 'string'
            || typeof entry.approved !== 'boolean' || typeof entry.enabled !== 'boolean' || entry.source?.kind !== 'local-directory' || typeof entry.source.path !== 'string') {
            throw new FacetError('E_PLUGIN_CATALOG', `Invalid registry entry: ${id}`);
          }
        }
        return structuredClone(file);
      };
      const write = async (file: CatalogFile): Promise<void> => {
        await mkdir(directory, { recursive: true, mode: 0o700 });
        const temp = join(dirname(catalogPath), `catalog.json.tmp.${process.pid}`);
        await writeFile(temp, JSON.stringify(file, null, 2), { encoding: 'utf8', mode: 0o600 });
        await rename(temp, catalogPath);
      };
      const mutate = async <T>(body: (file: CatalogFile) => Promise<T> | T): Promise<T> => {
        await lock.acquire(instanceId, 30000, ctx.signal);
        try {
          const file = await read();
          const result = await body(file);
          await write(file);
          return result;
        } finally { await lock.release(); }
      };
      const find = (file: CatalogFile, id: string): PluginRegistryEntry => {
        const entry = file.plugins[id];
        if (!entry) throw new FacetError('E_PLUGIN_NOT_FOUND', `Plugin not registered: ${id}`);
        return entry;
      };
      ctx.provide(pluginRegistry, {
        list: async () => Object.values((await read()).plugins).sort((a, b) => a.id.localeCompare(b.id)),
        get: async id => (await read()).plugins[validId(id)] ?? null,
        register: async input => {
          const id = validId(input.id);
          if (typeof input.version !== 'string' || !VERSION_PATTERN.test(input.version)) throw new FacetError('E_PLUGIN_VERSION', `Plugin version must match ${VERSION_PATTERN}`);
          if (typeof input.path !== 'string' || !input.path || input.path.includes('\0')) throw new FacetError('E_PLUGIN_PATH', 'Expected a local plugin directory path');
          if (input.note !== undefined && (typeof input.note !== 'string' || input.note.length > 256)) throw new FacetError('E_PLUGIN_ARGS', 'note must be at most 256 characters');
          // 登记的目录必须真实存在；只 stat 不读取内容。
          const info = await stat(input.path).catch(() => null);
          if (!info?.isDirectory()) throw new FacetError('E_PLUGIN_PATH', 'Expected an existing local directory');
          const path = await stat(input.path).then(() => input.path);
          return mutate(async file => {
            const now = new Date().toISOString();
            const previous = file.plugins[id];
            if (previous && previous.version === input.version && previous.source.path === path) {
              return structuredClone(previous); // 同版本同路径重复登记幂等。
            }
            const entry: PluginRegistryEntry = {
              id, version: input.version, source: { kind: 'local-directory', path },
              installedAt: previous?.installedAt ?? now, updatedAt: now,
              approved: false, enabled: false,
              // 升级后需要重新审批；旧版本进历史供回滚。
              history: previous ? [...previous.history, { version: previous.version, path: previous.source.path, at: previous.updatedAt, ...(previous.approveNote ? { note: previous.approveNote } : {}) }].slice(-20) : [],
            };
            file.plugins[id] = entry;
            return structuredClone(entry);
          });
        },
        approve: async (id, note) => mutate(async file => {
          const entry = find(file, validId(id));
          const updated: PluginRegistryEntry = { ...entry, approved: true, approvedAt: new Date().toISOString(), updatedAt: new Date().toISOString(), ...(note !== undefined && note ? { approveNote: note } : {}) };
          file.plugins[id] = updated;
          return structuredClone(updated);
        }),
        setEnabled: async (id, enabled) => mutate(async file => {
          const entry = find(file, validId(id));
          if (enabled && !entry.approved) throw new FacetError('E_PLUGIN_NOT_APPROVED', 'Approve the plugin before enabling it');
          const updated: PluginRegistryEntry = { ...entry, enabled, updatedAt: new Date().toISOString() };
          file.plugins[id] = updated;
          return structuredClone(updated);
        }),
        rollback: async id => mutate(async file => {
          const entry = find(file, validId(id));
          const previous = entry.history.at(-1);
          if (!previous) throw new FacetError('E_PLUGIN_NO_HISTORY', 'No previous registration to roll back to');
          const info = await stat(previous.path).catch(() => null);
          if (!info?.isDirectory()) throw new FacetError('E_PLUGIN_PATH', `Previous version directory no longer exists: ${previous.path}`);
          const updated: PluginRegistryEntry = {
            ...entry, version: previous.version, source: { kind: 'local-directory', path: previous.path },
            updatedAt: new Date().toISOString(), approved: false, enabled: false,
            history: entry.history.slice(0, -1),
          };
          file.plugins[id] = updated;
          return structuredClone(updated);
        }),
        remove: async id => mutate(async file => {
          find(file, validId(id));
          delete file.plugins[id];
        }),
      });
      void rm(join(directory, 'catalog.json.tmp.' + process.pid), { force: true }).catch(() => {});
    } }),
  };
}
