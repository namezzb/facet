import { execFile } from 'node:child_process';
import { isDeepStrictEqual, promisify } from 'node:util';
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { pluginHostResources, type PluginSurface } from '../../contracts/plugin-host.js';
import { pluginRegistry } from '../../contracts/plugin-registry.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { DirectoryLock } from '../../shared/directory-lock.js';

const run = promisify(execFile); const KEY = /^[A-Za-z0-9_.:-]{1,128}$/;
interface Manifest {
  manifestVersion: 1; id: string;
  permissions?: Array<{ name: string; keys?: string[]; hosts?: string[] }>;
  panel?: PluginSurface['panel']; overlay?: PluginSurface['overlay'];
}
const privateV4 = [/^127\./, /^0\./, /^10\./, /^172\.(1[6-9]|2\d|3[01])\./, /^192\.168\./, /^169\.254\./, /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./];
function fetchTargetDenied(url: URL): string | null {
  const host = url.hostname.toLowerCase(); if (!host) return 'empty host';
  if (host === 'localhost' || host.endsWith('.localhost') || host === '0.0.0.0') return 'loopback/wildcard host';
  if (privateV4.some(pattern => pattern.test(host))) return 'private IPv4 host';
  const v6 = host.replace(/^\[|\]$/g, ''); if (v6 === '::' || v6 === '::1' || /^fe[89ab]/.test(v6) || /^f[cd]/.test(v6)) return 'private IPv6 host';
  return null;
}

