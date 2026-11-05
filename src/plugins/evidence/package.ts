import { createHash } from 'node:crypto';
import { FacetError } from '../../contracts/errors.js';
import type { EvidenceAsset, EvidenceRecord, EvidenceSummary } from '../../contracts/evidence.js';
import type { Observation } from '../../contracts/observation.js';
import { indexObservation } from '../../contracts/observation-validation.js';
import { decodeSdkIdentity } from '../../contracts/sdk.js';
import { unzipAsync, zipAsync } from '../../shared/zip.js';

// Adapted from snapshot/snapshot-package.ts and recording/recording-package.ts.
// Only our manifest's named files are accepted; no arbitrary archive path is extracted.
export const MAX_BYTES = 64 * 1024 * 1024;
export const MAX_ASSETS = 32;
export interface Manifest { version: 1; summary: EvidenceSummary; snapshotHash: string }
export const digest = (bytes: Uint8Array): string => createHash('sha256').update(bytes).digest('hex');
export const json = (value: unknown): Buffer => Buffer.from(JSON.stringify(value));
export const fail = (message: string): never => { throw new FacetError('E_EVIDENCE_INVALID', message); };
export function safeName(name: string): void {
  if (typeof name !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(name)) fail('Invalid asset name');
}
export function validateSnapshot(snapshot: Observation): void {
  indexObservation(snapshot);
  decodeSdkIdentity(snapshot.identity);
  if (!snapshot.target || !['id', 'platform', 'appId', 'deviceId'].every(key => typeof snapshot.target[key as keyof Observation['target']] === 'string')
    || typeof snapshot.sessionId !== 'string' || !Number.isFinite(Date.parse(snapshot.startedAt)) || !Number.isFinite(Date.parse(snapshot.completedAt))
    || !['full', 'minimal'].includes(snapshot.mode) || !['ready', 'warming', 'empty', 'unknown'].includes(snapshot.readiness)
    || !snapshot.screen || ![snapshot.screen.width, snapshot.screen.height, snapshot.screen.scale].every(n => Number.isFinite(n) && n > 0)
    || !['pt', 'dp', 'vp'].includes(snapshot.screen.unit) || !snapshot.metadata || typeof snapshot.metadata !== 'object') fail('Invalid observation envelope');
  for (const node of snapshot.nodes) {
    if (![node.type, node.source, node.stablePath].every(v => typeof v === 'string')
      || ![node.runtimeId, node.hostRuntimeId, node.testId, node.text, node.label].every(v => v === null || typeof v === 'string')
      || node.coordinateSpace !== 'screen-logical'
      || !['localHidden', 'enabled', 'clickable', 'editable', 'focused'].every(k => { const v = node.state[k as keyof typeof node.state]; return v === null || typeof v === 'boolean'; })
      || (node.frame !== null && (!node.frame || ![node.frame.x, node.frame.y, node.frame.width, node.frame.height].every(Number.isFinite)))) fail('Invalid observation node');
  }
}
export function filesFor(record: EvidenceRecord): Record<string, Uint8Array> {
  validateSnapshot(record.snapshot);
  if (record.assets.length > MAX_ASSETS) fail('Too many assets');
  const snapshot = json(record.snapshot);
  const files: Record<string, Uint8Array> = { 'snapshot.json': snapshot };
  let total = snapshot.byteLength;
  for (const asset of record.assets) {
    safeName(asset.name);
    const key = `assets/${asset.name}`;
    if (files[key] || !(asset.bytes instanceof Uint8Array) || typeof asset.mimeType !== 'string' || asset.mimeType.length > 128) fail('Invalid or duplicate asset');
    total += asset.bytes.byteLength;
    if (total > MAX_BYTES) fail('Evidence exceeds byte budget');
    files[key] = asset.bytes;
  }
  files['manifest.json'] = json({ version: 1, summary: record.summary, snapshotHash: digest(snapshot) } satisfies Manifest);
  if (total + files['manifest.json'].byteLength > MAX_BYTES) fail('Evidence exceeds byte budget');
  return files;
}
export function readFiles(files: Record<string, Uint8Array>): EvidenceRecord {
  const manifest = JSON.parse(Buffer.from(files['manifest.json'] ?? fail('Missing manifest')).toString()) as Manifest;
  const bytes = files['snapshot.json'] ?? fail('Missing snapshot');
  if (manifest.version !== 1 || digest(bytes) !== manifest.snapshotHash) fail('Unsupported version or snapshot checksum mismatch');
  const s = manifest.summary;
  if (!s || typeof s.title !== 'string' || s.title.length > 1024 || typeof s.pinned !== 'boolean'
    || !Array.isArray(s.assets) || s.assets.length > MAX_ASSETS) fail('Invalid manifest');
  const snapshot = JSON.parse(Buffer.from(bytes).toString()) as Observation;
  validateSnapshot(snapshot);
  let total = bytes.byteLength;
  const names = new Set<string>();
  const assets = s.assets.map(ref => {
    safeName(ref.name);
    if (names.has(ref.name)) fail('Duplicate asset');
    names.add(ref.name);
    const data = files[`assets/${ref.name}`] ?? fail('Missing asset');
    total += data.byteLength;
    if (data.byteLength !== ref.bytes || digest(data) !== ref.sha256 || typeof ref.mimeType !== 'string') fail('Asset checksum or metadata mismatch');
    if (ref.capturedAt !== undefined && !Number.isFinite(Date.parse(ref.capturedAt))) fail('Invalid asset time');
    if ([ref.width, ref.height].some(v => v !== undefined && (!Number.isFinite(v) || v <= 0))) fail('Invalid asset dimensions');
    const { sha256: _, bytes: __, ...meta } = ref;
    return { ...meta, bytes: data };
  });
  if (Object.keys(files).length !== assets.length + 2 || total + files['manifest.json']!.byteLength > MAX_BYTES) fail('Unexpected files or excessive bytes');
  return { summary: s, snapshot, assets };
}
export async function pack(record: EvidenceRecord): Promise<Uint8Array> {
  return zipAsync(filesFor(record), { level: 6 });
}
export async function unpack(bytes: Uint8Array): Promise<EvidenceRecord> {
  if (bytes.byteLength > MAX_BYTES) fail('Archive exceeds byte budget');
  let count = 0; let total = 0;
  const files = await unzipAsync(bytes, { filter(entry) {
    if (!['manifest.json', 'snapshot.json'].includes(entry.name)) {
      if (!entry.name.startsWith('assets/')) fail('Unexpected archive path');
      safeName(entry.name.slice(7));
    }
    total += entry.originalSize;
    if (++count > MAX_ASSETS + 2 || total > MAX_BYTES) fail('Archive expands beyond budget');
    return true;
  } });
  return readFiles(files);
}
