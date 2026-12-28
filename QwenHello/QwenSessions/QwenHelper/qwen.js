// QwenHelper — content-скрипт для https://chat.qwen.ai/
// 1) Сообщает фону, что страница реально загрузилась (qh-ready с подтверждением ack),
//    независимо от того, выполнен вход в аккаунт или нет.
// 2) Отвечает на активную проверку фона (qh-ping), чтобы watchdog никогда не открывал
//    лишние вкладки на уже загруженных и авторизованных сессиях.
// 3) Определяет капчу / Access Verification и просит фон поставить повторы на паузу (qh-captcha).
// 4) Сообщает о действиях пользователя (qh-activity), чтобы не мешать во время ввода/капчи.
// 5) Автоматически жмёт «Зарегистрироваться» (Sign up) в правом верхнем углу,
//    только если пользователь ещё не авторизован и открыта главная страница.

(function () {
  'use strict';

  if (window.__qhQwenLoaded) { return; }
  window.__qhQwenLoaded = true;

  var BUTTON_SEL         = 'button.header-right-auth-button';
  var SIGNUP_WORDS       = ['зарегистрироваться', 'sign up', 'signup', '注册', '登録'];
  var HYDRATION_DELAY_MS = 1200;  // даём React подключить обработчики к SSR-кнопке
  var CLICK_RETRY_MS     = 5000;  // пауза перед повторным кликом, если SPA не перешла на /auth
  var MAX_CLICK_RETRIES  = 3;
  var ACK_RETRY_DELAYS   = [600, 1500, 3000, 5000];

  var CAPTCHA_URL_RE = /(_____tmd_____|[?&]x5sec|punish|captcha)/i;
  var CAPTCHA_SELECTORS = [
    '#waf_nc_block',
    '#WAF_NC_WRAPPER',
    '.waf-nc-mask',
    '[id^="aliyunCaptcha"]',
    '[class*="aliyunCaptcha"]',
    '#nc_1_n1z',
    '.nc-container',
    '.nc_wrapper',
    '.baxia-dialog',
    '.cf-turnstile',
    '#cf-challenge-running',
    'iframe[src*="captcha"]',
    'iframe[src*="baxia"]',
    'iframe[src*="challenges.cloudflare.com"]',
    'iframe[src*="recaptcha"]',
    'iframe[src*="hcaptcha"]'
  ];
  var CAPTCHA_PHRASES = [
    'access verification',
    'captcha interception',
    'verify that you are a real person',
    'verify you are human',
    'slide to verify',
    'please slide',
    'подтвердите, что вы человек',
    'подтвердите, что вы не робот',
    'проверка безопасности'
  ];
  var ERROR_PHRASES = [
    '502 bad gateway',
    '503 service temporarily unavailable',
    '503 service unavailable',
    '504 gateway time-out',
    '504 gateway timeout',
    '520 web server is returning an unknown error',
    '522 connection timed out',
    '524 a timeout occurred',
    'this site can’t be reached',
    "this site can't be reached",
    'err_connection_',
    'err_name_not_resolved',
    'err_timed_out',
    'err_empty_response'
  ];
  var DIALOG_SEL = '[role="dialog"], .ant-modal-wrap, .mms-popup__auth, [class*="auth-modal"]';
  var UI_READY_SEL = 'textarea, [contenteditable="true"], button, input, form, [role="textbox"], header, nav, aside, main';

  function sendMsg(payload, cb) {
    try {
      if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.sendMessage) {
        chrome.runtime.sendMessage(payload, function (resp) {
          var err = chrome.runtime.lastError;
          if (cb) { cb(!err && !!(resp && resp.ack), resp || null); }
        });
        return;
      }
      if (typeof browser !== 'undefined' && browser.runtime && browser.runtime.sendMessage) {
        var p = browser.runtime.sendMessage(payload);
        if (p && p.then) {
          p.then(
            function (resp) { if (cb) { cb(!!(resp && resp.ack), resp || null); } },
            function () { if (cb) { cb(false, null); } }
          );
          return;
        }
      }
    } catch (e) {}
    if (cb) { cb(false, null); }
  }

  // --- сигнал активности пользователя (не чаще раза в 2 секунды) ---
  var lastActivitySent = 0;
  function reportActivity() {
    var now = Date.now();
    if (now - lastActivitySent < 2000) { return; }
    lastActivitySent = now;
    sendMsg({ type: 'qh-activity' });
  }

  var activityEvents = ['pointerdown', 'keydown', 'touchstart', 'wheel'];
  for (var ai = 0; ai < activityEvents.length; ai++) {
    try {
      window.addEventListener(activityEvents[ai], reportActivity, { passive: true, capture: true });
    } catch (e) {}
  }

  function isVisible(el) {
    if (!el) { return false; }
    try {
      var style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') {
        return false;
      }
      var rect = el.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0;
    } catch (e) {
      return false;
    }
  }

  // Лёгкая проверка текста без лишнего reflow (для MutationObserver)
  var cachedText = '';
  var cachedTextAt = 0;
  function getSampleText(maxLen, forceFresh) {
    var now = Date.now();
    if (!forceFresh && (now - cachedTextAt) < 1000) {
      return cachedText;
    }
    var text = document.title || '';
    try {
      if (document.body && document.body.innerText) {
        var body = document.body.innerText;
        if (body.length <= maxLen) {
          text += '\n' + body;
        }
      }
    } catch (e) {}
    cachedText = text.toLowerCase();
    cachedTextAt = now;
    return cachedText;
  }

  function hasCaptcha() {
    try {
      if (CAPTCHA_URL_RE.test(location.href)) { return true; }

      for (var i = 0; i < CAPTCHA_SELECTORS.length; i++) {
        var nodes = document.querySelectorAll(CAPTCHA_SELECTORS[i]);
        for (var j = 0; j < nodes.length; j++) {
          if (isVisible(nodes[j])) { return true; }
        }
      }

      var low = getSampleText(4000, false);
      for (var k = 0; k < CAPTCHA_PHRASES.length; k++) {
        if (low.indexOf(CAPTCHA_PHRASES[k]) !== -1) { return true; }
      }
    } catch (e) {}
    return false;
  }

  function isAuthPage() {
    return location.pathname.indexOf('/auth') === 0;
  }

  function hasOpenDialog() {
    try {
      var list = document.querySelectorAll(DIALOG_SEL);
      for (var i = 0; i < list.length; i++) {
        if (isVisible(list[i])) { return true; }
      }
    } catch (e) {}
    return false;
  }

  function isUserTyping() {
    var el = document.activeElement;
    if (!el) { return false; }
    var tag = (el.tagName || '').toUpperCase();
    return tag === 'INPUT' || tag === 'TEXTAREA' || !!el.isContentEditable;
  }

  function findSignupButton() {
    var btns = document.querySelectorAll(BUTTON_SEL);
    for (var i = 0; i < btns.length; i++) {
      var text = (btns[i].textContent || '').trim().toLowerCase();
      for (var j = 0; j < SIGNUP_WORDS.length; j++) {
        if (text.indexOf(SIGNUP_WORDS[j]) !== -1) {
          return isVisible(btns[i]) ? btns[i] : null;
        }
      }
    }
    return null;
  }

  // Проверка, что страница Qwen реально отрисовалась (работает и для авторизованных, и для гостевых сессий)
  function isPageReady() {
    try {
      if (document.readyState === 'loading') { return false; }
      if (hasCaptcha()) { return false; }

      // Проверка на пустую / белую страницу
      var root = document.getElementById('root') || document.getElementById('app') || document.querySelector('main');
      var bodyText = (document.body && document.body.innerText) ? document.body.innerText.trim() : '';

      // Наличие хотя бы одного видимого элемента интерфейса Qwen (чат, поле ввода, шапка, форма /auth и т.д.)
      var uiNodes = document.querySelectorAll(UI_READY_SEL);
      var hasVisibleUI = false;
      for (var i = 0; i < uiNodes.length; i++) {
        if (isVisible(uiNodes[i])) {
          hasVisibleUI = true;
          break;
        }
      }

      if (!hasVisibleUI && bodyText.length < 15) {
        return false;
      }

      // Проверка, не является ли короткая страница ошибкой сервера (502/503/504 и т.п.)
      if (bodyText.length < 1500) {
        var low = ((document.title || '') + '\n' + bodyText).toLowerCase();
        for (var k = 0; k < ERROR_PHRASES.length; k++) {
          if (low.indexOf(ERROR_PHRASES[k]) !== -1) {
            // На странице ошибки нет полноценного интерфейса чата
            var hasComposer = document.querySelector('textarea, [contenteditable="true"], button.header-right-auth-button');
            if (!hasComposer || !isVisible(hasComposer)) {
              return false;
            }
          }
        }
      }

      if (root && !isVisible(root) && !hasVisibleUI) {
        return false;
      }

      return true;
    } catch (e) {
      return false;
    }
  }

  // --- надёжная отправка готовности с подтверждением (ack) и повтором ---
  var readyAcked = false;
  var readyRetryIdx = 0;
  var readyRetryTimer = null;
  var lastCaptchaState = null;

  function clearReadyRetry() {
    if (readyRetryTimer !== null) {
      clearTimeout(readyRetryTimer);
      readyRetryTimer = null;
    }
  }

  function sendReadyWithAck() {
    if (readyAcked || hasCaptcha() || !isPageReady()) { return; }
    clearReadyRetry();
    sendMsg({ type: 'qh-ready', url: location.href }, function (acked) {
      if (acked) {
        readyAcked = true;
        clearReadyRetry();
        maybeStopObserver();
        return;
      }
      if (readyRetryIdx < ACK_RETRY_DELAYS.length) {
        var delay = ACK_RETRY_DELAYS[readyRetryIdx++];
        readyRetryTimer = window.setTimeout(sendReadyWithAck, delay);
      }
    });
  }

  // --- активный опрос со стороны фона (qh-ping) ---
  function onRuntimeMessage(msg, sender, sendResponse) {
    if (!msg || typeof msg.type !== 'string') { return; }
    if (msg.type === 'qh-ping') {
      var cap = hasCaptcha();
      var ready = !cap && isPageReady();
      try {
        sendResponse({
          ok: true,
          ready: ready,
          captcha: cap,
          url: location.href
        });
      } catch (e) {}
      return;
    }
  }

  try {
    if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.onMessage) {
      chrome.runtime.onMessage.addListener(onRuntimeMessage);
    } else if (typeof browser !== 'undefined' && browser.runtime && browser.runtime.onMessage) {
      browser.runtime.onMessage.addListener(onRuntimeMessage);
    }
  } catch (e) {}

  // --- автоклик по кнопке «Зарегистрироваться» (только для неавторизованных сессий) ---
  var clicked = false;
  var lastPath = '';
  var retryLeft = MAX_CLICK_RETRIES;
  var retryTimer = null;

  function clearRetry() {
    if (retryTimer !== null) {
      clearTimeout(retryTimer);
      retryTimer = null;
    }
  }

  function canAutoClick() {
    return !isAuthPage() && !hasCaptcha() && !hasOpenDialog() && !isUserTyping();
  }

  function scheduleRetryCheck() {
    clearRetry();
    retryTimer = window.setTimeout(checkAfterClick, CLICK_RETRY_MS);
  }

  function checkAfterClick() {
    retryTimer = null;
    if ((location.pathname + location.search) !== lastPath) { return; }
    if (!canAutoClick()) { return; }
    var btn = findSignupButton();
    if (!btn) { return; }
    if (retryLeft <= 0) { return; }
    retryLeft--;
    try { btn.click(); } catch (e) {}
    if (retryLeft > 0) { scheduleRetryCheck(); }
  }

  function clickButton(btn) {
    if (clicked || !canAutoClick()) { return; }
    clicked = true;
    lastPath = location.pathname + location.search;
    try { btn.click(); } catch (e) {}
    if (retryLeft > 0) { scheduleRetryCheck(); }
    maybeStopObserver();
  }

  // --- ожидание готовности страницы + кнопки + отслеживание капчи ---
  var waitTimer   = null;
  var waitObs     = null;
  var waitStart   = Date.now();
  var lastDomRun  = 0;
  var MAX_WAIT    = 25000;
  var LOGGED_IN_IDLE_STOP_MS = 6000;

  function stopObserverAndTimer() {
    if (waitTimer !== null) {
      clearInterval(waitTimer);
      waitTimer = null;
    }
    if (waitObs !== null) {
      try { waitObs.disconnect(); } catch (e) {}
      waitObs = null;
    }
  }

  function maybeStopObserver() {
    if (!readyAcked) { return; }
    if (clicked || isAuthPage()) {
      stopObserverAndTimer();
      return;
    }
    // Если страница давно отрисована, вход выполнен (кнопки регистрации нет) —
    // отключаем тяжёлый MutationObserver, чтобы не тормозить стриминг ответов Qwen
    if ((Date.now() - waitStart) > LOGGED_IN_IDLE_STOP_MS && !findSignupButton()) {
      stopObserverAndTimer();
      return;
    }
    if ((Date.now() - waitStart) > MAX_WAIT) {
      stopObserverAndTimer();
    }
  }

  function tryClickIfReady() {
    if (clicked) { return; }
    if (!canAutoClick()) { return; }
    var btn = findSignupButton();
    if (!btn) { return; }
    if ((Date.now() - waitStart) < (HYDRATION_DELAY_MS - 20)) { return; }
    clickButton(btn);
  }

  function runDomCheck() {
    lastDomRun = Date.now();
    var cap = hasCaptcha();
    if (cap !== lastCaptchaState) {
      lastCaptchaState = cap;
      sendMsg({ type: 'qh-captcha', active: cap, url: location.href });
      if (cap) {
        clearRetry();
        return;
      }
      sendReadyWithAck();
    } else if (!readyAcked && !cap) {
      sendReadyWithAck();
    }

    if (!clicked) {
      if (isAuthPage() || (Date.now() - waitStart) > MAX_WAIT) {
        maybeStopObserver();
        return;
      }
      tryClickIfReady();
    }
    maybeStopObserver();
  }

  function onDomMutation() {
    if ((Date.now() - lastDomRun) < 400) { return; }
    runDomCheck();
  }

  // При возврате из bfcache повторно подтверждаем готовность
  window.addEventListener('pageshow', function () {
    readyAcked = false;
    readyRetryIdx = 0;
    sendReadyWithAck();
  });

  // --- старт ---
  var initialCaptcha = hasCaptcha();
  lastCaptchaState = initialCaptcha;
  sendMsg({ type: 'qh-captcha', active: initialCaptcha, url: location.href });
  if (!initialCaptcha) {
    sendReadyWithAck();
  }

  waitStart = Date.now();
  waitTimer = window.setInterval(runDomCheck, 1000);
  if (typeof MutationObserver !== 'undefined') {
    waitObs = new MutationObserver(onDomMutation);
    try {
      waitObs.observe(document.documentElement || document.body, {
        childList: true,
        subtree: true,
        attributes: true
      });
    } catch (e) {}
  }
  if (!isAuthPage()) {
    window.setTimeout(tryClickIfReady, HYDRATION_DELAY_MS);
  }
})();
