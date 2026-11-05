import { mkdtemp, readdir, readFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { evidence } from '../src/contracts/evidence.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';
import { createFacetHarness, expect as facetExpect, LocatorError } from '../src/testing/index.js';

const roots: string[] = [];
afterEach(async () => { for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

function snapshot(id: string) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [
    { cls: 'Button', oid: 2, accessibilityIdentifier: 'save', text: 'Save', enabled: true, frame: { x: 10, y: 20, width: 80, height: 30 }, subitems: [] },
    { cls: 'Button', oid: 3, accessibilityIdentifier: 'cancel', text: 'Cancel', frame: { x: 10, y: 60, width: 80, height: 30 }, subitems: [] },
    { cls: 'Label', oid: 4, accessibilityIdentifier: 'ghost', text: 'Ghost', isHidden: true, frame: { x: 10, y: 100, width: 80, height: 20 }, subitems: [] },
  ] }] }, { id, sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 1 } });
}

async function seededHarness() {
  const directory = await mkdtemp(join(tmpdir(), 'facet-automation-')); roots.push(directory);
  const seeder = new Runtime('seed', agentProfile({ directory }));
  await seeder.start();
  const saved = await seeder.service(evidence)!.save(snapshot('auto'));
  await seeder.stop();
  const harness = await createFacetHarness({ directory, timeoutMs: 3000, intervalMs: 50 });
  return { harness, id: saved.id, directory };
}

it('resolves locators with strict semantics, filters and picks over saved evidence', async () => {
  const { harness, id } = await seededHarness();
  const screen = harness.evidenceScreen(id);
  const save = await screen.getByTestId('save').waitFor();
  expect(save.text).toBe('Save');
  expect(save.state.enabled).toBe(true);

  const strict = screen.getByType('Button');
  await expect(strict.resolve()).rejects.toMatchObject({ code: 'E_LOCATOR_STRICT', candidates: [expect.anything(), expect.anything()] });
  const disambiguated = await screen.getByType('Button').filter({ hasText: 'Cancel' }).resolve();
  expect(disambiguated.testId).toBe('cancel');
  const nested = await screen.getByType('Window').getByText('Save').resolve();
  expect(nested.testId).toBe('save');
  expect(await screen.getByType('Button').nth(1).resolve()).toMatchObject({ testId: 'cancel' });
  expect(await screen.getByType('Button').first().resolve()).toMatchObject({ testId: 'save' });
  expect(await screen.getByTestId('save').or(screen.getByTestId('cancel')).count()).toBe(2);

  // 局部隐藏是可证明事实：hidden 节点不出现在可见平面，未命中而非猜测。
  await expect(screen.getByTestId('ghost').resolve()).rejects.toMatchObject({ code: 'E_LOCATOR_NO_MATCH' });
  await expect(screen.getByTestId('ghost').waitFor({ timeout: 250, interval: 40 })).rejects.toMatchObject({ code: 'E_LOCATOR_NO_MATCH', message: expect.stringContaining('等待超时') });
  await expect(async () => harness.screen()).rejects.toThrow('evidenceScreen');
  await expect(screen.getByTestId('save').tap()).rejects.toMatchObject({ code: 'E_AUTOMATION_NO_BACKEND' });
  await harness.stop();
}, 10000);

it('polls web-first assertions with .not negation and writes the trace report on stop', async () => {
  const { harness, id, directory } = await seededHarness();
  const screen = harness.evidenceScreen(id);
  const save = screen.getByTestId('save');
  await facetExpect(save).toBeVisible({ timeout: 500, interval: 50 });
  await facetExpect(save).toHaveText('Save', { timeout: 500, interval: 50 });
  await facetExpect(save).toContainText('av', { timeout: 500, interval: 50 });
  await facetExpect(save).toBeEnabled({ timeout: 500, interval: 50 });
  await facetExpect(screen.getByType('Button')).toHaveCount(2, { timeout: 500, interval: 50 });
  await facetExpect(screen.getByType('Button')).toHaveCount({ gte: 1, lt: 3 }, { timeout: 500, interval: 50 });

  // 未知状态（cancel 未报 enabled）不判为可用；取反断言在超时后失败。
  await expect(facetExpect(screen.getByTestId('cancel')).toBeEnabled({ timeout: 200, interval: 40 })).rejects.toMatchObject({ code: 'E_ASSERTION' });
  await expect(facetExpect(save).not.toBeVisible({ timeout: 200, interval: 40 })).rejects.toMatchObject({ code: 'E_ASSERTION' });
  await expect(facetExpect(save).toHaveText('Cancel', { timeout: 200, interval: 40 })).rejects.toMatchObject({ code: 'E_ASSERTION' });

  await harness.step({ category: 'custom', title: 'scenario: save flow' }, async () => { await facetExpect(save).toBeVisible({ timeout: 500, interval: 50 }); });
  await expect(harness.step({ category: 'custom', title: 'failing step' }, async () => { throw new LocatorError('E_LOCATOR_NO_MATCH', 'boom'); })).rejects.toMatchObject({ code: 'E_LOCATOR_NO_MATCH' });
  const events = harness.trace().events.map(e => [e.category, e.title, e.status]);
  expect(events).toContainEqual(['custom', 'scenario: save flow', 'passed']);
  expect(events).toContainEqual(['custom', 'failing step', 'failed']);
  await harness.stop();
  const reports = await readdir(join(directory, 'automation'));
  expect(reports).toHaveLength(1);
  const report = JSON.parse(await readFile(join(directory, 'automation', reports[0]!), 'utf8')) as { version: number; events: Array<{ status: string }> };
  expect(report.version).toBe(1);
  expect(report.events.filter(e => e.status === 'failed')).toHaveLength(1);
}, 10000);
