import assert from 'node:assert/strict';
import {test} from 'node:test';
import {loadArkTs} from './arkts-module.mjs';
const collect=loadArkTs(new URL('../library/src/main/ets/hierarchy/ArkuiInputEvidence.ets',import.meta.url)).arkuiInputEvidence;
const result=v=>JSON.parse(JSON.stringify(collect(v)));
test('preserves actual mode and raw mixed-unit regions without Boolean string coercion',()=>{
 assert.deepEqual(result({hitTestBehavior:'HitTestMode.None',enabled:'false',touchable:true,responseRegion:['{"x":"2vp","width":"100px"}']}),{collector:'arkui-node',hitTestBehavior:'HitTestMode.None',enabled:false,touchable:true,responseRegion:['{"x":"2vp","width":"100px"}']});
});
test('missing and invalid observations stay absent, including oversized regions',()=>{
 assert.deepEqual(result({enabled:'unknown',touchable:0,responseRegion:Array(33).fill('{}')}),{collector:'arkui-node'});
 assert.deepEqual(result({responseRegion:[{}]}),{collector:'arkui-node'});
});
