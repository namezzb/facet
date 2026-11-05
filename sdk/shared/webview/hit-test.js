(function(){
  var CW=window.__cw||{}, entries=[];
  if(!CW.elementIds||!CW.frameOf)return {entries:entries,complete:false};
  function deepest(root,x,y,depth){
    if(depth>24||!root.elementFromPoint)return null;
    var el=root.elementFromPoint(x,y);if(!el)return null;
    if(el.shadowRoot&&el.shadowRoot!==root){
      var shadowHit=deepest(el.shadowRoot,x,y,depth+1);
      if(shadowHit&&shadowHit!==el)return shadowHit;
    }
    if(el.tagName==='IFRAME'){
      try{
        var doc=el.contentDocument,body=doc&&(doc.body||doc.documentElement);
        if(body&&CW.frameOf(body)){
          var viewport=CW.frameViewport(el);
          if(!viewport)return el;
          var frameHit=deepest(doc,(x-viewport.left)/viewport.k-viewport.insetX,(y-viewport.top)/viewport.k-viewport.insetY,depth+1);
          if(frameHit)return frameHit;
        }
      }catch(e){}
    }
    return el;
  }
  var el=deepest(document,__FACET_X__,__FACET_Y__,0),seen=new Set(),count=0;
  while(el&&!seen.has(el)&&count++<128){
    seen.add(el);
    var id=CW.elementIds.get(el);
    if(id){
      var text='';for(var n=el.firstChild;n;n=n.nextSibling)if(n.nodeType===3)text+=n.nodeValue;
      text=text.replace(/\s+/g,' ').trim().slice(0,200);
      entries.push({id:id,className:el.tagName.toLowerCase(),text:text||null});
    }
    if(el.assignedSlot)el=el.assignedSlot;
    else if(el.parentElement)el=el.parentElement;
    else{
      var tree=el.getRootNode();
      if(tree.host)el=tree.host;
      else {try{el=el.ownerDocument.defaultView.frameElement;}catch(e){el=null;}}
    }
  }
  return {entries:entries,complete:count<128,source:'dom-hit-test'};
})();
