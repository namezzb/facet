import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';

// Execute the real dispatch, collector, registry and codec. Only platform/lifecycle
// collaborators unrelated to hierarchy capture are supplied as device seams.
function fixture() {
  const file = new URL('../library/src/main/ets/transport/RequestHandler.ets', import.meta.url);
  const cache = new Map();
  const stub = (relative, exports) => cache.set(new URL(relative + '.ets', file).href, exports);
  const tree = { $type: 'root', $resolution: 1, width: 200, height: 100, $children: [
    { $ID: 1, $type: 'Text', $rect: '[0,0],[200,40]', $attrs: { content: 'queryable title' } },
  ] };
  const ui = { getFilteredInspectorTree: () => JSON.stringify(tree),
    getFrameNodeByUniqueId: id => ({ getUniqueId: () => id, getNodeType: () => 'Text', isAttached: () => true }) };
  const main = { getUIContext: () => ui,
    getWindowProperties: () => ({ id: 1, displayId: 0, touchable: true,
      windowRect: { left: 0, top: 0, width: 200, height: 100 } }),
    getWindowAvoidArea: () => ({ bottomRect: { height: 0 } }),
  };
  stub('../Facet', { Facet: { getMainWindow: () => main, getWindowStage: () => undefined,
    getAppState: () => 'foreground' } });
  stub('../../../../BuildProfile', { HAR_VERSION: 'test' });
  stub('../hierarchy/ArkWebCollector', { ArkWebCollector: { prefetch: async () => {} } });
  for (const relative of ['../EventStore', '../StableDeviceId', '../DeviceModel', '../PopupShieldStore',
    '../hierarchy/ComponentSnapshot', '../highlight/HighlightOverlay', '../highlight/TouchVisualizerOverlay',
    './TouchVisualizerPolicy', './TouchVisualizerDraw', '../DeviceTouchEmitter', '../DevicePluginRuntime',
    '../WindowSecureBypass']) stub(relative, {});
  const context = { modules: {
    '@kit.ArkUI': { display: { getDefaultDisplaySync: () => ({ id: 0, densityPixels: 1 }) },
      window: { getWindowsByCoordinate: async () => [main], AvoidAreaType: { TYPE_KEYBOARD: 1 } } },
    '@kit.AbilityKit': {}, '@kit.ImageKit': {},
  } };
  const data = loadArkTs(new URL('../ViewDataProvider.ets', file), context, cache);
  const events = [];
  data.ViewDataProviderRegistry.register({ openCapture(ctx) {
    events.push('open');
    return { associatedData(node) {
      events.push('query:' + node.uniqueId);
      return { categories: [{ name: 'Comp', ref: ctx.shareJson('comp', '{"id":42}') }], scope: 'subtree' };
    }, close() { events.push('close'); } };
  } });
  const { RequestHandler } = loadArkTs(file, context, cache);
  const handler = new RequestHandler({}, { builtInPlugins: ['identity', 'capture'] }, 'test');
  const capture = async captureMode => {
    const request = { type: 'request', method: 'getHierarchySnapshot', tag: 1, params: { captureMode } };
    return JSON.parse(await handler.dispatch(request, JSON.stringify(request)));
  };
  const collector = loadArkTs(new URL('../hierarchy/HierarchyCollector.ets', file), context, cache).HierarchyCollector;
  return { events, capture, collector };
}

test('minimal requests never open, query or close providers, before and after a full capture', async () => {
  const f = fixture();
  const assertMinimal = response => {
    assert.equal(response.error, undefined);
    const result = response.result;
    assert.equal(result.displayItems[0].subitems[0].text, 'queryable title');
    assert.equal(result.displayItems[0].subitems[0].associatedData, undefined);
    assert.equal(result.sharedAssociatedData, undefined);
    assert.equal(Object.keys(result.captureDiagnostics).some(k => k.startsWith('associatedData')), false);
  };
  assertMinimal(await f.capture('minimal')); assert.deepEqual(f.events, []);
  const full = await f.capture('full'); assert.equal(full.error, undefined);
  assert.deepEqual(f.events, ['open', 'query:1', 'close']);
  const owner = full.result.displayItems[0].subitems[0];
  assert.equal(full.result.sharedAssociatedData[owner.associatedData[0].ref].id, 42);
  assert.equal(full.result.captureDiagnostics.associatedDataNodes, 1);
  assertMinimal(await f.capture('minimal')); assert.deepEqual(f.events, ['open', 'query:1', 'close']);
});

test('full request closes its provider session if hierarchy collection throws', async () => {
  const f = fixture();
  f.collector.collectWindows = () => { throw Error('collector failure'); };
  const response = await f.capture('full');
  assert.equal(response.error.code, 'E_HANDLER');
  assert.deepEqual(f.events, ['open', 'close']);
});
