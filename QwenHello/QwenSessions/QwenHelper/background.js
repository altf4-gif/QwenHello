// QwenHelper — фоновый контроллер загрузки (Chrome MV3 + Firefox MV3).
//
// Следит за загрузкой сайтов из SITES. Если страница не подала сигнал готовности
// (qh-ready) за отведённое время (10 секунд), контроллер НЕ полагается слепо на
// таймер: он активно опрашивает content-скрипт (qh-ping) и проверяет, реально ли
// страница уже загружена (как в гостевой сессии, так и в уже авторизованной).
//
// Повтор срабатывает ТОЛЬКО если вкладка действительно не загрузилась (страница
// ошибки браузера chrome-error:// / about:neterror, пустой белый экран, HTTP 5xx,
// зависший рендер) И в этом окне ещё нет рабочей вкладки этого сайта:
//   - Chrome (chat.qwen.ai):       открывает новую вкладку с чистым адресом сайта (до 3 раз);
//   - Firefox (temporary-mail.net): перезагружает вкладку с нарастающей паузой (до 5 раз).
//
// ВАЖНО: если на странице обнаружена капча (qh-captcha) или пользователь активно
// взаимодействует со страницей (qh-activity), перезагрузки и новые вкладки
// ставятся на паузу, чтобы не мешать проходить проверку.

