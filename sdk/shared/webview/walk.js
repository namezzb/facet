(function(){
  var MAX_NODES=4000, MAX_DEPTH=40, MAX_TEXT=200;
  var started=Date.now(), count=0, truncated=false, seq=0;
  var CW = window.__cw = window.__cw || {};
  CW.reg = {};
  CW.captureStyles = new WeakMap();
  CW.elementIds = new WeakMap();
  var visited = new WeakSet();
  CW.frameViewport=function(host){
    var cs=host.ownerDocument.defaultView.getComputedStyle(host),r=host.getBoundingClientRect();
    var bl=parseFloat(cs.borderLeftWidth)||0,br=parseFloat(cs.borderRightWidth)||0;
    var bt=parseFloat(cs.borderTopWidth)||0,bb=parseFloat(cs.borderBottomWidth)||0;
    var pl=parseFloat(cs.paddingLeft)||0,pr=parseFloat(cs.paddingRight)||0;
    var pt=parseFloat(cs.paddingTop)||0,pb=parseFloat(cs.paddingBottom)||0;
    var width=parseFloat(cs.width),height=parseFloat(cs.height);
    if(cs.boxSizing!=='border-box'){width+=bl+br+pl+pr;height+=bt+bb+pt+pb;}
    if(!(width>0)||!(height>0))return null;
    var k=r.width/width,ky=r.height/height;
    if(!isFinite(k)||k<=0||Math.abs(k-ky)>0.0001*Math.max(1,k))return null;
    return {left:r.left,top:r.top,k:k,insetX:bl+pl,insetY:bt+pt};
  };
  // frameMapping 的结果只取决于 el.ownerDocument——同一个 iframe 里所有元素拿到的是同一份
  // 映射。而它每次都要沿宿主 iframe 的祖先链调 getComputedStyle（强制布局）：500 个元素 ×
  // 20 层嵌套就是上万次冗余调用。按文档缓存，一个 iframe 只算一次。
  // 用两个 WeakMap 而不是一个：结果可能是 null（表示"映射不出来"），null 存进 WeakMap 后
  // 无法与"没算过"区分。
  var frameMappingCache=new WeakMap(), frameMappingDone=new WeakMap();
  function frameMapping(el){
    var ownerDoc=el.ownerDocument;
    if(frameMappingDone.has(ownerDoc))return frameMappingCache.get(ownerDoc)||null;
    var result=computeFrameMapping(el);
    frameMappingDone.set(ownerDoc,true);
    if(result)frameMappingCache.set(ownerDoc,result);
    return result;
  }
  function computeFrameMapping(el){
    var doc=el.ownerDocument, x=0, y=0, scale=1, guard=0;
    try {
      while(doc!==document){
        if(++guard>12)return null;
        var host=doc.defaultView.frameElement;if(!host)return null;
        for(var ancestor=host;ancestor;ancestor=ancestor.parentElement){
          var cs=ancestor.ownerDocument.defaultView.getComputedStyle(ancestor);
          if((cs.rotate&&cs.rotate!=='none'&&cs.rotate!=='0deg')||(cs.perspective&&cs.perspective!=='none'))return null;
          if(cs.transform&&cs.transform!=='none'){
            var Matrix=ancestor.ownerDocument.defaultView.DOMMatrix;if(!Matrix)return null;
            var m=new Matrix(cs.transform);
            if(!m.is2D||m.b!==0||m.c!==0||m.a<=0||m.d<=0||Math.abs(m.a-m.d)>0.0001)return null;
          }
        }
        var viewport=CW.frameViewport(host);if(!viewport)return null;
        var k=viewport.k;
        x=viewport.left+(viewport.insetX+x)*k;y=viewport.top+(viewport.insetY+y)*k;scale*=k;
        doc=host.ownerDocument;
      }
      return {x:x,y:y,k:scale};
    }catch(e){return null;}
  }
  CW.frameOf=function(el){
    if(!el||!el.isConnected)return null;
    var m=frameMapping(el);if(!m)return null;
    var r=el.getBoundingClientRect();
    return {left:m.x+r.left*m.k,top:m.y+r.top*m.k,width:r.width*m.k,height:r.height*m.k,k:m.k};
  };
  var active = null, activeKnown = false;
  try { active = document.activeElement; activeKnown = true; } catch(e){}
  function pxNum(v){ var n=parseFloat(v); return isFinite(n)?n:null; }
  function colorOrNull(v){ return (v && v!=='rgba(0, 0, 0, 0)' && v!=='transparent') ? v : null; }
  function firstFont(v){ if(!v)return null; var f=v.split(',')[0].trim(); if(f.length>=2){ var a=f.charAt(0), b=f.charAt(f.length-1); if((a==='"'||a==="'")&&a===b){ f=f.slice(1,-1); } } return f||null; }
  function weightNum(v){ if(v==='normal')return 400; if(v==='bold')return 700; var n=parseInt(v,10); return isFinite(n)?n:null; }
  function alignMap(v){ if(v==='justify')return 'justified'; if(v==='left'||v==='right'||v==='center')return v; if(v==='end')return 'right'; return 'natural'; }
  function directText(el){
    var s='';
    for(var n=el.firstChild;n;n=n.nextSibling){ if(n.nodeType===3){ s+=n.nodeValue; } }
    s=s.replace(/\s+/g,' ').replace(/^ | $/g,'');
    if(s.length>MAX_TEXT){ s=s.slice(0,MAX_TEXT)+'…'; }
    return s;
  }
  function trunc(v,max){ if(v===null||v===undefined)return null; v=String(v); return v.length>max ? v.slice(0,max)+'…' : v; }
  function attr(el,name){ try { return el.getAttribute ? el.getAttribute(name) : null; } catch(e){ return null; } }
  function posInt(v){ var n=parseInt(v,10); return isFinite(n)&&n>0 ? n : null; }
  function testId(el){ var names=['data-testid','data-test','data-qa','data-cy']; for(var i=0;i<names.length;i++){ var v=attr(el,names[i]); if(v)return v; } return null; }
  function domPath(el){
    var parts=[], cur=el;
    while(cur && cur.nodeType===1 && parts.length<8){
      var tag=cur.tagName ? cur.tagName.toLowerCase() : 'node', part=tag, id=cur.id;
      if(id){ parts.unshift(part+'#'+trunc(id,80)); break; }
      var n=1, prev=cur.previousElementSibling;
      while(prev){ if(prev.tagName===cur.tagName)n++; prev=prev.previousElementSibling; }
      parts.unshift(part+':nth-of-type('+n+')'); cur=cur.parentElement;
    }
    return parts.join(' > ');
  }
  function textMetrics(el,r,cs,hasText){
    if(!hasText)return null;
    var first=null,last=null;
    for(var n=el.firstChild;n;n=n.nextSibling){ if(n.nodeType===3 && n.nodeValue && n.nodeValue.length){ if(!first)first=n; last=n; } }
    if(!first)return null;
    try {
      // Range 必须来自元素自己的文档：顶层文档创建的 Range 对 iframe 内节点调用
      // setStart 会抛 WrongDocumentError，被下面的 catch 吞掉，于是 iframe 内**所有**
      // 元素的行数/文本边界/截断检测静默全失。
      var range=el.ownerDocument.createRange(); range.setStart(first,0); range.setEnd(last,last.nodeValue.length);
      var rects=range.getClientRects(), lines=0;
      for(var i=0;i<rects.length;i++){ if(rects[i].width>0 || rects[i].height>0)lines++; }
      var box=range.getBoundingClientRect(), max=posInt(cs&&(cs.webkitLineClamp||cs.lineClamp));
      var clipped=cs&&/(hidden|clip)/.test((cs.overflow||'')+' '+(cs.overflowX||'')+' '+(cs.overflowY||''));
      var ellipsis=cs&&cs.textOverflow==='ellipsis'&&(el.scrollWidth>el.clientWidth+1||el.scrollHeight>el.clientHeight+1);
      return {max:max, lines:max ? Math.min(lines,max) : lines, truncated:!!((max&&lines>max&&clipped)||ellipsis), x:box.left-r.left, y:box.top-r.top, w:box.width, h:box.height};
    }catch(e){ return null; }
  }
  function pseudoContent(el,pseudo){ try { var v=el.ownerDocument.defaultView.getComputedStyle(el,pseudo).content; return v&&v!=='none'&&v!=='normal' ? trunc(v,120) : null; }catch(e){ return null; } }
  function createsStackingContext(cs){
    if(!cs)return false;
    return (cs.position!=='static'&&cs.zIndex!=='auto') || parseFloat(cs.opacity)<1 || cs.transform!=='none' || cs.filter!=='none' || cs.backdropFilter!=='none' || cs.isolation==='isolate' || cs.mixBlendMode!=='normal';
  }
  function pageUrl(){ try { var u=new URL(window.location.href); return u.origin+u.pathname; }catch(e){ return trunc(window.location.href,200); } }
  function ser(el, depth){
    if(count>=MAX_NODES || depth>MAX_DEPTH){ truncated=true; return null; }
    if(visited.has(el)||attr(el,'data-facet-highlight')==='true')return null;
    visited.add(el);
    var cs;
    try { cs=el.ownerDocument.defaultView.getComputedStyle(el); CW.captureStyles.set(el,cs); } catch(e){ cs=null; }
    if(cs && cs.display==='none'){ return null; }
    var r;
    try { r=el.getBoundingClientRect(); } catch(e){ return null; }
    var screenRect=CW.frameOf(el);if(!screenRect)return null;
    count++;
    var myId = ++seq;
    CW.reg[myId] = el;
    CW.elementIds.set(el,myId);
    var tag = el.tagName ? el.tagName.toLowerCase() : 'node';
    var oy = cs ? cs.overflowY : '';
    var ox = cs ? cs.overflowX : '';
    var vScroll = el.scrollHeight>el.clientHeight+1 && /(auto|scroll)/.test(oy);
    var hScroll = el.scrollWidth>el.clientWidth+1 && /(auto|scroll)/.test(ox);
    var sd = vScroll && hScroll ? 'both' : (vScroll ? 'vertical' : (hScroll ? 'horizontal' : null));
    var cls = null;
    if(el.className){ cls = (el.className.baseVal!==undefined) ? el.className.baseVal : (typeof el.className==='string' ? el.className : null); }
    var dt = directText(el);
    var hasText = !!dt;
    var tm = textMetrics(el,r,cs,hasText);
    var op = cs ? pxNum(cs.opacity) : null;
    var bg = cs ? colorOrNull(cs.backgroundColor) : null;
    var rad = cs ? Math.max(pxNum(cs.borderTopLeftRadius)||0, pxNum(cs.borderTopRightRadius)||0, pxNum(cs.borderBottomLeftRadius)||0, pxNum(cs.borderBottomRightRadius)||0) : 0;
    var bw = cs ? (pxNum(cs.borderTopWidth)||0) : 0;
    var bc = (bw>0 && cs) ? colorOrNull(cs.borderTopColor) : null;
    var clip = cs ? (/(hidden|clip)/.test(ox) || /(hidden|clip)/.test(oy)) : false;
    var rot=null, kx=null, ky=null;
    if(cs && cs.transform && cs.transform!=='none'){
      try {
        var m = new DOMMatrix(cs.transform);
        var sX = Math.sqrt(m.a*m.a + m.b*m.b);
        var sY = Math.sqrt(m.c*m.c + m.d*m.d);
        var rr = Math.atan2(m.b, m.a) * 180 / Math.PI;
        if(Math.abs(sX-1)>1e-3) kx = sX;
        if(Math.abs(sY-1)>1e-3) ky = sY;
        if(Math.abs(rr)>1e-2) rot = rr;
      } catch(e){}
    }
    var ariaDisabled = attr(el,'aria-disabled'), ariaSelected = attr(el,'aria-selected'), ariaPressed = attr(el,'aria-pressed');
    var nativeDisabled = el.disabled===true || (el.matches && el.matches(':disabled'));
    // Enabled describes the control itself. Flat-tree inertness and modal
    // blocking are separate captured input relationships, not DOM ancestry.
    var en = (nativeDisabled || ariaDisabled==='true') ? false : null;
    var sel = (el.checked===true || el.selected===true || ariaSelected==='true' || ariaPressed==='true') ? true : null;
    var foc=null;try { foc=el===el.ownerDocument.activeElement; }catch(e){}
    var col = (hasText && cs) ? colorOrNull(cs.color) : null;
    var fs = (hasText && cs) ? pxNum(cs.fontSize) : null;
    var ff = (hasText && cs) ? firstFont(cs.fontFamily) : null;
    var fw = (hasText && cs) ? weightNum(cs.fontWeight) : null;
    var ta = (hasText && cs) ? alignMap(cs.textAlign) : null;
    var lh = (hasText && cs) ? pxNum(cs.lineHeight) : null;
    var zi = (cs && cs.zIndex && cs.zIndex!=='auto') ? cs.zIndex : null;
    var bgi = (cs && cs.backgroundImage && cs.backgroundImage!=='none') ? trunc(cs.backgroundImage,200) : null;
    var src = null, isz = null;
    if(tag==='img'){ src = el.currentSrc || el.src || null; if(src && src.length>200){ src = src.slice(0,200)+'…'; } if(el.naturalWidth>0){ isz = el.naturalWidth + 'x' + el.naturalHeight; } }
    var ph = (el.getAttribute && el.getAttribute('placeholder')) || null;
    var itype = (tag==='input' && el.getAttribute) ? (el.getAttribute('type') || 'text') : null;
    var semanticTag=/^(a|button|input|select|textarea|summary)$/i.test(tag);
    var role=attr(el,'role'), tabindex=attr(el,'tabindex'), pointer=cs&&cs.cursor==='pointer';
    var reasons=[];
    if(semanticTag)reasons.push('semantic:'+tag);
    if(role==='button'||role==='link'||role==='menuitem'||role==='checkbox'||role==='switch'||role==='tab')reasons.push('role:'+role);
    if(pointer)reasons.push('cursor:pointer');
    if(tabindex!==null&&tabindex!=='-1')reasons.push('keyboard');
    if(typeof el.onclick==='function')reasons.push('onclick');
    if(typeof el.onpointerup==='function')reasons.push('pointerup');
    var clickable=reasons.length>0;
    var formControl=/^(input|textarea|select)$/i.test(tag);
    var textInput=tag==='textarea'||(tag==='input'&&!/^(button|submit|reset|checkbox|radio|range|color|file|hidden|image)$/i.test(itype));
    var editingHost=el.isContentEditable===true && !(el.parentElement&&el.parentElement.isContentEditable);
    var focusable=!nativeDisabled&&(el.tabIndex>=0||tabindex!==null||editingHost);
    var editable=(textInput||editingHost) ? !(el.readOnly===true||attr(el,'aria-readonly')==='true') : null;
    var secret=(formControl||editingHost) && (itype==='password'||attr(el,'autocomplete')==='current-password'||attr(el,'autocomplete')==='new-password');
    var rawValue=formControl && typeof el.value==='string' ? el.value : (editingHost ? el.textContent : null);
    var value=rawValue!==null&&!secret ? trunc(rawValue,200) : null;
    var valueState=(formControl||editingHost) ? (secret ? 'redacted' : (rawValue ? 'set' : 'empty')) : null;
    var box=cs ? 'margin='+[cs.marginTop,cs.marginRight,cs.marginBottom,cs.marginLeft].join(' ')+'; padding='+[cs.paddingTop,cs.paddingRight,cs.paddingBottom,cs.paddingLeft].join(' ')+'; border='+[cs.borderTopWidth,cs.borderRightWidth,cs.borderBottomWidth,cs.borderLeftWidth].join(' ') : null;
    var radii=cs ? [cs.borderTopLeftRadius,cs.borderTopRightRadius,cs.borderBottomRightRadius,cs.borderBottomLeftRadius].join(' ') : null;
    var frameAccess=null;
    if(tag==='iframe'){ try { frameAccess=el.contentDocument ? 'same-origin' : 'unavailable'; }catch(e){ frameAccess='cross-origin'; } }
    var node = {
      id: myId,
      visibility: cs ? cs.visibility : null,
      tag: tag,
      domId: el.id || null,
      cls: cls,
      role: el.getAttribute ? el.getAttribute('role') : null,
      aria: el.getAttribute ? (el.getAttribute('aria-label') || el.getAttribute('title')) : null,
      text: dt || null,
      x: screenRect.left, y: screenRect.top, w: screenRect.width, h: screenRect.height,
      clickable: clickable,
      scrollable: (vScroll || hScroll),
      sd: sd,
      href: (tag==='a' && el.getAttribute) ? el.getAttribute('href') : null,
      itype: itype,
      sx: (vScroll||hScroll) ? (el.scrollLeft||0) : null,
      sy: (vScroll||hScroll) ? (el.scrollTop||0) : null,
      cw: (vScroll||hScroll) ? el.scrollWidth : null,
      ch: (vScroll||hScroll) ? el.scrollHeight : null,
      children: []
    };
    if(op!==null && op!==1) node.op = op;
    if(bg) node.bg = bg;
    if(rad>0) node.rad = rad;
    if(bw>0){ node.bw = bw; if(bc) node.bc = bc; }
    if(clip) node.clip = true;
    if(rot!==null) node.rot = rot;
    if(kx!==null) node.kx = kx;
    if(ky!==null) node.ky = ky;
    if(en===false) node.en = false;
    if(sel) node.sel = true;
    if(foc!==null)node.foc = foc;
    node.focusable = focusable;
    if(editable!==null)node.editable=editable;
    if(col) node.col = col;
    if(fs!==null) node.fs = fs;
    if(ff) node.ff = ff;
    if(fw!==null) node.fw = fw;
    if(ta) node.ta = ta;
    if(lh!==null) node.lh = lh;
    if(tm){
      if(tm.max!==null) node.ml=tm.max;
      if(tm.lines>0) node.lc=tm.lines;
      node.tr=tm.truncated;
      if(tm.w>0||tm.h>0){ node.tx=tm.x; node.ty=tm.y; node.tw=tm.w; node.th=tm.h; }
      if(lh!==null&&fs!==null&&lh>fs) node.lsp=lh-fs;
    }
    if(zi) node.zi = zi;
    if(bgi) node.bgi = bgi;
    if(src) node.src = src;
    if(isz) node.isz = isz;
    if(ph) node.ph = ph;
    var tid=testId(el), path=domPath(el), ariaDescription=attr(el,'aria-description'), ariaExpanded=attr(el,'aria-expanded'), ariaChecked=attr(el,'aria-checked');
    if(tid)node.tid=trunc(tid,160);
    if(path)node.path=trunc(path,300);
    if(reasons.length)node.ir=reasons.join(',');
    if(ariaDescription)node.ad=trunc(ariaDescription,200);
    if(ariaDisabled)node.aD=ariaDisabled;
    if(ariaExpanded)node.ae=ariaExpanded;
    if(ariaChecked)node.ac=ariaChecked;
    if(ariaSelected)node.aS=ariaSelected;
    if(attr(el,'name'))node.nm=trunc(attr(el,'name'),160);
    if(attr(el,'target'))node.target=trunc(attr(el,'target'),80);
    if(attr(el,'autocomplete'))node.auto=trunc(attr(el,'autocomplete'),80);
    if(attr(el,'inputmode'))node.im=trunc(attr(el,'inputmode'),80);
    if(el.isContentEditable)node.ce='true';
    if(value!==null)node.val=value;
    if(valueState)node.vs=valueState;
    if(typeof el.oncontextmenu==='function')node.lclick=true;
    if(cs){
      node.disp=cs.display; node.pos=cs.position; node.ov=cs.overflowX+'/'+cs.overflowY; node.pe=cs.pointerEvents;
      if(box)node.box=trunc(box,200); if(radii)node.rads=trunc(radii,120);
      if(cs.boxShadow&&cs.boxShadow!=='none')node.sh=trunc(cs.boxShadow,200);
      if(cs.outline&&cs.outline!=='none')node.ol=trunc(cs.outline,160);
      if(cs.filter&&cs.filter!=='none')node.fil=trunc(cs.filter,160);
      if(cs.backdropFilter&&cs.backdropFilter!=='none')node.bfil=trunc(cs.backdropFilter,160);
      if(cs.transformOrigin&&cs.transformOrigin!=='50% 50%')node.tor=trunc(cs.transformOrigin,100);
      if(hasText){
        node.ws=cs.whiteSpace; if(cs.letterSpacing&&cs.letterSpacing!=='normal')node.ls=cs.letterSpacing;
        if(cs.textDecorationLine&&cs.textDecorationLine!=='none')node.td=cs.textDecorationLine;
        if(cs.textOverflow&&cs.textOverflow!=='clip')node.to=cs.textOverflow;
      }
      if(tag==='img'||tag==='video'||tag==='canvas'){ if(cs.objectFit)node.ofit=cs.objectFit; if(cs.objectPosition)node.opos=cs.objectPosition; }
      if(createsStackingContext(cs))node.stack='true';
    }
    if(tag==='img'&&attr(el,'alt'))node.alt=trunc(attr(el,'alt'),200);
    var pb=pseudoContent(el,'::before'), pa=pseudoContent(el,'::after');
    if(pb)node.pb=pb; if(pa)node.pa=pa;
    if(el.shadowRoot&&el.shadowRoot.mode==='open')node.shadow='true';
    if(tag==='iframe'){ if(attr(el,'src'))node.fsrc=trunc(attr(el,'src'),200); if(frameAccess)node.faccess=frameAccess; }
    var childElements;
    if(el.shadowRoot&&el.shadowRoot.mode==='open')childElements=Array.from(el.shadowRoot.children);
    else if(tag==='slot'){
      childElements=el.assignedElements ? el.assignedElements({flatten:true}) : [];
      if(!childElements.length)childElements=Array.from(el.children);
    }else childElements=Array.from(el.children);
    for(var ci=0;ci<childElements.length;ci++){
      var sn = ser(childElements[ci], depth+1);
      if(sn){ node.children.push(sn); }
    }
    if(tag==='iframe'){
      try{
        var doc=el.contentDocument, body=doc&&(doc.body||doc.documentElement);
        if(body){var frameRoot=ser(body,depth+1);if(frameRoot){node.children.push(frameRoot);node.clip=true;}else node.faccess='unmapped-or-truncated';}
      }catch(e){node.faccess='cross-origin';}
    }
    if((tag==='slot'||(cs&&cs.display==='contents'))&&node.children.length){
      node.x=Math.min.apply(null,node.children.map(function(c){return c.x;}));
      node.y=Math.min.apply(null,node.children.map(function(c){return c.y;}));
      node.w=Math.max.apply(null,node.children.map(function(c){return c.x+c.w;}))-node.x;
      node.h=Math.max.apply(null,node.children.map(function(c){return c.y+c.h;}))-node.y;
      node.clip=false;node.geometrySource='children-union';
    }
    if(screenRect.k!==1){
      ['rad','bw','fs','lh','tx','ty','tw','th','lsp','sx','sy','cw','ch'].forEach(function(key){if(typeof node[key]==='number')node[key]*=screenRect.k;});
    }
    return node;
  }
  var rootEl = document.body || document.documentElement;
  var root = rootEl ? ser(rootEl, 0) : null;
  var de=document.documentElement;
  var paintScene=collectPaintScene(CW);
  return {
    dpr: (window.devicePixelRatio||1), count: count, truncated: truncated, ms: Date.now()-started,
    doc: {url:pageUrl(), title:trunc(document.title||'',160), lang:(de&&de.lang)||null, ready:document.readyState||null, viewport:(window.innerWidth||0)+'x'+(window.innerHeight||0)+'@'+(window.devicePixelRatio||1)},
    root: root,
    paintScene: paintScene
  };
})();
