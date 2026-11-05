// Public replay format deliberately uses existing Facet actions/queries; no implicit coordinate conversion.
const selector = { type: 'object' };
const action = { oneOf: [
  { type: 'object', properties: { kind: { enum: ['tap', 'doubleTap', 'clear'] } }, required: ['kind'], additionalProperties: false },
  { type: 'object', properties: { kind: { const: 'longPress' }, durationMs: { type: 'integer', minimum: 1, maximum: 60000 } }, required: ['kind'], additionalProperties: false },
  { type: 'object', properties: { kind: { const: 'fill' }, text: { type: 'string', maxLength: 10000 } }, required: ['kind', 'text'], additionalProperties: false },
  { type: 'object', properties: { kind: { const: 'key' }, key: { enum: ['backspace', 'enter'] } }, required: ['kind', 'key'], additionalProperties: false },
  { type: 'object', properties: { kind: { const: 'swipe' }, direction: { enum: ['up', 'down', 'left', 'right'] }, distance: { type: 'string', minLength: 1, maxLength: 32 }, durationMs: { type: 'integer', minimum: 1, maximum: 60000 } }, required: ['kind', 'direction', 'distance'], additionalProperties: false },
] };
export const replayScriptSchema = { type: 'object', properties: { schema: { const: 'facet.replay.v1' }, steps: { type: 'array', minItems: 1, maxItems: 100, items: { oneOf: [
  { type: 'object', properties: { kind: { const: 'action' }, selector, action }, required: ['kind', 'selector', 'action'], additionalProperties: false },
  { type: 'object', properties: { kind: { const: 'wait' }, selector, condition: { enum: ['present', 'absent', 'focused'] } }, required: ['kind', 'selector', 'condition'], additionalProperties: false },
  { type: 'object', properties: { kind: { const: 'assert' }, selector, count: { type: 'integer', minimum: 0, maximum: 50000 } }, required: ['kind', 'selector', 'count'], additionalProperties: false },
  { type: 'object', properties: { kind: { const: 'snapshot' }, title: { type: 'string', maxLength: 256 } }, required: ['kind'], additionalProperties: false },
] } } }, required: ['schema', 'steps'], additionalProperties: false };
