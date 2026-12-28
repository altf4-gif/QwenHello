'use strict';

// ---------------------------------------------------------------------------
// QwenHelper — фоновый скрипт (Chrome: service worker, Firefox: event page).
//
// Следит, чтобы сайты в окнах сессий реально загружались:
//   • chat.qwen.ai         — не загрузился за 3 секунды → открыть новую вкладку
//                            с тем же адресом;
//   • temporary-mail.net   — не загрузился за 3 секунды → перезагрузить вкладку.
//
// «Загрузился» = content-скрипт страницы прислал qh-ready (срабатывает на
// document_idle). Страницы ошибок (chrome-error://, about:neterror) content-
// скрипт не получают, поэтому сигнала нет — срабатывает повтор.
// ---------------------------------------------------------------------------

var api = (typeof browser !== 'undefined' && browser.tabs) ? browser : chrome;

var LOAD_TIMEOUT_MS   = 3000;                          // первая проверка — через 3 секунды
var RELOAD_TIMEOUTS   = [3000, 4000, 6000, 9000, 12000]; // паузы перед повторами 2..N (Firefox)
var MAX_RELOADS       = 5;                             // максимум перезагрузок подряд (Firefox)
var MAX_NEW_TABS      = 3;                             // максимум новых вкладок подряд (Chrome)
var CHAIN_RESET_MS    = 120000;                        // через 2 минуты счётчик неудач сбрасывается
var MANUAL_RESET_MS   = 15000;                         // заход позже 15 с после нашей перезагрузки = ручной (F5)
var COMPLETE_GRACE_MS = 700;                           // status=complete, а сигнал ещё не пришёл — чуть подождём

// Какие сайты проверяем и что делаем, если не загрузились
var SITES = [
  { host: 'chat.qwen.ai',       action: 'newtab' },
  { host: 'temporary-mail.net', action: 'reload' }
];

var tabState   = {};  // tabId -> { url, host, action, attempts, ready, confirmed, timer, lastAutoAt }
var chainState = {};  // host  -> { count, at }

function watched(url) {
  if (!url) { return null; }
  var host;
  try { host = new URL(url).hostname.toLowerCase(); } catch (e) { return null; }
  for (var i = 0; i < SITES.length; i++) {
    var s = SITES[i];
    if (host === s.host) { return s; }
    if (host.length > s.host.length && host.slice(-(s.host.length + 1)) === '.' + s.host) { return s; }
  }
  return null;
}

function clearTimer(s) {
  if (s && s.timer) { clearTimeout(s.timer); s.timer = null; }
}

function clearWatch(tabId) {
  var s = tabState[tabId];
  if (s) { clearTimer(s); }
  delete tabState[tabId];
}

function timeoutFor(s) {
  var idx = s.attempts;
  if (idx < 0) { idx = 0; }
  if (idx >= RELOAD_TIMEOUTS.length) { idx = RELOAD_TIMEOUTS.length - 1; }
  return RELOAD_TIMEOUTS[idx];
}

function scheduleCheck(tabId, s, delay) {
  clearTimer(s);
  s.timer = setTimeout(function () { checkTab(tabId); }, delay);
}

function startWatch(tabId, url) {
  var site = watched(url);
  if (!site) { clearWatch(tabId); return; }

  var now = Date.now();
  var s = tabState[tabId];
  if (!s || s.host !== site.host) {
    s = {
      url: url,
      host: site.host,
      action: site.action,
      attempts: 0,
      ready: false,
      confirmed: false,
      timer: null,
      lastAutoAt: 0
    };
    tabState[tabId] = s;
  }
  // Ручной заход (например, F5) — начинаем счёт попыток заново
  if (s.lastAutoAt && (now - s.lastAutoAt) > MANUAL_RESET_MS) { s.attempts = 0; }

  s.url = url;
  s.ready = false;
  s.confirmed = false;

  scheduleCheck(tabId, s, s.action === 'newtab' ? LOAD_TIMEOUT_MS : timeoutFor(s));
}

function checkTab(tabId) {
  var s = tabState[tabId];
  if (!s) { return; }
  s.timer = null;
  if (s.ready) { return; }

  api.tabs.get(tabId, function (tab) {
    void chrome.runtime.lastError;
    if (!tab) { clearWatch(tabId); return; }
    if (s.ready) { return; }

    // Вкладка уже «complete», но сигнал мог чуть опоздать — даём короткую фору
    if (tab.status === 'complete' && !s.confirmed) {
      s.confirmed = true;
      scheduleCheck(tabId, s, COMPLETE_GRACE_MS);
      return;
    }
    handleStuck(tabId, tab, s);
  });
}

function handleStuck(tabId, tab, s) {
  if (s.action === 'newtab') {
    // Chrome: открываем новую вкладку с тем же адресом
    var now = Date.now();
    var chain = chainState[s.host];
    if (!chain || (now - chain.at) > CHAIN_RESET_MS) {
      chain = { count: 0, at: now };
      chainState[s.host] = chain;
    }
    chain.at = now;
    if (chain.count >= MAX_NEW_TABS) { return; }
    chain.count++;

    var opts = { url: tab.url || s.url, active: true };
    if (typeof tab.windowId === 'number') { opts.windowId = tab.windowId; }
    try {
      api.tabs.create(opts, function () { void chrome.runtime.lastError; });
    } catch (e) {}
    return;
  }

  // Firefox: перезагружаем вкладку
  if (s.attempts >= MAX_RELOADS) { return; }
  s.attempts++;
  s.lastAutoAt = Date.now();
  try {
    api.tabs.reload(tabId, {}, function () { void chrome.runtime.lastError; });
  } catch (e) {}
}

function markReady(tabId, url) {
  var s = tabState[tabId];
  if (s) {
    s.ready = true;
    clearTimer(s);
    s.attempts = 0;
  }
  var site = watched(url);
  if (site) { delete chainState[site.host]; }
}

api.tabs.onUpdated.addListener(function (tabId, changeInfo, tab) {
  if (!changeInfo) { return; }
  if (changeInfo.status === 'loading') {
    var url = changeInfo.url || (tab && (tab.url || tab.pendingUrl)) || '';
    startWatch(tabId, url);
  }
});

api.tabs.onRemoved.addListener(function (tabId) {
  clearWatch(tabId);
});

api.runtime.onMessage.addListener(function (msg, sender) {
  if (!msg || msg.type !== 'qh-ready') { return; }
  if (!sender || !sender.tab) { return; }
  markReady(sender.tab.id, sender.tab.url || msg.url || '');
});

// Если фон запустился, когда вкладка уже грузится (старт браузера, перезапуск
// service worker) — подхватываем такие вкладки
function scanOpenTabs() {
  api.tabs.query({}, function (tabs) {
    void chrome.runtime.lastError;
    if (!tabs) { return; }
    for (var i = 0; i < tabs.length; i++) {
      var t = tabs[i];
      if (!t || typeof t.id !== 'number') { continue; }
      if (t.status === 'loading' && t.url && watched(t.url)) {
        startWatch(t.id, t.url);
      }
    }
  });
}

scanOpenTabs();
