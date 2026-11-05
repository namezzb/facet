import { RE2JS } from 're2js';
import { FacetError } from '../../contracts/errors.js';
import type { Observation, ObservedNode } from '../../contracts/observation.js';
import type { MatchField, PickStrategy, Selector, StateField, TextPattern } from '../../contracts/query.js';

const fields = ['ref', 'runtimeId', 'testId', 'role', 'label', 'text', 'type', 'placeholder', 'value', 'source', 'stablePath', 'semantic', 'accessibilityName'];
const states = ['localHidden', 'enabled', 'clickable', 'editable', 'focused', 'selected', 'checked', 'scrollable', 'longClickable', 'visible', 'occluded'];
const picks = ['first', 'last', 'largest', 'smallest', 'topmost', 'leftmost', 'bottommost', 'rightmost'];
const bad = (message: string): never => { throw new FacetError('E_SELECTOR_BAD_ARGS', message); };
const object = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === 'object' && !Array.isArray(v);

function pattern(input: TextPattern): (text: string) => boolean {
  if (typeof input === 'string') {
    if (input.length > 4096) bad('Text pattern too long');
    return text => text === input;
  }
  if (!object(input)) bad('Expected text pattern');
  if (input.kind === 'string') {
    if (typeof input.value !== 'string' || input.value.length > 4096 || typeof input.exact !== 'boolean'
      || (input.ignoreCase !== undefined && typeof input.ignoreCase !== 'boolean')) bad('Invalid string pattern');
    const expected = input.ignoreCase ? input.value.toLowerCase() : input.value;
    return text => { const actual = input.ignoreCase ? text.toLowerCase() : text; return input.exact ? actual === expected : actual.includes(expected); };
  }
  if (input.kind !== 'regex' || typeof input.source !== 'string' || input.source.length > 512) bad('Invalid regex pattern');
  const flags = input.flags ?? '';
  if (typeof flags !== 'string' || [...flags].some(f => !'ims'.includes(f)) || new Set(flags).size !== flags.length) bad('Only unique i/m/s flags are allowed');
  try {
    const compiled = RE2JS.compile(input.source, (flags.includes('i') ? RE2JS.CASE_INSENSITIVE : 0) | (flags.includes('m') ? RE2JS.MULTILINE : 0) | (flags.includes('s') ? RE2JS.DOTALL : 0));
    return text => compiled.test(text);
  } catch (error) { throw new FacetError('E_SELECTOR_BAD_PATTERN', String(error)); }
}

/** Validates relations before any selector can traverse an imported snapshot. */
export function indexObservation(snapshot: Observation): Map<string, ObservedNode> {
  if (!snapshot || typeof snapshot.id !== 'string' || !Array.isArray(snapshot.nodes) || snapshot.nodes.length > 50000 || !Array.isArray(snapshot.roots)) bad('Invalid snapshot');
  const nodes = new Map<string, ObservedNode>();
  for (const node of snapshot.nodes) {
    if (!node || typeof node.ref !== 'string' || !node.ref.startsWith(`${snapshot.id}/`) || nodes.has(node.ref)
      || !Array.isArray(node.children) || !object(node.state) || !object(node.attributes)) bad('Invalid or duplicate node');
    nodes.set(node.ref, node);
  }
  const roots = new Set(snapshot.roots);
  if (roots.size !== snapshot.roots.length || [...roots].some(ref => !nodes.has(ref))) bad('Invalid roots');
  for (const node of nodes.values()) {
    if ((node.parent === null) !== roots.has(node.ref)) bad('Root/parent mismatch');
    if (node.parent !== null && !nodes.get(node.parent)?.children.includes(node.ref)) bad('Missing parent relation');
    if (new Set(node.children).size !== node.children.length || node.children.some(ref => nodes.get(ref)?.parent !== node.ref)) bad('Invalid child relation');
    let parent = node.parent;
    for (let depth = 0; parent !== null; depth++) {
      if (depth > 128 || !nodes.has(parent) || parent === node.ref) bad('Invalid tree depth or cycle');
      parent = nodes.get(parent)!.parent;
    }
  }
  const ordered = new Map<string, ObservedNode>();
  const stack = [...snapshot.roots].reverse();
  while (stack.length) {
    const ref = stack.pop()!;
    const node = nodes.get(ref)!;
    ordered.set(ref, node);
    stack.push(...[...node.children].reverse());
  }
  return ordered;
}

function values(node: ObservedNode, by: MatchField): string[] {
  if (by === 'semantic') return ['text', 'label', 'placeholder', 'value', 'testId', 'type'].flatMap(field => values(node, field as MatchField));
  const value = ['role', 'placeholder', 'value'].includes(by) ? node.attributes[by] : node[by as keyof ObservedNode];
  return typeof value === 'string' ? [value] : [];
}
function state(node: ObservedNode, key: StateField): boolean | null {
  if (key === 'visible' || key === 'occluded') throw new FacetError('E_SELECTOR_STATE_NOT_OBSERVABLE', `${key} requires a rendering/input evidence provider`);
  const value = Object.hasOwn(node.state, key) ? node.state[key as keyof ObservedNode['state']] : node.attributes[key === 'longClickable' ? 'longClick' : key];
  return typeof value === 'boolean' ? value : null;
}

