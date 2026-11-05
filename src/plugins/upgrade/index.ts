import { toolCatalog } from '../../contracts/tools.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { parseReleaseCatalog, selectReleaseUpdates, isComparableReleaseVersion, type ReleaseCatalog, type ReleaseUpdateCheck } from '../../adapters/release-catalog.js';

const CATALOG_TTL_MS = 5 * 60_000;
const MIN_RETRY_MS = 30_000;
const REQUEST_TIMEOUT_MS = 5000;
const MAX_CATALOG_BYTES = 4 * 1024 * 1024;

/**
 * P25 升级预检：只读目录传输（原 ReleaseCatalogClient 的缓存/TTL/在途去重/退避语义）。
 * 目录 URL 必须显式传入或经 FACET_RELEASE_CATALOG_URL 配置；HTTPS（loopback HTTP 例外）、
 * 无凭据。目录只是声明：本工具不下载、不安装、不执行任何内容。
 */
export function upgradeCheckToolsPlugin(): PluginDefinition {
  return {
    id: 'builtin.tools-upgrade', title: '升级预检工具', description: '读取版本目录并对比当前版本；只读声明，不下载安装。',
    provides: [], requires: [toolCatalog],
    load: async () => ({ activate(ctx) {
      let catalog: ReleaseCatalog | null = null;
      let checkedAt: number | null = null;
      let successAt: number | null = null;
      let error: string | null = null;
      let inFlight: Promise<void> | null = null;
      const resolveUrl = (value: unknown): string => {
        const raw = typeof value === 'string' && value ? value : process.env.FACET_RELEASE_CATALOG_URL;
        if (!raw) throw new FacetError('E_CATALOG_URL', 'Pass url or set FACET_RELEASE_CATALOG_URL');
        const url = new URL(raw);
        const loopback = ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname);
        if (url.username || url.password || (url.protocol !== 'https:' && !(url.protocol === 'http:' && loopback))) {
          throw new FacetError('E_CATALOG_URL', 'Release catalog requires credential-free HTTPS (HTTP on loopback only)');
        }
        return url.href;
      };
      const download = async (url: string): Promise<void> => {
        checkedAt = Date.now();
        try {
          const response = await fetch(url, { signal: AbortSignal.any([ctx.signal, AbortSignal.timeout(REQUEST_TIMEOUT_MS)]) });
          if (!response.ok) throw new Error(`catalog responded ${response.status}`);
          const raw = await response.text();
          if (raw.length > MAX_CATALOG_BYTES) throw new Error(`catalog exceeds ${MAX_CATALOG_BYTES} bytes`);
          catalog = parseReleaseCatalog(JSON.parse(raw));
          successAt = checkedAt;
          error = null;
        } catch (failure) {
          error = failure instanceof Error ? failure.message : String(failure);
        }
      };
      const refresh = async (url: string, force: boolean): Promise<void> => {
        if (inFlight) return inFlight;
        if (checkedAt !== null && Date.now() - checkedAt < MIN_RETRY_MS) return;
        if (!force && successAt !== null && !error && Date.now() - successAt < CATALOG_TTL_MS) return;
        inFlight = download(url).finally(() => { inFlight = null; });
        return inFlight;
      };
      const snapshot = (currentVersion: string, channel: 'stable' | 'beta'): ReleaseUpdateCheck => {
        const fresh = successAt !== null && !error && Date.now() - successAt < CATALOG_TTL_MS;
        const comparable = isComparableReleaseVersion(currentVersion);
        const selected = fresh && comparable
          ? selectReleaseUpdates(catalog?.releases ?? [], currentVersion, channel, { nodeVersion: process.versions.node })
          : { available: null, recommended: null };
        return {
          currentVersion, currentVersionComparable: comparable, channel,
          catalogRevision: catalog?.catalogRevision ?? null,
          checkedAt: checkedAt === null ? null : new Date(checkedAt).toISOString(),
          lastSuccessAt: successAt === null ? null : new Date(successAt).toISOString(),
          fresh, error, releases: catalog?.releases ?? [],
          updateAvailable: selected.available !== null, ...selected,
        };
      };
      ctx.use(toolCatalog).register([{
        name: 'facet_upgrade_check', description: '读取版本目录（HTTPS 或 loopback HTTP，无凭据）并与当前版本比较：available/recommended、渠道、变更与破坏性说明、requirements。不可比版本如实标注「没法判断」而非「没有新版」。只读声明，不下载安装；目录 TTL 5 分钟，失败 30 秒内不重试。',
        inputSchema: { type: 'object', properties: {
          url: { type: 'string', maxLength: 2000 }, channel: { enum: ['stable', 'beta'] },
          currentVersion: { type: 'string', maxLength: 64 }, force: { type: 'boolean' },
        }, additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: true },
        run: async a => {
          const url = resolveUrl(a.url);
          await refresh(url, a.force === true);
          return snapshot(typeof a.currentVersion === 'string' && a.currentVersion ? a.currentVersion : '0.0.0', a.channel === 'beta' ? 'beta' : 'stable');
        },
      }], ctx.signal);
    } }),
  };
}
