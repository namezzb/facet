import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';

// 执行真实 ArkTS 采集器的纯属性转换；仅替换设备提供的 getInspectorTree。
// 这不是 ArkTS 编译验证，平台编译仍由 hvigor assembleHap 单独执行。
function collect(attrs, type = 'TextInput', minimal = false) {
  const exports = loadArkTs(new URL('../library/src/main/ets/hierarchy/HierarchyCollector.ets', import.meta.url), { getInspectorTree: () => ({
    $type: type, $resolution: 1, width: 200, height: 40, $attrs: attrs,
  }) });
  return JSON.parse(JSON.stringify(exports.HierarchyCollector.collect(minimal)[0]));
}

test('retains a visible overflow descendant of an off-screen unclipped ancestor', () => {
  const exports=loadArkTs(new URL('../library/src/main/ets/hierarchy/HierarchyCollector.ets',import.meta.url),{getInspectorTree:()=>({
    $type:'root',$resolution:1,width:200,height:200,$children:[{$type:'Column',$rect:'[-200.00, 0.00],[-100.00,100.00]',$attrs:{clip:'false',zIndex:0},
      $children:[{$type:'Text',$rect:'[20.00,20.00],[60.00,60.00]',$attrs:{id:'visible-overflow',zIndex:0}}]}],
  })});
  const root=exports.HierarchyCollector.collect()[0];
  assert.equal(root.subitems[0].subitems[0].accessibilityIdentifier,'visible-overflow');
  assert.equal(root.subitems[0].clipsToBounds,false);
});

test('clip boolean and string boolean retain their values; a shape is not a bounds flag', () => {
  for (const clip of [false, 'false']) assert.equal(collect({ clip }, 'Stack').clipsToBounds, false);
  for (const clip of [true, 'true']) assert.equal(collect({ clip }, 'Stack').clipsToBounds, true);
  for (const clip of [undefined, null, 0, 1, {}, '{"shape":"Circle"}', 'unknown']) {
    assert.equal(collect({ clip }, 'Stack').clipsToBounds, undefined);
  }
});

test('Inspector string false remains false; focus/editing capabilities survive minimal capture', () => {
  for (const minimal of [false, true]) {
    const item = collect({ text: '', placeholder: '搜索', enabled: 'false', focused: 'false',
      selected: 'false', focusable: 'true', editable: 'false', editing: false }, 'TextInput', minimal);
    assert.equal(item.enabled, false);
    assert.equal(item.focused, false);
    assert.equal(item.selected, false);
    assert.equal(item.focusable, true);
    assert.equal(item.editable, false);
    assert.equal(item.editing, false);
    assert.equal(item.value, '');
    assert.equal(item.placeholder, '搜索');
    assert.equal(item.text, undefined);
  }
});

test('input text is current value, including empty; placeholder and labels cannot replace it', () => {
  for (const type of ['TextInput', 'TextArea', 'Search']) {
    const item = collect({ text: '第一行\n第二行', label: '不是输入值', placeholder: '提示', focused: true }, type);
    assert.equal(item.text, '第一行\n第二行');
    assert.equal(item.value, '第一行\n第二行');
    assert.equal(item.placeholder, '提示');
    assert.equal(item.focused, true);
    assert.equal(collect({ text: '', value: '旧值' }, type).value, '');
    assert.equal(collect({ value: '明确值' }, type).value, '明确值');
  }
});

test('missing/invalid input state stays unknown and normal label extraction remains intact', () => {
  const item = collect({ placeholder: '请输入', focused: 'unknown', focusable: {}, editable: 'undefined' });
  assert.equal(item.focused, undefined);
  assert.equal(item.focusable, undefined);
  assert.equal(item.editable, undefined);
  assert.equal(item.editing, undefined);
  assert.equal(item.value, undefined);
  assert.equal(item.text, undefined);
  assert.equal(collect({ content: '标题' }, 'Text').text, '标题');
});

test('observed zero opacity stays zero rather than becoming opaque', () => {
  for (const opacity of [0, '0', '0.00']) assert.equal(collect({ opacity }, 'Stack').alpha, 0);
  assert.equal(collect({ opacity: '.35' }, 'Stack').alpha, .35);
  for (const opacity of ['invalid', '-1', '2', undefined]) assert.equal(collect({ opacity }, 'Stack').alpha, 1);
});

test('each window reads its own UIContext and receives a stable, disjoint oid range', () => {
  const exports = loadArkTs(new URL('../library/src/main/ets/hierarchy/HierarchyCollector.ets', import.meta.url), {
    getInspectorTree: () => { throw Error('global tree must not be used'); },
  });
  const makeWindow = (id, text) => ({
    getWindowProperties: () => ({ id, touchable: true, windowRect: { left: id === 20 ? 40 : 0, top: id === 20 ? 60 : 0, width: 200, height: 100 } }),
    getUIContext: () => ({ getFilteredInspectorTree: () => JSON.stringify({
      $type: 'Text', $resolution: 1, width: 200, height: 100, $attrs: { content: text },
    }) }),
  });
  const windows = [makeWindow(10, 'main'), makeWindow(20, 'sub')];
  const first = exports.HierarchyCollector.collectWindows(windows);
  const second = exports.HierarchyCollector.collectWindows(windows);
  assert.deepEqual(Array.from(first, n => n.text), ['main', 'sub']);
  assert.notEqual(first[0].oid, first[1].oid);
  assert.deepEqual(Array.from(first, n => n.oid), Array.from(second, n => n.oid));
  assert.equal(first[0].representedAsKeyWindow, true);
  assert.equal(first[1].representedAsKeyWindow, false);
  assert.equal(first[1].frame.x, 40);
  assert.equal(first[1].frame.y, 60);
});

