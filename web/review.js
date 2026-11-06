const $ = id => document.getElementById(id);
let current; let selected; let epoch = 0; let annotate = false;
let records = []; let reviews = []; let bindRef; let draft; let dragFrom;
const el = (tag, text, cls) => { const node = document.createElement(tag); if (text !== undefined) node.textContent = text; if (cls) node.className = cls; return node; };
const showError = reason => { $('error').hidden = !reason; $('error').textContent = reason?.message ?? ''; };
async function request(path, options = {}) {
  const response = await fetch(path, { ...options, signal: AbortSignal.timeout(60000) });
  const data = await response.json(); if (!response.ok) throw new Error(data.error ?? `HTTP ${response.status}`); return data;
}
async function call(name, input = {}) {
  const result = await request(`/api/tools/${name}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(input) });
  if (!result.ok) throw new Error(`${result.error.code}: ${result.error.message}`); return result.data;
}
const statusName = { open: '待处理', 'fixed-pending-review': '修复待复核', verified: '已复核', closed: '已关闭', rejected: '已拒绝' };

function history() {
  $('history').replaceChildren(...records.map(record => {
    const button = el('button', undefined, `history-item ${record.id === current?.summary.id ? 'selected' : ''}`);
    button.append(el('strong', `${record.pinned ? '◆ ' : ''}${record.title || record.target.appId}`), el('small', `${new Date(record.storedAt).toLocaleTimeString()} · ${record.nodes} 节点`), el('small', record.id.slice(0, 8)));
    button.addEventListener('click', () => load(record.id).catch(showError)); return button;
  }));
  if (!records.length) $('history').append(el('p', '暂无证据。可在 CLI/MCP 或设备检查器采集。', 'empty'));
}

async function refresh() { records = await call('facet_evidence_list'); history(); }

function renderReviews() {
  $('count').textContent = reviews.length ? `${reviews.length} 条` : '—';
  $('reviews').replaceChildren(...reviews.map(review => {
    const button = el('button', undefined, `review-item ${selected?.id === review.id ? 'selected' : ''}`);
    const row = el('div', undefined, 'row');
    row.append(el('span', statusName[review.status] ?? review.status, `badge ${review.status}`), el('span', review.type, 'badge'));
    if (review.provenance === 'imported') row.append(el('span', '导入', 'badge imported'));
    if (review.evidenceMissing) row.append(el('span', '证据缺失', 'badge closed'));
    if (review.stale) row.append(el('span', '过期', 'badge open'));
    button.append(row, el('span', review.text), el('small', `#${review.ordinal} · rev ${review.revision} · ${review.comments.length} 评论`));
    button.addEventListener('click', () => selectReview(review.id).catch(showError)); return button;
  }));
  if (!reviews.length) $('reviews').append(el('p', '这份证据还没有走查。开启标注模式，在截图上点击或拖拽创建。', 'empty'));
}

async function loadReviews(id) { reviews = await call('facet_review_list', { evidenceId: id }); renderReviews(); }

function renderOverlay() {
  $('review-overlay').replaceChildren();
  if (!current) return;
  call('facet_review_overlay', { evidenceId: current.summary.id }).then(overlay => {
    // 服务端 SVG 也走解析与节点白名单，不把整串标记直接交给 innerHTML。
    const parsed = new DOMParser().parseFromString(overlay.svg, 'image/svg+xml');
    const svg = parsed.documentElement;
    if (svg && svg.namespaceURI === 'http://www.w3.org/2000/svg') {
      svg.querySelectorAll('script, foreignObject, iframe, use').forEach(node => node.remove());
      $('review-overlay').replaceChildren(svg);
      svg.style.width = '100%'; svg.style.height = '100%'; svg.style.display = 'block';
    }
    $('review-overlay').style.visibility = $('image-wrap').dataset.aligned === 'true' ? 'visible' : 'hidden';
  }).catch(() => { $('review-overlay').replaceChildren(); });
}

