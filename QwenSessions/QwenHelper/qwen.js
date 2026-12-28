// QwenHelper — content-скрипт для https://chat.qwen.ai/
// 1) Сообщает фону, что страница загрузилась (qh-ready), чтобы watchdog не открывал лишние вкладки.
// 2) Определяет капчу / Access Verification и просит фон поставить повторы на паузу (qh-captcha).
// 3) Сообщает о действиях пользователя (qh-activity), чтобы не мешать во время ввода/капчи.
// 4) Автоматически жмёт «Зарегистрироваться» (Sign up) в правом верхнем углу, если открыта главная.

(function () {
  'use strict';

  if (window.__qhQwenLoaded) { return; }
  window.__qhQwenLoaded = true;

  var BUTTON_SEL         = 'button.header-right-auth-button';
  var SIGNUP_WORDS       = ['зарегистрироваться', 'sign up', 'signup', '注册', '登録'];
  var HYDRATION_DELAY_MS = 1200;  // даём React подключить обработчики к SSR-кнопке
  var CLICK_RETRY_MS     = 5000;  // пауза перед повторным кликом, если SPA не перешла на /auth
  var MAX_CLICK_RETRIES  = 3;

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
  var DIALOG_SEL = '[role="dialog"], .ant-modal-wrap, .mms-popup__auth, [class*="auth-modal"]';

  function sendMsg(payload) {
    try {
      if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.sendMessage) {
        chrome.runtime.sendMessage(payload, function () { void chrome.runtime.lastError; });
      }
    } catch (e) {}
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

  function hasCaptcha() {
    try {
      if (CAPTCHA_URL_RE.test(location.href)) { return true; }

      for (var i = 0; i < CAPTCHA_SELECTORS.length; i++) {
        var nodes = document.querySelectorAll(CAPTCHA_SELECTORS[i]);
        for (var j = 0; j < nodes.length; j++) {
          if (isVisible(nodes[j])) { return true; }
        }
      }

      var sample = (document.title || '') + '\n';
      if (document.body && document.body.innerText && document.body.innerText.length < 4000) {
        sample += document.body.innerText;
      }
      var low = sample.toLowerCase();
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

  // --- синхронизация готовности и капчи с фоном ---
  var readySent = false;
  var lastCaptchaState = null;

  function sendReadyOnce() {
    if (readySent) { return; }
    readySent = true;
    sendMsg({ type: 'qh-ready', url: location.href });
  }

  // --- автоклик по кнопке «Зарегистрироваться» ---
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
    stopButtonWait();
    try { btn.click(); } catch (e) {}
    if (retryLeft > 0) { scheduleRetryCheck(); }
  }

  // --- ожидание появления кнопки + отслеживание капчи ---
  var waitTimer  = null;
  var waitObs    = null;
  var waitStart  = Date.now();
  var MAX_WAIT   = 25000;

  function stopButtonWait() {
    if (waitTimer !== null) {
      clearInterval(waitTimer);
      waitTimer = null;
    }
    if (waitObs !== null) {
      try { waitObs.disconnect(); } catch (e) {}
      waitObs = null;
    }
  }

  function tryClickIfReady() {
    if (clicked) { return; }
    if (!canAutoClick()) { return; }
    var btn = findSignupButton();
    if (!btn) { return; }
    if ((Date.now() - waitStart) < HYDRATION_DELAY_MS) { return; }
    clickButton(btn);
  }

  function onDomCheck() {
    var cap = hasCaptcha();
    if (cap !== lastCaptchaState) {
      lastCaptchaState = cap;
      sendMsg({ type: 'qh-captcha', active: cap, url: location.href });
      if (cap) {
        clearRetry();
        return;
      }
      sendReadyOnce();
    }

    if (!clicked) {
      if (isAuthPage() || (Date.now() - waitStart) > MAX_WAIT) {
        stopButtonWait();
        return;
      }
      tryClickIfReady();
    }
  }

  // --- старт ---
  var initialCaptcha = hasCaptcha();
  lastCaptchaState = initialCaptcha;
  sendMsg({ type: 'qh-captcha', active: initialCaptcha, url: location.href });
  if (!initialCaptcha) {
    sendReadyOnce();
  }

  waitStart = Date.now();
  waitTimer = window.setInterval(onDomCheck, 1000);
  if (typeof MutationObserver !== 'undefined') {
    waitObs = new MutationObserver(onDomCheck);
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
