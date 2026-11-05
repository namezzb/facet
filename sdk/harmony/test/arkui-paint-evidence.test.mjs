import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {loadArkTs} from './arkts-module.mjs';
const {arkuiPaintEvidence,arkuiWindowPaintEvidence}=loadArkTs(new URL('../library/src/main/ets/hierarchy/ArkuiPaintEvidence.ets',import.meta.url));
const captured=JSON.parse(readFileSync(new URL('./fixtures/arkui-paint-attributes.json',import.meta.url)));
const attrs=name=>({...captured.base,...captured.samples[name]});
const frame={x:10,y:20,width:100,height:48},paint=(a,type='Text',children=0)=>JSON.parse(JSON.stringify(arkuiPaintEvidence(a,type,frame,3.5,children,true,true)));
test('real default and solid samples produce explicit empty/opaque backgrounds',()=>{
 assert.deepEqual(paint(attrs('unset')).background,{state:'known',value:[]});
 const solid=paint(attrs('solid'));assert.equal(solid.compositing.state,'known');assert.deepEqual(solid.localToScreen.value,[1,0,0,1,10,20]);assert.equal(solid.background.value[0].colors[0],'#FF2864DC');
});
test('real rounded and shape clips retain their different certainty',()=>{
 const round=paint(attrs('round'));assert.deepEqual(round.clipRadii.value,Array(8).fill(20));assert.equal(round.clipBounds.value.w,100);
 assert.equal(paint(attrs('shape')).clipBounds.state,'unknown');
});
test('effects, transforms, missing opacity and unsupported painters do not become source-over proof',()=>{
 for(const a of[attrs('transform'),attrs('effect'),{}, {...attrs('solid'),opacity:undefined}])assert.equal(paint(a).compositing.state,'unknown');
 assert.equal(paint(attrs('solid'),'Canvas').compositing.state,'unknown');
});
test('a Web whose content is collected elsewhere passes the painter gate but not the effect checks',()=>{
 // planning/310：白名单问的是「这个组件自己画的东西看不看得懂」。Web 的内容由 ArkWeb
 // 采集器独立采走时这个问题已有答案，但 normalEffects 这一关照旧要过。
 const collected=(a,type='Web')=>JSON.parse(JSON.stringify(arkuiPaintEvidence(a,type,frame,3.5,0,true,true,true,true)));
 assert.equal(paint(attrs('solid'),'Web').compositing.state,'unknown');
 assert.equal(collected(attrs('solid')).compositing.state,'known');
 assert.equal(collected(attrs('effect')).compositing.state,'unknown');
 assert.equal(collected(attrs('transform')).compositing.state,'unknown');
});
test('intrinsic Button geometry is not guessed from a zero borderRadius',()=>{
 const b=paint(attrs('solid'),'Button',1);assert.deepEqual(b.background.value,[]);assert.equal(b.childClipBounds.state,'unknown');
});
test('window root is an explicitly clipped local surface and unknown corners stay unknown',()=>{
 const w=JSON.parse(JSON.stringify(arkuiWindowPaintEvidence(frame,2,true,true)));assert.deepEqual(w.childOrder.value,[0,1]);assert.equal(w.clipBounds.value.w,100);
 assert.equal(arkuiWindowPaintEvidence(frame,2,false,true).clipBounds.state,'unknown');
});

test('all observed opaque gradient stops prove coverage; mixed alpha and missing gradients do not',()=>{
 const a=structuredClone(attrs('gradient'));assert.equal(paint(a).background.value[0].kind,'linear-gradient');
 a.linearGradient.colors[1][0]='#007050D4';assert.deepEqual(paint(a).background.value,[]);
 const missing={...attrs('solid')};delete missing.linearGradient;assert.equal(paint(missing).background.state,'unknown');
 assert.equal(arkuiWindowPaintEvidence(frame,2,true,false).childOrder.state,'unknown');
});

test('missing geometry cannot be upgraded from a fallback zero frame',()=>{assert.equal(arkuiPaintEvidence(attrs('solid'),'Text',frame,3.5,0,true,false).localToScreen.state,'unknown')});

test('collector checks actual native geometry and presentation properties before proving a paint box',()=>{
 const defaults={isAttached:()=>true,getNodeType:()=> 'Text',getMeasuredSize:()=>({width:100,height:48}),getPositionToScreenWithTransform:()=>({x:10,y:20}),getNodePropertyValue:p=>p===0?[0,0,0]:p===1?[0,0]:p===2?[1,1]:[1]};
 const tree={$type:'Text',$ID:7,$rect:'[10.00,20.00],[110.00,68.00]',$resolution:1,width:200,height:200,$attrs:attrs('solid')};
 const read=change=>{const sdk=loadArkTs(new URL('../library/src/main/ets/hierarchy/HierarchyCollector.ets',import.meta.url),{AnimationPropertyType:{ROTATION:0,TRANSLATION:1,SCALE:2,OPACITY:3}});return sdk.HierarchyCollector.collect(false,tree,0,{getFrameNodeByUniqueId:()=>({...defaults,...change})})[0].paintEvidence};
 assert.equal(read({}).localToScreen.state,'known');
 const rounded=read({getMeasuredSize:()=>({width:99.5,height:48})});
 assert.equal(rounded.background.value[0].frame.w,99.5,'proof uses measured width rather than the rounded Inspector envelope');
 for(const change of[{isAttached:()=>false},{getMeasuredSize:()=>({width:NaN,height:48})},{getPositionToScreenWithTransform:()=>({x:12,y:20})},{getNodePropertyValue:p=>p===2?[0.8,1]:defaults.getNodePropertyValue(p)},{getNodePropertyValue:p=>p===3?[0.9999999]:defaults.getNodePropertyValue(p)}])assert.equal(read(change).localToScreen.state,'unknown');
});