(function () {
  'use strict';

  // =========================================================================
  // НАСТРОЙКИ (при желании правьте прямо здесь)
  // =========================================================================
  var LOAD_TIMEOUT_MS   = 10000;                               // первая проверка — через 10 секунд
  var RELOAD_TIMEOUTS   = [10000, 12000, 15000, 20000, 25000]; // паузы перед повторами 1..N (Firefox)
  var MAX_RELOADS       = 5;                                   // максимум перезагрузок подряд (Firefox)
  var MAX_NEW_TABS      = 3;                                   // максимум новых вкладок подряд (Chrome)
  var MANUAL_RESET_MS   = 30000;                               // заход позже 30 с после автоповтора = ручной (F5)
  var COMPLETE_GRACE_MS = 2500;                                // status=complete, а сигнал ещё не пришёл — ждём ещё 2.5 с
  var LOADING_EXTEND_MS = 5000;                                // если страница всё ещё грузится — даём ещё 5 с
  var RENDER_WAIT_MS    = 4000;                                // content-скрипт жив, но SPA ещё дорисовывается — ждём 4 с
  var MAX_RENDER_WAITS  = 3;                                   // сколько раз ждать дорисовку SPA (итого +12 с)
  var ACTIVITY_GRACE_MS = 10000;                               // если пользователь кликает/вводит на вкладке — не мешаем 10 с
  var PING_TIMEOUT_MS   = 1500;                                // страховочный таймаут ожидания ответа от вкладки
  var READY_CACHE_MS    = 5000;                                // память о qh-ready на случай гонки событий при старте

  var SITES = [
    { host: 'chat.qwen.ai',       homeUrl: 'https://chat.qwen.ai/',       action: 'newtab' },
    { host: 'temporary-mail.net', homeUrl: 'https://temporary-mail.net/', action: 'reload' }
  ];
  // =========================================================================

  var tabState   = {}; // tabId -> состояние наблюдения
  var chainState = {}; // (windowId + ':' + host) -> { count, at }
  var readyCache = {}; // tabId -> { host, at } на случай, если qh-ready пришёл до tabs.onUpdated

  function siteFor(url) {
    if (!url || typeof url !== 'string') { return null; }
    var m = /^https?:\/\/([^\/?#]+)/i.exec(url);
    if (!m) { return null; }
    var host = m[1].toLowerCase();
    for (var i = 0; i < SITES.length; i++) {
      if (SITES[i].host === host) { return SITES[i]; }
    }
    return null;
  }

  function watched(url) {
    return siteFor(url) !== null;
  }

  function makeChainKey(windowId, host) {
    return (typeof windowId === 'number' ? String(windowId) : 'global') + ':' + host;
  }

  function resetChain(windowId, host) {
    var key = makeChainKey(windowId, host);
    if (chainState[key]) { delete chainState[key]; }
    if (typeof windowId === 'number' && chainState[makeChainKey('global', host)]) {
      delete chainState[makeChainKey('global', host)];
    }
  }

  // --- кросс-браузерные обёртки над chrome / browser API ---
  function sendTabMessage(tabId, payload, cb) {
    var done = false;
    var guard = null;
    function finish(resp) {
      if (done) { return; }
      done = true;
      if (guard !== null) {
        clearTimeout(guard);
        guard = null;
      }
      try { cb(resp || null); } catch (e) {}
    }

    guard = setTimeout(function () { finish(null); }, PING_TIMEOUT_MS);

    try {
      if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.sendMessage) {
        chrome.tabs.sendMessage(tabId, payload, function (resp) {
          void chrome.runtime.lastError;
          finish(resp);
        });
        return;
      }
      if (typeof browser !== 'undefined' && browser.tabs && browser.tabs.sendMessage) {
        var p = browser.tabs.sendMessage(tabId, payload);
        if (p && p.then) {
          p.then(finish, function () { finish(null); });
          return;
        }
      }
    } catch (e) {}
    finish(null);
  }

  function getTab(tabId, cb) {
    try {
      if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.get) {
        chrome.tabs.get(tabId, function (tab) {
          void chrome.runtime.lastError;
          cb(tab || null);
        });
        return;
      }
      if (typeof browser !== 'undefined' && browser.tabs && browser.tabs.get) {
        var p = browser.tabs.get(tabId);
        if (p && p.then) {
          p.then(function (tab) { cb(tab || null); }, function () { cb(null); });
          return;
        }
      }
    } catch (e) {}
    cb(null);
  }

  function queryTabs(queryInfo, cb) {
    try {
      if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.query) {
        chrome.tabs.query(queryInfo, function (tabs) {
          void chrome.runtime.lastError;
          cb(tabs || []);
        });
        return;
      }
      if (typeof browser !== 'undefined' && browser.tabs && browser.tabs.query) {
        var p = browser.tabs.query(queryInfo);
        if (p && p.then) {
          p.then(function (tabs) { cb(tabs || []); }, function () { cb([]); });
          return;
        }
      }
    } catch (e) {}
    cb([]);
  }

  function createTab(opts) {
    try {
      if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.create) {
        chrome.tabs.create(opts, function () { void chrome.runtime.lastError; });
        return;
      }
      if (typeof browser !== 'undefined' && browser.tabs && browser.tabs.create) {
        var p = browser.tabs.create(opts);
        if (p && p.catch) { p.catch(function () {}); }
      }
    } catch (e) {}
  }

  function reloadTab(tabId) {
    try {
      if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.reload) {
        chrome.tabs.reload(tabId, {}, function () { void chrome.runtime.lastError; });
        return;
      }
      if (typeof browser !== 'undefined' && browser.tabs && browser.tabs.reload) {
        var p = browser.tabs.reload(tabId, {});
        if (p && p.catch) { p.catch(function () {}); }
      }
    } catch (e) {}
  }

  function clearTimer(s) {
    if (s && s.timer !== null) {
      clearTimeout(s.timer);
      s.timer = null;
    }
  }

  function clearWatch(tabId) {
    var s = tabState[tabId];
    if (!s) { return; }
    clearTimer(s);
    delete tabState[tabId];
  }

  function markTabReady(tabId, windowId, host) {
    var s = tabState[tabId];
    if (s) {
      s.ready = true;
      s.captchaActive = false;
      clearTimer(s);
      s.attempts = 0;
      resetChain(typeof windowId === 'number' ? windowId : s.windowId, s.host);
    } else if (host) {
      resetChain(windowId, host);
    }
  }

  function timeoutFor(s) {
    if (s.action === 'reload') {
      var idx = s.attempts < RELOAD_TIMEOUTS.length ? s.attempts : RELOAD_TIMEOUTS.length - 1;
      return RELOAD_TIMEOUTS[idx];
    }
    return LOAD_TIMEOUT_MS;
  }

  function scheduleCheck(tabId, s, delayMs) {
    clearTimer(s);
    s.timer = setTimeout(function () {
      checkTab(tabId);
    }, delayMs);
  }

  // Проверяет, есть ли в этом же окне ДРУГАЯ уже загруженная вкладка с тем же сайтом
  function hasHealthyTabInWindow(windowId, host, excludeTabId, cb) {
    var query = (typeof windowId === 'number') ? { windowId: windowId } : {};
    queryTabs(query, function (tabs) {
      var candidates = [];
      for (var i = 0; i < tabs.length; i++) {
        var t = tabs[i];
        if (!t || typeof t.id !== 'number' || t.id === excludeTabId || t.discarded) { continue; }
        var site = siteFor(t.url || t.pendingUrl || '');
        if (!site || site.host !== host) { continue; }
        var st = tabState[t.id];
        if (st && st.ready && !st.captchaActive) {
          cb(true);
          return;
        }
        if (t.status === 'complete') {
          candidates.push(t.id);
        }
      }

      if (candidates.length === 0) {
        cb(false);
        return;
      }

      var idx = 0;
      function next() {
        if (idx >= candidates.length) {
          cb(false);
          return;
        }
        var cid = candidates[idx++];
        sendTabMessage(cid, { type: 'qh-ping' }, function (resp) {
          if (resp && resp.ok && (resp.ready || resp.captcha)) {
            markTabReady(cid, windowId, host);
            cb(true);
            return;
          }
          next();
        });
      }
      next();
    });
  }

  function openReplacementTab(tabId, tab, s) {
    var winId = typeof tab.windowId === 'number' ? tab.windowId : s.windowId;
    var key = makeChainKey(winId, s.host);
    var chain = chainState[key] || { count: 0, at: Date.now() };
    chain.at = Date.now();
    chainState[key] = chain;

    if (chain.count >= MAX_NEW_TABS) {
      clearWatch(tabId);
      return;
    }
    chain.count++;
    s.lastAutoAt = Date.now();

    // Прекращаем наблюдение за битой вкладкой, чтобы не дублировать повторы
    clearWatch(tabId);

    var opts = { url: s.homeUrl, active: true };
    if (typeof winId === 'number') { opts.windowId = winId; }
    createTab(opts);
  }

  function recoverStuckTab(tabId, tab, s) {
    var cur = tabState[tabId];
    if (!cur || cur.ready || cur.captchaActive) { return; }

    if (s.action === 'newtab') {
      var winId = typeof tab.windowId === 'number' ? tab.windowId : s.windowId;
      // Перед открытием новой вкладки убеждаемся, что в этом окне ещё нет рабочего Qwen
      hasHealthyTabInWindow(winId, s.host, tabId, function (hasHealthy) {
        var latest = tabState[tabId];
        if (!latest || latest.ready || latest.captchaActive) { return; }
        if (hasHealthy) {
          clearWatch(tabId);
          return;
        }
        openReplacementTab(tabId, tab, latest);
      });
      return;
    }

    // Firefox: перезагружаем текущую вкладку
    if (s.attempts >= MAX_RELOADS) {
      clearWatch(tabId);
      return;
    }
    s.attempts++;
    s.lastAutoAt = Date.now();
    reloadTab(tabId);
  }

  function confirmAndRecover(tabId, tab, s) {
    // Страница всё ещё активно грузится — один раз даём дополнительное время
    if (tab.status === 'loading' && !s.loadingExtended) {
      s.loadingExtended = true;
      scheduleCheck(tabId, s, LOADING_EXTEND_MS);
      return;
    }

    // Вкладка уже «complete», но сигнал мог чуть опоздать — даём короткую фору
    if (tab.status === 'complete' && !s.confirmed) {
      s.confirmed = true;
      scheduleCheck(tabId, s, COMPLETE_GRACE_MS);
      return;
    }

    recoverStuckTab(tabId, tab, s);
  }

  function checkTab(tabId) {
    var s = tabState[tabId];
    if (!s) { return; }
    s.timer = null;
    if (s.ready || s.captchaActive) { return; }

    getTab(tabId, function (tab) {
      if (!tab || tab.discarded) { clearWatch(tabId); return; }
      s = tabState[tabId];
      if (!s || s.ready || s.captchaActive) { return; }

      if (typeof tab.windowId === 'number') { s.windowId = tab.windowId; }

      var curUrl = tab.pendingUrl || tab.url || '';
      if (!watched(curUrl)) {
        clearWatch(tabId);
        return;
      }

      // Если пользователь недавно взаимодействовал со страницей (клик/ввод/капча) — откладываем
      var now = Date.now();
      if (s.lastActivityAt && (now - s.lastActivityAt) < ACTIVITY_GRACE_MS) {
        var left = ACTIVITY_GRACE_MS - (now - s.lastActivityAt);
        scheduleCheck(tabId, s, left);
        return;
      }

      // Активная проверка: жива ли вкладка и реально ли отрисован интерфейс?
      // Работает одинаково и для гостевых, и для уже авторизованных сессий Qwen.
      sendTabMessage(tabId, { type: 'qh-ping' }, function (resp) {
        var cur = tabState[tabId];
        if (!cur || cur.ready) { return; }

        if (resp && resp.ok) {
          if (resp.captcha) {
            cur.captchaActive = true;
            clearTimer(cur);
            return;
          }
          if (resp.ready) {
            markTabReady(tabId, tab.windowId, cur.host);
            return;
          }
          // Content-скрипт отвечает, но интерфейс ещё дорисовывается — подождём
          if (cur.renderWaits < MAX_RENDER_WAITS) {
            cur.renderWaits++;
            scheduleCheck(tabId, cur, RENDER_WAIT_MS);
            return;
          }
        }

        confirmAndRecover(tabId, tab, cur);
      });
    });
  }

  function pickWatchedUrl(changeInfo, tab) {
    if (changeInfo.url && watched(changeInfo.url)) { return changeInfo.url; }
    if (tab.pendingUrl && watched(tab.pendingUrl)) { return tab.pendingUrl; }
    if (tab.url && watched(tab.url)) { return tab.url; }
    return changeInfo.url || tab.pendingUrl || tab.url || '';
  }

  function startWatch(tabId, url, windowId) {
    var site = siteFor(url);
    if (!site) {
      clearWatch(tabId);
      return;
    }

    var now = Date.now();

    // Если qh-ready только что пришёл до tabs.onUpdated — не запускаем лишнюю слежку
    var cached = readyCache[tabId];
    if (cached && cached.host === site.host && (now - cached.at) < READY_CACHE_MS) {
      resetChain(windowId, site.host);
      return;
    }

    var existing = tabState[tabId];

    // Chrome иногда шлёт status=loading и следом changeInfo.url для того же захода —
    // не сбрасываем уже запущенный таймер
    if (existing && existing.host === site.host && existing.url === url &&
        !existing.ready && existing.timer !== null && (now - existing.startedAt) < 2500) {
      if (typeof windowId === 'number') { existing.windowId = windowId; }
      return;
    }

    var attempts = existing ? existing.attempts : 0;
    var lastAutoAt = existing ? existing.lastAutoAt : 0;
    if (lastAutoAt && (now - lastAutoAt) > MANUAL_RESET_MS) {
      attempts = 0;
      resetChain(typeof windowId === 'number' ? windowId : (existing && existing.windowId), site.host);
    }

    if (existing) { clearTimer(existing); }

    var s = {
      url: url,
      homeUrl: site.homeUrl,
      host: site.host,
      action: site.action,
      windowId: typeof windowId === 'number' ? windowId : (existing ? existing.windowId : null),
      startedAt: now,
      attempts: attempts,
      ready: false,
      confirmed: false,
      loadingExtended: false,
      renderWaits: 0,
      captchaActive: false,
      lastActivityAt: existing ? existing.lastActivityAt : 0,
      timer: null,
      lastAutoAt: lastAutoAt
    };
    tabState[tabId] = s;
    scheduleCheck(tabId, s, timeoutFor(s));
  }

  // --- события вкладок ---
  if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.onUpdated) {
    chrome.tabs.onUpdated.addListener(function (tabId, changeInfo, tab) {
      if (!changeInfo || !tab) { return; }
      if (tab.discarded) { clearWatch(tabId); return; }
      if (changeInfo.status === 'loading') {
        delete readyCache[tabId];
        var url = pickWatchedUrl(changeInfo, tab);
        startWatch(tabId, url, tab.windowId);
      } else if (changeInfo.url && tab.status === 'loading') {
        var existing = tabState[tabId];
        if (!existing || existing.url !== changeInfo.url) {
          var url2 = pickWatchedUrl(changeInfo, tab);
          startWatch(tabId, url2, tab.windowId);
        }
      }
    });
  }

  if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.onRemoved) {
    chrome.tabs.onRemoved.addListener(function (tabId) {
      delete readyCache[tabId];
      clearWatch(tabId);
    });
  }

  // --- сообщения от content-скриптов ---
  if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.onMessage) {
    chrome.runtime.onMessage.addListener(function (msg, sender, sendResponse) {
      if (!msg || typeof msg.type !== 'string') { return; }
      if (!sender || !sender.tab || typeof sender.tab.id !== 'number') { return; }

      var tabId = sender.tab.id;
      var winId = sender.tab.windowId;
      var msgUrl = (typeof msg.url === 'string' && msg.url) ? msg.url : (sender.tab.url || '');
      var site = siteFor(msgUrl);

      if (msg.type === 'qh-ready') {
        var s = tabState[tabId];
        if (s) {
          markTabReady(tabId, winId, s.host);
        } else if (site) {
          readyCache[tabId] = { host: site.host, at: Date.now() };
          resetChain(winId, site.host);
        }
        try { sendResponse({ ack: true }); } catch (e) {}
        return;
      }

      if (msg.type === 'qh-captcha') {
        var cs = tabState[tabId];
        if (msg.active) {
          if (!cs && site) {
            cs = {
              url: msgUrl,
              homeUrl: site.homeUrl,
              host: site.host,
              action: site.action,
              windowId: typeof winId === 'number' ? winId : null,
              startedAt: Date.now(),
              attempts: 0,
              ready: false,
              confirmed: false,
              loadingExtended: false,
              renderWaits: 0,
              captchaActive: false,
              lastActivityAt: 0,
              timer: null,
              lastAutoAt: 0
            };
            tabState[tabId] = cs;
          }
          if (cs) {
            cs.captchaActive = true;
            clearTimer(cs);
          }
        } else if (cs) {
          cs.captchaActive = false;
          if (!cs.ready && cs.timer === null) {
            scheduleCheck(tabId, cs, timeoutFor(cs));
          }
        }
        try { sendResponse({ ack: true }); } catch (e) {}
        return;
      }

      if (msg.type === 'qh-activity') {
        var as = tabState[tabId];
        if (as) {
          as.lastActivityAt = Date.now();
        }
      }
    });
  }

  // --- при старте / пробуждении смотрим уже открытые грузящиеся вкладки ---
  function scanOpenTabs() {
    queryTabs({}, function (tabs) {
      if (!tabs) { return; }
      for (var i = 0; i < tabs.length; i++) {
        var t = tabs[i];
        if (!t || typeof t.id !== 'number' || t.discarded) { continue; }
        if (t.status === 'loading' && t.url && watched(t.url)) {
          startWatch(t.id, t.url, t.windowId);
        }
      }
    });
  }

  scanOpenTabs();
})();
