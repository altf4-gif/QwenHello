(function () {
  'use strict';

  if (window.__blockSpyLoaded) { return; }
  window.__blockSpyLoaded = true;

  var state = { active: false, capture: false, blocks: [] };
  var host = null;
  var shadow = null;
  var panel = null;
  var listEl = null;
  var countEl = null;
  var hintEl = null;
  var hlEl = null;
  var tipEl = null;
  var flashEl = null;
  var flashTimer = null;
  var pauseBtn = null;
  var toastTimer = null;
  var hoverEl = null;
  var pendingMove = null;
  var moveScheduled = false;
  var pickDepth = 0;
  var lastDeepest = null;
  var lastX = -1;
  var lastY = -1;

  var CSS = [
    '* { box-sizing: border-box; }',
    '.panel {',
    '  position: fixed; right: 16px; bottom: 16px; width: 380px; max-width: calc(100vw - 32px);',
    '  max-height: 60vh; display: flex; flex-direction: column;',
    '  background: rgba(23, 21, 31, 0.97); color: #ece9f7;',
    '  border: 1px solid #3a3552; border-radius: 12px;',
    '  box-shadow: 0 12px 40px rgba(0, 0, 0, 0.45);',
    '  font: 13px/1.4 "Segoe UI", system-ui, -apple-system, sans-serif;',
    '  overflow: hidden; pointer-events: auto;',
    '}',
    '.head { display: flex; align-items: center; gap: 8px; padding: 9px 10px; background: rgba(34, 31, 46, 0.9); border-bottom: 1px solid #2c2840; }',
    '.logo { font-size: 16px; }',
    '.title { font-weight: 600; font-size: 13px; }',
    '.badge { background: #2a2640; color: #cfc8ea; border-radius: 20px; padding: 1px 9px; font-size: 11px; font-weight: 600; }',
    '.spacer { flex: 1; }',
    '.icon { width: 26px; height: 24px; border: 1px solid transparent; background: transparent; color: #b9b2d4; border-radius: 6px; cursor: pointer; font-size: 13px; line-height: 1; padding: 0; }',
    '.icon:hover { background: #2f2a45; color: #fff; border-color: #413a5e; }',
    '.hint { padding: 8px 12px; font-size: 11px; color: #9d97b8; background: #1d1a28; border-bottom: 1px solid #262234; min-height: 30px; }',
    '.hint.ok { color: #9fe3b8; }',
    '.hint.err { color: #ffb4c0; }',
    '.list { overflow: auto; padding: 6px; display: flex; flex-direction: column; gap: 5px; }',
    '.empty { padding: 16px 12px; text-align: center; color: #7e7899; font-size: 12px; }',
    '.item { border: 1px solid #302b45; border-radius: 8px; background: #201d2c; overflow: hidden; }',
    '.row { display: flex; align-items: center; gap: 6px; padding: 6px 7px; }',
    '.num { flex: none; width: 18px; height: 18px; border-radius: 50%; background: #5a37e8; color: #fff; font-size: 10px; display: grid; place-items: center; font-weight: 600; }',
    '.tag { flex: none; font-family: Consolas, monospace; font-size: 11px; color: #b7a6ff; }',
    '.sel { flex: 1; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-family: Consolas, monospace; font-size: 11px; color: #8b85a5; }',
    '.mini { flex: none; border: 1px solid #3a3552; background: #262238; color: #cfc8ea; border-radius: 5px; font: 10px/1 "Segoe UI", sans-serif; padding: 3px 5px; cursor: pointer; }',
    '.mini:hover { background: #332d49; color: #fff; }',
    '.code { margin: 0; padding: 8px 9px; border-top: 1px solid #2c2840; background: #0f0d16; color: #c7c1e0; font: 11px/1.45 Consolas, monospace; white-space: pre-wrap; word-break: break-word; max-height: 170px; overflow: auto; }',
    '.hl { position: fixed; display: none; border: 2px solid #8b70ff; background: rgba(122, 92, 255, 0.12); border-radius: 4px; pointer-events: none; box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.35); }',
    '.tip { position: fixed; display: none; max-width: 70vw; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; background: #17151f; color: #e7e2f8; border: 1px solid #4a4169; border-radius: 6px; padding: 3px 7px; font: 11px/1.3 Consolas, monospace; pointer-events: none; box-shadow: 0 4px 14px rgba(0, 0, 0, 0.4); }',
    '.flash { position: fixed; display: none; border: 3px solid #46d17f; background: rgba(70, 209, 127, 0.12); border-radius: 4px; pointer-events: none; box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.35); }'
  ].join('\n');

  function ensureUI() {
    if (host) { return; }

    host = document.createElement('div');
    host.id = '__blockspy_host';
    host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647; pointer-events: none;';
    shadow = host.attachShadow({ mode: 'open' });

    var style = document.createElement('style');
    style.textContent = CSS;
    shadow.appendChild(style);

    panel = document.createElement('div');
    panel.className = 'panel';
    panel.style.display = 'none';
    panel.innerHTML =
      '<div class="head">' +
        '<span class="logo">🧩</span>' +
        '<span class="title">BlockSpy</span>' +
        '<span class="badge" id="cnt">0</span>' +
        '<span class="spacer"></span>' +
        '<button class="icon" id="pause" title="Пауза / продолжить (Esc)">⏸</button>' +
        '<button class="icon" id="copyAll" title="Копировать все блоки">📋</button>' +
        '<button class="icon" id="clear" title="Очистить список">🗑</button>' +
        '<button class="icon" id="close" title="Закрыть">✕</button>' +
      '</div>' +
      '<div class="hint" id="hint"></div>' +
      '<div class="list" id="list"></div>';

    hlEl = document.createElement('div');
    hlEl.className = 'hl';

    tipEl = document.createElement('div');
    tipEl.className = 'tip';

    flashEl = document.createElement('div');
    flashEl.className = 'flash';

    shadow.appendChild(panel);
    shadow.appendChild(hlEl);
    shadow.appendChild(tipEl);
    shadow.appendChild(flashEl);
    document.documentElement.appendChild(host);

    listEl = shadow.getElementById('list');
    countEl = shadow.getElementById('cnt');
    hintEl = shadow.getElementById('hint');
    pauseBtn = shadow.getElementById('pause');

    shadow.getElementById('pause').addEventListener('click', function () {
      setCapture(!state.capture);
    });
    shadow.getElementById('copyAll').addEventListener('click', function () {
      if (!state.blocks.length) { toast('Сначала выберите блоки', 'err'); return; }
      copyText(buildReport(), 'Скопировано блоков: ' + state.blocks.length);
    });
    shadow.getElementById('clear').addEventListener('click', function () {
      state.blocks = [];
      renderList();
      toast('Список очищен');
    });
    shadow.getElementById('close').addEventListener('click', function () {
      deactivate();
    });

    listEl.addEventListener('click', function (ev) {
      var item = ev.target.closest ? ev.target.closest('.item') : null;
      if (!item) { return; }
      var idx = parseInt(item.getAttribute('data-i'), 10);
      if (isNaN(idx) || !state.blocks[idx]) { return; }
      var btn = ev.target.closest('button');
      if (btn) {
        var act = btn.getAttribute('data-act');
        if (act === 'html') { copyText(state.blocks[idx].html, 'HTML блока скопирован'); }
        else if (act === 'css') { copyText(state.blocks[idx].selector, 'CSS-селектор скопирован'); }
        else if (act === 'del') { state.blocks.splice(idx, 1); renderList(); }
        return;
      }
      var pre = item.querySelector('.code');
      if (pre) { pre.hidden = !pre.hidden; }
    });

    renderList();
  }

  function defaultHint() {
    if (!state.active) { return 'BlockSpy выключен.'; }
    return state.capture
      ? 'Наведите курсор на блок и кликните по нему. ↑ — взять родителя, Esc — пауза.'
      : 'Выбор на паузе. Нажмите ▶, чтобы продолжить.';
  }

  function toast(text, kind) {
    if (!hintEl) { return; }
    hintEl.textContent = text;
    hintEl.className = 'hint ' + (kind || 'ok');
    if (toastTimer) { clearTimeout(toastTimer); }
    toastTimer = setTimeout(function () {
      hintEl.className = 'hint';
      hintEl.textContent = defaultHint();
    }, 2400);
  }

  function publicState() {
    return { active: state.active, capture: state.capture, count: state.blocks.length };
  }

  function activate() {
    ensureUI();
    state.active = true;
    panel.style.display = 'flex';
    setCapture(true);
    renderList();
  }

  function deactivate() {
    state.active = false;
    setCapture(false);
    if (panel) { panel.style.display = 'none'; }
    hideHighlight();
    if (hintEl) { hintEl.textContent = defaultHint(); hintEl.className = 'hint'; }
  }

  function setCapture(on) {
    if (!state.active && on) { state.active = true; }
    state.capture = !!on;
    pickDepth = 0;
    lastDeepest = null;
    if (pauseBtn) { pauseBtn.textContent = state.capture ? '⏸' : '▶'; }
    if (hintEl) {
      hintEl.className = 'hint';
      hintEl.textContent = defaultHint();
    }
    document.documentElement.style.cursor = state.capture ? 'crosshair' : '';
    if (!state.capture) { hideHighlight(); }
  }

  function pickElement(ev) {
    var path = [];
    if (ev.composedPath) {
      try { path = ev.composedPath(); } catch (e) { path = []; }
    }
    if (!path.length && ev.target) { path = [ev.target]; }
    if (host && path.indexOf(host) !== -1) { return null; }
    for (var i = 0; i < path.length; i++) {
      var n = path[i];
      if (n && n.nodeType === 1) { return n; }
    }
    return null;
  }

  function onPointerMove(ev) {
    if (!state.capture) { return; }
    lastX = ev.clientX;
    lastY = ev.clientY;
    pendingMove = ev;
    if (moveScheduled) { return; }
    moveScheduled = true;
    requestAnimationFrame(function () {
      moveScheduled = false;
      var e = pendingMove;
      pendingMove = null;
      if (!e || !state.capture) { return; }
      handleMove(e);
    });
  }

  function climb(el, steps) {
    var node = el;
    for (var i = 0; i < steps && node && node.parentElement; i++) {
      node = node.parentElement;
    }
    return node;
  }

  function deepestAtPoint(x, y) {
    if (x < 0 || y < 0) { return null; }
    var el = null;
    try { el = document.elementFromPoint(x, y); } catch (e) { el = null; }
    if (!el) { return null; }
    if (host && (el === host || (host.contains && host.contains(el)))) { return null; }
    try { if (el.getRootNode && el.getRootNode() !== document) { return null; } } catch (e) { return null; }
    return el;
  }

  function handleMove(ev) {
    var deepest = pickElement(ev);
    if (deepest !== lastDeepest) {
      lastDeepest = deepest;
      pickDepth = 0;
    }
    if (!deepest || deepest === document.documentElement) {
      hoverEl = null;
      hideHighlight();
      return;
    }
    var el = climb(deepest, pickDepth);
    if (!el || el === document.documentElement) {
      hideHighlight();
      return;
    }
    hoverEl = el;
    drawHighlight(el, ev);
  }

  // ↑ или ← — подняться к родителю блока, ↓ или → — вернуться к элементу под курсором
  function changeDepth(delta) {
    if (!state.capture) { return; }
    var deepest = deepestAtPoint(lastX, lastY);
    if (!deepest) { deepest = lastDeepest; }
    if (!deepest || deepest === document.documentElement) { return; }
    var next = pickDepth + delta;
    if (next < 0) { next = 0; }
    var el = climb(deepest, next);
    if (!el || el === document.documentElement) { return; }
    pickDepth = next;
    lastDeepest = deepest;
    hoverEl = el;
    drawHighlight(el, { clientX: lastX, clientY: lastY });
  }

  function drawHighlight(el, ev) {
    if (!hlEl) { return; }
    var r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) { hideHighlight(); return; }
    hlEl.style.display = 'block';
    hlEl.style.left = Math.round(r.left) + 'px';
    hlEl.style.top = Math.round(r.top) + 'px';
    hlEl.style.width = Math.round(r.width) + 'px';
    hlEl.style.height = Math.round(r.height) + 'px';

    tipEl.style.display = 'block';
    tipEl.textContent = labelOf(el) + '  ' + Math.round(r.width) + '×' + Math.round(r.height) + (pickDepth > 0 ? '  (родитель +' + pickDepth + ')' : '');
    var x = ev.clientX + 14;
    var y = ev.clientY + 16;
    if (x + 260 > window.innerWidth) { x = Math.max(4, ev.clientX - 260); }
    if (y + 28 > window.innerHeight) { y = Math.max(4, ev.clientY - 30); }
    tipEl.style.left = x + 'px';
    tipEl.style.top = y + 'px';
  }

  function hideHighlight() {
    if (hlEl) { hlEl.style.display = 'none'; }
    if (tipEl) { tipEl.style.display = 'none'; }
  }

  function labelOf(el) {
    var s = el.tagName.toLowerCase();
    if (el.id) { s += '#' + el.id; }
    var cls = (el.getAttribute('class') || '').trim();
    if (cls) {
      var first = cls.split(/\s+/).slice(0, 2);
      s += '.' + first.join('.');
    }
    return s;
  }

  function onPointerDown(ev) {
    if (!state.capture) { return; }
    if (ev.button !== 0) { return; }
    var deepest = pickElement(ev);
    if (!deepest) { return; }
    var el = climb(deepest, pickDepth);
    if (!el || el === document.documentElement) { return; }
    ev.preventDefault();
    ev.stopPropagation();
    if (ev.stopImmediatePropagation) { ev.stopImmediatePropagation(); }
    addBlock(el);
  }

  function addBlock(el) {
    var info = describe(el);
    state.blocks.push(info);
    renderList();
    flash(el);
    toast('Блок добавлен: ' + info.tag + (info.id ? '#' + info.id : ''), 'ok');
  }

  function flash(el) {
    // подсветка рисуется в нашей shadow-панели, а не в стилях страницы,
    // чтобы не портить HTML блока, который копируется следом
    if (!flashEl) { return; }
    try {
      var r = el.getBoundingClientRect();
      if (r.width < 1 || r.height < 1) { return; }
      flashEl.style.left = Math.round(r.left) + 'px';
      flashEl.style.top = Math.round(r.top) + 'px';
      flashEl.style.width = Math.round(r.width) + 'px';
      flashEl.style.height = Math.round(r.height) + 'px';
      flashEl.style.display = 'block';
      if (flashTimer) { clearTimeout(flashTimer); }
      flashTimer = setTimeout(function () { flashEl.style.display = 'none'; }, 450);
    } catch (e) { /* ignore */ }
  }

  function describe(el) {
    var html = el.outerHTML || '';
    var truncated = false;
    if (html.length > 6000) {
      html = html.slice(0, 6000);
      truncated = true;
    }
    var text = (el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim();
    return {
      tag: el.tagName.toLowerCase(),
      id: el.id || '',
      classes: (el.getAttribute('class') || '').trim(),
      selector: selectorFor(el),
      xpath: xpathFor(el),
      text: text.slice(0, 800),
      html: html,
      truncated: truncated,
      url: location.href,
      title: document.title
    };
  }

  function cssEscape(s) {
    if (window.CSS && typeof window.CSS.escape === 'function') { return window.CSS.escape(s); }
    return String(s)
      .replace(/([^a-zA-Z0-9_\u00a0-\uffff-])/g, '\\$1')
      .replace(/^(\d)/, '\\3$1 ');
  }

  function isUniqueId(id) {
    try {
      return document.querySelectorAll('#' + cssEscape(id)).length === 1;
    } catch (e) {
      return false;
    }
  }

  function selectorFor(el) {
    if (!el || el.nodeType !== 1) { return ''; }
    if (el.id && isUniqueId(el.id)) { return '#' + cssEscape(el.id); }

    var parts = [];
    var node = el;
    while (node && node.nodeType === 1) {
      var part = node.tagName.toLowerCase();
      if (node.id && isUniqueId(node.id)) {
        parts.unshift(part + '#' + cssEscape(node.id));
        break;
      }
      var parent = node.parentElement;
      if (parent) {
        var index = 1;
        var sib = node.previousElementSibling;
        while (sib) {
          if (sib.tagName === node.tagName) { index++; }
          sib = sib.previousElementSibling;
        }
        var total = index;
        var next = node.nextElementSibling;
        while (next) {
          if (next.tagName === node.tagName) { total++; }
          next = next.nextElementSibling;
        }
        if (total > 1) { part += ':nth-of-type(' + index + ')'; }
      }
      parts.unshift(part);
      if (node === document.documentElement) { break; }
      node = parent;
    }
    return parts.join(' > ');
  }

  function xpathFor(el) {
    if (!el || el.nodeType !== 1) { return ''; }
    if (el.id) { return '//*[@id="' + el.id + '"]'; }
    var parts = [];
    var node = el;
    while (node && node.nodeType === 1) {
      var index = 1;
      var sib = node.previousElementSibling;
      while (sib) {
        if (sib.tagName === node.tagName) { index++; }
        sib = sib.previousElementSibling;
      }
      parts.unshift(node.tagName.toLowerCase() + '[' + index + ']');
      node = node.parentElement;
    }
    return '/' + parts.join('/');
  }

  function buildReport() {
    var lines = [];
    lines.push('# BlockSpy — ' + (document.title || 'без названия'));
    lines.push('URL: ' + location.href);
    lines.push('Блоков: ' + state.blocks.length);
    lines.push('');
    state.blocks.forEach(function (b, i) {
      lines.push('## Блок ' + (i + 1) + ' — ' + b.tag + (b.id ? '#' + b.id : ''));
      lines.push('- CSS: `' + b.selector + '`');
      lines.push('- XPath: `' + b.xpath + '`');
      if (b.text) { lines.push('- Текст: ' + JSON.stringify(b.text)); }
      lines.push('- HTML:');
      lines.push('```html');
      lines.push(b.html + (b.truncated ? '\n<!-- ...обрезано -->' : ''));
      lines.push('```');
      lines.push('');
    });
    return lines.join('\n');
  }

  function copyText(text, okMessage, cb) {
    function done(ok) {
      if (ok) { toast(okMessage || 'Скопировано', 'ok'); }
      else { toast('Не удалось скопировать — попробуйте ещё раз', 'err'); }
      if (cb) { try { cb(ok); } catch (e) { /* ignore */ } }
    }
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(function () { done(true); }, function () { done(fallbackCopy(text)); });
    } else {
      done(fallbackCopy(text));
    }
  }

  function fallbackCopy(text) {
    try {
      var ta = document.createElement('textarea');
      ta.value = text;
      ta.setAttribute('readonly', '');
      ta.style.cssText = 'position:fixed;top:0;left:0;width:1px;height:1px;opacity:0;';
      (document.body || document.documentElement).appendChild(ta);
      ta.select();
      var ok = false;
      try { ok = document.execCommand('copy'); } catch (e) { ok = false; }
      ta.remove();
      return ok;
    } catch (e) {
      return false;
    }
  }

  function renderList() {
    if (!listEl) { return; }
    countEl.textContent = String(state.blocks.length);
    listEl.textContent = '';

    if (!state.blocks.length) {
      var empty = document.createElement('div');
      empty.className = 'empty';
      empty.textContent = 'Пока пусто. Кликните по блоку на странице.';
      listEl.appendChild(empty);
      return;
    }

    state.blocks.forEach(function (b, i) {
      var item = document.createElement('div');
      item.className = 'item';
      item.setAttribute('data-i', String(i));

      var row = document.createElement('div');
      row.className = 'row';

      var num = document.createElement('span');
      num.className = 'num';
      num.textContent = String(i + 1);

      var tag = document.createElement('span');
      tag.className = 'tag';
      tag.textContent = b.tag + (b.id ? '#' + b.id : '');

      var sel = document.createElement('span');
      sel.className = 'sel';
      sel.textContent = b.selector;
      sel.title = b.selector;

      var htmlBtn = document.createElement('button');
      htmlBtn.className = 'mini';
      htmlBtn.setAttribute('data-act', 'html');
      htmlBtn.textContent = 'HTML';
      htmlBtn.title = 'Копировать HTML блока';

      var cssBtn = document.createElement('button');
      cssBtn.className = 'mini';
      cssBtn.setAttribute('data-act', 'css');
      cssBtn.textContent = 'CSS';
      cssBtn.title = 'Копировать CSS-селектор';

      var delBtn = document.createElement('button');
      delBtn.className = 'mini';
      delBtn.setAttribute('data-act', 'del');
      delBtn.textContent = '✕';
      delBtn.title = 'Удалить из списка';

      row.appendChild(num);
      row.appendChild(tag);
      row.appendChild(sel);
      row.appendChild(htmlBtn);
      row.appendChild(cssBtn);
      row.appendChild(delBtn);

      var code = document.createElement('pre');
      code.className = 'code';
      code.hidden = true;
      code.textContent = b.html + (b.truncated ? '\n<!-- ...обрезано -->' : '');

      item.appendChild(row);
      item.appendChild(code);
      listEl.appendChild(item);
    });
  }

  function blockEvent(ev) {
    if (!state.capture) { return; }
    if (!pickElement(ev)) { return; }
    ev.preventDefault();
    ev.stopPropagation();
    if (ev.stopImmediatePropagation) { ev.stopImmediatePropagation(); }
  }

  document.addEventListener('pointermove', onPointerMove, true);
  document.addEventListener('pointerdown', onPointerDown, true);
  document.addEventListener('mousedown', blockEvent, true);
  document.addEventListener('click', blockEvent, true);
  document.addEventListener('keydown', function (ev) {
    if (state.active && state.capture) {
      if (ev.key === 'ArrowUp' || ev.key === 'ArrowLeft') {
        changeDepth(1);
        ev.preventDefault();
        ev.stopPropagation();
        if (ev.stopImmediatePropagation) { ev.stopImmediatePropagation(); }
        return;
      }
      if (ev.key === 'ArrowDown' || ev.key === 'ArrowRight') {
        changeDepth(-1);
        ev.preventDefault();
        ev.stopPropagation();
        if (ev.stopImmediatePropagation) { ev.stopImmediatePropagation(); }
        return;
      }
    }
    if (ev.key !== 'Escape' || !state.active) { return; }
    if (state.capture) { setCapture(false); }
    else { deactivate(); }
    ev.preventDefault();
    ev.stopPropagation();
  }, true);

  window.addEventListener('blur', function () {
    hideHighlight();
  });

  chrome.runtime.onMessage.addListener(function (msg, sender, sendResponse) {
    if (!msg || typeof msg !== 'object' || !msg.cmd) { return; }
    if (msg.cmd === 'state') {
      sendResponse(publicState());
    } else if (msg.cmd === 'toggle') {
      if (state.active) { deactivate(); } else { activate(); }
      sendResponse(publicState());
    } else if (msg.cmd === 'getReport') {
      if (!state.blocks.length) {
        sendResponse({ ok: false, count: 0, text: '' });
      } else {
        sendResponse({ ok: true, count: state.blocks.length, text: buildReport() });
      }
    } else if (msg.cmd === 'copyAll') {
      if (!state.blocks.length) {
        sendResponse({ ok: false, count: 0, error: 'empty' });
      } else {
        copyText(buildReport(), 'Скопировано блоков: ' + state.blocks.length, function (ok) {
          sendResponse({ ok: ok, count: state.blocks.length, error: ok ? '' : 'copy' });
        });
        return true;   // ответ отправим из колбэка
      }
    } else if (msg.cmd === 'clear') {
      state.blocks = [];
      renderList();
      sendResponse(publicState());
    }
  });
})();
