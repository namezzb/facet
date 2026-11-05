import { FacetError } from './errors.js';
import type { Observation, ObservedNode } from './observation.js';
const object = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === 'object' && !Array.isArray(v);
const invalid = (message: string): never => { throw new FacetError('E_SNAPSHOT_INVALID', message); };

/** Validates relations before any selector can traverse an imported snapshot. */
export function indexObservation(snapshot: Observation): Map<string, ObservedNode> {
  if (!snapshot || typeof snapshot.id !== 'string' || !Array.isArray(snapshot.nodes) || snapshot.nodes.length > 50000 || !Array.isArray(snapshot.roots)) invalid('Invalid snapshot');
  const nodes = new Map<string, ObservedNode>();
  for (const node of snapshot.nodes) {
    if (!node || typeof node.ref !== 'string' || !node.ref.startsWith(`${snapshot.id}/`) || nodes.has(node.ref)
      || !Array.isArray(node.children) || !object(node.state) || !object(node.attributes)) invalid('Invalid or duplicate node');
    nodes.set(node.ref, node);
  }
  const roots = new Set(snapshot.roots);
  if (roots.size !== snapshot.roots.length || [...roots].some(ref => !nodes.has(ref))) invalid('Invalid roots');
  for (const node of nodes.values()) {
    if ((node.parent === null) !== roots.has(node.ref)) invalid('Root/parent mismatch');
    if (node.parent !== null && !nodes.get(node.parent)?.children.includes(node.ref)) invalid('Missing parent relation');
    if (new Set(node.children).size !== node.children.length || node.children.some(ref => nodes.get(ref)?.parent !== node.ref)) invalid('Invalid child relation');
    let parent = node.parent;
    for (let depth = 0; parent !== null; depth++) {
      if (depth > 128 || !nodes.has(parent) || parent === node.ref) invalid('Invalid tree depth or cycle');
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

