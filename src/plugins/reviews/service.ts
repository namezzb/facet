import { createHash, randomUUID } from 'node:crypto';
import type { Evidence } from '../../contracts/evidence.js';
import { FacetError } from '../../contracts/errors.js';
import type { ReviewActor, ReviewChange, ReviewDraft, ReviewRecord, Reviews } from '../../contracts/reviews.js';
import { REVIEW_STATUSES, REVIEW_STATUS_TRANSITIONS } from '../../adapters/reviews/status.js';
import * as valid from '../../adapters/reviews/validation.js';
import { buildReviewOverlaySvg } from '../../adapters/reviews/overlay.js';
import { zipAsync, unzipAsync } from '../../shared/zip.js';
import { ReviewStore, type ReviewData } from './store.js';

const hash = (bytes: Uint8Array | string) => createHash('sha256').update(bytes).digest('hex');
const bundleLimit = 64 * 1024 * 1024;
const evidenceIds = (rows: ReviewRecord[]) => [...new Set(rows.flatMap(r => [r.evidenceId, ...r.verifications.map(v => v.evidenceId)]))];
function find(data: ReviewData, id: string, revision?: number): ReviewRecord {
  valid.uuid(id);
  const row = data.records.find(r => r.id === id); if (!row) valid.fail(`Review not found: ${id}`, 'E_REVIEW_NOT_FOUND');
  if (revision !== undefined) { valid.integer(revision); if (row.revision !== revision) valid.fail(`Revision changed: current ${row.revision}`, 'E_REVIEW_CONFLICT'); }
  return row;
}
function draft(input: ReviewDraft): void {
  if (!valid.object(input)) valid.fail('Expected review draft');
  if (typeof input.requestId !== 'string' || !/^[a-zA-Z0-9_-]{1,96}$/.test(input.requestId)) valid.fail('requestId must be 1..96 letters/digits/_/-');
  valid.uuid(input.evidenceId); valid.string(input.text); valid.shape(input.shape);
  if (input.type !== undefined && !['bug', 'change_request', 'question', 'note'].includes(input.type)) valid.fail('Invalid review type');
  if (input.style !== undefined) valid.style(input.style);
}

