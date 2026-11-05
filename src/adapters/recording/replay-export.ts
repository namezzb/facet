/** Convert captured interactions once for CLI and MCP. Does not read files or operate devices. */
export interface ReplayExportInput {
  steps: Array<{ selector?: unknown; interaction?: { kind?: string; point?: { x: number; y: number }; text?: string; key?: string; direction?: string; distance?: number } }>;
}
export function buildReplayScript(interactions: ReplayExportInput): { script: { version: number; steps: Record<string, unknown>[] }; coordinateSteps: number; assertCount: number } {
  // Map SDK input kinds to replay action names
  const kindToAction: Record<string, string> = {
    tap: 'tap', doubleTap: 'double-tap', longPress: 'long-press',
    swipe: 'swipe', text: 'type-text', textInput: 'type-text',
    key: 'press-key', keyPress: 'press-key',
  };

  // Convert to replay format — prefer selector (portable) over coordinates
  const steps = interactions.steps;
  const replaySteps = steps.map((step, idx) => {
    const interaction = step.interaction;
    const rawKind = interaction?.kind ?? 'tap';
    const action = kindToAction[rawKind] ?? rawKind;
    const out: Record<string, unknown> = { action };
    if (step.selector) {
      out.selector = step.selector;
    } else if (interaction?.point) {
      out.x = interaction.point.x;
      out.y = interaction.point.y;
    }
    if (interaction?.text) out.text = interaction.text;
    if (interaction?.key) out.key = interaction.key;
    if (interaction?.direction) out.direction = interaction.direction;
    if (interaction?.distance) out.distance = interaction.distance;

    // auto-generate waitAfter for tap actions when next step has a selector
    if (idx + 1 < steps.length && (action === 'tap' || action === 'double-tap' || action === 'long-press')) {
      const next = steps[idx + 1]!;
      const nextSelector = next.selector;
      if (nextSelector) {
        out.waitAfter = { selector: nextSelector, timeout: 5000 };
      }
    }

    return out;
  });

  // auto-generate assert steps after type-text (verify input took effect)
  const withAsserts: Record<string, unknown>[] = [];
  for (const step of replaySteps) {
    withAsserts.push(step);
    if (step.action === 'type-text' && step.text) {
      // find the most recent tap's selector as the target input field
      let inputSelector: unknown = null;
      for (let j = withAsserts.length - 2; j >= 0; j--) {
        const prev = withAsserts[j]!;
        if (prev.action === 'tap' && prev.selector) {
          inputSelector = prev.selector;
          break;
        }
      }
      if (inputSelector) {
        withAsserts.push({
          action: 'assert',
          selector: inputSelector,
          expect: { text: step.text },
        });
      }
    }
  }
  const finalSteps = withAsserts;
  const withCoords = finalSteps.filter((s) => s.x !== undefined).length;
  return { script: { version: 1, steps: finalSteps }, coordinateSteps: withCoords, assertCount: finalSteps.filter((s) => s.action === 'assert').length };
}
