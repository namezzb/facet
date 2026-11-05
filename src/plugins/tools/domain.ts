import { FacetError } from '../../contracts/errors.js';
import { authorityTarget } from '../../contracts/authority.js';
import { evidence } from '../../contracts/evidence.js';
import { observations } from '../../contracts/observation.js';
import { query, type Selector } from '../../contracts/query.js';
import { sdkConnection } from '../../contracts/sdk.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import { runtimeControl, type PluginDefinition } from '../../runtime/contracts.js';

const string = { type: 'string', minLength: 1 };
const boolean = { type: 'boolean' };
const number = { type: 'number' };
const integer = { type: 'integer', minimum: 0 };
function tool(name: string, description: string, properties: Record<string, unknown>, required: string[], run: ToolDefinition['run'], write = false, destructive = false): ToolDefinition {
  return { name, description, inputSchema: { type: 'object', properties, required, additionalProperties: false }, annotations: { readOnlyHint: !write, destructiveHint: destructive, openWorldHint: false }, run };
}
export function offlineToolsPlugin(): PluginDefinition {
  return {
    id: 'builtin.tools-offline', title: '离线工具', description: '运行态、证据与查询共用入口。', provides: [], requires: [toolCatalog, evidence, query, runtimeControl],
    load: async () => ({ activate(ctx) {
      const catalog = ctx.use(toolCatalog); const store = ctx.use(evidence); const q = ctx.use(query); const runtime = ctx.use(runtimeControl);
      catalog.register([
        tool('facet_status', '运行态、插件依赖和资源诊断。', {}, [], () => runtime.snapshot()),
        tool('facet_evidence_list', '列出本地证据历史（不需要设备）。', {}, [], () => store.list()),
        tool('facet_evidence_load', '读取证据中的完整观测与附件元数据。', { id: string }, ['id'], async a => { const { summary, snapshot } = await store.load(a.id as string); return { summary, snapshot }; }),
        tool('facet_evidence_asset', '读取一个附件，返回 base64 和 MIME 类型。', { id: string, name: string }, ['id', 'name'], async a => {
          const asset = (await store.load(a.id as string)).assets.find(asset => asset.name === a.name);
          if (!asset) throw new FacetError('E_ASSET_NOT_FOUND', 'Asset not found');
          const { bytes, ...meta } = asset; return { ...meta, base64: Buffer.from(bytes).toString('base64') };
        }),
        tool('facet_query', '对保存的快照执行 selector AST；strict 要求恰好一个结果。', { id: string, selector: { type: 'object' }, strict: boolean, limit: { type: 'integer', minimum: 1, maximum: 50000 } }, ['id', 'selector'], async a => q.find((await store.load(a.id as string)).snapshot, a.selector as Selector, { ...(a.strict !== undefined ? { strict: a.strict as boolean } : {}), ...(a.limit !== undefined ? { limit: a.limit as number } : {}) })),
        tool('facet_detail', '读取本次快照中 ref 的属性和原始扩展数据。', { id: string, ref: string }, ['id', 'ref'], async a => q.detail((await store.load(a.id as string)).snapshot, a.ref as string)),
        tool('facet_point', '按屏幕逻辑坐标查询几何候选，不断言遮挡或实际输入命中。', { id: string, x: number, y: number }, ['id', 'x', 'y'], async a => q.atPoint((await store.load(a.id as string)).snapshot, a.x as number, a.y as number)),
        tool('facet_evidence_export', '导出自包含 ZIP，返回 base64。', { id: string }, ['id'], async a => ({ mimeType: 'application/zip', base64: Buffer.from(await store.export(a.id as string)).toString('base64') })),
        tool('facet_evidence_import', '导入自包含 ZIP base64，分配新的证据 ID。', { base64: { type: 'string', maxLength: 90000000 } }, ['base64'], a => store.import(Buffer.from(a.base64 as string, 'base64')), true),
        tool('facet_evidence_pin', '固定或解除固定证据；固定项不自动淘汰。', { id: string, pinned: boolean }, ['id', 'pinned'], async a => { await store.pin(a.id as string, a.pinned as boolean); return { id: a.id, pinned: a.pinned }; }, true),
        tool('facet_evidence_remove', '显式删除一份证据和附件。', { id: string }, ['id'], async a => { await store.remove(a.id as string); return { removed: a.id }; }, true, true),
        tool('facet_evidence_prune', '按字节/数量/年龄清理未固定证据，保留最新项。', { maxBytes: integer, maxCount: integer, maxAgeMs: integer }, [], a => store.prune(a), true, true),
      ], ctx.signal);
    } }),
  };
}
export function liveToolsPlugin(options: { expectedApp?: string } = {}): PluginDefinition {
  return {
    id: 'builtin.tools-live', title: '设备只读工具', description: 'SDK 身份和真实采集，保存到同一证据库。', provides: [], requires: [toolCatalog, observations, sdkConnection, evidence],
    load: async () => ({ activate(ctx) {
      const catalog = ctx.use(toolCatalog); const observe = ctx.use(observations); const sdk = ctx.use(sdkConnection); const store = ctx.use(evidence);
      const checkTarget = () => {
        const state = sdk.describe();
        if (!state.connected) throw new FacetError('E_SDK_DISCONNECTED', 'SDK disconnected');
        if (options.expectedApp && state.identity.appBundleId !== options.expectedApp) throw new FacetError('E_TARGET_MISMATCH', 'Connected SDK is not the expected app');
        return state;
      };
      catalog.register([
        tool('facet_target', '读取已连接 SDK 的身份、连接状态与物理目标使用权 key。', {}, [], () => { const state = checkTarget(); return { ...state, authorityTarget: authorityTarget(state.identity) }; }),
        tool('facet_capture', '捕获 full/minimal 树并保存证据，默认附带独立时刻的截图；返回可离线查询的证据 ID。', {
          mode: { enum: ['full', 'minimal'] }, screenshot: boolean, title: { type: 'string', maxLength: 1024 }, pinned: boolean,
        }, [], async (a, signal) => {
          const session = checkTarget().sessionId;
          const snapshot = await observe.capture({ mode: a.mode === 'minimal' ? 'minimal' : 'full', signal });
          const assets = [];
          if (a.screenshot !== false) {
            const raw = await sdk.read('getScreenshot', {}, { signal }) as Record<string, unknown>;
            if (typeof raw.base64 !== 'string' || !['png', 'jpeg'].includes(String(raw.format)) || typeof raw.width !== 'number' || typeof raw.height !== 'number') throw new FacetError('E_SCREENSHOT_SCHEMA', 'Unsupported SDK screenshot shape');
            assets.push({ name: `screenshot.${raw.format}`, mimeType: `image/${raw.format}`, bytes: Buffer.from(raw.base64, 'base64'), width: raw.width, height: raw.height, capturedAt: new Date().toISOString() });
          }
          if (checkTarget().sessionId !== session) throw new FacetError('E_SESSION_CHANGED', 'SDK changed during capture');
          signal.throwIfAborted();
          // Once an atomic store transaction starts, await its actual result even if cancellation arrives.
          return store.save(snapshot, assets, { ...(a.title !== undefined ? { title: a.title as string } : {}), ...(a.pinned !== undefined ? { pinned: a.pinned as boolean } : {}) });
        }, true),
      ], ctx.signal);
    } }),
  };
}