export function evaluate(snapshot: Observation, selector: Selector): ObservedNode[] {
  const indexed = indexObservation(snapshot);
  const orderedNodes = [...indexed.values()];
  // Relations use parent references. stablePath is descriptive, never parsed as ancestry.
  const ancestors = (ref: string): string[] => {
    const result: string[] = [];
    let parent = indexed.get(ref)!.parent;
    while (parent !== null) { result.push(parent); parent = indexed.get(parent)!.parent; }
    return result;
  };
  const matchers = new Map<TextPattern, (text: string) => boolean>();
  const prepare = (p: TextPattern) => { matchers.set(p, pattern(p)); };
  let expressions = 0;
  const validate = (expr: Selector, depth = 0): void => {
    if (!object(expr) || ++expressions > 128 || depth > 16) bad('Selector exceeds expression/depth budget');
    const child = (s: Selector) => validate(s, depth + 1);
    switch (expr.op) {
      case 'all': return;
      case 'match': if (!fields.includes(expr.by)) bad('Unknown match field'); prepare(expr.value); return;
      case 'and': case 'or': if (!Array.isArray(expr.items) || expr.items.length === 0) bad('Expected nonempty selector list'); expr.items.forEach(child); return;
      case 'descendant': child(expr.parent); child(expr.child); return;
      case 'index': if (!Number.isSafeInteger(expr.index) || expr.index < 0) bad('index must be nonnegative'); child(expr.base); return;
      case 'pick': if (!picks.includes(expr.strategy)) bad('Unknown pick strategy'); child(expr.base); return;
      case 'filter':
        child(expr.base);
        if (expr.has !== undefined) child(expr.has);
        if (expr.hasNot !== undefined) child(expr.hasNot);
        if (expr.hasText !== undefined) prepare(expr.hasText);
        if (expr.hasNotText !== undefined) prepare(expr.hasNotText);
        if (expr.state !== undefined) {
          if (!object(expr.state)) bad('Expected state map');
          for (const [key, value] of Object.entries(expr.state)) {
            if (!states.includes(key) || typeof value !== 'boolean') bad('Unknown or invalid state');
            if (key === 'visible' || key === 'occluded') throw new FacetError('E_SELECTOR_STATE_NOT_OBSERVABLE', `${key} requires a rendering/input evidence provider`);
          }
        }
        return;
      default: bad('Unknown selector operation');
    }
  };
  validate(selector);
  const all = orderedNodes.map(n => n.ref);
  const test = (node: ObservedNode, field: MatchField, p: TextPattern) => values(node, field).some(matchers.get(p)!);
  const parentSet = (matches: Set<string>) => new Set([...matches].flatMap(ancestors));
  const textSet = (p: TextPattern) => {
    const own = new Set(orderedNodes.filter(n => test(n, 'text', p)).map(n => n.ref));
    return new Set([...own, ...parentSet(own)]);
  };
  const run = (expr: Selector): Set<string> => {
    switch (expr.op) {
      case 'all': return new Set(all);
      case 'match': {
        const matches = (field: MatchField) => new Set(orderedNodes.filter(n => test(n, field, expr.value)).map(n => n.ref));
        if (expr.by !== 'accessibilityName') return matches(expr.by);
        const ids = matches('testId'); return ids.size ? ids : matches('label');
      }
      case 'and': { const sets = expr.items.map(run); return new Set(all.filter(ref => sets.every(s => s.has(ref)))); }
      case 'or': return new Set(expr.items.flatMap(e => [...run(e)]));
      case 'descendant': { const parents = run(expr.parent); return new Set([...run(expr.child)].filter(ref => ancestors(ref).some(p => parents.has(p)))); }
      case 'index': { const selected = run(expr.base); const ref = all.filter(r => selected.has(r))[expr.index]; return new Set(ref ? [ref] : []); }
      case 'pick': { const selected = run(expr.base); const ordered = orderedNodes.filter(n => selected.has(n.ref)); return new Set(pick(ordered, expr.strategy).map(n => n.ref)); }
      case 'filter': {
        const base = run(expr.base);
        const has = expr.has ? parentSet(run(expr.has)) : null;
        const hasNot = expr.hasNot ? parentSet(run(expr.hasNot)) : null;
        const hasText = expr.hasText !== undefined ? textSet(expr.hasText) : null;
        const hasNotText = expr.hasNotText !== undefined ? textSet(expr.hasNotText) : null;
        return new Set([...base].filter(ref => (!has || has.has(ref)) && (!hasNot || !hasNot.has(ref))
          && (!hasText || hasText.has(ref)) && (!hasNotText || !hasNotText.has(ref))
          && Object.entries(expr.state ?? {}).every(([key, expected]) => state(indexed.get(ref)!, key as StateField) === expected)));
      }
    }
  };
  const selected = run(selector);
  return orderedNodes.filter(node => selected.has(node.ref));
}

function pick(nodes: ObservedNode[], strategy: PickStrategy): ObservedNode[] {
  if (!nodes.length) return [];
  if (strategy === 'first') return nodes.slice(0, 1);
  if (strategy === 'last') return nodes.slice(-1);
  if (nodes.some(n => !n.frame)) throw new FacetError('E_GEOMETRY_UNKNOWN', 'Cannot compare candidates with missing geometry');
  const score = (node: ObservedNode) => {
    const f = node.frame!;
    switch (strategy) {
      case 'largest': return -f.width * f.height;
      case 'smallest': return f.width * f.height;
      case 'topmost': return f.y;
      case 'leftmost': return f.x;
      case 'bottommost': return -(f.y + f.height);
      case 'rightmost': return -(f.x + f.width);
    }
  };
  return [...nodes].sort((a, b) => score(a) - score(b)).slice(0, 1);
}
