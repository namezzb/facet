import { actions } from '../../contracts/actions.js';
import { authority } from '../../contracts/authority.js';
import { sdkInput } from '../../contracts/input.js';
import { observations } from '../../contracts/observation.js';
import { query } from '../../contracts/query.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function actionsPlugin(directory: string): PluginDefinition {
  return { id: 'builtin.actions', title: '语义动作', description: '严格定位、稳定性、输入组合、等待和持久化请求回执。', provides: [actions], requires: [authority, sdkInput, observations, query],
    load: async () => {
      const { createActions } = await import('./service.js');
      return { activate(ctx) { ctx.provide(actions, createActions({ observe: ctx.use(observations), query: ctx.use(query), input: ctx.use(sdkInput), authority: ctx.use(authority), directory, signal: ctx.signal })); } };
    },
  };
}