export class ReviewService implements Reviews {
  private readonly store: ReviewStore;
  constructor(directory: string, private readonly evidence: Evidence, private readonly lifetime: AbortSignal) { this.store = new ReviewStore(directory, lifetime); }
  close(): Promise<void> { return this.store.close(); }
  list(filter: Parameters<Reviews['list']>[0] = {}) {
    if (filter.evidenceId !== undefined) valid.uuid(filter.evidenceId);
    if (filter.status !== undefined && (!Array.isArray(filter.status) || filter.status.some(s => !REVIEW_STATUSES.includes(s)))) valid.fail('Invalid status filter');
    return this.store.run(false, async data => {
      const ids = new Set((await this.evidence.list()).map(r => r.id));
      return data.records.filter(r => (!filter.evidenceId || r.evidenceId === filter.evidenceId) && (!filter.status?.length || filter.status.includes(r.status))).map(r => ({ ...r, evidenceMissing: !ids.has(r.evidenceId) || r.verifications.some(v => !ids.has(v.evidenceId)) }));
    });
  }
  get(id: string) { return this.store.run(false, data => find(data, id)); }
  create(input: ReviewDraft, actor: ReviewActor) {
    input = structuredClone(input); valid.actor(actor); draft(input);
    const inputHash = hash(JSON.stringify({ input, actor }));
    return this.store.run(true, async data => {
      const existing = data.records.find(r => r.origin.storeId === data.storeId && r.requestId === input.requestId);
      if (existing) { if (existing.inputHash !== inputHash) valid.fail('requestId belongs to different review input', 'E_REQUEST_REUSE'); return existing; }
      if (data.records.length >= 5000) valid.fail('Review store is full');
      const { snapshot } = await this.evidence.load(input.evidenceId);
      const at = new Date().toISOString(); const id = randomUUID();
      const row: ReviewRecord = {
        id, origin: { storeId: data.storeId, id }, provenance: 'local', requestId: input.requestId, inputHash,
        revision: 1, ordinal: data.nextOrdinal++, evidenceId: input.evidenceId, snapshotId: snapshot.id, target: snapshot.target,
        coordinateUnit: snapshot.screen.unit, type: input.type ?? 'note', text: input.text, shape: input.shape,
        ...(input.style ? { style: input.style } : {}), bindings: valid.bind(input, snapshot), measurements: valid.measurements(input.measurements ?? [], snapshot),
        status: 'open', execution: 'idle', stale: false, createdAt: at, updatedAt: at, createdBy: actor,
        comments: [], history: [], verifications: [], ext: {},
      };
      valid.record(row); await this.evidence.pin(input.evidenceId, true); data.records.push(row); return row;
    });
  }
  change(id: string, revision: number, change: ReviewChange, actor: ReviewActor) {
    change = structuredClone(change); valid.actor(actor);
    return this.store.run(true, async data => {
      const row = find(data, id, revision); const at = new Date().toISOString();
      if (!valid.object(change)) valid.fail('Expected review change');
      switch (change.kind) {
        case 'edit': {
          if (change.text !== undefined) { valid.string(change.text); row.text = change.text; }
          if (change.style !== undefined) { valid.style(change.style); row.style = change.style; }
          if (change.shape !== undefined || change.nodes !== undefined || change.scope !== undefined || change.measurements !== undefined) {
            const { snapshot } = await this.evidence.load(row.evidenceId);
            if (change.shape !== undefined) { valid.shape(change.shape); row.shape = change.shape; }
            if (change.shape !== undefined || change.nodes !== undefined || change.scope !== undefined) {
              row.bindings = valid.bind({ shape: row.shape,
                ...(change.nodes ? { nodes: change.nodes } : change.shape === undefined && row.bindings.source === 'manual-override' ? { nodes: row.bindings.nodes.map(n => ({ ref: n.ref, role: n.role })) } : {}),
                ...(change.scope ? { scope: change.scope } : {}) }, snapshot);
            }
            if (change.measurements !== undefined) row.measurements = valid.measurements(change.measurements, snapshot);
          }
          break;
        }
        case 'comment': valid.string(change.text); row.comments.push({ id: randomUUID(), at, actor, text: change.text }); break;
        case 'status': {
          if (change.note !== undefined) valid.string(change.note, 8192, true);
          if (change.status !== undefined) {
            if (!REVIEW_STATUSES.includes(change.status)) valid.fail('Unknown review status');
            if (actor === 'agent' && !['open', 'fixed-pending-review'].includes(change.status)) valid.fail('Agent may only set open/fixed-pending-review', 'E_REVIEW_ACTOR');
            if (change.status !== row.status && !REVIEW_STATUS_TRANSITIONS[row.status].includes(change.status)) valid.fail(`Invalid status transition ${row.status} -> ${change.status}`);
            if (change.status === 'verified' && change.verification?.outcome !== 'passed') valid.fail('Verified requires an explicit passed verification with evidence');
          }
          if (change.verification !== undefined) {
            valid.verification(change.verification);
            if (actor === 'agent' && change.verification.method === 'user-confirmed') valid.fail('Agent cannot report user confirmation', 'E_REVIEW_ACTOR');
            const { snapshot } = await this.evidence.load(change.verification.evidenceId);
            if (snapshot.target.appId !== row.target.appId || snapshot.target.platform !== row.target.platform) valid.fail('Verification evidence belongs to another app/platform');
            await this.evidence.pin(change.verification.evidenceId, true);
            row.verifications.push({ ...change.verification, at, actor });
          }
          if (change.status !== undefined && change.status !== row.status) { row.history.push({ from: row.status, to: change.status, at, actor, note: change.note ?? change.verification?.note ?? '' }); row.status = change.status; }
          if (change.execution !== undefined) { if (!['idle', 'submitted', 'failed'].includes(change.execution)) valid.fail('Invalid execution state'); row.execution = change.execution; }
          if (change.stale !== undefined) { if (typeof change.stale !== 'boolean') valid.fail('stale must be boolean'); row.stale = change.stale; }
          break;
        }
        default: valid.fail('Unknown review change');
      }
      row.revision++; row.updatedAt = at; valid.record(row); return row;
    });
  }
  remove(id: string, revision: number) { return this.store.run(true, data => { const row = find(data, id, revision); data.records.splice(data.records.indexOf(row), 1); }); }
  setExtension(id: string, revision: number, pluginId: string, value: Record<string, unknown> | null) {
    if (!/^[a-z][a-z0-9._-]{1,95}$/.test(pluginId) || ['constructor', 'prototype', '__proto__'].includes(pluginId) || (value !== null && !valid.object(value))) valid.fail('Invalid extension slot');
    value = structuredClone(value);
    return this.store.run(true, data => {
      const row = find(data, id, revision);
      if (value === null) delete row.ext[pluginId]; else row.ext[pluginId] = value;
      row.revision++; row.updatedAt = new Date().toISOString(); valid.record(row); return row;
    });
  }
  overlay(evidenceId: string) {
    valid.uuid(evidenceId);
    return this.store.run(false, async data => {
      const { snapshot } = await this.evidence.load(evidenceId);
      return { mimeType: 'image/svg+xml' as const, svg: buildReviewOverlaySvg(data.records.filter(r => r.evidenceId === evidenceId), { imageWidth: snapshot.screen.width, imageHeight: snapshot.screen.height, scaleX: 1, scaleY: 1 }), coordinateSpace: 'screen-logical' as const, unit: snapshot.screen.unit };
    });
  }
  export(ids: string[]) {
    if (!Array.isArray(ids) || !ids.length || ids.length > 100 || new Set(ids).size !== ids.length) valid.fail('Export 1..100 unique review ids');
    return this.store.run(false, async data => {
      const rows = ids.map(id => find(data, id));
      const refs = evidenceIds(rows); if (refs.length > 8) valid.fail('A bundle may reference at most 8 evidence packages');
      const files: Record<string, Uint8Array> = {};
      const entries: Array<{ id: string; bytes: number; sha256: string }> = []; let size = 0; let innerBytes = 0;
      for (const id of refs) {
        this.lifetime.throwIfAborted();
        const bytes = await this.evidence.export(id); size += bytes.byteLength; if (size > bundleLimit) valid.fail('Review bundle exceeds 64 MiB');
        await unzipAsync(bytes, { filter(entry) { innerBytes += entry.originalSize; if (innerBytes > bundleLimit) valid.fail('Nested evidence expands beyond 64 MiB'); return false; } });
        files[`evidence/${id}.zip`] = bytes; entries.push({ id, bytes: bytes.byteLength, sha256: hash(bytes) });
        const { snapshot } = await this.evidence.load(id);
        files[`overlays/${id}.svg`] = Buffer.from(buildReviewOverlaySvg(rows.filter(r => r.evidenceId === id), { imageWidth: snapshot.screen.width, imageHeight: snapshot.screen.height, scaleX: 1, scaleY: 1 }));
      }
      files['reviews.json'] = Buffer.from(JSON.stringify({ schema: 'facet.review-bundle.v1', items: rows, evidence: entries }));
      if (Object.values(files).reduce((n, bytes) => n + bytes.byteLength, 0) > bundleLimit) valid.fail('Review bundle exceeds 64 MiB');
      const archive = await zipAsync(files, { level: 6 }); if (archive.byteLength > bundleLimit) valid.fail('Review archive exceeds 64 MiB'); return archive;
    });
  }
  import(bytes: Uint8Array) {
    bytes = Uint8Array.from(bytes); if (bytes.byteLength > bundleLimit) valid.fail('Review archive exceeds 64 MiB');
    const createdEvidenceIds: string[] = [];
    return this.store.run(true, async data => {
      let expanded = 0; const seen = new Set<string>();
      const files = await unzipAsync(bytes, { filter(entry) {
        if (seen.has(entry.name) || (entry.name !== 'reviews.json' && !/^(evidence\/[0-9a-f-]{36}\.zip|overlays\/[0-9a-f-]{36}\.svg)$/.test(entry.name))) valid.fail('Unexpected or repeated archive entry');
        seen.add(entry.name); expanded += entry.originalSize;
        if (seen.size > 17 || expanded > bundleLimit || (entry.name === 'reviews.json' && entry.originalSize > valid.MAX_STORE_BYTES)) valid.fail('Review archive expands beyond budget'); return true;
      } });
      if (!files['reviews.json']) valid.fail('Missing review bundle manifest');
      const bundle: unknown = JSON.parse(Buffer.from(files['reviews.json']).toString());
      if (!valid.object(bundle) || bundle.schema !== 'facet.review-bundle.v1' || !Array.isArray(bundle.items) || !bundle.items.length || bundle.items.length > 100 || !Array.isArray(bundle.evidence) || bundle.evidence.length > 8) valid.fail('Invalid review bundle');
      bundle.items.forEach(valid.record);
      const rows = bundle.items as ReviewRecord[]; const refs = evidenceIds(rows);
      if (refs.length !== bundle.evidence.length || new Set(rows.map(r => `${r.origin.storeId}/${r.origin.id}`)).size !== rows.length) valid.fail('Duplicate origin or missing evidence references');
      const archives = new Map<string, Uint8Array>();
      for (const entry of bundle.evidence) {
        if (!valid.object(entry)) valid.fail('Invalid evidence entry'); valid.uuid(entry.id);
        const payload = files[`evidence/${entry.id}.zip`];
        if (!refs.includes(entry.id) || archives.has(entry.id) || !payload || payload.byteLength !== entry.bytes || hash(payload) !== entry.sha256) valid.fail('Evidence digest/reference mismatch');
        archives.set(entry.id, payload);
      }
      if (Object.keys(files).some(name => name !== 'reviews.json' && !refs.some(id => name === `evidence/${id}.zip` || name === `overlays/${id}.svg`))) valid.fail('Unreferenced bundle file');
      // Bound the total inner expansion before any evidence is persisted. Evidence validates its own format/hash.
      let innerBytes = 0;
      for (const payload of archives.values()) await unzipAsync(payload, { filter(entry) { innerBytes += entry.originalSize; if (innerBytes > bundleLimit) valid.fail('Nested evidence expands beyond 64 MiB'); return false; } });
      const skipped: string[] = []; const incoming = rows.filter(row => {
        if (data.records.some(r => r.origin.storeId === row.origin.storeId && r.origin.id === row.origin.id)) { skipped.push(row.id); return false; } return true;
      });
      if (data.records.length + incoming.length > 5000) valid.fail('Review store is full');
      const mapping = new Map<string, string>();
      try {
        for (const id of evidenceIds(incoming)) {
          this.lifetime.throwIfAborted();
          const summary = await this.evidence.import(archives.get(id)!); createdEvidenceIds.push(summary.id);
          await this.evidence.pin(summary.id, true); mapping.set(id, summary.id);
        }
        const imported: ReviewRecord[] = [];
        for (const row of incoming) {
          const id = randomUUID(); const evidenceId = mapping.get(row.evidenceId)!;
          const { snapshot } = await this.evidence.load(evidenceId);
          if (snapshot.id !== row.snapshotId || (['id', 'appId', 'platform', 'deviceId'] as const).some(key => snapshot.target[key] !== row.target[key]) || snapshot.screen.unit !== row.coordinateUnit) valid.fail('Review does not match embedded evidence');
          const importedRow: ReviewRecord = { ...row, id, provenance: 'imported', revision: 1, evidenceId,
            bindings: valid.bind({ shape: row.shape, nodes: row.bindings.nodes.map(n => ({ ref: n.ref, role: n.role })), scope: row.bindings.scope }, snapshot),
            measurements: valid.measurements(row.measurements, snapshot),
            verifications: row.verifications.map(v => ({ ...v, evidenceId: mapping.get(v.evidenceId)! })) };
          for (const v of importedRow.verifications) { const proof = await this.evidence.load(v.evidenceId); if (proof.snapshot.target.appId !== row.target.appId || proof.snapshot.target.platform !== row.target.platform) valid.fail('Verification belongs to another app/platform'); }
          valid.record(importedRow); data.records.push(importedRow); data.nextOrdinal = Math.max(data.nextOrdinal, row.ordinal + 1); imported.push(importedRow);
        }
        return { imported, skipped };
      } catch (error) {
        throw new FacetError('E_REVIEW_IMPORT', String(error), { createdEvidenceIds, note: 'Evidence and reviews are separate stores. Imported evidence may remain pinned after failure.' });
      }
    }).catch(error => {
      if (!createdEvidenceIds.length) throw error;
      throw new FacetError('E_REVIEW_IMPORT', String(error), { createdEvidenceIds,
        note: 'Imported evidence may remain pinned. If final commit/cleanup failed, inspect the review list before removing evidence.' });
    });
  }
}
