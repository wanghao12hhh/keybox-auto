/* Keybox Auto — WebUI 逻辑 */
'use strict';

const MOD = '/data/adb/modules/keybox_auto';
const CTL = `sh ${MOD}/core/kbctl.sh`;

/* ---------------- KernelSU WebUI 桥 ---------------- */

/* 诊断：枚举 WebView 里可用的 bridge 对象 */
function dumpBridges() {
  const out = [];
  const names = ['ksu','sukisu','ksud','KernelSU','SukiSU','ksuAPI','ksuBridge','Native','Android','ksuExec'];
  for (const n of names) {
    if (window[n] !== undefined) out.push(n + '=' + typeof window[n]);
  }
  try {
    for (const k of Object.keys(window)) {
      let v;
      try { v = window[k]; } catch (e) { continue; }
      if (!v || (typeof v !== 'object' && typeof v !== 'function')) continue;
      try {
        if (typeof v.exec === 'function' || typeof v.spawn === 'function' || typeof v.run === 'function') {
          const keys = Object.keys(v).slice(0, 6).join('|');
          out.push('★' + k + '[' + keys + ']');
        }
      } catch (e) { /* 忽略跨域对象 */ }
    }
  } catch (e) { out.push('enum-fail:' + e.message); }
  return out;
}

/* 执行统一走 bridge.js（兼容多种管理器实现） */
function exec(cmd) {
  if (!window.Bridge) return Promise.reject(new Error('bridge.js 未加载'));
  return window.Bridge.exec(cmd);
}

function setSub(t) { const el = document.getElementById('sub'); if (el) el.textContent = t; }

async function initBridge() {
  if (!window.Bridge) throw new Error('bridge.js 未加载');
  const d = window.Bridge.diagnose();
  if (!d.bridgeFound.length) {
    throw new Error('没有发现 WebUI 桥对象，请从 Root 管理器的模块页打开本页面');
  }
  // 先用一条无害命令触发模式探测
  await window.Bridge.exec('echo __kba_ready__');
  const after = window.Bridge.diagnose();
  return after.chosen;
}

function parseJson(text) {
  if (!text) throw new Error('空输出');
  const s = String(text);
  const a = s.indexOf('{');
  const b = s.lastIndexOf('}');
  if (a < 0 || b < 0) throw new Error('输出不是 JSON: ' + s.slice(0, 80));
  return JSON.parse(s.slice(a, b + 1));
}

async function call(sub) {
  return parseJson(await exec(`${CTL} ${sub}`));
}

/* ---------------- 工具 ---------------- */
const $ = (id) => document.getElementById(id);

function toast(msg, kind = '') {
  const el = $('toast');
  el.textContent = msg;
  el.className = 'toast show ' + kind;
  clearTimeout(toast._t);
  toast._t = setTimeout(() => { el.className = 'toast ' + kind; }, 2600);
}

