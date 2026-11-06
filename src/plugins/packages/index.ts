import { createHash } from 'node:crypto';
import { lookup } from 'node:dns/promises';
import { createReadStream } from 'node:fs';
import { lstat, mkdir, readFile, readdir, rename, rm, stat, writeFile } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { packageSources, type PackageArtifact, type PackagePlatform } from '../../contracts/packages.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const extensions: Record<PackagePlatform, string> = { android: '.apk', harmony: '.hap', 'ios-usb': '.ipa' };
const privateV4 = [/^127\./, /^0\./, /^10\./, /^172\.(1[6-9]|2\d|3[01])\./, /^192\.168\./, /^169\.254\./, /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./];
function denied(address: string): boolean {
  if (privateV4.some(pattern => pattern.test(address))) return true;
  const value = address.toLowerCase(); return value === '::' || value === '::1' || value.startsWith('fe8') || value.startsWith('fe9') || value.startsWith('fea') || value.startsWith('feb') || value.startsWith('fc') || value.startsWith('fd');
}
async function publicHttps(raw: string): Promise<URL> {
  const url = new URL(raw);
  if (url.protocol !== 'https:' || url.username || url.password || url.hash) throw new FacetError('E_PACKAGE_URL', 'Package URL must be credential-free HTTPS without a fragment');
  const addresses = await lookup(url.hostname, { all: true });
  if (!addresses.length || addresses.some(row => denied(row.address))) throw new FacetError('E_PACKAGE_URL', 'Package host resolves to a loopback/private address; use an external business plugin for private repositories');
  return url;
}
async function hashFile(path: string): Promise<string> {
  const hash = createHash('sha256'); for await (const chunk of createReadStream(path)) hash.update(chunk as Buffer); return hash.digest('hex');
}

export function packageSourcesPlugin(directory: string): PluginDefinition {
  return { id: 'builtin.package-sources', title: '远程安装包源', description: '按 SHA-256 下载公开 HTTPS APK/HAP/IPA 到内容寻址缓存。', provides: [packageSources], requires: [],
    load: async () => ({ async activate(ctx) {
      const root = join(directory, 'packages'); await mkdir(root, { recursive: true });
      const metadataPath = (digest: string) => join(root, `${digest}.json`);
      const loadMetadata = async (name: string): Promise<PackageArtifact | null> => {
        try {
          const value = JSON.parse(await readFile(join(root, name), 'utf8')) as PackageArtifact;
          if (!value || !/^[a-f0-9]{64}$/.test(value.sha256) || name !== `${value.sha256}.json` || !Object.hasOwn(extensions, value.platform)) return null;
          const expectedPath = join(root, `${value.sha256}${extensions[value.platform]}`);
          if (value.path !== expectedPath || !Number.isSafeInteger(value.bytes) || value.bytes < 1 || typeof value.sourceUrl !== 'string' || !Number.isFinite(Date.parse(value.fetchedAt))) return null;
          return value;
        } catch { return null; }
      };
      ctx.provide(packageSources, {
        async fetch(request, callerSignal) {
          if (!/^[a-f0-9]{64}$/i.test(request.sha256) || !Object.hasOwn(extensions, request.platform)) throw new FacetError('E_PACKAGE_INPUT', 'Expected platform and SHA-256');
          const expected = request.sha256.toLowerCase(); const extension = extensions[request.platform]; const url = await publicHttps(request.url);
          if (extname(url.pathname).toLowerCase() !== extension) throw new FacetError('E_PACKAGE_INPUT', `Expected ${extension} package URL`);
          const limit = request.maxBytes ?? 1024 ** 3;
          if (!Number.isSafeInteger(limit) || limit < 1 || limit > 1024 ** 3) throw new FacetError('E_PACKAGE_BUDGET', 'maxBytes must be 1..1 GiB');
          const finalPath = join(root, `${expected}${extension}`); const existing = await stat(finalPath).catch(() => null);
          if (existing?.isFile() && existing.size > 0 && existing.size <= limit && await hashFile(finalPath) === expected) {
            const old = await loadMetadata(`${expected}.json`); if (old) return old;
            const artifact: PackageArtifact = { sha256: expected, path: finalPath, bytes: existing.size, platform: request.platform, sourceUrl: url.href, fetchedAt: new Date(existing.mtimeMs).toISOString() };
            await writeFile(metadataPath(expected), JSON.stringify(artifact, null, 2), { mode: 0o600 }); return artifact;
          }
          const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(120000), ...(callerSignal ? [callerSignal] : [])]);
          const response = await fetch(url, { redirect: 'error', signal, headers: { Accept: 'application/octet-stream' } });
          if (!response.ok || !response.body) throw new FacetError('E_PACKAGE_FETCH', `Package host returned HTTP ${response.status}`);
          const announced = Number(response.headers.get('content-length')); if (Number.isFinite(announced) && announced > limit) throw new FacetError('E_PACKAGE_BUDGET', 'Package exceeds maxBytes');
          const temporary = join(root, `.${expected}.${process.pid}.${Date.now()}.tmp`); const handle = await import('node:fs/promises').then(fs => fs.open(temporary, 'wx', 0o600));
          const hash = createHash('sha256'); let bytes = 0;
          try {
            for await (const chunk of response.body as unknown as AsyncIterable<Uint8Array>) { signal.throwIfAborted(); const part = Buffer.from(chunk); bytes += part.length; if (bytes > limit) throw new FacetError('E_PACKAGE_BUDGET', 'Package exceeds maxBytes'); hash.update(part); await handle.write(part); }
            await handle.sync(); await handle.close();
            if (bytes === 0 || hash.digest('hex') !== expected) throw new FacetError('E_PACKAGE_HASH', 'Downloaded package SHA-256 mismatch');
            await rename(temporary, finalPath);
            const artifact: PackageArtifact = { sha256: expected, path: finalPath, bytes, platform: request.platform, sourceUrl: url.href, fetchedAt: new Date().toISOString() };
            await writeFile(metadataPath(expected), JSON.stringify(artifact, null, 2), { mode: 0o600 }); return artifact;
          } catch (error) { await handle.close().catch(() => {}); await rm(temporary, { force: true }); throw error; }
        },
        async list() {
          const rows = await Promise.all((await readdir(root)).filter(name => /^[a-f0-9]{64}\.json$/.test(name)).map(loadMetadata));
          const result: PackageArtifact[] = [];
          for (const row of rows) if (row) { const info = await lstat(row.path).catch(() => null); if (info?.isFile() && info.size === row.bytes) result.push(row); }
          return result.sort((a, b) => b.fetchedAt.localeCompare(a.fetchedAt));
        },
        async prune(options = {}) {
          const maxAgeMs = options.maxAgeMs ?? 30 * 86400000; const maxBytes = options.maxBytes ?? 4 * 1024 ** 3;
          if (!Number.isSafeInteger(maxAgeMs) || maxAgeMs < 0 || !Number.isSafeInteger(maxBytes) || maxBytes < 0) throw new FacetError('E_PACKAGE_BUDGET', 'Invalid prune budget');
          const rows = await this.list(); let retainedBytes = 0; const removed: string[] = [];
          for (const row of rows) {
            const expired = Date.now() - Date.parse(row.fetchedAt) > maxAgeMs; const over = retainedBytes + row.bytes > maxBytes;
            if (expired || over) { await rm(row.path, { force: true }); await rm(metadataPath(row.sha256), { force: true }); removed.push(row.sha256); } else retainedBytes += row.bytes;
          }
          return { removed, retainedBytes };
        },
      });
    } }),
  };
}
