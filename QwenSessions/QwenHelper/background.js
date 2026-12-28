// QwenHelper — фоновый контроллер загрузки (Chrome MV3 + Firefox MV3).
//
// Следит за загрузкой сайтов из SITES. Если страница не подала сигнал готовности
// от своего content-скрипта за отведённое время (10 секунд), контроллер повторяет
// попытку:
//   - Chrome (chat.qwen.ai):       открывает новую вкладку с чистым адресом сайта (до 3 раз подряд);
//   - Firefox (temporary-mail.net): перезагружает вкладку с нарастающей паузой (до 5 раз подряд).
//
// ВАЖНО: если на странице обнаружена капча (qh-captcha) или пользователь активно
// взаимодействует со страницей (qh-activity), перезагрузки и новые вкладки
// ставятся на паузу, чтобы не мешать проходить проверку.
//
// Обычные страницы ошибок браузера (chrome-error://, about:neterror) не получают
// content-скрипты, поэтому сигнал готовности оттуда не приходит — срабатывает повтор.

(function () {
  'use strict';

  var api = (typeof browser !== 'undefined' && browser.tabs) ? browser : chrome;

  // =========================================================================
  // НАСТРОЙКИ (при желании правьте прямо здесь)
  // =========================================================================
  var LOAD_TIMEOUT_MS   = 10000;                               // первая проверка — через 10 секунд
  var RELOAD_TIMEOUTS   = [10000, 12000, 15000, 20000, 25000]; // паузы перед повторами 1..N (Firefox)
  var MAX_RELOADS       = 5;                                   // максимум перезагрузок подряд (Firefox)
  var MAX_NEW_TABS      = 3;                                   // максимум новых вкладок подряд (Chrome)
  var CHAIN_RESET_MS    = 120000;                              // через 2 минуты счётчик неудач сбрасывается
  var MANUAL_RESET_MS   = 30000;                               // заход позже 30 с после автоповтора = ручной (F5)
  var COMPLETE_GRACE_MS = 2500;                                // status=complete, а сигнал ещё не пришёл — ждём ещё 2.5 с
  var LOADING_EXTEND_MS = 5000;                                // если страница всё ещё грузится — даём ещё 5 с
  var ACTIVITY_GRACE_MS = 10000;                               // если пользователь кликает/вводит на вкладке — не мешаем 10 с

  var SITES = [
    { host: 'chat.qwen.ai',       homeUrl: 'https://chat.qwen.ai/',       action: 'newtab' },
    { host: 'temporary-mail.net', homeUrl: 'https://temporary-mail.net/', action: 'reload' }
  ];
  // =========================================================================

  var tabState   = {}; // tabId -> состояние наблюдения
  var chainState = {}; // host  -> { count, at } для ограничения новых вкладок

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

  function handleStuck(tabId, tab, s) {
    if (s.action === 'newtab') {
      // Chrome: открываем новую вкладку с чистым адресом сайта (не копируем возможный битый URL)
      var now = Date.now();
      var chain = chainState[s.host];
      if (!chain || (now - chain.at) > CHAIN_RESET_MS) {
        chain = { count: 0, at: now };
        chainState[s.host] = chain;
      }
      chain.at = now;
      if (chain.count >= MAX_NEW_TABS) {
        clearWatch(tabId);
        return;
      }
      chain.count++;

      var opts = { url: s.homeUrl, active: true };
      if (typeof tab.windowId === 'number') { opts.windowId = tab.windowId; }
      try {
        api.tabs.create(opts, function () { void chrome.runtime.lastError; });
      } catch (e) {}
      return;
    }

    // Firefox: перезагружаем текущую вкладку
    if (s.attempts >= MAX_RELOADS) { return; }
    s.attempts++;
    s.lastAutoAt = Date.now();
    try {
      api.tabs.reload(tabId, {});
    } catch (e) {}
  }

  function checkTab(tabId) {
    var s = tabState[tabId];
    if (!s) { return; }
    s.timer = null;
    if (s.ready || s.captchaActive) { return; }

    api.tabs.get(tabId, function (tab) {
      void chrome.runtime.lastError;
      if (!tab || tab.discarded) { clearWatch(tabId); return; }
      if (s.ready || s.captchaActive) { return; }

      // Если пользователь недавно взаимодействовал со страницей (клик/ввод/капча) — откладываем
      var now = Date.now();
      if (s.lastActivityAt && (now - s.lastActivityAt) < ACTIVITY_GRACE_MS) {
        var left = ACTIVITY_GRACE_MS - (now - s.lastActivityAt);
        scheduleCheck(tabId, s, left);
        return;
      }

      // Вкладка уже «complete», но сигнал мог чуть опоздать — даём короткую фору
      if (tab.status === 'complete' && !s.confirmed) {
        s.confirmed = true;
        scheduleCheck(tabId, s, COMPLETE_GRACE_MS);
        return;
      }

      // Страница всё ещё активно грузится — один раз даём дополнительное время
      if (tab.status === 'loading' && !s.loadingExtended) {
        s.loadingExtended = true;
        scheduleCheck(tabId, s, LOADING_EXTEND_MS);
        return;
      }

      handleStuck(tabId, tab, s);
    });
  }

  function startWatch(tabId, url) {
    var site = siteFor(url);
    if (!site) {
      clearWatch(tabId);
      return;
    }

    var now = Date.now();
    var existing = tabState[tabId];

    // Chrome иногда шлёт status=loading и следом changeInfo.url для того же захода —
    // не сбрасываем уже запущенный таймер
    if (existing && existing.url === url && !existing.ready && existing.timer !== null &&
        (now - existing.startedAt) < 2000) {
      return;
    }

    var attempts = existing ? existing.attempts : 0;
    var lastAutoAt = existing ? existing.lastAutoAt : 0;
    if (lastAutoAt && (now - lastAutoAt) > MANUAL_RESET_MS) {
      attempts = 0;
      if (chainState[site.host]) { delete chainState[site.host]; }
    }

    if (existing) { clearTimer(existing); }

    var s = {
      url: url,
      homeUrl: site.homeUrl,
      host: site.host,
      action: site.action,
      startedAt: now,
      attempts: attempts,
      ready: false,
      confirmed: false,
      loadingExtended: false,
      captchaActive: false,
      lastActivityAt: existing ? existing.lastActivityAt : 0,
      timer: null,
      lastAutoAt: lastAutoAt
    };
    tabState[tabId] = s;
    scheduleCheck(tabId, s, timeoutFor(s));
  }

  // --- события вкладок ---
  api.tabs.onUpdated.addListener(function (tabId, changeInfo, tab) {
    if (!changeInfo || !tab) { return; }
    if (tab.discarded) { clearWatch(tabId); return; }
    if (changeInfo.status === 'loading' || (changeInfo.url && tab.status === 'loading')) {
      var url = changeInfo.url || tab.url || tab.pendingUrl || '';
      startWatch(tabId, url);
    }
  });

  api.tabs.onRemoved.addListener(function (tabId) {
    clearWatch(tabId);
  });

  // --- сообщения от content-скриптов ---
  api.runtime.onMessage.addListener(function (msg, sender) {
    if (!msg || typeof msg.type !== 'string') { return; }
    if (!sender || !sender.tab || typeof sender.tab.id !== 'number') { return; }

    var tabId = sender.tab.id;

    if (msg.type === 'qh-ready') {
      var s = tabState[tabId];
      if (!s) { return; }
      s.ready = true;
      s.captchaActive = false;
      clearTimer(s);
      s.attempts = 0;
      if (chainState[s.host]) { delete chainState[s.host]; }
      return;
    }

    if (msg.type === 'qh-captcha') {
      var cs = tabState[tabId];
      if (!cs) {
        var msgUrl = (typeof msg.url === 'string' && msg.url) ? msg.url : (sender.tab.url || '');
        var site = siteFor(msgUrl);
        if (!site) { return; }
        cs = {
          url: msgUrl,
          homeUrl: site.homeUrl,
          host: site.host,
          action: site.action,
          startedAt: Date.now(),
          attempts: 0,
          ready: false,
          confirmed: false,
          loadingExtended: false,
          captchaActive: false,
          lastActivityAt: 0,
          timer: null,
          lastAutoAt: 0
        };
        tabState[tabId] = cs;
      }

      if (msg.active) {
        cs.captchaActive = true;
        clearTimer(cs);
      } else {
        cs.captchaActive = false;
        if (!cs.ready) {
          scheduleCheck(tabId, cs, timeoutFor(cs));
        }
      }
      return;
    }

    if (msg.type === 'qh-activity') {
      var as = tabState[tabId];
      if (as) {
        as.lastActivityAt = Date.now();
      }
    }
  });

  // --- при старте / пробуждении смотрим уже открытые грузящиеся вкладки ---
  function scanOpenTabs() {
    api.tabs.query({}, function (tabs) {
      void chrome.runtime.lastError;
      if (!tabs) { return; }
      for (var i = 0; i < tabs.length; i++) {
        var t = tabs[i];
        if (!t || typeof t.id !== 'number' || t.discarded) { continue; }
        if (t.status === 'loading' && t.url && watched(t.url)) {
          startWatch(t.id, t.url);
        }
      }
    });
  }

  scanOpenTabs();
})();