function esc(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;')
    .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function daysLeft(iso) {
  if (!iso) return null;
  const t = Date.parse(iso);
  if (isNaN(t)) return null;
  return Math.floor((t - Date.now()) / 86400000);
}

function shortDate(iso) {
  if (!iso) return '—';
  const t = Date.parse(iso);
  if (isNaN(t)) return iso.slice(0, 16).replace('T', ' ');
  const d = new Date(t);
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
}

function expiryText(iso) {
  const d = daysLeft(iso);
  if (d === null) return '未知';
  if (d < 0) return `${shortDate(iso)}（已过期 ${-d} 天）`;
  if (d === 0) return `${shortDate(iso)}（今天到期）`;
  return `${shortDate(iso)}（剩 ${d} 天）`;
}

function busy(btn, on, text) {
  if (!btn) return;
  if (on) {
    btn._old = btn.textContent;
    btn.disabled = true;
    btn.textContent = text || '处理中…';
  } else {
    btn.disabled = false;
    btn.textContent = btn._old || btn.textContent;
  }
}

/* ---------------- 渲染 ---------------- */
function renderStatus(s) {
  const dot = $('dot');
  dot.className = 'dot ' + (s.exists ? 'ok' : 'err');

  const badge = $('cur-badge');
  if (!s.exists) {
    badge.className = 'badge bad';
    badge.textContent = '无证书';
  } else {
    const d = daysLeft(s.expires);
    if (d === null) { badge.className = 'badge soft'; badge.textContent = '未知'; }
    else if (d < 0) { badge.className = 'badge bad'; badge.textContent = '已过期'; }
    else if (d <= 3) { badge.className = 'badge warn'; badge.textContent = `剩 ${d} 天`; }
    else { badge.className = 'badge ok'; badge.textContent = `剩 ${d} 天`; }
  }

  $('cur-device').textContent = s.device || '—';
  $('cur-expire').textContent = s.exists ? expiryText(s.expires) : '—';
  $('cur-certs').textContent = s.exists ? `${s.certs} 张` : '—';
  $('cur-sha').textContent = s.sha256 ? s.sha256.slice(0, 16) + '…' : '—';
  $('cur-lastupd').textContent = s.last_update || '—';

  $('sw-auto').checked = String(s.auto) === '1';
  $('sw-lite').checked = String(s.lite) === '1';
  $('inp-proxy').value = s.proxy || '';
  $('inp-index').value = s.index_url || '';
  $('sw-restart').checked = String(s.restart_keystore) === '1';
  $('sel-interval').value = String(s.interval_h || 12);
}

function renderSources(items) {
  const box = $('source-list');
  $('src-count').textContent = items.length ? `${items.length} 条` : '—';
  if (!items.length) {
    box.innerHTML = '<div class="empty">索引里没有可用条目</div>';
    return;
  }
  box.innerHTML = items.map((it) => {
    const d = daysLeft(it.expires);
    const expTxt = d === null ? '—' : (d < 0 ? '已过期' : `剩 ${d} 天`);
    const expCls = d === null ? 'gray' : (d < 0 ? 'gray' : '');
    return `
      <div class="item ${it.current ? 'current' : ''}">
        <div class="meta">
          <div class="name">${esc(it.name)}</div>
          <div class="sub">
            <i>${esc(it.updated ? it.updated.slice(0, 10) : '—')}</i>
            <i class="tag ${expCls}">${esc(expTxt)}</i>
            <i class="tag">${it.green}绿</i>
            ${it.current ? '<i class="tag">当前</i>' : ''}
          </div>
        </div>
        ${it.current ? '' : `<button class="btn sm ghost" data-sha="${esc(it.sha256)}">使用</button>`}
      </div>`;
  }).join('');

  box.querySelectorAll('button[data-sha]').forEach((b) => {
    b.addEventListener('click', async () => {
      const sha = b.getAttribute('data-sha');
      busy(b, true, '…');
      try {
        const r = await call(`use ${sha}`);
        if (!r.ok) throw new Error(r.error || '失败');
        toast(`已更新：${r.name}`, 'ok');
        await refreshAll();
      } catch (e) {
        toast(e.message, 'err');
        busy(b, false);
      }
    });
  });
}

function renderBackups(items) {
  const box = $('backup-list');
  $('bk-count').textContent = items.length ? `${items.length} 份` : '0 份';
  if (!items.length) {
    box.innerHTML = '<div class="empty">还没有备份，首次更新时会自动创建</div>';
    return;
  }
  box.innerHTML = items.map((it) => `
    <div class="item">
      <div class="meta">
        <div class="name">${esc(it.name)}</div>
        <div class="sub"><i>${(it.size / 1024).toFixed(1)} KB</i><i class="mono">${esc(String(it.sha256).slice(0, 10))}</i></div>
      </div>
      <button class="btn sm ghost" data-bk="${esc(it.name)}">恢复</button>
    </div>`).join('');

  box.querySelectorAll('button[data-bk]').forEach((b) => {
    b.addEventListener('click', async () => {
      const name = b.getAttribute('data-bk');
      if (!confirm(`用这份备份覆盖当前证书？\n${name}`)) return;
      busy(b, true, '…');
      try {
        const r = await call(`restore ${name}`);
        if (!r.ok) throw new Error(r.error || '失败');
        toast('已恢复备份', 'ok');
        await refreshAll();
      } catch (e) {
        toast(e.message, 'err');
        busy(b, false);
      }
    });
  });
}

function renderLog(r) {
  const box = $('log-box');
  const lines = (r && r.lines) || [];
  box.textContent = lines.length ? lines.join('\n') : '（暂无日志）';
  box.scrollTop = box.scrollHeight;
}

function renderCrl(r) {
  const el = $('cur-crl');
  if (!r || r.ok === false) { el.textContent = r && r.error ? r.error : '检查失败'; return; }
  if (!r.checked) { el.textContent = r.reason || '无法核对'; return; }
  if (r.revoked > 0) {
    el.innerHTML = `<span style="color:#ff6b6b">${r.revoked}/${r.total} 张已吊销</span>`;
  } else {
    el.innerHTML = `<span style="color:#3ddc84">正常（${r.total} 张）</span>`;
  }
}

/* ---------------- 数据加载 ---------------- */
async function refreshStatus() {
  try { renderStatus(await call('status')); }
  catch (e) { $('cur-badge').textContent = '读取失败'; toast(e.message, 'err'); }
}

let lastSources = null;
async function refreshSources() {
  const box = $('source-list');
  try {
    const r = await call('list 20');
    lastSources = r.items || [];
    renderSources(lastSources);
  } catch (e) {
    if (lastSources && lastSources.length) {
      renderSources(lastSources);
      const tip = document.createElement('div');
      tip.className = 'empty';
      tip.style.paddingTop = '4px';
      tip.textContent = '离线 · 显示上次列表（' + e.message + '）';
      box.appendChild(tip);
    } else {
      box.innerHTML = `<div class="empty" style="word-break:break-all;line-height:1.7">${esc(e.message)}<br><span style="color:#5f6a7d">点右上角刷新重试；网络不通时可在设置里填代理</span></div>`;
    }
  }
}

let lastBackups = null;
async function refreshBackups() {
  try {
    const r = await call('backups');
    lastBackups = r.items || [];
    renderBackups(lastBackups);
  } catch (e) {
    if (lastBackups && lastBackups.length) renderBackups(lastBackups);
    else $('backup-list').innerHTML = `<div class="empty">${esc(e.message)}</div>`;
  }
}

async function refreshLog() {
  try { renderLog(await call('log 60')); }
  catch (e) { $('log-box').textContent = e.message; }
}

async function refreshCrl() {
  try { renderCrl(await call('crl')); }
  catch (e) { $('cur-crl').textContent = '未检查'; }
}

async function refreshAll() {
  await Promise.all([refreshStatus(), refreshBackups(), refreshLog()]);
}

/* ---------------- 事件 ---------------- */
function bind() {
  $('btn-refresh').addEventListener('click', async () => {
    $('btn-refresh').classList.add('spin');
    await Promise.all([refreshStatus(), refreshSources(), refreshBackups(), refreshLog(), refreshCrl()]);
    $('btn-refresh').classList.remove('spin');
    toast('已刷新', 'ok');
  });

  $('btn-check').addEventListener('click', async () => {
    const btn = $('btn-check');
    const out = $('check-result');
    busy(btn, true, '检查中…');
    out.className = 'hint';
    out.textContent = '';
    try {
      const r = await call('check');
      if (r.has_update) {
        out.className = 'hint warn';
        out.textContent = `发现新证书：${r.latest_name}（到期 ${shortDate(r.latest_expires)}）`;
      } else {
        out.className = 'hint ok';
        out.textContent = '已是最新，或索引中没有更新的合格条目';
      }
      await refreshSources();
    } catch (e) {
      out.className = 'hint err';
      out.textContent = e.message;
    } finally {
      busy(btn, false);
    }
  });

  $('btn-update').addEventListener('click', async () => {
    const btn = $('btn-update');
    if (!confirm('从索引中取最新可用证书并替换当前证书？\n更新前会自动备份。')) return;
    busy(btn, true, '更新中…');
    try {
      const r = await call('update');
      if (!r.ok) throw new Error(r.error || '更新失败');
      toast(`已更新：${r.name}`, 'ok');
      $('check-result').className = 'hint ok';
      $('check-result').textContent = `已更新到 ${r.name}，${r.certs} 张证书，${r.restarted ? 'keystore2 已重启' : '重启后生效'}`;
      await refreshAll();
    } catch (e) {
      toast(e.message, 'err');
    } finally {
      busy(btn, false);
    }
  });

  $('sw-auto').addEventListener('change', async (e) => {
    try { await call(`set auto ${e.target.checked ? 1 : 0}`); toast(e.target.checked ? '已开启自动更新' : '已关闭自动更新', 'ok'); }
    catch (err) { toast(err.message, 'err'); e.target.checked = !e.target.checked; }
  });

  $('sw-lite').addEventListener('change', async (e) => {
    try { await call(`set lite ${e.target.checked ? 1 : 0}`); toast(e.target.checked ? '已开启轻量模式（重启后生效）' : '已关闭轻量模式', 'ok'); }
    catch (err) { toast(err.message, 'err'); e.target.checked = !e.target.checked; }
  });

  $('btn-crl').addEventListener('click', async () => {
    const btn = $('btn-crl');
    busy(btn, true, '查询中…');
    try {
      const r = await call('crl force');
      renderCrl(r);
      toast(r.revoked > 0 ? `发现 ${r.revoked} 张证书已被吊销` : '未发现吊销', r.revoked > 0 ? 'err' : 'ok');
    } catch (e) { toast(e.message, 'err'); }
    finally { busy(btn, false); }
  });

  $('sw-restart').addEventListener('change', async (e) => {
    try { await call(`set restart_keystore ${e.target.checked ? 1 : 0}`); toast('已保存', 'ok'); }
    catch (err) { toast(err.message, 'err'); e.target.checked = !e.target.checked; }
  });

  $('sel-interval').addEventListener('change', async (e) => {
    try { await call(`set interval_h ${e.target.value}`); toast(`检查间隔已设为 ${e.target.value} 小时`, 'ok'); }
    catch (err) { toast(err.message, 'err'); }
  });

  const saveOnBlur = (id, key, tip) => {
    const el = $(id);
    el.addEventListener('change', async () => {
      const v = el.value.trim();
      try { await call(`set ${key} ${v}`.trimEnd()); toast(tip, 'ok'); }
      catch (e) { toast(e.message, 'err'); }
    });
  };
  saveOnBlur('inp-proxy', 'proxy', '代理已保存');
  saveOnBlur('inp-index', 'index_url', '索引地址已保存');

  const btnDiag = $('btn-diag');
  if (btnDiag) {
    btnDiag.addEventListener('click', () => {
      const d = window.Bridge ? window.Bridge.diagnose() : { error: 'bridge.js 未加载' };
      const lines = [];
      lines.push('== Keybox Auto 环境诊断 ==');
      lines.push('UA: ' + d.ua);
      lines.push('URL: ' + d.location);
      lines.push('已选: ' + (d.chosen ? d.chosen.apiName + ' / ' + d.chosen.mode : '未连接'));
      lines.push('桥对象:');
      (d.bridgeFound || []).forEach(b => lines.push('  ' + b.name + ' [' + (b.keys || []).join('|') + ']'));
      if (d.probe) {
        lines.push('探测记录:');
        (d.probe.results || []).forEach(r => lines.push('  ' + r.mode + ' → ' + (r.ok ? 'OK' : (r.err || 'fail'))));
      }
      const txt = lines.join('\n');
      $('log-box').textContent = txt;
      const box = $('log-box'); box.scrollTop = 0;
      try { if (navigator.clipboard) navigator.clipboard.writeText(txt); } catch (e) {}
      toast('诊断信息已输出到日志区（可复制）', 'ok');
    });
  }

  $('btn-log-refresh').addEventListener('click', refreshLog);
}

/* ---------------- 启动 ---------------- */
window.__kbaLoaded = true;

(async function init() {
  bind();
  setSub('正在连接…');
  try {
    const ch = await initBridge();
    if (ch) setSub(`已连接 · ${ch.apiName} / ${ch.mode}`);
  } catch (e) {
    $('dot').className = 'dot err';
    setSub('执行接口不可用');
    $('source-list').innerHTML = `<div class="empty" style="word-break:break-all;line-height:1.7">${esc(e.message)}</div>`;
    $('check-result').className = 'hint err';
    $('check-result').textContent = '点右上角旋转图标可重试；仍失败请用「环境诊断」导出信息反馈';
    return;
  }
  await refreshSources();          // 先取索引，status 的到期时间依赖它
  await refreshStatus();
  await Promise.all([refreshBackups(), refreshLog(), refreshCrl()]);
})();