// 屏外子树跳过证据采集：省掉的必须只是「省了也答得出」的那部分。
// 属性取真机抓到的那份 fixture，不手搓——手搓少一个 linearGradient 就会让
// 背景在「有没有跳过」之外的原因上变 unknown，测试于是测了个寂寞。
const painted = JSON.parse(readFileSync(new URL('./fixtures/arkui-paint-attributes.json', import.meta.url)));
const paintAttrs = (id, extra = {}) => ({ ...painted.base, ...painted.samples.solid, id, zIndex: 0, clip: 'false', ...extra });
function offScreenTree({ width = 200, height = 200, escapeRect = null } = {}) {
  const escaping = escapeRect === null ? [] : [{ $type: 'Text', $rect: escapeRect, $attrs: paintAttrs('escapes') }];
  return loadArkTs(new URL('../library/src/main/ets/hierarchy/HierarchyCollector.ets', import.meta.url), { getInspectorTree: () => ({
    $type: 'root', $resolution: 1, width, height, $children: [
      { $type: 'Column', $rect: '[0.00,0.00],[200.00,100.00]', $attrs: paintAttrs('on-screen') },
      { $type: 'Column', $rect: '[0.00,900.00],[200.00,1000.00]', $attrs: paintAttrs('below', { zIndex: 1 }),
        $children: [{ $type: 'Text', $rect: '[0.00,910.00],[200.00,950.00]', $attrs: paintAttrs('below-child') }, ...escaping] },
    ],
  }) }).HierarchyCollector.collect()[0];
}
const byId = (root, id) => JSON.parse(JSON.stringify(root)).subitems.flatMap(function walk(n) { return [n, ...n.subitems.flatMap(walk)]; })
  .find(n => n.accessibilityIdentifier === id);
const SOLID = painted.samples.solid.backgroundColor.toUpperCase();

test('a subtree that cannot reach the window gives up its background and nothing else', () => {
  const root = offScreenTree();
  const below = byId(root, 'below'), child = byId(root, 'below-child'), onScreen = byId(root, 'on-screen');
  // The node itself is still there — scrolling to it must stay possible, and
  // "absent" must not become indistinguishable from "not collected".
  assert.ok(below && child);
  // The same node moved onto the screen, to say exactly what the skip costs.
  // Every field but background must survive: a consumer uses compositing,
  // mapping, clip and child order to decide that an *ancestor's* on-screen area
  // is accounted for, and losing them would turn this subtree into a paint gap
  // over that ancestor's clip — answered points would become uncertain.
  const seen = byId(offScreenTree({ height: 2000 }), 'below');
  assert.deepEqual(Object.keys(below.paintEvidence).sort(), Object.keys(seen.paintEvidence).sort());
  for (const key of Object.keys(seen.paintEvidence)) {
    if (key !== 'background') assert.deepEqual(below.paintEvidence[key], seen.paintEvidence[key], key);
  }
  assert.deepEqual(seen.paintEvidence.background.value[0].colors, [SOLID]);
  for (const node of [below, child]) {
    assert.deepEqual(node.paintEvidence.background, { state: 'unknown', reason: 'arkui-outside-window' });
    assert.equal(node.arkuiInput, undefined);
  }
  assert.deepEqual(onScreen.paintEvidence.background.value[0].colors, [SOLID]);
  assert.equal(onScreen.arkuiInput.collector, 'arkui-node');
  assert.equal(seen.arkuiInput.collector, 'arkui-node');
});

test('an off-window box whose descendant reaches the screen is collected in full', () => {
  const root = offScreenTree({ escapeRect: '[0.00,10.00],[200.00,50.00]' });
  const escaping = byId(root, 'escapes'), below = byId(root, 'below');
  assert.equal(escaping.arkuiInput.collector, 'arkui-node');
  assert.deepEqual(below.paintEvidence.background.value[0].colors, [SOLID]);
  assert.equal(below.arkuiInput.collector, 'arkui-node');
  // Its own sibling still cannot reach the screen and is still given up.
  assert.equal(byId(root, 'below-child').paintEvidence.background.reason, 'arkui-outside-window');
});

test('an unmeasured window skips nothing: a skip must rest on an observation', () => {
  for (const size of [{ width: 0, height: 200 }, { width: 200, height: 0 }]) {
    const below = byId(offScreenTree(size), 'below');
    assert.deepEqual(below.paintEvidence.background.value[0].colors, [SOLID]);
    assert.equal(below.arkuiInput.collector, 'arkui-node');
  }
});
