import { inspection, designTokens } from '../../contracts/inspection.js';
import { evidence } from '../../contracts/evidence.js';
import { FacetError } from '../../contracts/errors.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
const string = { type: 'string', minLength: 1 };
export function inspectionToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-inspection', title: '离线分析工具', description: 'CLI/MCP 读取同一证据库。', provides: [], requires: [toolCatalog, evidence, inspection],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(inspection); const store = ctx.use(evidence);
      const definitions: ToolDefinition[] = (['spacing', 'associated', 'visual'] as const).map(method => ({
        name: `facet_${method}`, description: `离线 ${method} 分析，保留未知值与来源。`, inputSchema: { type: 'object', properties: { id: string, ref: string }, required: ['id', 'ref'], additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: async a => service[method]((await store.load(a.id as string)).snapshot, a.ref as string),
      }));
      definitions.push({ name: 'facet_diff', description: '比较同一目标的两份快照，标明身份匹配依据与变更字段。', inputSchema: { type: 'object', properties: { before: string, after: string }, required: ['before', 'after'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: async a => service.diff((await store.load(a.before as string)).snapshot, (await store.load(a.after as string)).snapshot) });
      // P11 取色：读取证据截图中逻辑坐标的实际像素（sharp 采样），是渲染结果的采样事实，
      // 不解释为语义颜色；比例不一致/坐标越界/无截图明确拒绝。
      definitions.push({
        name: 'facet_pixel_color',
        description: '读取证据截图中某逻辑坐标的实际像素颜色（可给 radius 做 (2r-1)² 平均）。返回的是渲染结果采样，不是语义颜色声明；截图与快照比例不一致、坐标越界或无截图时拒绝。',
        inputSchema: { type: 'object', properties: { id: string, x: { type: 'number' }, y: { type: 'number' }, radius: { type: 'integer', minimum: 1, maximum: 8 } }, required: ['id', 'x', 'y'], additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
        run: async a => {
          const record = await store.load(a.id as string);
          const snapshot = record.snapshot;
          const asset = record.assets.find(item => ['image/png', 'image/jpeg'].includes(item.mimeType));
          if (!asset) throw new FacetError('E_PIXEL_SCREENSHOT', 'Evidence has no screenshot asset to sample');
          if (!(asset.width! > 0) || !(asset.height! > 0)) throw new FacetError('E_PIXEL_SCREENSHOT', 'Screenshot asset lacks pixel dimensions');
          const x = a.x as number; const y = a.y as number; const radius = a.radius === undefined ? 1 : a.radius as number;
          if (!Number.isFinite(x) || !Number.isFinite(y) || x < 0 || y < 0 || x >= snapshot.screen.width || y >= snapshot.screen.height) {
            throw new FacetError('E_PIXEL_BOUNDS', `Coordinates must be within 0..${snapshot.screen.width}x0..${snapshot.screen.height} logical`);
          }
          const scaleX = asset.width! / snapshot.screen.width; const scaleY = asset.height! / snapshot.screen.height;
          if (Math.abs(scaleX - scaleY) / Math.max(scaleX, scaleY) > 0.005) throw new FacetError('E_PIXEL_RATIO', 'Screenshot aspect ratio does not match the snapshot; refusing to invent a mapping');
          const pixelX = Math.min(asset.width! - 1, Math.round(x * scaleX)); const pixelY = Math.min(asset.height! - 1, Math.round(y * scaleY));
          const left = Math.max(0, pixelX - radius + 1); const top = Math.max(0, pixelY - radius + 1);
          const width = Math.min(asset.width!, pixelX + radius) - left; const height = Math.min(asset.height!, pixelY + radius) - top;
          const { default: sharp } = await import('sharp');
          const { data, info } = await sharp(Buffer.from(asset.bytes)).extract({ left, top, width, height }).raw().toBuffer({ resolveWithObject: true });
          let r = 0; let g = 0; let b = 0; const count = width * height;
          for (let i = 0; i < data.length; i += info.channels) { r += data[i]!; g += data[i + 1]!; b += data[i + 2]!; }
          const rgb: [number, number, number] = [Math.round(r / count), Math.round(g / count), Math.round(b / count)];
          const hex = `#${rgb.map(v => v.toString(16).padStart(2, '0')).join('')}`;
          return { coordinateSpace: 'screen-logical' as const, screenshotAsset: asset.name, scale: scaleX, pixelX, pixelY, ...(radius !== 1 ? { radius, averaged: count } : {}), rgb, hex };
        },
      });
      ctx.use(toolCatalog).register(definitions, ctx.signal);
    } }),
  };
}
export function tokenToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-tokens', title: '设计 Token 工具', description: '离线匹配外部提供的 Token catalog。', provides: [], requires: [toolCatalog, evidence, designTokens],
    load: async () => ({ activate(ctx) { const service = ctx.use(designTokens); const store = ctx.use(evidence);
      ctx.use(toolCatalog).register([{ name: 'facet_design_tokens', description: '以传入 catalog 分析快照，返回模式、候选、归属及覆盖率；值相同不冒充运行时绑定。',
        inputSchema: { type: 'object', properties: { id: string, catalog: { type: 'object' }, axes: { type: 'object', additionalProperties: { type: 'string' } }, windowWidthDp: { type: 'number', exclusiveMinimum: 0 } }, required: ['id', 'catalog'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
        run: async a => service.evaluate((await store.load(a.id as string)).snapshot, a.catalog, { ...(a.axes ? { axes: a.axes as Record<string, string> } : {}), ...(typeof a.windowWidthDp === 'number' ? { windowWidthDp: a.windowWidthDp } : {}) }),
      }], ctx.signal);
    } }),
  };
}