async function load(id) {
  const turn = ++epoch; showError(null);
  const data = await call('facet_evidence_load', { id });
  if (turn !== epoch) return;
  current = data; selected = undefined; bindRef = undefined; cancelDraft();
  $('snapshot-title').textContent = data.summary.title || '证据画面';
  $('status').textContent = `${data.snapshot.target.platform} · ${data.snapshot.screen.width} × ${data.snapshot.screen.height} ${data.snapshot.screen.unit}`;
  $('detail').replaceChildren(el('p', '点击一条走查查看详情', 'empty')); $('revision').textContent = '—';
  $('image-wrap').hidden = true; $('image-empty').hidden = false; $('image-empty').textContent = '正在读取截图…';
  $('export').disabled = true; $('candidates').replaceChildren();
  history(); await loadReviews(id); $('export').disabled = !reviews.length; location.hash = id;
  const asset = data.summary.assets.find(a => ['image/png', 'image/jpeg'].includes(a.mimeType));
  if (!asset) { $('image-empty').textContent = '这份证据未包含截图，走查列表与详情仍可用。'; renderOverlay(); return; }
  const image = await call('facet_evidence_asset', { id, name: asset.name });
  if (turn !== epoch) return;
  const screen = data.snapshot.screen;
  const aligned = image.width > 0 && image.height > 0 && Math.abs(image.width / image.height - screen.width / screen.height) < .005;
  $('image-wrap').dataset.aligned = String(aligned);
  $('image-wrap').dataset.ratio = String(image.width / image.height);
  $('draft-overlay').setAttribute('viewBox', `0 0 ${screen.width} ${screen.height}`);
  $('screenshot').src = `data:${image.mimeType};base64,${image.base64}`;
  $('image-wrap').hidden = false; $('image-empty').hidden = true;
  if (!aligned) $('capture-info').textContent = '截图比例与快照不一致：标注覆盖层已隐藏，逻辑坐标仍可创建。';
  else $('capture-info').textContent = '标注使用快照逻辑坐标；几何候选不是可点击性结论。';
  renderOverlay();
}

