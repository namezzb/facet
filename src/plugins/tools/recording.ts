import { recordingAnalysis, recordingCapture } from '../../contracts/recording.js';
import { replay, type ReplayRequest } from '../../contracts/replay.js';
import { sdkConnection } from '../../contracts/sdk.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const readOnly = { readOnlyHint: true, destructiveHint: false, openWorldHint: false };
export function recordingAnalysisToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-recording-analysis', title: '离线时间线工具', description: '查看交互时间线与候选回放脚本。', provides: [], requires: [toolCatalog, recordingAnalysis],
    load: async () => ({ activate(ctx) {
      const analysis = ctx.use(recordingAnalysis);
      ctx.use(toolCatalog).register([
        { name: 'facet_record_timeline', description: '读取证据 recording.json，按主机收件时间展示步骤，可查询 atMs 前后交互；不把它当作视频 PTS。', inputSchema: { type: 'object', properties: { id: { type: 'string' }, atMs: { type: 'number', minimum: 0 } }, required: ['id'], additionalProperties: false }, annotations: readOnly, run: a => analysis.timeline(a.id as string, a.atMs as number | undefined) },
        { name: 'facet_replay_export', description: '由录制交互生成待人工/Agent 审阅的回放候选。坐标、文本插入/替换和推断断言不能直接视为执行意图；不运行设备。', inputSchema: { type: 'object', properties: { id: { type: 'string' } }, required: ['id'], additionalProperties: false }, annotations: readOnly, run: a => analysis.replayCandidate(a.id as string) },
        { name: 'facet_record_codegen', description: '把 recording.json 生成为 Vitest/Playwright/standalone TypeScript 候选；无稳定 selector 的步骤保留 TODO，不伪造可执行定位。', inputSchema: { type: 'object', properties: { id: { type: 'string' }, template: { enum: ['vitest', 'playwright', 'standalone'] }, testName: { type: 'string', maxLength: 256 }, importFrom: { type: 'string', maxLength: 1024 } }, required: ['id'], additionalProperties: false }, annotations: readOnly, run: a => analysis.codegen(a.id as string, { ...(typeof a.template === 'string' ? { template: a.template as 'vitest' | 'playwright' | 'standalone' } : {}), ...(typeof a.testName === 'string' ? { testName: a.testName } : {}), ...(typeof a.importFrom === 'string' ? { importFrom: a.importFrom } : {}) }) },
      ], ctx.signal);
    } }),
  };
}

export function recordingCaptureToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-recording-capture', title: '交互录制工具', description: '采集当前 SDK 上报的交互并归档。', provides: [], requires: [toolCatalog, recordingCapture],
    load: async () => ({ activate(ctx) {
      const recording = ctx.use(recordingCapture);
      ctx.use(toolCatalog).register([{
        name: 'facet_record_events', description: '先采真实树，再被动订阅 userInteraction，保存 recording.json。仅覆盖 SDK 已启用的交互上报，零事件不代表没有交互；不安装 hook、不采视频。长录制需提高调用 timeout。',
        inputSchema: { type: 'object', properties: { durationMs: { type: 'integer', minimum: 100, maximum: 60000 }, limit: { type: 'integer', minimum: 1, maximum: 2000 }, title: { type: 'string', maxLength: 256 }, captureSnapshots: { type: 'boolean' }, maxSnapshots: { type: 'integer', minimum: 1, maximum: 20 } }, required: ['durationMs'], additionalProperties: false },
        annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }, run: (a, signal) => recording.capture(a as unknown as { durationMs: number; limit?: number; title?: string; captureSnapshots?: boolean; maxSnapshots?: number }, { signal }),
      }], ctx.signal);
    } }),
  };
}

export function replayToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-replay', title: '回放执行工具', description: '受控执行已审阅脚本，返回每步真实回执。', provides: [], requires: [toolCatalog, replay, sdkConnection],
    load: async () => ({ activate(ctx) {
      const runner = ctx.use(replay); const sdk = ctx.use(sdkConnection);
      ctx.use(toolCatalog).register([{
        name: 'facet_replay', description: '执行 facet.replay.v1：最多 100 步 action/wait/assert/snapshot，action 复用 facet_action；assert 用 selector+count，字段/状态写在 selector 中。requestId 持久去重，每步失败/unknown 立即停止，不重试。completed 表示步骤已处理，acknowledged 不等于效果已验证。',
        inputSchema: { type: 'object', properties: { requestId: { type: 'string', pattern: '^[a-zA-Z0-9_-]{1,96}$' }, task: { type: 'object' }, lease: { type: 'object' }, sessionId: { type: 'string' }, script: { type: 'object', required: ['schema', 'steps'] }, timeoutMs: { type: 'integer', minimum: 1, maximum: 120000 } }, required: ['requestId', 'task', 'lease', 'script'], additionalProperties: false },
        annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
        run: (a, signal) => { const { timeoutMs, ...request } = a; return runner.run({ ...request, sessionId: request.sessionId ?? sdk.describe().sessionId } as unknown as ReplayRequest, { signal, ...(typeof timeoutMs === 'number' ? { timeoutMs } : {}) }); },
      }], ctx.signal);
    } }),
  };
}
