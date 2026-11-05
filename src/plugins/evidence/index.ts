import { evidence } from '../../contracts/evidence.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function evidencePlugin(options: { directory: string }): PluginDefinition {
  return {
    id: 'builtin.evidence', title: '证据存储', description: '快照、附件、历史、离线读取与自包含导入导出。',
    provides: [evidence], requires: [],
    load: async () => {
      const { EvidenceStore } = await import('./store.js');
      return { activate(ctx) {
        const store = new EvidenceStore(options.directory, ctx.signal);
        ctx.effect('evidence operations', () => () => store.close());
        ctx.provide(evidence, {
          save: store.save.bind(store), list: store.list.bind(store), load: store.load.bind(store),
          pin: store.pin.bind(store), remove: store.remove.bind(store), prune: store.prune.bind(store),
          export: store.export.bind(store), import: store.import.bind(store),
        });
      } };
    },
  };
}
