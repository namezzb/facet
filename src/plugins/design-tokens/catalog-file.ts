import { readdir, readFile, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { tokenCatalog, type TokenCatalogEntry, type TokenCatalogInput, type TokenCatalogVersion } from '../../contracts/token-catalog.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { validateDesignTokenCatalog, type DesignTokenCatalog } from './algorithm.js';

interface CachedFile { mtimeMs: number; catalog: DesignTokenCatalog | null; problems: string[] }
interface Discovered { file: string; label: string; default: boolean; entry: CachedFile }

/**
 * 文件 catalog provider：目录内 `catalog.json` 是默认那份，`*.catalog.json` 的文件名是 label。
 * 每次调用按 mtime 重读变更过的文件，不常驻 watcher；结构不合法如实报 problems，不静默跳过默认那份。
 */
export function tokenCatalogFilePlugin(directory: string): PluginDefinition {
  return {
    id: 'builtin.token-catalog-file', title: '文件 catalog provider', description: '从目录读取外部设计 Token catalog；不写死业务 catalog。',
    provides: [tokenCatalog], requires: [],
    load: async () => ({ activate(ctx) {
      const cache = new Map<string, CachedFile>();
      ctx.effect('token catalog file cache', () => () => { cache.clear(); });
      const read = async (file: string): Promise<CachedFile> => {
        const path = join(directory, file);
        const { mtimeMs } = await stat(path);
        const hit = cache.get(file);
        if (hit && hit.mtimeMs === mtimeMs) return hit;
        const entry: CachedFile = { mtimeMs, catalog: null, problems: [] };
        try {
          const raw: unknown = JSON.parse(await readFile(path, 'utf8'));
          const problems = validateDesignTokenCatalog(raw);
          if (problems.length) entry.problems = problems;
          else entry.catalog = raw as DesignTokenCatalog;
        } catch (error) {
          entry.problems = [`${file} 无法读取或解析：${error instanceof Error ? error.message : String(error)}`];
        }
        cache.set(file, entry);
        return entry;
      };
      const discover = async (): Promise<Discovered[]> => {
        let names: string[];
        try { names = await readdir(directory); } catch { return []; }
        const out: Discovered[] = [];
        for (const name of names.sort()) {
          const isDefault = name === 'catalog.json';
          if (!isDefault && !name.endsWith('.catalog.json')) continue;
          out.push({ file: name, label: isDefault ? 'catalog' : name.slice(0, -'.catalog.json'.length), default: isDefault, entry: await read(name) });
        }
        return out;
      };
      const versionList = (discovered: Discovered[], platform: string | undefined): TokenCatalogVersion[] => {
        const out: TokenCatalogVersion[] = [];
        const seen = new Set<string>();
        for (const d of discovered) {
          const catalog = d.entry.catalog;
          if (!catalog) continue;
          if (catalog.platform !== undefined && platform !== undefined && catalog.platform !== platform) continue;
          if (seen.has(catalog.version)) continue;
          seen.add(catalog.version);
          out.push({ version: catalog.version, ...(d.label ? { label: d.label } : {}), ...(d.default ? { default: true } : {}) });
        }
        return out;
      };
      ctx.provide(tokenCatalog, {
        versions: async input => versionList(await discover(), input.platform),
        load: async (input: TokenCatalogInput): Promise<TokenCatalogEntry> => {
          const platform = input.platform;
          const discovered = await discover();
          const versions = versionList(discovered, platform);
          const requested = input.catalogVersion !== undefined && input.catalogVersion !== '' ? input.catalogVersion : undefined;
          if (requested) {
            const hit = discovered.find(d => d.entry.catalog !== null && (d.entry.catalog.version === requested || d.label === requested)
              && (d.entry.catalog.platform === undefined || platform === undefined || d.entry.catalog.platform === platform));
            return hit ? { catalog: hit.entry.catalog, versions } : { catalog: null, versions };
          }
          const fallback = discovered.find(d => d.default);
          if (fallback) {
            const catalog = fallback.entry.catalog;
            if (catalog && (catalog.platform === undefined || platform === undefined || catalog.platform === platform)) return { catalog, versions };
            if (!catalog) return { catalog: null, problems: fallback.entry.problems, versions };
          }
          return { catalog: null, versions };
        },
      });
    } }),
  };
}
