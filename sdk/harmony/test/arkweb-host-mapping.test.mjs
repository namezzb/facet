import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';
const url=new URL('../library/src/main/ets/hierarchy/ArkWebHostMapping.ets',import.meta.url);
const module=()=>loadArkTs(url,{AnimationPropertyType:{ROTATION:0,TRANSLATION:1,SCALE:2}});
const defaults={transform:{},rotate:{},scale:{},translate:{},blur:0,backdropBlur:0,sphericalEffect:0,foregroundEffect:{radius:'0.000000'},pixelStretchEffect:{left:'0.00px',right:'0.00px',top:'0.00px',bottom:'0.00px'},renderFit:'RenderFit.TOP_LEFT',useEffect:'false'};
function frame(attrs=defaults,parent=null){
 return {getNodeType:()=> 'Web',isAttached:()=>true,getMeasuredSize:()=>({width:400,height:600}),getPositionToScreen:()=>({x:10,y:20}),
 getInspectorInfo:()=>({'$attrs':attrs}),getNodePropertyValue:p=>p===2?[1,1]:p===0?[0,0,0]:[0,0],getParent:()=>parent};
}
const host={x:0,y:0,width:200,height:300};
test('binds the actual declarative host and observed identity ancestor chain',()=>{
 const f=frame(undefined,frame());const r=module().arkWebHostMapping({getFrameNodeById:()=>f},'web',host,2,1);
 assert.deepEqual(JSON.parse(JSON.stringify(r)),{state:'known',value:[1,0,0,1,10,20]});
});
test('non-default declarative rotation is not erased by an unrelated zero-valued runtime getter',()=>{
 const f=frame({...defaults,rotate:{angle:'20.0'}});
 const r=module().arkWebHostMapping({getFrameNodeById:()=>f},'web',host,2,1);assert.equal(r.state,'unknown');
});
test('missing inspector fields or runtime getter stay unknown',()=>{
 for(const f of[frame({}),{...frame(),getNodePropertyValue:undefined}]){
 const r=module().arkWebHostMapping({getFrameNodeById:()=>f},'web',host,2,1);assert.equal(r.state,'unknown');}
});
test('nonidentity ancestor scale and a resized native host invalidate the map',()=>{
 const parent={...frame(),getNodePropertyValue:p=>p===2?[.8,.8]:p===0?[0,0,0]:[0,0]};
 assert.equal(module().arkWebHostMapping({getFrameNodeById:()=>frame(undefined,parent)},'web',host,2,1).state,'unknown');
 assert.equal(module().arkWebHostMapping({getFrameNodeById:()=>frame()},'web',{...host,width:100},2,1).state,'unknown');
});

test('native pixel effects invalidate a layout-only coordinate map',()=>{
 for(const attrs of [{...defaults,blur:3},{...defaults,renderFit:'RenderFit.RESIZE_FILL'},{...defaults,foregroundEffect:{radius:'2'}}])assert.equal(module().arkWebHostMapping({getFrameNodeById:()=>frame(attrs)},'web',host,2,1).state,'unknown');
});
