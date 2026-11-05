import { authority } from '../../contracts/authority.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function authorityPlugin(options: { directory: string }): PluginDefinition {
  return {
    id: 'builtin.authority', title: '本机使用权', description: '任务凭据、持久租约、FIFO 排队与派发前 fence 校验。', provides: [authority], requires: [],
    load: async () => {
      const { AuthorityService } = await import('./service.js');
      return { activate(ctx) {
        const service = new AuthorityService(options.directory, ctx.signal);
        ctx.effect('authority transactions', () => () => service.close());
        ctx.provide(authority, {
          createTask: service.createTask.bind(service), renewTask: service.renewTask.bind(service), closeTask: service.closeTask.bind(service),
          claim: service.claim.bind(service), ticket: service.ticket.bind(service), cancel: service.cancel.bind(service),
          renew: service.renew.bind(service), release: service.release.bind(service), status: service.status.bind(service),
          view: service.view.bind(service), unview: service.unview.bind(service), guard: service.guard.bind(service),
        });
      } };
    },
  };
}
