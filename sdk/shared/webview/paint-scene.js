(function collectPaintScene(CW) {
  // CSSOM observations, not a replay of the browser's paint algorithm. Bounding
  // rectangles are explicitly labelled; rotated boxes are not opaque rectangles.
  var limit = 4000, maxDepth = 64, maxFragments = 32, maxAnimations = 256;
  var started = performance.now(), nodes = [], documents = [], issues = [], styles = [], styleIds = new Map();
  var visited = new WeakSet(), documentIds = new WeakMap(), truncated = false;
  CW.paintIds = CW.paintIds || new WeakMap();
  CW.paintSequence = CW.paintSequence || 0;
  CW.paintEpoch = CW.paintEpoch || (Date.now().toString(36) + '-' + Math.random().toString(36).slice(2));
  CW.paintGeneration = (CW.paintGeneration || 0) + 1;
  var properties = [
    'display', 'visibility', 'opacity', 'position', 'zIndex', 'order', 'float', 'pointerEvents',
    'left', 'right', 'top', 'bottom',
    'transform', 'transformOrigin', 'transformStyle', 'perspective', 'perspectiveOrigin', 'backfaceVisibility',
    'translate', 'rotate', 'scale', 'zoom', 'offsetPath', 'overlay', 'interactivity', 'isolation', 'mixBlendMode', 'filter', 'backdropFilter', 'webkitBackdropFilter',
    'contain', 'containerType', 'willChange', 'contentVisibility',
    'overflowX', 'overflowY', 'overflowClipMargin', 'clip', 'clipPath', 'maskImage', 'webkitMaskImage',
    'maskBorderSource', 'webkitMaskBoxImageSource', 'borderShape', 'cornerShape',
    'cornerTopLeftShape', 'cornerTopRightShape', 'cornerBottomLeftShape', 'cornerBottomRightShape',
    'width', 'height', 'boxSizing', 'paddingTop', 'paddingRight', 'paddingBottom', 'paddingLeft',
    'borderTopWidth', 'borderRightWidth', 'borderBottomWidth', 'borderLeftWidth',
    'borderTopStyle', 'borderRightStyle', 'borderBottomStyle', 'borderLeftStyle',
    'borderTopColor', 'borderRightColor', 'borderBottomColor', 'borderLeftColor',
    'borderTopLeftRadius', 'borderTopRightRadius', 'borderBottomRightRadius', 'borderBottomLeftRadius',
    'backgroundColor', 'backgroundImage', 'backgroundClip', 'backgroundOrigin', 'backgroundPosition',
    'backgroundSize', 'backgroundRepeat', 'backgroundAttachment', 'backgroundBlendMode',
    'boxShadow', 'outlineStyle', 'outlineWidth', 'outlineOffset', 'appearance', 'webkitAppearance',
    'writingMode', 'columnCount', 'columnWidth', 'content', 'animationName', 'transitionProperty'
  ];
  var cssNames = properties.map(function (key) {
    var property = key.replace(/[A-Z]/g, function (letter) { return '-' + letter.toLowerCase(); });
    return property.indexOf('webkit-') === 0 ? '-' + property : property;
  });
  function id(el) {
    var value = CW.paintIds.get(el);
    if (!value) { value = ++CW.paintSequence; CW.paintIds.set(el, value); }
    return value;
  }
  function unknown(reason) { return { state: 'unknown', reason: reason }; }
  function known(value) { return { state: 'known', value: value }; }
  function selector(el, text) {
    try { return known(el.matches(text)); } catch (e) { return unknown('selector-unavailable:' + text); }
  }
  function css(el, pseudo) {
    try {
      var style = !pseudo && CW.captureStyles && CW.captureStyles.get(el);
      if (!style) style = el.ownerDocument.defaultView.getComputedStyle(el, pseudo || null);
      if (pseudo && pseudo !== '::backdrop' && (style.content === 'none' || style.content === 'normal')) return known(null);
      var result = {}, complete = true;
      properties.forEach(function (key, index) {
        var value = style.getPropertyValue(cssNames[index]);
        if (typeof value !== 'string' || value.length === 0) result[key] = null;
        else { if (value.length > 4096) complete = false; result[key] = value.slice(0, 4096); }
      });
      var key = JSON.stringify(result), index = styleIds.get(key);
      if (index === undefined) { index = styles.length; styleIds.set(key, index); styles.push(result); }
      return { state: 'known', value: index, complete: complete };
    } catch (e) { return unknown('computed-style-unavailable'); }
  }
  // The six values the walk itself branches on. Reading these for every element
  // is cheap; the full property set is read later, and only where it can answer
  // a question about the screen.
  var screenKeys = ['display', 'overlay', 'overflowX', 'overflowY', 'contain', 'pointerEvents'];
  var screenNames = screenKeys.map(function (key) { return cssNames[properties.indexOf(key)]; });
  function screen(el) {
    try {
      var style = (CW.captureStyles && CW.captureStyles.get(el)) || el.ownerDocument.defaultView.getComputedStyle(el);
      var out = {};
      for (var i = 0; i < screenKeys.length; i++) out[screenKeys[i]] = style.getPropertyValue(screenNames[i]);
      return out;
    } catch (e) { return null; }
  }
  function rect(r) { return { x: r.left, y: r.top, w: r.width, h: r.height }; }
  // Modal input blocking survives display:none. Search DOM/open-shadow roots
  // independently of paint-box pruning; a bounded positive observation is
  // enough, while absence cannot rule out inaccessible closed shadow roots.
  function modalPresence(doc) {
    var remaining = limit;
    function scan(root, depth) {
      if (!root || depth > maxDepth || remaining-- <= 0) return false;
      if (root.namespaceURI === 'http://www.w3.org/1999/xhtml' && root.localName === 'dialog') {
        var modal = selector(root, ':modal');
        if (modal.state === 'known' && modal.value) return true;
      }
      if (root.shadowRoot && scan(root.shadowRoot, depth + 1)) return true;
      for (var child = root.firstElementChild; child && remaining > 0; child = child.nextElementSibling) {
        if (scan(child, depth + 1)) return true;
      }
      return false;
    }
    return scan(doc.documentElement, 0) ? known(true) : unknown(remaining <= 0 ? 'modal-presence-scan-budget' : 'modal-presence-not-proven');
  }
  function documentInfo(doc, frameId) {
    if (documentIds.has(doc)) return documentIds.get(doc);
    var index = documents.length, win = doc.defaultView;
    documentIds.set(doc, index);
    var info = { id: index, frameId: frameId, rootId: null,
      viewport: { w: win.innerWidth, h: win.innerHeight, dpr: win.devicePixelRatio },
      scroll: { x: win.scrollX, y: win.scrollY }, readyState: doc.readyState,
      visualViewport: win.visualViewport ? { x: win.visualViewport.offsetLeft, y: win.visualViewport.offsetTop,
        w: win.visualViewport.width, h: win.visualViewport.height, scale: win.visualViewport.scale } : null,
      fullscreenId: doc.fullscreenElement ? id(doc.fullscreenElement) : null,
      animations: unknown('animation-list-unavailable'), modalPresent: modalPresence(doc),
      unsupportedProperties: unknown('css-property-support-unavailable') };
    try {
      if (win.CSS && typeof win.CSS.supports === 'function') {
        info.unsupportedProperties = known(properties.filter(function (key, index) {
          return !win.CSS.supports(cssNames[index], 'initial');
        }));
      }
    } catch (e) { /* Missing observation is not an unsupported feature. */ }
    try {
      if (typeof doc.getAnimations === 'function') {
        // Paused and finished fill effects can still establish stacking
        // contexts even when their current opacity/transform looks initial.
        var active = doc.getAnimations().filter(function (a) { return a.playState !== 'idle' || a.pending; });
        info.animations = { state: 'known', complete: active.length <= maxAnimations, value: active.slice(0, maxAnimations).map(function (a) {
          var target = a.effect && a.effect.target;
          return { targetId: target && target.nodeType === 1 ? id(target) : null, playState: a.playState, pending: !!a.pending };
        }) };
      }
    } catch (e) { /* Preserve the explicit observation gap. */ }
    info.localToRoot = unknown('document-viewport-mapping-unavailable');
    try {
      var root = doc.documentElement, mapped = root && CW.frameOf(root), box = root && root.getBoundingClientRect();
      if (mapped && box) info.localToRoot = known([mapped.k, 0, 0, mapped.k, mapped.left - box.left * mapped.k, mapped.top - box.top * mapped.k]);
    } catch (e) { /* A rotated or inaccessible frame cannot invent a mapping. */ }
    documents.push(info);
    return index;
  }
  function collect(el, parentId, docId, depth) {
    if (visited.has(el)) return null;
    if (nodes.length >= limit || depth > maxDepth) { truncated = true; return null; }
    visited.add(el);
    var nodeId = id(el), probe = screen(el), frame = null, fragments = [], geometryComplete = true;
    // display:none suppresses the whole CSS box subtree. visibility:hidden does
    // not: a descendant can explicitly become visible again.
    if (probe && probe.display === 'none' && el !== el.ownerDocument.documentElement) return null;
    try {
      frame = rect(el.getBoundingClientRect());
      var clientRects = el.getClientRects();
      geometryComplete = clientRects.length <= maxFragments;
      for (var i = 0; i < Math.min(clientRects.length, maxFragments); i++) fragments.push(rect(clientRects[i]));
    } catch (e) { geometryComplete = false; }
    var modal = selector(el, ':modal'), popover = selector(el, ':popover-open');
    var inTopLayer = (probe && probe.overlay === 'auto') || (modal.state === 'known' && modal.value) || (popover.state === 'known' && popover.value) || el.ownerDocument.fullscreenElement === el;
    var row = { id: nodeId, parentId: parentId, documentId: docId,
      semanticId: CW.elementIds.get(el) || null, tag: (el.localName || '').toLowerCase(), namespace: el.namespaceURI,
      css: null, element: el, frame: frame, fragments: fragments, geometryComplete: geometryComplete,
      geometryKind: 'document-viewport-axis-aligned-bounds', children: [], offsetParentId: null,
      pointerEvents: null, inert: null, modal: modal, popover: popover,
      shadow: el.shadowRoot ? 'open' : 'not-observable', frameAccess: null,
      pseudo: { before: css(el, '::before'), after: css(el, '::after'), backdrop: inTopLayer ? css(el, '::backdrop') : known(null) } };
    if (probe && (/(hidden|clip|auto|scroll)/.test(probe.overflowX + ' ' + probe.overflowY)
      || /\b(paint|strict|content)\b/.test(probe.contain))) {
      try {
        var client = { x: el.clientLeft, y: el.clientTop, w: el.clientWidth, h: el.clientHeight };
        row.clientBox = Object.keys(client).every(function (key) { return typeof client[key] === 'number' && isFinite(client[key]) && client[key] >= 0; })
          ? known(client) : unknown('client-box-unavailable');
      } catch (e) { row.clientBox = unknown('client-box-unavailable'); }
    }
    try { row.offsetParentId = el.offsetParent ? id(el.offsetParent) : null; } catch (e) { issues.push({ id: nodeId, reason: 'offset-parent-unavailable' }); }
    if (probe) {
      row.pointerEvents = probe.pointerEvents;
    }
    try { row.inert = typeof el.inert === 'boolean' ? el.inert : null; } catch (e) { /* no value is not false */ }
    nodes.push(row);
    var children;
    if (el.shadowRoot) children = Array.from(el.shadowRoot.children);
    else if (row.tag === 'slot') {
      children = el.assignedElements ? el.assignedElements({ flatten: true }) : [];
      if (!children.length) children = Array.from(el.children);
    } else children = Array.from(el.children);
    children.forEach(function (child) { var next = collect(child, nodeId, docId, depth + 1); if (next !== null) row.children.push(next); });
    if (row.tag === 'iframe') {
      try {
        var nested = el.contentDocument;
        if (nested && nested.documentElement) {
          var nestedId = documentInfo(nested, nodeId);
          var nestedRoot = collect(nested.documentElement, nodeId, nestedId, depth + 1);
          documents[nestedId].rootId = nestedRoot;
          if (nestedRoot !== null) row.children.push(nestedRoot);
          row.frameAccess = 'same-origin';
        } else row.frameAccess = 'unavailable';
      } catch (e) { row.frameAccess = 'cross-origin'; }
    }
    return nodeId;
  }
  var mainDoc = documentInfo(document, null);
  if (document.documentElement) documents[mainDoc].rootId = collect(document.documentElement, null, mainDoc, 0);
  // A node that is entirely outside its own document's viewport cannot answer a
  // question about a point on the screen, so its property set is never read.
  // Ancestors of anything on screen are always read: the clip chain runs through
  // them. A box with no area cannot be ruled out by its own geometry either.
  var rowsById = new Map();
  nodes.forEach(function (node) { rowsById.set(node.id, node); });
  for (var back = nodes.length - 1; back >= 0; back--) {
    var row = nodes[back];
    if (!row.needed) {
      var view = documents[row.documentId] && documents[row.documentId].viewport, box = row.frame;
      row.needed = !view || !box || box.w <= 0 || box.h <= 0
        || (box.x < view.w && box.y < view.h && box.x + box.w > 0 && box.y + box.h > 0);
    }
    if (row.needed && row.parentId !== null) {
      var owner = rowsById.get(row.parentId);
      if (owner) owner.needed = true;
    }
  }
  nodes.forEach(function (node) {
    node.css = node.needed ? css(node.element) : unknown('outside-viewport');
    delete node.element; delete node.needed;
  });
  var actualIds = new Set(nodes.map(function (n) { return n.id; }));
  nodes.forEach(function (n) { if (n.offsetParentId !== null && !actualIds.has(n.offsetParentId)) issues.push({ id: n.id, reason: 'offset-parent-outside-capture' }); });
  // Factor observed common values out of the templates. This is a lossless
  // dictionary of this capture, never an assumption about browser defaults.
  var styleBase = {};
  properties.forEach(function (property) {
    var counts = new Map(), winner = null, max = 0;
    styles.forEach(function (style) { var value = style[property], n = (counts.get(value) || 0) + 1; counts.set(value, n); if (n > max) { max = n; winner = value; } });
    styleBase[property] = winner;
  });
  styles = styles.map(function (style) { var delta = {}; properties.forEach(function (property) { if (style[property] !== styleBase[property]) delta[property] = style[property]; }); return delta; });
  var nodeFlags = [], flagIds = new Map();
  var flagKeys = ['namespace', 'pointerEvents', 'inert', 'modal', 'popover', 'shadow', 'frameAccess', 'pseudo'];
  nodes.forEach(function (node) {
    var flags = {}; flagKeys.forEach(function (key) { flags[key] = node[key]; delete node[key]; });
    var key = JSON.stringify(flags), index = flagIds.get(key);
    if (index === undefined) { index = nodeFlags.length; flagIds.set(key, index); nodeFlags.push(flags); }
    node.flags = index;
    delete node.geometryKind;
  });
  return { collector: 'dom-css', epoch: CW.paintEpoch, generation: CW.paintGeneration,
    source: 'cssom-single-task', documents: documents, nodes: nodes, styles: styles, styleBase: styleBase, nodeFlags: nodeFlags, geometryKind: 'document-viewport-axis-aligned-bounds', truncated: truncated, issues: issues,
    topLayerOrder: unknown('browser-top-layer-order-not-exposed'),
    composedFrame: unknown('browser-compositor-frame-not-exposed'), elapsedMs: performance.now() - started };
})
