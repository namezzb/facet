import { inspection } from '../../contracts/inspection.js';
import { FacetError } from '../../contracts/errors.js';
import { indexObservation } from '../../contracts/observation-validation.js';
import type { Observation } from '../../contracts/observation.js';
import { normalizePaintEvidence } from '../../contracts/visual/paint-evidence.js';
import { normalizeRenderEvidence } from '../../contracts/visual/render-evidence.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { categories, object, projectTree } from '../../shared/visual-projection.js';
import { computeNodeSpacing, projectNodeSpacing } from './spacing.js';

function get(snapshot: Observation, ref: string) {
  indexObservation(snapshot);
  const node = snapshot.nodes.find(n => n.ref === ref);
  if (!node) throw new FacetError('E_NODE_NOT_FOUND', 'Node is absent from this snapshot');
  return node;
}
export function inspectionPlugin(): PluginDefinition {
  return { id: 'builtin.inspection', title: '离线分析', description: '迁移边距、关联数据继承、视觉事实与快照差异。', provides: [inspection], requires: [],
    load: async () => ({ activate(ctx) { ctx.provide(inspection, {
      spacing(snapshot, ref) {
        const original = get(snapshot, ref); const { nodes } = projectTree(snapshot);
        const node = nodes.get(ref)!; const parent = original.parent ? nodes.get(original.parent)! : null;
        return { basis: 'geometry-only', unit: snapshot.screen.unit, result: projectNodeSpacing(computeNodeSpacing(node, parent, { x: 0, y: 0, w: snapshot.screen.width, h: snapshot.screen.height }), new Map([...nodes].map(([ref, n]) => [n.identity.runtimeId, ref]))) };
      },
      associated(snapshot, ref) {
        let node = get(snapshot, ref); const byRef = new Map(snapshot.nodes.map(n => [n.ref, n]));
        const seen = new Set<string>(); const data: unknown[] = []; let inherited = false;
        const shared = object(snapshot.metadata.sharedAssociatedData) ? snapshot.metadata.sharedAssociatedData : {};
        // Migrated nearest-ancestor/per-category scope rules; opaque namespaces remain intact.
        for (;;) {
          for (const category of categories(node.attributes.associatedData)) {
            if (seen.has(category.name) || inherited && (category.scope ?? node.attributes.associatedDataScope) !== 'subtree') continue;
            seen.add(category.name);
            const fields = category.ref ? Object.hasOwn(shared, category.ref) ? shared[category.ref] : undefined : category.fields;
            data.push({ category: structuredClone(category), sourceRef: node.ref, inherited, resolved: fields !== undefined, fields: fields === undefined ? null : structuredClone(fields) });
          }
          if (!node.parent) break; node = byRef.get(node.parent)!; inherited = true;
        }
        return { ref, data };
      },
      visual(snapshot, ref) {
        const node = get(snapshot, ref);
        return { ref, paint: normalizePaintEvidence(node.attributes.paintEvidence, node.children.length, snapshot.target.platform === 'android' ? snapshot.screen.scale : 1) ?? null, render: normalizeRenderEvidence(node.attributes.renderEvidence, snapshot.target.platform === 'android' ? snapshot.screen.scale : 1) ?? null, touchDispatch: node.attributes.touchDispatch ?? null, geometry: node.frame, state: node.state, attributes: structuredClone(node.attributes) };
      },
      diff(before, after) {
        indexObservation(before); indexObservation(after);
        if (before.target.id !== after.target.id) throw new FacetError('E_DIFF_TARGET', 'Snapshots belong to different targets');
        const matches = new Map<string, typeof after.nodes>();
        for (const n of after.nodes) { const key = n.stablePath; const list = matches.get(key) ?? []; list.push(n); matches.set(key, list); }
        const used = new Set<string>(); const changes: unknown[] = [];
        for (const a of before.nodes) {
          const identity = before.sessionId === after.sessionId && a.runtimeId ? after.nodes.filter(b => b.runtimeId === a.runtimeId) : [];
          const candidates = identity.length ? identity : matches.get(a.stablePath) ?? [];
          if (candidates.length !== 1 || used.has(candidates[0]!.ref)) { changes.push({ beforeRef: a.ref, state: candidates.length ? 'ambiguous' : 'removed' }); continue; }
          const b = candidates[0]!; used.add(b.ref);
          const fields = (['frame', 'text', 'label', 'state', 'attributes'] as const).filter(k => JSON.stringify(a[k]) !== JSON.stringify(b[k])).map(field => ({ field, before: a[field], after: b[field] }));
          if (fields.length) changes.push({ beforeRef: a.ref, afterRef: b.ref, basis: identity.length ? 'runtimeId' : 'stablePath', state: 'changed', fields });
        }
        for (const node of after.nodes) if (!used.has(node.ref)) changes.push({ afterRef: node.ref, state: 'added' });
        return { before: before.id, after: after.id, changes };
      },
    }); } }),
  };
}