async function selectReview(id) {
  selected = await call('facet_review_get', { id });
  const review = selected;
  $('revision').textContent = `rev ${review.revision}`;
  $('reviews').replaceChildren(); renderReviews();
  const dl = el('dl');
  const fields = { 状态: `${statusName[review.status]}（${review.status}）`, 类型: review.type, 文字: review.text, 证据: review.evidenceId, 来源: `${review.provenance} · ${review.createdBy}`, 执行: review.execution, 过期: review.stale ? '是' : '否', 标注: describeShape(review.shape), 绑定: review.bindings.nodes.map(n => `${n.role === 'subject' ? '主体' : '参考'} ${n.type}${n.testId ? `(${n.testId})` : ''}`).join('\n') || '（几何建议）' };
  for (const [key, value] of Object.entries(fields)) dl.append(el('dt', key), el('dd', String(value)));
  const detail = $('detail'); detail.replaceChildren(el('h3', `走查 #${review.ordinal}`), dl);
  const actions = el('div', undefined, 'actions');
  for (const status of ['open', 'fixed-pending-review']) {
    const button = el('button', statusName[status]);
    button.addEventListener('click', async () => { await change({ kind: 'status', status }); });
    actions.append(button);
  }
  const edit = el('button', '保存文字修改');
  edit.addEventListener('click', async () => {
    const text = $('edit-text').value.trim(); if (!text) return;
    await change({ kind: 'edit', text });
  });
  actions.append(edit);
  const remove = el('button', '删除走查', 'danger');
  remove.addEventListener('click', async () => {
    if (!confirm(`删除走查 #${review.ordinal}？证据仍保留。`)) return;
    await call('facet_review_remove', { id: review.id, revision: review.revision });
    selected = undefined; $('detail').replaceChildren(el('p', '已删除。', 'empty')); await loadReviews(current.summary.id).catch(showError); renderOverlay();
  });
  actions.append(remove);
  detail.append(actions);
  detail.append(el('label', undefined), (() => { const textarea = document.createElement('textarea'); textarea.id = 'edit-text'; textarea.value = review.text; return textarea; })());
  const thread = el('div', undefined, 'thread');
  for (const comment of review.comments) {
    const article = el('article'); article.append(el('div', comment.text), el('footer', `${comment.actor} · ${new Date(comment.at).toLocaleString()}`));
    thread.append(article);
  }
  if (review.verifications.length) for (const verification of review.verifications) {
    const article = el('article'); article.append(el('div', `复验 ${verification.outcome} · ${verification.method} · ${verification.note}`), el('footer', `${verification.actor} · ${new Date(verification.at).toLocaleString()} · 证据 ${verification.evidenceId.slice(0, 8)}`));
    thread.append(article);
  }
  if (!review.comments.length && !review.verifications.length) thread.append(el('p', '暂无评论与复验。', 'empty'));
  const commentBox = document.createElement('textarea'); commentBox.id = 'comment-text'; commentBox.placeholder = '添加评论（agent 入口）';
  const commentButton = el('button', '添加评论');
  commentButton.addEventListener('click', async () => {
    const text = commentBox.value.trim(); if (!text) return;
    await change({ kind: 'comment', text }); commentBox.value = '';
  });
  detail.append(thread, commentBox, commentButton);
  // 录制时间锚：锚是关联声明，抽帧经 facet_video_frame 取该时刻的实际画面。
  const anchor = review.ext && review.ext['facet.recording'];
  if (anchor) {
    const section = el('div', undefined, 'anchor');
    section.append(el('strong', `录制时间锚 @ ${anchor.atMs}ms`),
      el('p', `视频证据 ${anchor.videoEvidenceId.slice(0, 8)}${anchor.note ? ` · ${anchor.note}` : ''}`, 'hint'));
    const frameButton = el('button', '抽帧查看');
    const frameHost = el('div', undefined, 'anchor-frame');
    frameButton.addEventListener('click', async () => {
      frameHost.replaceChildren(el('p', '正在抽取该时刻的帧…', 'hint'));
      try {
        const frame = await call('facet_video_frame', { id: anchor.videoEvidenceId, atMs: anchor.atMs });
        const image = await call('facet_evidence_asset', { id: frame.evidence.id, name: 'frame.jpg' });
        const img = document.createElement('img');
        img.src = `data:${image.mimeType};base64,${image.base64}`;
        img.alt = `录制帧 @ ${anchor.atMs}ms`;
        frameHost.replaceChildren(img);
      } catch (error) { frameHost.replaceChildren(); showError(error); }
    });
    section.append(frameButton, frameHost);
    detail.append(section);
  } else {
    // 设锚表单：选择视频证据与时刻；值形状由服务校验（非视频证据/超时长如实报错）。
    const section = el('div', undefined, 'anchor');
    section.append(el('strong', '锚定到录制视频'));
    const select = document.createElement('select');
    for (const record of records) { const option = el('option', `${record.id.slice(0, 8)}${record.title ? ` · ${record.title}` : ''}`); option.value = record.id; select.append(option); }
    const atMs = document.createElement('input'); atMs.type = 'number'; atMs.min = 0; atMs.value = 0; atMs.placeholder = '时刻 ms';
    const note = document.createElement('input'); note.type = 'text'; note.maxLength = 512; note.placeholder = '备注（可选）';
    const setButton = el('button', '设锚');
    setButton.addEventListener('click', async () => {
      try {
        await call('facet_review_anchor', { id: review.id, revision: review.revision, videoEvidenceId: select.value, atMs: Number(atMs.value), ...(note.value ? { note: note.value } : {}) });
        await selectReview(review.id);
      } catch (error) { showError(error); }
    });
    section.append(el('p', '关联声明：锚=视频证据+时刻，抽帧才取实际画面。', 'hint'), select, atMs, note, setButton);
    detail.append(section);
  }
  // 烧录导出：全部走查的 SVG 标注烧进截图，产物是新证据（原图不动）。
  const burnSection = el('div', undefined, 'anchor');
  burnSection.append(el('strong', '烧录标注到截图'));
  const burnButton = el('button', '生成烧录图');
  const burnHost = el('div', undefined, 'anchor-frame');
  burnButton.addEventListener('click', async () => {
    burnHost.replaceChildren(el('p', '正在烧录全部走查标注…', 'hint'));
    try {
      const burned = await call('facet_review_burn', { evidenceId: current.summary.id });
      const image = await call('facet_evidence_asset', { id: burned.evidence.id, name: 'burned.png' });
      const img = document.createElement('img');
      img.src = `data:${image.mimeType};base64,${image.base64}`;
      img.alt = '烧录标注的截图';
      const link = document.createElement('a');
      link.href = img.src; link.download = `facet-burned-${current.summary.id.slice(0, 8)}.png`;
      link.textContent = '下载烧录图';
      burnHost.replaceChildren(img, link);
    } catch (error) { burnHost.replaceChildren(); showError(error); }
  });
  burnSection.append(burnButton, burnHost);
  detail.append(burnSection);
  const verify = el('div', undefined, 'verify');
  verify.append(el('strong', '人工复核（本机受信入口，user 身份）'));
  const note = document.createElement('input'); note.id = 'verify-note'; note.placeholder = '复核结论备注'; note.maxLength = 8192;
  const row = el('div', undefined, 'row');
  const select = document.createElement('select'); select.id = 'verify-evidence';
  for (const record of records) { const option = el('option', record.id.slice(0, 8)); option.value = record.id; if (record.id === current.summary.id) option.selected = true; select.append(option); }
  const verifyButton = el('button', '人工复核通过', 'primary');
  verifyButton.addEventListener('click', async () => {
    const text = note.value.trim();
    try {
      // 受信入口直接返回更新后的走查记录；错误由 request 按 HTTP 状态抛出。
      const record = await request('/api/review-verify', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id: selected.id, revision: selected.revision, note: text, evidenceId: select.value }) });
      await selectReview(record.id); await loadReviews(current.summary.id).catch(showError);
    } catch (error) { showError(error); }
  });
  row.append(select, verifyButton);
  verify.append(note, row, el('p', '复核关联同 App/平台的证据；verified 结论由人工入口记录，不替代测试。', 'hint'));
  detail.append(verify);
}

