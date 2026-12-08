/*!
 * Keybox Auto — 通用 WebUI 桥接层 (bridge.js)
 * 兼容 KernelSU / KernelSU-Next / SukiSU / SukiSU-Next / APatch / Magisk(配合 KsuWebUI) / MMRL WebUI
 *
 * 已知的 exec 实现差异（这是踩过的坑，按顺序探测）：
 *   1) exec(cmd, opts, "全局回调函数名")   ← KernelSU 官方实现，第三参是字符串
 *   2) exec(cmd) → string                  ← 同步返回
 *   3) exec(cmd, opts, fn)                 ← 部分分支把第三参当函数对象
 *   4) exec(cmd, fn)
 *   5) spawn(cmd, args, opts) → Promise<{errno,stdout,stderr}>
 *
 * 用法：
 *   Bridge.exec('sh /path/script.sh status').then(out => ...)
 *   Bridge.diagnose()  → 返回环境报告对象，用于排障反馈
 *   Bridge.toast('文本')
 */
(function (global) {
  'use strict';

  var NAMES = ['ksu', 'sukisu', 'ksud', 'KernelSU', 'SukiSU', 'apatch', 'APatch', 'mmrl', 'MMRL', '$webui', 'webui', 'ksuBridge'];
  var MODES = ['cbname', 'sync', 'cbfunc', 'cb2', 'spawn'];
  var seq = 0;
  var chosen = null;      // 已确认可用的 { api, apiName, mode }
  var probeCache = null;  // 诊断结果

  /* ---------- 找可用的桥对象 ---------- */
  function pickApi() {
    for (var i = 0; i < NAMES.length; i++) {
      var n = NAMES[i];
      var o;
      try { o = global[n]; } catch (e) { continue; }
      if (!o) continue;
      if (typeof o.exec === 'function' || typeof o.spawn === 'function') {
        return { api: o, apiName: n };
      }
    }
    // 兜底：扫描全局里带 exec/spawn 的对象
    try {
      var SKIP = { Bridge: 1, window: 1, self: 1, top: 1, parent: 1, frames: 1,
                   document: 1, navigator: 1, location: 1, localStorage: 1,
                   sessionStorage: 1, console: 1, history: 1, screen: 1 };
      var keys = Object.keys(global);
      for (var k = 0; k < keys.length; k++) {
        var name = keys[k], v;
        if (SKIP[name]) continue;
        try { v = global[name]; } catch (e) { continue; }
        if (!v || (typeof v !== 'object' && typeof v !== 'function')) continue;
        try {
          if (typeof v.exec === 'function' || typeof v.spawn === 'function') {
            return { api: v, apiName: name };
          }
        } catch (e) { /* ignore */ }
      }
    } catch (e) { /* ignore */ }
    return null;
  }

  /* ---------- 单次执行（指定模式） ---------- */
  function runOnce(cmd, mode, timeoutMs) {
    return new Promise(function (resolve, reject) {
      var picked = chosen || pickApi();
      if (!picked) return reject(new Error('找不到 WebUI 桥对象'));
      var api = picked.api;
      var settled = false;
      var timer = null;

      function done(errno, stdout, stderr) {
        if (settled) return;
        settled = true;
        if (timer) clearTimeout(timer);
        if (errno !== 0 && errno !== '0' && !stdout) {
          reject(new Error(String(stderr || '').trim() || ('退出码 ' + errno)));
        } else {
          resolve(String(stdout == null ? '' : stdout));
        }
      }
      function fail(e) {
        if (settled) return;
        settled = true;
        if (timer) clearTimeout(timer);
        reject(e instanceof Error ? e : new Error(String(e)));
      }

      timer = setTimeout(function () { fail(new Error('超时（' + mode + '）')); }, timeoutMs);

      try {
        if (mode === 'cbname') {
          var cbName = '__kba_cb_' + Date.now() + '_' + (++seq);
          global[cbName] = function (errno, stdout, stderr) {
            try { delete global[cbName]; } catch (e) {}
            done(errno, stdout, stderr);
          };
          api.exec(cmd, '{}', cbName);

        } else if (mode === 'sync') {
          var out = api.exec(cmd);
          if (typeof out === 'string') return done(0, out, '');
          if (out && typeof out.then === 'function') {
            out.then(function (r) {
              if (r && typeof r === 'object') done(r.errno || 0, r.stdout || '', r.stderr || '');
              else done(0, String(r == null ? '' : r), '');
            }).catch(fail);
            return;
          }
          fail(new Error('同步返回值类型异常: ' + typeof out));

        } else if (mode === 'cbfunc') {
          api.exec(cmd, '{}', function (errno, stdout, stderr) { done(errno, stdout, stderr); });

        } else if (mode === 'cb2') {
          api.exec(cmd, function (errno, stdout, stderr) { done(errno, stdout, stderr); });

        } else if (mode === 'spawn') {
          var p = api.spawn(cmd, [], {});
          if (!p || typeof p.then !== 'function') return fail(new Error('spawn 未返回 Promise'));
          p.then(function (r) {
            done((r && r.errno) || 0, (r && r.stdout) || '', (r && r.stderr) || '');
          }).catch(fail);

        } else {
          fail(new Error('未知模式 ' + mode));
        }
      } catch (e) {
        fail(e);
      }
    });
  }

  /* ---------- 探测可用模式 ---------- */
  function probe(timeoutMs) {
    if (probeCache) return Promise.resolve(probeCache);
    var picked = pickApi();
    if (!picked) {
      probeCache = { ok: false, reason: '没找到任何 WebUI 桥对象', results: [] };
      return Promise.resolve(probeCache);
    }
    var results = [];
    var idx = 0;
    function next() {
      if (idx >= MODES.length) {
        probeCache = { ok: false, apiName: picked.apiName, reason: '所有调用方式都失败', results: results };
        return Promise.resolve(probeCache);
      }
      var m = MODES[idx++];
      return runOnce('echo __kba_probe__', m, timeoutMs || 2000).then(function (out) {
        var ok = String(out).indexOf('__kba_probe__') >= 0;
        results.push({ mode: m, ok: ok, sample: String(out).slice(0, 40) });
        if (ok) {
          chosen = { api: picked.api, apiName: picked.apiName, mode: m };
          probeCache = { ok: true, apiName: picked.apiName, mode: m, results: results };
          try {
            if (global.sessionStorage) {
              global.sessionStorage.setItem('kba_exec_mode', m);
              global.sessionStorage.setItem('kba_api_name', picked.apiName);
            }
          } catch (e) { /* 忽略 */ }
          return probeCache;
        }
        return next();
      }).catch(function (e) {
        results.push({ mode: m, ok: false, err: e.message });
        return next();
      });
    }
    return next();
  }

  /* ---------- 对外 ---------- */
  function exec(cmd, timeoutMs) {
    return probe().then(function (p) {
      if (!p.ok) throw new Error('WebUI 执行接口不可用：' + (p.reason || '未知'));
      return runOnce(cmd, chosen.mode, timeoutMs || 12000);
    });
  }

  function toast(msg) {
    var picked = chosen || pickApi();
    try {
      if (picked && typeof picked.api.toast === 'function') return picked.api.toast(String(msg));
      if (global.ksu && typeof global.ksu.toast === 'function') return global.ksu.toast(String(msg));
    } catch (e) { /* 忽略 */ }
    return null;
  }

  function fullScreen(on) {
    var picked = chosen || pickApi();
    try {
      if (picked && typeof picked.api.fullScreen === 'function') return picked.api.fullScreen(!!on);
    } catch (e) { /* 忽略 */ }
    return null;
  }

  /* ---------- 诊断报告（供用户反馈用） ---------- */
  function diagnose() {
    var found = [];
    for (var i = 0; i < NAMES.length; i++) {
      var n = NAMES[i], v;
      try { v = global[n]; } catch (e) { continue; }
      if (v === undefined || v === null) continue;
      var keys = [];
      try { keys = Object.keys(v).slice(0, 12); } catch (e) {}
      found.push({ name: n, type: typeof v, keys: keys });
    }
    // 扫描未命名对象
    try {
      var SKIP2 = { Bridge: 1, window: 1, self: 1, top: 1, parent: 1, frames: 1,
                    document: 1, navigator: 1, location: 1, localStorage: 1,
                    sessionStorage: 1, console: 1, history: 1, screen: 1 };
      var all = Object.keys(global);
      for (var k = 0; k < all.length; k++) {
        var nm = all[k], ob;
        if (SKIP2[nm]) continue;
        try { ob = global[nm]; } catch (e) { continue; }
        if (!ob || (typeof ob !== 'object' && typeof ob !== 'function')) continue;
        try {
          if (typeof ob.exec === 'function' || typeof ob.spawn === 'function') {
            var ks = [];
            try { ks = Object.keys(ob).slice(0, 12); } catch (e) {}
            found.push({ name: nm, type: typeof ob, keys: ks, auto: true });
          }
        } catch (e) {}
      }
    } catch (e) {}

    return {
      ua: (global.navigator && global.navigator.userAgent) || 'n/a',
      location: String(global.location && global.location.href || '').slice(0, 120),
      bridgeFound: found,
      probe: probeCache,
      chosen: chosen ? { apiName: chosen.apiName, mode: chosen.mode } : null
    };
  }

  function reset() { chosen = null; probeCache = null; }

  global.Bridge = {
    exec: exec,
    toast: toast,
    fullScreen: fullScreen,
    diagnose: diagnose,
    reset: reset,
    MODES: MODES.slice(),
    NAMES: NAMES.slice()
  };
})(window);
