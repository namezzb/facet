import { basename, join } from 'node:path';
import { createFacetHarness, type FacetHarness, type FacetHarnessOptions } from './index.js';
import type { Screen } from '../adapters/automation/locator.js';

export interface FacetPlaywrightFixtures { facet: FacetHarness; screen: Screen }
export interface PlaywrightTestInfoLike {
  title: string; status?: string; expectedStatus?: string;
  outputDir: string;
  attach(name: string, options: { path: string; contentType?: string }): Promise<void>;
}
type Use<T> = (value: T) => Promise<void>;

/** 传给项目自己那份 `@playwright/test` 的 `base.extend(facetPlaywrightFixtures(...))`；本包不硬依赖 runner。 */
export function facetPlaywrightFixtures(options: FacetHarnessOptions) {
  return {
    facet: async ({}: Record<string, never>, use: Use<FacetHarness>, testInfo: PlaywrightTestInfoLike): Promise<void> => {
      const harness = await createFacetHarness({ ...options, label: options.label ?? testInfo.title });
      try { await use(harness); }
      finally {
        const failed = testInfo.status !== testInfo.expectedStatus;
        if (failed) {
          const artifact = await harness.failureArtifact(join(testInfo.outputDir, 'facet'), testInfo.title).catch(() => undefined);
          if (artifact) await testInfo.attach(basename(artifact), { path: artifact, contentType: 'application/zip' });
        }
        const stopped = await harness.stop();
        if (stopped.tracePath) await testInfo.attach('facet-trace.json', { path: stopped.tracePath, contentType: 'application/json' });
      }
    },
    screen: async ({ facet }: { facet: FacetHarness }, use: Use<Screen>): Promise<void> => { await use(facet.screen()); },
  };
}
