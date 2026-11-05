import { expect, it } from 'vitest';
import { zipAsync } from '../src/shared/zip.js';
import { unpack, readFiles } from '../src/plugins/evidence/package.js';

it('rejects archive traversal and expansion before extraction', async () => {
  await expect(unpack(await zipAsync({ '../escape': new Uint8Array([1]) }))).rejects.toThrow('archive path');
  await expect(unpack(await zipAsync({ 'assets/../../escape': new Uint8Array([1]) }))).rejects.toThrow('asset name');
  await expect(unpack(await zipAsync({ 'snapshot.json': new Uint8Array(65 * 1024 * 1024) }))).rejects.toThrow('budget');
});

it('rejects mutated evidence before trusting imported snapshot fields', () => {
  expect(() => readFiles({
    'manifest.json': Buffer.from(JSON.stringify({ version: 1, snapshotHash: 'bad', summary: {} })),
    'snapshot.json': Buffer.from('{}'),
  })).toThrow('checksum');
});
