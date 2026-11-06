import { evidence } from '../../contracts/evidence.js';
import { FacetError } from '../../contracts/errors.js';
import { recordingAnalysis, type RecordingDocument } from '../../contracts/recording.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function recordingAnalysisPlugin(): PluginDefinition {
  return { id: 'builtin.recording-analysis', title: '离线录制分析', description: '时间线、相邻步骤与待审阅回放候选；无需 SDK。', provides: [recordingAnalysis], requires: [evidence],
    load: async () => {
      const timeline = await import('../../adapters/recording/recording-timeline.js');
      const replay = await import('../../adapters/recording/replay-export.js');
      const codegen = await import('../../adapters/automation/codegen.js');
      return { activate(ctx) {
        const store = ctx.use(evidence);
        const load = async (id: string): Promise<RecordingDocument> => {
          const item = await store.load(id); const asset = item.assets.find(a => a.name === 'recording.json');
          if (!asset || asset.bytes.byteLength > 4 * 1024 * 1024) throw new FacetError('E_RECORD_DOCUMENT', 'Missing or oversized recording.json');
          const data = JSON.parse(Buffer.from(asset.bytes).toString('utf8')) as RecordingDocument;
          if (!data || data.schema !== 'facet.recording.v1' || data.clock !== 'host-receive' || data.sessionId !== item.snapshot.sessionId || data.snapshotId !== item.snapshot.id
            || !Number.isFinite(data.startedAtMs) || !Number.isFinite(data.completedAtMs) || data.completedAtMs < data.startedAtMs || !Array.isArray(data.steps) || data.steps.length > 2000) throw new FacetError('E_RECORD_DOCUMENT', 'Invalid recording document');
          for (const step of data.steps) {
            if (!step || !Number.isFinite(step.receivedAtMs) || !step.interaction || typeof step.interaction.kind !== 'string'
              || ['text', 'key', 'direction'].some(k => step.interaction[k] !== undefined && typeof step.interaction[k] !== 'string')
              || (step.interaction.point !== undefined && (!step.interaction.point || !Number.isFinite(step.interaction.point.x) || !Number.isFinite(step.interaction.point.y)))) throw new FacetError('E_RECORD_DOCUMENT', 'Invalid interaction entry');
          }
          return data;
        };
        ctx.provide(recordingAnalysis, {
          async timeline(id, atMs) {
            if (atMs !== undefined && (!Number.isFinite(atMs) || atMs < 0)) throw new FacetError('E_RECORD_TIME', 'atMs must be nonnegative');
            const doc = await load(id); const timing = { startedAtMs: doc.startedAtMs };
            const steps = doc.steps.map((step, i) => timeline.summarizeRecordingStep(step, i, timing));
            return { id, sessionId: doc.sessionId, state: doc.state, clock: doc.clock, durationMs: doc.completedAtMs - doc.startedAtMs, dropped: doc.dropped, invalid: doc.invalid, coverage: doc.coverage, steps, ...(atMs !== undefined ? { around: timeline.recordingStepsAround(doc.steps, timing, atMs) } : {}) };
          },
          async replayCandidate(id) {
            const doc = await load(id);
            return { ...replay.buildReplayScript(doc), format: 'captured-replay-candidate-v1', reviewRequired: true,
              source: { id, sessionId: doc.sessionId, state: doc.state, dropped: doc.dropped, invalid: doc.invalid },
              warnings: ['Selector uniqueness and coordinate units need review.', 'Text may be insertion or replacement; inferred waits/assertions are suggestions.', 'This candidate is not an executable facet.replay.v1 script.'] };
          },
          async codegen(id, options = {}) {
            const doc = await load(id);
            return { source: codegen.generateFacetTest(doc.steps, options), steps: doc.steps.length, reviewRequired: true,
              warnings: ['Generated source is a review candidate.', 'Coordinate-only steps remain TODO comments.', 'Set FACET_SDK_URL or edit the harness options before running.'] };
          },
        });
      } };
    },
  };
}