async function change(patch) {
  if (!selected) return;
  try {
    selected = await call('facet_review_change', { id: selected.id, revision: selected.revision, change: patch });
    await selectReview(selected.id); await loadReviews(current.summary.id).catch(showError); renderOverlay();
  } catch (error) { showError(error); throw error; }
}

function describeShape(shape) {
  switch (shape.kind) {
    case 'pin': return `图钉 (${shape.point.x.toFixed(0)}, ${shape.point.y.toFixed(0)})`;
    case 'text': return `文字 "${shape.text}" @ (${shape.point.x.toFixed(0)}, ${shape.point.y.toFixed(0)})`;
    case 'rect': case 'ellipse': return `${shape.kind === 'rect' ? '矩形' : '椭圆'} ${shape.rect.w.toFixed(0)}×${shape.rect.h.toFixed(0)} @ (${shape.rect.x.toFixed(0)}, ${shape.rect.y.toFixed(0)})`;
    case 'arrow': return `箭头 (${shape.from.x.toFixed(0)}, ${shape.from.y.toFixed(0)}) → (${shape.to.x.toFixed(0)}, ${shape.to.y.toFixed(0)})`;
    case 'freehand': return `手绘 ${shape.points.length} 点`;
  }
}

function cancelDraft() { draft = undefined; bindRef = undefined; dragFrom = undefined; $('draft').hidden = true; $('draft').reset?.(); drawDraft(); $('candidates').replaceChildren(); }

function drawDraft() {
  const rect = $('draft-overlay').querySelector('rect');
  if (rect) rect.remove();
  if (!draft || draft.shape.kind !== 'rect') return;
  const shape = draft.shape.rect;
  const node = document.createElementNS('http://www.w3.org/2000/svg', 'rect');
  node.setAttribute('x', shape.x); node.setAttribute('y', shape.y); node.setAttribute('width', shape.w); node.setAttribute('height', shape.h);
  $('draft-overlay').append(node);
}

const logicalPoint = event => {
  const box = $('screenshot').getBoundingClientRect(); const screen = current.snapshot.screen;
  return { x: (event.clientX - box.left) / box.width * screen.width, y: (event.clientY - box.top) / box.height * screen.height };
};

function openDraft(shape) {
  draft = { shape };
  $('draft-text').value = ''; $('draft').hidden = false; $('draft-bind').replaceChildren(el('p', '可选：从几何候选中选择要绑定的节点。', 'hint'));
}

