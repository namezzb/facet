const $ = id => document.getElementById(id);
let current; let selected; let epoch = 0; let busy = false;
let records = []; let byRef = new Map(); const collapsed = new Set();
const el = (tag, text, cls) => { const node = document.createElement(tag); if (text !== undefined) node.textContent = text; if (cls) node.className = cls; return node; };
const showError = reason => { $('error').hidden = !reason; $('error').textContent = reason?.message ?? ''; };
async function request(path, options = {}) {
  const response = await fetch(path, { ...options, signal: AbortSignal.timeout(35000) });
  const data = await response.json(); if (!response.ok) throw new Error(data.error ?? `HTTP ${response.status}`); return data;
}
async function call(name, input = {}) {
  const result = await request(`/api/tools/${name}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(input) });
  if (!result.ok) throw new Error(`${result.error.code}: ${result.error.message}`); return result.data;
}
function history() {
  $('history').replaceChildren(...records.map(record => {
    const button = el('button', undefined, `history-item ${record.id === current?.summary.id ? 'selected' : ''}`);
    button.append(el('strong', `${record.pinned ? '◆ ' : ''}${record.title || record.target.appId}`), el('small', `${new Date(record.storedAt).toLocaleTimeString()} · ${record.nodes} 节点`), el('small', record.id.slice(0, 8)));
    button.addEventListener('click', () => load(record.id).catch(showError)); return button;
  }));
  if (!records.length) $('history').append(el('p', '暂无证据。采集一次真实快照即可开始。', 'empty'));
}
async function refresh() {
  const [tools, list] = await Promise.all([request('/api/tools'), call('facet_evidence_list')]);
  records = list; history();
  const live = tools.some(t => t.name === 'facet_capture');
  $('capture').disabled = busy || !live;
  $('target').textContent = live ? 'SDK 已装配' : '离线模式 · 读取本地证据';
  if (live) {
    try { const target = await call('facet_target'); $('target').textContent = `${target.identity.deviceType.toUpperCase()} · ${target.identity.appBundleId}`; }
    catch (error) { $('target').textContent = error.message; $('capture').disabled = true; }
  }
}
async function load(id) {
  const turn = ++epoch; showError(null); const data = await call('facet_evidence_load', { id });
  if (turn !== epoch) return;
  current = data; selected = undefined; collapsed.clear(); byRef = new Map(data.snapshot.nodes.map(n => [n.ref, n]));
  $('search').value = ''; $('count').textContent = `${data.snapshot.nodes.length}`;
  $('snapshot-title').textContent = data.summary.title || '真实设备画面';
  $('pin').disabled = false; $('pin').textContent = data.summary.pinned ? '解除固定' : '固定证据';
  $('metadata').textContent = JSON.stringify(data.snapshot.metadata, null, 2);
  $('status').textContent = `${data.snapshot.target.platform} · ${data.snapshot.screen.width} × ${data.snapshot.screen.height} pt · ${data.snapshot.mode} · ${data.snapshot.readiness}`;
  $('capture-info').textContent = `树采集 ${new Date(data.snapshot.completedAt).toLocaleTimeString()} · 画面独立采集 · 图上选择为几何候选`;
  $('detail').replaceChildren(el('p', '点击节点或截图查看属性', 'empty')); $('raw').textContent = '—'; $('source').textContent = '—';
  $('selection').setAttribute('visibility', 'hidden'); $('selection').style.visibility = 'hidden'; $('candidates').replaceChildren();
  $('image-wrap').hidden = true; $('image-empty').hidden = false; $('image-empty').textContent = '正在读取截图…';
  history(); tree(); location.hash = id;
  const asset = data.summary.assets.find(a => ['image/png', 'image/jpeg'].includes(a.mimeType));
  if (!asset) { $('image-empty').textContent = '这份证据未包含截图，节点树仍可离线查看。'; return; }
  const image = await call('facet_evidence_asset', { id, name: asset.name });
  if (turn !== epoch) return;
  // A different aspect ratio has no verified mapping. Disable overlay rather than invent coordinates.
  const screen = data.snapshot.screen;
  const aligned = image.width > 0 && image.height > 0 && Math.abs(image.width / image.height - screen.width / screen.height) < .005;
  $('image-wrap').dataset.aligned = String(aligned);
  $('image-wrap').dataset.ratio = String(image.width / image.height);
  $('overlay').setAttribute('viewBox', `0 0 ${screen.width} ${screen.height}`);
  $('overlay').hidden = !aligned;
  $('screenshot').src = `data:${image.mimeType};base64,${image.base64}`;
  $('image-wrap').hidden = false; $('image-empty').hidden = true; resizeImage();
  if (!aligned) $('capture-info').textContent += ' · 比例不一致，无法叠加坐标';
  drawSelection();
}
function tree() {
  if (!current) return;
  const filter = $('search').value.toLowerCase(); const rows = [];
  const stack = current.snapshot.roots.map(ref => ({ ref, depth: 0 })).reverse();
  while (stack.length) {
    const { ref, depth } = stack.pop(); const node = byRef.get(ref);
    if (!node) continue;
    const matches = !filter || [node.type, node.text, node.label, node.testId, node.ref].some(v => v?.toLowerCase().includes(filter));
    if (matches) {
      const row = el('div', undefined, 'tree-row');
      for (let i = 0; i < Math.min(depth, 6); i++) row.append(el('span', '', 'tree-indent'));
      const fold = el('button', node.children.length ? (collapsed.has(ref) ? '▸' : '▾') : '·', 'fold');
      fold.setAttribute('aria-label', `${collapsed.has(ref) ? '展开' : '折叠'} ${node.type}`); fold.disabled = !node.children.length || Boolean(filter);
      fold.addEventListener('click', () => { collapsed.has(ref) ? collapsed.delete(ref) : collapsed.add(ref); tree(); });
      const button = el('button', node.type, `tree-node ${selected?.ref === ref ? 'selected' : ''}`); button.dataset.ref = ref;
      const text = node.text || node.label || node.testId; if (text) button.append(el('small', text));
      button.title = `${node.type} ${text || ''}`; button.addEventListener('click', () => select(ref)); row.append(fold, button); rows.push(row);
    }
    if (!collapsed.has(ref) || filter) for (const child of [...node.children].reverse()) stack.push({ ref: child, depth: depth + 1 });
  }
  $('tree').replaceChildren(...rows); if (!rows.length) $('tree').append(el('p', '没有匹配节点', 'empty'));
}
function select(ref) {
  selected = byRef.get(ref); if (!selected) return;
  const node = selected; $('source').textContent = node.source;
  const dl = el('dl');
  for (const [key, value] of Object.entries({ 文字: node.text, 标识: node.testId, 标签: node.label, ref: node.ref, runtimeId: node.runtimeId, host: node.hostRuntimeId, 几何: node.frame, 局部状态: node.state, 路径: node.stablePath })) {
    dl.append(el('dt', key), el('dd', value === null ? '未知 / 未提供' : typeof value === 'object' ? JSON.stringify(value) : value));
  }
  $('detail').replaceChildren(el('h3', node.type), dl); $('raw').textContent = JSON.stringify(node.attributes, null, 2);
  tree(); drawSelection();
}
function resizeImage() {
  const wrap = $('image-wrap'); const stage = wrap.parentElement;
  const ratio = Number(wrap.dataset.ratio); if (!(ratio > 0)) return;
  const width = Math.max(1, Math.min(stage.clientWidth - 40, (stage.clientHeight - 40) * ratio));
  wrap.style.width = `${width}px`; wrap.style.height = `${width / ratio}px`;
}
new ResizeObserver(resizeImage).observe($('image-wrap').parentElement);
function drawSelection() {
  const rect = $('selection'); const f = selected?.frame;
  const show = f && $('image-wrap').dataset.aligned === 'true'; rect.style.visibility = show ? 'visible' : 'hidden';
  if (show) for (const key of ['x', 'y', 'width', 'height']) rect.setAttribute(key, String(f[key]));
}
$('screenshot').addEventListener('click', async event => {
  if (!current || $('image-wrap').dataset.aligned !== 'true') return;
  const id = current.summary.id; const box = event.target.getBoundingClientRect(); const screen = current.snapshot.screen;
  try {
    const result = await call('facet_point', { id, x: (event.clientX - box.left) / box.width * screen.width, y: (event.clientY - box.top) / box.height * screen.height });
    if (current?.summary.id !== id) return;
    const candidates = result.candidates.sort((a, b) => a.frame.width * a.frame.height - b.frame.width * b.frame.height);
    $('candidates').replaceChildren(...candidates.map(node => { const button = el('button', `${node.type} · ${node.ref.split('/').at(-1)}`); button.addEventListener('click', () => select(node.ref)); return button; }));
    if (candidates[0]) select(candidates[0].ref);
  } catch (error) { showError(error); }
});
$('search').addEventListener('input', tree);
$('refresh').addEventListener('click', () => refresh().catch(showError));
$('pin').addEventListener('click', async () => {
  if (!current) return; const id = current.summary.id; $('pin').disabled = true;
  try { await call('facet_evidence_pin', { id, pinned: !current.summary.pinned }); await refresh(); await load(id); }
  catch (error) { showError(error); } finally { $('pin').disabled = !current; }
});
$('capture').addEventListener('click', async () => {
  busy = true; $('capture').disabled = true; $('capture').textContent = '正在采集…'; showError(null);
  try { const result = await call('facet_capture'); await refresh(); await load(result.id); }
  catch (error) { showError(error); }
  finally { busy = false; $('capture').textContent = '采集新快照'; await refresh().catch(showError); }
});
await refresh().then(() => { const id = location.hash.slice(1) || records[0]?.id; if (id) return load(id); }).catch(showError);
