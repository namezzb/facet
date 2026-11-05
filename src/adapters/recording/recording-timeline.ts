// 354 —— 录制的视频时间轴：步骤、快照的墙钟时刻换算到 `<video>` 的时刻（与查看器的步骤标记同一换算），
// 以及「这一刻前后各发生了什么交互」。core 的取帧、两套 MCP、交给 Agent 的上下文共用这一份。

/**
 * 墙钟 → 视频时刻（ms）。视频从**第一帧**算起，比录制起点晚 `videoStartOffsetMs`
 * （起流要时间，慢的时候 2–3 秒），直接拿墙钟偏移当视频时刻会让每一步整体后移。
 */
export function recordingVideoTimeMs(wallMs: number, startedAtMs: number, videoStartOffsetMs = 0): number {
  return Math.max(0, wallMs - startedAtMs - videoStartOffsetMs);
}

/** `interactions.json` 里一步的最小形状（server 的 `InteractionTimelineEntry` 与 web 的类型都满足它）。 */
export interface RecordingStepLike {
  receivedAtMs: number;
  interaction: {
    kind: string;
    point?: { x: number; y: number } | undefined;
    direction?: string | undefined;
    text?: string | undefined;
    key?: string | undefined;
  };
  selector?: unknown;
  beforeSnapshotId?: string | undefined;
  afterSnapshotId?: string | undefined;
}

export interface RecordingStepSummary {
  /** 第几步（0 起），与 `interactions.json` 的 `steps` 下标一致。 */
  index: number;
  /** 视频时间轴上的时刻（ms）。 */
  atMs: number;
  kind: string;
  point?: { x: number; y: number };
  direction?: string;
  text?: string;
  key?: string;
  /** 这一步点中的控件（录制时解析出的 selector 里人读得懂的那部分）。 */
  target?: string;
  beforeSnapshotId?: string;
  afterSnapshotId?: string;
}

export interface RecordingTiming {
  startedAtMs: number;
  videoStartOffsetMs?: number | undefined;
}

/** 人读得懂的 selector 字段，按优先级：可见文字 > 无障碍文案 > 无障碍 / 测试 id > 类名。带引号的是给人看的文字。 */
const SELECTOR_LABEL_KEYS: ReadonlyArray<[key: string, quoted: boolean]> = [
  ['text', true], ['textContains', true], ['accessibilityLabel', true],
  ['accessibilityId', false], ['testId', false], ['accessibilityName', false], ['className', false], ['type', false],
];

function selectorLabel(selector: unknown): string | undefined {
  if (!selector || typeof selector !== 'object') return undefined;
  const s = selector as Record<string, unknown>;
  for (const [key, quoted] of SELECTOR_LABEL_KEYS) {
    const value = s[key];
    if (typeof value === 'string' && value.trim()) return quoted ? JSON.stringify(value) : value;
  }
  return undefined;
}

export function summarizeRecordingStep(step: RecordingStepLike, index: number, timing: RecordingTiming): RecordingStepSummary {
  const { interaction } = step;
  const target = selectorLabel(step.selector);
  return {
    index,
    atMs: Math.round(recordingVideoTimeMs(step.receivedAtMs, timing.startedAtMs, timing.videoStartOffsetMs ?? 0)),
    kind: interaction.kind,
    ...(interaction.point ? { point: { x: Math.round(interaction.point.x), y: Math.round(interaction.point.y) } } : {}),
    ...(interaction.direction ? { direction: interaction.direction } : {}),
    ...(interaction.text ? { text: interaction.text } : {}),
    ...(interaction.key ? { key: interaction.key } : {}),
    ...(target ? { target } : {}),
    ...(step.beforeSnapshotId ? { beforeSnapshotId: step.beforeSnapshotId } : {}),
    ...(step.afterSnapshotId ? { afterSnapshotId: step.afterSnapshotId } : {}),
  };
}

/**
 * `atMs` 这一刻前后各最近的一步：`before` 是时刻不晚于它的最后一步（画面多半是它的结果），
 * `after` 是之后的第一步。「11.8 秒点了登录，12.3 秒菊花与按钮重叠」—— 录制上的走查
 * 比快照走查多出来的正是这一句。
 */
export function recordingStepsAround(
  steps: readonly RecordingStepLike[],
  timing: RecordingTiming,
  atMs: number,
): { before?: RecordingStepSummary; after?: RecordingStepSummary } {
  let before: RecordingStepSummary | undefined;
  let after: RecordingStepSummary | undefined;
  steps.forEach((step, index) => {
    const summary = summarizeRecordingStep(step, index, timing);
    if (summary.atMs <= atMs) {
      if (!before || summary.atMs >= before.atMs) before = summary;
    } else if (!after || summary.atMs < after.atMs) {
      after = summary;
    }
  });
  return { ...(before ? { before } : {}), ...(after ? { after } : {}) };
}

/** 一行给人 / Agent 读：`11.8s tap (540, 1200) on "登录"`。 */
export function formatRecordingStep(step: RecordingStepSummary): string {
  const parts = [`${(step.atMs / 1000).toFixed(1)}s`, step.kind];
  if (step.point) parts.push(`(${step.point.x}, ${step.point.y})`);
  if (step.direction) parts.push(step.direction);
  if (step.key) parts.push(`key ${step.key}`);
  if (step.text) parts.push(JSON.stringify(step.text.length > 40 ? `${step.text.slice(0, 40)}…` : step.text));
  if (step.target) parts.push(`on ${step.target}`);
  return parts.join(' ');
}
