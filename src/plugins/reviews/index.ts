import { evidence } from '../../contracts/evidence.js';
import { reviews } from '../../contracts/reviews.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function reviewsPlugin(directory: string): PluginDefinition {
  return { id: 'builtin.reviews', title: '走查与复验', description: '标注、评论、状态与证据关联，离线可用。', provides: [reviews], requires: [evidence],
    load: async () => { const { ReviewService } = await import('./service.js'); return { activate(ctx) {
      const service = new ReviewService(directory, ctx.use(evidence), ctx.signal);
      ctx.effect('review transactions', () => () => service.close());
      ctx.provide(reviews, {
        list: service.list.bind(service), get: service.get.bind(service), create: service.create.bind(service),
        change: service.change.bind(service), remove: service.remove.bind(service), setExtension: service.setExtension.bind(service),
        overlay: service.overlay.bind(service), export: service.export.bind(service), import: service.import.bind(service),
      });
    } }; },
  };
}
