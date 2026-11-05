const $ = id => document.getElementById(id);
const labels = { active:'运行中', blocked:'等待依赖', disabled:'已停用', starting:'启动中', stopping:'停止中', failed:'失败', stopped:'已停止' };
let busy = false;
let timer;
let pluginSignature = '';
let eventSignature = '';
let online = false;
let lastSnapshot;

async function api(path, options) {
  const response = await fetch(path, { ...options, signal: AbortSignal.timeout(8000) });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || `HTTP ${response.status}`);
  return data;
}
function error(value) { $('error').hidden = !value; $('error').textContent = value || ''; }
function node(tag, text, className) {
  const element = document.createElement(tag);
  if (text !== undefined) element.textContent = text;
  if (className) element.className = className;
  return element;
}
function render(data) {
  lastSnapshot = data;
  document.querySelector('.profile').textContent = data.profile;
  if (data.profile === 'device-inspector') {
    document.querySelector('h1').textContent = '当前装配与插件依赖';
    document.querySelector('.heading p').textContent = '设备、存储和入口均由插件提供；停用 SDK 后仍可读取离线证据。';
    document.querySelector('.eyebrow').textContent = 'FACET · PLUGIN RUNTIME';
    document.querySelector('aside .panel').hidden = true;
    document.querySelector('.architecture > p').textContent = '返回首页查看真实设备树、截图与证据历史。';
  }
  $('active').textContent = `${data.plugins.filter(p => p.state === 'active').length} / ${data.plugins.length}`;
  $('resources').textContent = String(data.plugins.reduce((sum, p) => sum + p.resources.length, 0));
  $('uptime').textContent = `${Math.floor(data.uptime)} s`;
  $('readiness').textContent = data.ready ? '依赖已就绪' : '存在未就绪能力';
  $('process').textContent = `PID ${data.pid} · ${data.instanceId.slice(0, 8)}`;
  $('invoke').disabled = busy || !online || !data.plugins.some(p => p.id === 'example.message' && p.state === 'active');
  const signature = JSON.stringify([data.plugins, busy, online]);
  if (signature !== pluginSignature) {
    pluginSignature = signature;
    $('plugins').replaceChildren(...data.plugins.map(plugin => {
      const item = node('article', undefined, 'plugin'); item.dataset.plugin = plugin.id;
      const top = node('div', undefined, 'pluginTop');
      const title = node('div', undefined, 'pluginTitle');
      title.append(node('h3', plugin.title), node('span', labels[plugin.state] || plugin.state, `state ${plugin.state}`));
      top.append(title);
      if (plugin.pinned) top.append(node('span', '随当前装配启动', 'pinned'));
      else {
        const toggle = node('button', plugin.enabled ? '停用' : '启用', 'toggle');
        toggle.type = 'button'; toggle.disabled = busy || !online;
        toggle.setAttribute('aria-label', `${plugin.enabled ? '停用' : '启用'}${plugin.title}`);
        toggle.addEventListener('click', () => change(plugin.id, !plugin.enabled));
        top.append(toggle);
      }
      item.append(top, node('p', plugin.description), node('div', plugin.id, 'pluginId'));
      const meta = node('div', undefined, 'pluginMeta');
      meta.append(node('span', `实例代次 ${plugin.generation}`), node('span', `资源 ${plugin.resources.length}`), node('span', `依赖 ${plugin.requires.length}`));
      item.append(meta);
      if (plugin.missing.length) item.append(node('div', `缺少服务：${plugin.missing.join(', ')}`, 'missing'));
      if (plugin.error) item.append(node('div', plugin.error, 'missing'));
      return item;
    }));
  }
  const events = data.events.slice(-10).reverse();
  const nextEvents = JSON.stringify(events);
  if (nextEvents !== eventSignature) {
    eventSignature = nextEvents;
    $('events').replaceChildren(...events.map(event => {
      const row = node('li');
      const time = node('time', new Date(event.at).toLocaleTimeString('zh-CN', { hour12:false }));
      time.dateTime = event.at;
      row.append(time, node('code', event.plugin), node('span', labels[event.message] || event.message));
      return row;
    }));
  }
}
async function refresh() {
  clearTimeout(timer);
  try {
    const data = await api('/api/status');
    online = true;
    $('connection').textContent = '运行时已连接'; $('connection').className = 'connection online';
    render(data);
  } catch (reason) {
    online = false;
    $('connection').textContent = '连接已断开'; $('connection').className = 'connection';
    if (lastSnapshot) render(lastSnapshot);
    error(`无法读取运行态：${reason.message}`);
  } finally { if (!document.hidden) timer = setTimeout(refresh, 1000); }
}
async function change(id, enabled) {
  busy = true; error(null); if (lastSnapshot) render(lastSnapshot);
  try {
    await api(`/api/plugins/${encodeURIComponent(id)}`, { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({enabled}) });
    $('result').textContent = '插件状态已变化；可重新调用示例。';
  } catch (reason) { error(reason.message); }
  finally { busy = false; await refresh(); }
}
$('invoke').addEventListener('click', async () => {
  busy = true; error(null); if (lastSnapshot) render(lastSnapshot);
  try { const result = await api('/api/example'); $('result').textContent = result.value ? JSON.stringify(result.value, null, 2) : '服务当前不可用'; }
  catch (reason) { error(reason.message); }
  finally { busy = false; if (lastSnapshot) render(lastSnapshot); }
});
document.addEventListener('visibilitychange', () => { clearTimeout(timer); if (!document.hidden) void refresh(); });
void refresh();
