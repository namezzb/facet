import { designTokens } from '../../contracts/inspection.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { projectSnapshot } from '../../shared/visual-projection.js';
import { validateDesignTokenCatalog, matchSnapshotTokens, mergeTokenCoverage, type DesignTokenCatalog } from './algorithm.js';

export function designTokensPlugin(): PluginDefinition {
  return { id: 'builtin.design-tokens', title: '设计 Token 分析', description: '通用颜色/尺寸/模式/覆盖率算法；catalog 由调用者或业务插件提供。', provides: [designTokens], requires: [],
    load: async () => ({ activate(ctx) { ctx.provide(designTokens, {
      evaluate(snapshot, catalog, options = {}) {
        const problems = validateDesignTokenCatalog(catalog);
        if (problems.length) throw new FacetError('E_TOKEN_CATALOG', 'Invalid catalog', { problems });
        const results = projectSnapshot(snapshot).map(s => matchSnapshotTokens(s, catalog as DesignTokenCatalog, options));
        return { snapshotId: snapshot.id, results, coverage: mergeTokenCoverage(results.map(r => r.coverage)) };
      },
    }); } }),
  };
}
