import assert from 'node:assert/strict';
import {test} from 'node:test';
import {loadArkTs} from './arkts-module.mjs';
const {windowOrderEntry,windowOrderEvidence,windowOrderLevel}=loadArkTs(new URL('../library/src/main/ets/hierarchy/WindowOrderEvidence.ets',import.meta.url));
const win=(id,left=0,top=0,touchable=true)=>windowOrderEntry(id,left,top,1316,2832,touchable);
const evidence=(before,after,collected=[78,77])=>JSON.parse(JSON.stringify(windowOrderEvidence(before,after,collected,0,7)));

test('keeps the observed high-to-low order and the raw physical bounds',()=>{
 const observed=[win(78,350,700),win(77)];
 assert.deepEqual(evidence(observed,[win(78,350,700),win(77)]),{collector:'harmony-window-manager',state:'known',consistency:'bracket-matched',
  scope:'application-visible',displayId:0,elapsedMs:7,
  windows:[{windowId:78,leftPx:350,topPx:700,widthPx:1316,heightPx:2832,touchable:true},
   {windowId:77,leftPx:0,topPx:0,widthPx:1316,heightPx:2832,touchable:true}]});
 assert.equal(windowOrderLevel(windowOrderEvidence(observed,[win(78,350,700),win(77)],[78,77],0,7),77),0);
 assert.equal(windowOrderLevel(windowOrderEvidence(observed,[win(78,350,700),win(77)],[78,77],0,7),78),1);
});

test('an unreadable window entry never becomes a usable observation',()=>{
 assert.equal(windowOrderEntry(0,0,0,10,10,true),null);
 assert.equal(windowOrderEntry(7,Number.NaN,0,10,10,true),null);
 assert.equal(windowOrderEntry(7,0,0,-1,10,true),null);
 assert.equal(evidence([win(78),null],[win(78),null]).reason,'harmony-window-order-entry-unreadable');
 assert.equal(evidence([win(78),win(78)],[win(78),win(78)]).reason,'harmony-window-order-entry-unreadable');
});

test('order that moves during the capture, or disagrees with the collected trees, is not used',()=>{
 assert.equal(evidence([win(78),win(77)],[win(77),win(78)]).reason,'harmony-window-order-changed-during-capture');
 assert.equal(evidence([win(78),win(77)],[win(78)]).reason,'harmony-window-order-changed-during-capture');
 assert.equal(evidence([win(78),win(77)],[win(78),win(77)],[77]).reason,'harmony-window-order-set-mismatch');
 assert.equal(evidence([win(77)],[win(77)],[77,78]).reason,'harmony-window-order-set-mismatch');
 assert.equal(evidence(null,[win(77)],[77]).reason,'harmony-window-order-unavailable');
 assert.equal(evidence([],[],[]).reason,'harmony-window-order-empty-or-oversized');
});

test('touchable stays absent when the platform did not report it',()=>{
 const entry=JSON.parse(JSON.stringify(windowOrderEntry(77,0,0,10,10,undefined)));
 assert.deepEqual(entry,{windowId:77,leftPx:0,topPx:0,widthPx:10,heightPx:10});
 assert.equal(windowOrderLevel({state:'unknown'},77),-1);
});
