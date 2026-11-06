import type { RecordedInteraction } from '../../contracts/recording.js';

export type FacetCodeTemplate = 'vitest' | 'playwright' | 'standalone';
export interface FacetCodegenOptions { template?: FacetCodeTemplate; testName?: string; importFrom?: string }
type SelectorHint = Record<string, unknown>;

function locator(selector: unknown): { source: string; portable: boolean } | null {
  if (!selector || typeof selector !== 'object' || Array.isArray(selector)) return null;
  const value = selector as SelectorHint;
  for (const key of ['testId', 'accessibilityId'] as const) if (typeof value[key] === 'string' && value[key]) return { source: `screen.getByTestId(${JSON.stringify(value[key])})`, portable: true };
  for (const key of ['label', 'accessibilityLabel', 'accessibilityName'] as const) if (typeof value[key] === 'string' && value[key]) return { source: `screen.getByLabel(${JSON.stringify(value[key])})`, portable: true };
  if (typeof value.text === 'string' && value.text.trim()) return { source: `screen.getByText(${JSON.stringify(value.text.trim())}, { exact: true })`, portable: true };
  const type = value.type ?? value.className;
  if (typeof type === 'string' && type) return { source: `screen.getByType(${JSON.stringify(type)})`, portable: false };
  return null;
}
function line(step: RecordedInteraction): string {
  const hit = locator(step.selector); const action = step.interaction; const note = hit && !hit.portable ? ' // 结构性 selector，建议补 testId' : '';
  if (hit && ['tap', 'doubleTap', 'longPress'].includes(action.kind)) return `  await ${hit.source}.${action.kind}();${note}`;
  if (hit && (action.kind === 'text' || action.kind === 'textInput') && typeof action.text === 'string') return `  await ${hit.source}.fill(${JSON.stringify(action.text)});${note}`;
  if (hit && action.kind === 'clear') return `  await ${hit.source}.clear();${note}`;
  if (hit && action.kind === 'swipe' && ['up', 'down', 'left', 'right'].includes(action.direction ?? '')) return `  await ${hit.source}.swipe(${JSON.stringify(action.direction)}, ${JSON.stringify(action.distance === undefined ? '50%' : String(action.distance))});${note}`;
  if (action.point) return `  // TODO: ${action.kind} 只有录制坐标 (${action.point.x}, ${action.point.y})，请补稳定 selector`;
  return `  // TODO: 未识别或缺少 selector 的交互 ${JSON.stringify(action.kind)}`;
}

export function generateFacetTest(steps: RecordedInteraction[], options: FacetCodegenOptions = {}): string {
  const template = options.template ?? 'vitest'; const name = options.testName ?? 'recorded flow'; const body = steps.length ? steps.map(line) : ['  // 无录制步骤'];
  if (template === 'playwright') return [`import { test, expect } from ${JSON.stringify(options.importFrom ?? './facet.fixtures.js')};`, '', `test(${JSON.stringify(name)}, async ({ screen }) => {`, ...body, '});', ''].join('\n');
  if (template === 'standalone') return [
    `import { createFacetHarness } from ${JSON.stringify(options.importFrom ?? 'facet/src/testing/index.js')};`, '',
    `const harness = await createFacetHarness({ directory: process.env.FACET_DATA_DIR ?? '.facet-test', sdkUrl: process.env.FACET_SDK_URL });`,
    'try {', '  const screen = harness.screen();', ...body.map(value => `  ${value}`), '} finally {', '  await harness.stop();', '}', '',
  ].join('\n');
  return [
    `import { test } from 'vitest';`, `import { createFacetHarness, expect } from ${JSON.stringify(options.importFrom ?? 'facet/src/testing/index.js')};`, '',
    `test(${JSON.stringify(name)}, async () => {`, `  const harness = await createFacetHarness({ directory: '.facet-test', sdkUrl: process.env.FACET_SDK_URL });`,
    '  try {', '    const screen = harness.screen();', ...body.map(value => `  ${value}`), '  } finally {', '    await harness.stop();', '  }', '});', '',
  ].join('\n');
}
