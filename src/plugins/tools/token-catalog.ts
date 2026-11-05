import { designTokens } from '../../contracts/inspection.js';
import { evidence } from '../../contracts/evidence.js';
import type { Observation } from '../../contracts/observation.js';
import { FacetError } from '../../contracts/errors.js';
import { tokenCatalog, type TokenCatalogAnnotate } from '../../contracts/token-catalog.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { projectSnapshot } from '../../shared/visual-projection.js';
import type { ViewNode } from '../../contracts/visual/types.js';
import { pairAcrossModes, mergeTokenCoverage, type DesignTokenCatalog, type SnapshotTokenResult, type TokenFindingStatus } from '../design-tokens/algorithm.js';

const string = { type: 'string', minLength: 1 };
const STATUSES: readonly TokenFindingStatus[] = ['match', 'mismatch', 'ambiguous', 'offPalette', 'undefinedInMode', 'hardcoded'];
const MAX_CLASS_NAMES = 5000;

/** 快照里出现过的类名（provider annotate 的入参），含句柄宿主与父类链；它们多半不在树上。 */
function classNamesOf(observation: Observation): string[] {
  const names = new Set<string>();
  const walk = (node: ViewNode): void => {
    if (names.size >= MAX_CLASS_NAMES) return;
    if (node.className) names.add(node.className);
    for (const c of node.debug?.classChain ?? []) if (c) names.add(c);
    if (node.debug?.qualifiedClassName) names.add(node.debug.qualifiedClassName);
    for (const c of node.debug?.qualifiedClassChain ?? []) if (c) names.add(c);
    for (const t of node.debug?.ivarTraces ?? []) {
      if (t.hostClassName) names.add(t.hostClassName);
      if (t.qualifiedHostClassName) names.add(t.qualifiedHostClassName);
    }
    if (node.debug?.hostViewController) names.add(node.debug.hostViewController);
    if (node.debug?.qualifiedHostViewController) names.add(node.debug.qualifiedHostViewController);
    for (const child of node.children ?? []) walk(child);
  };
  for (const s of projectSnapshot(observation)) if (s.rootView) walk(s.rootView);
  return [...names];
}

/** 调用方参数错误：结构化 code，由工具目录统一转成错误结果。 */
function badArgs(message: string): never { throw new FacetError('E_TOOL_ARGS', message); }

export function catalogTokenToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-token-catalog', title: 'Token catalog 工具', description: '用装配的 catalog provider 分析快照；版本解析、匹配、覆盖率。', provides: [], requires: [toolCatalog, evidence, designTokens, tokenCatalog],
    load: async () => ({ activate(ctx) {
      const store = ctx.use(evidence); const tokens = ctx.use(designTokens); const provider = ctx.use(tokenCatalog);
      const definition: ToolDefinition = {
        name: 'facet_design_tokens_catalog',
        description: '用装配的 catalog provider 分析快照：模式轴、匹配/归属、跨模式配对与覆盖率；无 catalog 或版本缺失时如实报告状态。',
        inputSchema: {
          type: 'object',
          properties: {
            id: string, pairWith: string, catalogVersion: { type: 'string' },
            axes: { type: 'object', additionalProperties: { type: 'string' } },
            windowWidthDp: { type: 'number', exclusiveMinimum: 0 },
            summary: { type: 'boolean' },
            status: { type: 'array', items: { type: 'string', enum: [...STATUSES] } },
          },
          required: ['id'], additionalProperties: false,
        },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
        run: async a => {
          const snapshot = (await store.load(a.id as string)).snapshot;
          const platform = snapshot.target.platform;
          const catalogVersion = typeof a.catalogVersion === 'string' && a.catalogVersion ? a.catalogVersion : undefined;
          const entry = await provider.load({ platform, ...(catalogVersion ? { catalogVersion } : {}) });
          if (!entry.catalog) {
            if (catalogVersion) return { snapshotId: snapshot.id, platform, status: 'unknownVersion', available: (entry.versions ?? []).map(v => v.label ?? v.version) };
            if (entry.problems?.length) return { snapshotId: snapshot.id, platform, status: 'invalidCatalog', problems: entry.problems.slice(0, 5) };
            return { snapshotId: snapshot.id, platform, status: 'noCatalog', catalogVersions: entry.versions ?? [] };
          }
          const catalog = entry.catalog as DesignTokenCatalog;
          // 轴从哪来：请求指定 › provider context › 没有；context 失败按没有处理，对全部模式比。
          let axes = a.axes as Record<string, string> | undefined;
          let modeSource: 'request' | 'context' | 'none' = axes ? 'request' : 'none';
          if (!axes && provider.contextAxes) {
            try { axes = (await provider.contextAxes({ snapshotId: snapshot.id, platform })) ?? undefined; if (axes) modeSource = 'context'; }
            catch { /* 模式未知，对全部模式比 */ }
          }
          let annotation: TokenCatalogAnnotate | null = null;
          if (provider.annotate) {
            try { annotation = await provider.annotate({ snapshotId: snapshot.id, platform, ...(catalogVersion ? { catalogVersion } : {}), classNames: classNamesOf(snapshot) }); }
            catch { annotation = null; }
          }
          const options = { ...(axes ? { axes } : {}), ...(typeof a.windowWidthDp === 'number' ? { windowWidthDp: a.windowWidthDp } : {}), ...(annotation?.references ? { references: annotation.references } : {}), ...(annotation?.facts ? { facts: annotation.facts } : {}) };
          let results = (tokens.evaluate(snapshot, entry.catalog, options) as { results: SnapshotTokenResult[] }).results;
          let pairedWith: string | undefined;
          if (typeof a.pairWith === 'string' && a.pairWith) {
            pairedWith = a.pairWith;
            const other = (tokens.evaluate((await store.load(a.pairWith)).snapshot, entry.catalog, options) as { results: SnapshotTokenResult[] }).results;
            if (other.length !== results.length) badArgs('pairWith requires snapshots with the same root count');
            results = results.map((r, i) => pairAcrossModes(r, other[i]!));
          }
          const keep = Array.isArray(a.status) ? (a.status as unknown[]).filter((s): s is TokenFindingStatus => (STATUSES as readonly string[]).includes(s as string)) : [];
          if (keep.length) results = results.map(r => ({ ...r, nodes: r.nodes.map(n => ({ ...n, findings: n.findings.filter(f => keep.includes(f.status)) })).filter(n => n.findings.length > 0) }));
          const facts = annotation?.facts;
          return {
            snapshotId: snapshot.id, platform, status: 'ok',
            catalog: { id: catalog.id, version: catalog.version, ...(catalog.platform ? { platform: catalog.platform } : {}), ...(catalog.modeLabels ? { modeLabels: catalog.modeLabels } : {}) },
            catalogVersions: entry.versions ?? [],
            modeSource, ...(axes ? { axes } : {}),
            ...(pairedWith ? { pairedWith } : {}),
            ...(facts?.length ? { facts: { count: facts.length, ...(annotation?.factsSource ? { source: annotation.factsSource } : {}), ...(annotation?.pending ? { pending: true } : {}) } } : {}),
            coverage: mergeTokenCoverage(results.map(r => r.coverage)),
            ...(a.summary === true ? {} : { results }),
          };
        },
      };
      ctx.use(toolCatalog).register([definition], ctx.signal);
    } }),
  };
}