async function candidatesAt(point) {
  const id = current.summary.id;
  try {
    const result = await call('facet_point', { id, x: point.x, y: point.y });
    if (current?.summary.id !== id) return;
    const candidates = result.candidates.sort((a, b) => a.frame.width * a.frame.height - b.frame.width * b.frame.height);
    $('candidates').replaceChildren(...candidates.map(node => {
      const button = el('button', `${node.type} · ${node.ref.split('/').at(-1)}${bindRef === node.ref ? ' ✓' : ''}`);
      button.addEventListener('click', () => { bindRef = bindRef === node.ref ? undefined : node.ref; openDraft(draft?.shape ?? { kind: 'pin', point }); });
      return button;
    }));
  } catch (error) { showError(error); }
}

$('screenshot').addEventListener('pointerdown', event => {
  if (!annotate || !current) return;
  dragFrom = logicalPoint(event);
});
$('screenshot').addEventListener('pointerup', event => {
  if (!annotate || !current || !dragFrom) return;
  const point = logicalPoint(event); const from = dragFrom; dragFrom = undefined;
  const shape = Math.hypot(point.x - from.x, point.y - from.y) > 8
    ? { kind: 'rect', rect: { x: Math.min(from.x, point.x), y: Math.min(from.y, point.y), w: Math.abs(point.x - from.x), h: Math.abs(point.y - from.y) } }
    : { kind: 'pin', point };
  openDraft(shape); drawDraft(); void candidatesAt(shape.kind === 'pin' ? shape.point : { x: shape.rect.x + shape.rect.w / 2, y: shape.rect.y + shape.rect.h / 2 });
});
$('screenshot').addEventListener('pointermove', event => {
  if (!annotate || !current || !dragFrom || !draft) return;
  const point = logicalPoint(event);
  draft.shape = { kind: 'rect', rect: { x: Math.min(dragFrom.x, point.x), y: Math.min(dragFrom.y, point.y), w: Math.abs(point.x - dragFrom.x), h: Math.abs(point.y - dragFrom.y) } };
  drawDraft();
});
$('draft').addEventListener('submit', async event => {
  event.preventDefault();
  if (!draft || !current) return;
  const text = $('draft-text').value.trim(); if (!text) return;
  try {
    await call('facet_review_create', {
      requestId: `web-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`, evidenceId: current.summary.id, text,
      type: $('draft-type').value, shape: draft.shape, ...(bindRef ? { nodes: [{ ref: bindRef, role: 'subject' }] } : {}),
    });
    cancelDraft(); await loadReviews(current.summary.id).catch(showError); renderOverlay();
  } catch (error) { showError(error); }
});
$('draft-cancel').addEventListener('click', cancelDraft);

$('annotate').addEventListener('click', () => { annotate = !annotate; $('annotate').textContent = `标注模式：${annotate ? '开' : '关'}`; $('annotate').classList.toggle('primary', !annotate); if (!annotate) cancelDraft(); });
$('refresh').addEventListener('click', () => refresh().catch(showError));
$('export').addEventListener('click', async () => {
  if (!current || !reviews.length) return;
  try {
    const bundle = await call('facet_review_export', { ids: reviews.map(review => review.id) });
    const link = document.createElement('a');
    link.href = `data:application/zip;base64,${bundle.base64}`;
    link.download = `facet-review-${current.summary.id.slice(0, 8)}.zip`;
    link.click();
  } catch (error) { showError(error); }
});
$('import').addEventListener('change', async event => {
  const file = event.target.files?.[0]; event.target.value = '';
  if (!file) return;
  try {
    const bytes = new Uint8Array(await file.arrayBuffer());
    let binary = ''; for (const byte of bytes) binary += String.fromCharCode(byte);
    const result = await call('facet_review_import', { base64: btoa(binary) });
    await refresh(); if (current) await loadReviews(current.summary.id).catch(showError);
    $('status').textContent = `导入 ${result.imported.length} 条，跳过 ${result.skipped.length} 条`;
  } catch (error) { showError(error); }
});
await refresh().then(() => { const id = location.hash.slice(1) || records[0]?.id; if (id) return load(id); }).catch(showError);