export function pluginHostResourcesPlugin(directory: string): PluginDefinition {
  return { id: 'builtin.plugin-host-resources', title: '插件宿主资源', description: '插件私有存储、密钥、受控 fetch 与 UI 声明。', provides: [pluginHostResources], requires: [pluginRegistry],
    load: async () => ({ activate(ctx) {
      const registry = ctx.use(pluginRegistry); const dataRoot = join(directory, 'data'); const mountedSecrets = process.env['FACET_PLUGIN_SECRET_DIR']?.trim() || null;
      const entry = async (pluginId: string) => { const value = await registry.get(pluginId); if (!value?.approved || !value.enabled) throw new FacetError('E_PLUGIN_DISABLED', 'Plugin must be approved and enabled'); return value; };
      const manifest = async (pluginId: string): Promise<Manifest> => {
        const value = await entry(pluginId); let parsed: unknown;
        try { parsed = JSON.parse(await readFile(join(value.source.path, 'facet-plugin.json'), 'utf8')); } catch (error) { throw new FacetError('E_PLUGIN_MANIFEST', `Cannot read facet-plugin.json: ${error instanceof Error ? error.message : String(error)}`); }
        const document = parsed as Manifest; if (!document || document.manifestVersion !== 1 || document.id !== pluginId || (document.permissions !== undefined && !Array.isArray(document.permissions))) throw new FacetError('E_PLUGIN_MANIFEST', 'Invalid facet-plugin.json'); return document;
      };
      const permission = async (pluginId: string, name: string, key?: string) => {
        const found = (await manifest(pluginId)).permissions?.find(value => value.name === name);
        if (!found || key && found.keys && !found.keys.includes(key)) throw new FacetError('E_PLUGIN_PERMISSION', `Missing ${name} permission${key ? ` for ${key}` : ''}`);
        return found;
      };
      const path = (pluginId: string) => join(dataRoot, pluginId, 'storage.json');
      const load = async (pluginId: string) => { try { const value = JSON.parse(await readFile(path(pluginId), 'utf8')); if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('not an object'); return value as Record<string, unknown>; } catch (error) { if ((error as NodeJS.ErrnoException).code === 'ENOENT') return {}; throw new FacetError('E_PLUGIN_STORAGE', `Invalid plugin storage: ${String(error)}`); } };
      const mutate = async <T>(pluginId: string, body: (data: Record<string, unknown>) => T) => {
        const root = dirname(path(pluginId)); await mkdir(root, { recursive: true }); const lock = new DirectoryLock(root); await lock.acquire(randomUUID(), 30000, ctx.signal);
        try { const data = await load(pluginId); const result = body(data); const bytes = JSON.stringify(data, null, 2); if (Buffer.byteLength(bytes) > 1024 * 1024) throw new FacetError('E_PLUGIN_STORAGE', 'Plugin storage exceeds 1 MiB'); const temporary = join(root, `storage.${randomUUID()}.tmp`); await writeFile(temporary, bytes, { mode: 0o600, flag: 'wx' }); try { lock.commit(() => {}); await rename(temporary, path(pluginId)); } finally { await rm(temporary, { force: true }).catch(() => {}); } return result; } finally { await lock.release(); }
      };
      const validKey = (key: string) => { if (!KEY.test(key)) throw new FacetError('E_PLUGIN_KEY', 'Invalid plugin key'); return key; };
      const mountedPath = (pluginId: string, key: string) => mountedSecrets ? join(mountedSecrets, pluginId, key) : null;
      const keychainService = (pluginId: string, key: string) => `facet.plugin/${pluginId}/${key}`;
      ctx.provide(pluginHostResources, {
        async surfaces() {
          const output: PluginSurface[] = [];
          for (const value of await registry.list()) if (value.approved && value.enabled) { const document = await manifest(value.id); if (document.panel || document.overlay) output.push({ pluginId: value.id, ...(document.panel ? { panel: structuredClone(document.panel) } : {}), ...(document.overlay ? { overlay: structuredClone(document.overlay) } : {}) }); }
          return output;
        },
        async storageGet(pluginId, key) { validKey(key); await permission(pluginId, 'storage:plugin-data', key); return (await load(pluginId))[key] ?? null; },
        async storageSet(pluginId, key, value, expected) { validKey(key); await permission(pluginId, 'storage:plugin-data', key); return mutate(pluginId, data => { if (expected !== undefined && !isDeepStrictEqual(data[key] ?? null, expected)) return { updated: false }; data[key] = structuredClone(value); return { updated: true }; }); },
        async storageDelete(pluginId, key) { validKey(key); await permission(pluginId, 'storage:plugin-data', key); await mutate(pluginId, data => { delete data[key]; }); },
        async secretStatus(pluginId, key) {
          validKey(key); await permission(pluginId, 'secret:read', key); const mounted = mountedPath(pluginId, key);
          if (mounted) { const value = await readFile(mounted, 'utf8').catch(() => ''); if (value.trim()) return { isSet: true, source: 'mounted', readOnly: true }; }
          if (process.platform === 'darwin') { try { const result = await run('security', ['find-generic-password', '-s', keychainService(pluginId, key), '-a', pluginId, '-w']); if (result.stdout.trim()) return { isSet: true, source: 'keychain', readOnly: false }; } catch { /* absent */ } }
          return { isSet: false, source: 'none', readOnly: Boolean(mountedSecrets) || process.platform !== 'darwin' };
        },
        async secretGet(pluginId, key) {
          validKey(key); await permission(pluginId, 'secret:read', key); const mounted = mountedPath(pluginId, key);
          if (mounted) { const value = await readFile(mounted, 'utf8').catch(() => ''); if (value.trim()) return value.trim(); }
          if (process.platform !== 'darwin') return null; try { return (await run('security', ['find-generic-password', '-s', keychainService(pluginId, key), '-a', pluginId, '-w'])).stdout.trim() || null; } catch { return null; }
        },
        async secretSet(pluginId, key, value) {
          validKey(key); await permission(pluginId, 'secret:write', key); if (mountedSecrets) throw new FacetError('E_PLUGIN_SECRET', 'Mounted secrets are read-only'); if (process.platform !== 'darwin') throw new FacetError('E_PLUGIN_SECRET', 'Secret writes require macOS Keychain'); if (!value || Buffer.byteLength(value) > 65536) throw new FacetError('E_PLUGIN_SECRET', 'Secret must be 1..65536 bytes'); await run('security', ['add-generic-password', '-s', keychainService(pluginId, key), '-a', pluginId, '-w', value, '-U']);
        },
        async secretDelete(pluginId, key) { validKey(key); await permission(pluginId, 'secret:write', key); if (mountedSecrets || process.platform !== 'darwin') return; await run('security', ['delete-generic-password', '-s', keychainService(pluginId, key), '-a', pluginId]).catch(() => {}); },
        async fetch(pluginId, request) {
          const grant = await permission(pluginId, 'network:fetch'); const url = new URL(request.url); if (url.protocol !== 'https:') throw new FacetError('E_PLUGIN_FETCH', 'Plugin fetch requires HTTPS'); const denial = fetchTargetDenied(url); if (denial) throw new FacetError('E_PLUGIN_FETCH', denial);
          if (!grant.hosts?.includes(url.hostname)) throw new FacetError('E_PLUGIN_FETCH', 'Host is not approved in facet-plugin.json'); const timeoutMs = request.timeoutMs ?? 15000; if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60000) throw new FacetError('E_PLUGIN_FETCH', 'timeoutMs must be 1..60000');
          const headers = new Headers(); for (const [key, value] of Object.entries(request.headers ?? {})) { const lower = key.toLowerCase(); if (['authorization', 'cookie', 'host', 'connection'].includes(lower)) throw new FacetError('E_PLUGIN_FETCH', `Header not allowed: ${key}`); headers.set(key, value); }
          const response = await globalThis.fetch(url, { method: request.method ?? 'GET', headers, ...(request.body !== undefined ? { body: request.body } : {}), redirect: 'error', signal: AbortSignal.any([ctx.signal, AbortSignal.timeout(timeoutMs)]) });
          const bytes = new Uint8Array(await response.arrayBuffer()); if (bytes.length > 4 * 1024 * 1024) throw new FacetError('E_PLUGIN_FETCH', 'Response exceeds 4 MiB');
          const responseHeaders: Record<string, string> = {}; response.headers.forEach((value, key) => { if (['content-type', 'etag', 'last-modified'].includes(key.toLowerCase())) responseHeaders[key] = value; });
          return { status: response.status, headers: responseHeaders, body: new TextDecoder().decode(bytes), truncated: false };
        },
      });
    } }),
  };
}
