// QwenHelper — content-скрипт для temporary-mail.net
// 1) Сообщает фону, что страница реально загрузилась (qh-ready с подтверждением ack)
//    и отвечает на активную проверку фона (qh-ping), чтобы watchdog не перезагружал её зря.
// 2) Определяет капчу (Cloudflare Turnstile / reCAPTCHA / hCaptcha) и ставит watchdog на паузу (qh-captcha).
// 3) Сообщает о действиях пользователя (qh-activity), чтобы не мешать во время ввода/капчи.
// 4) Автоматически открывает «Change» (#modalChange), пока не выпадет @gmail.com, затем жмёт «Activate» (.activeBtn).

(function () {
  'use strict';

  if (window.__qhTempMailLoaded) { return; }
  window.__qhTempMailLoaded = true;

  var EMAIL_SEL         = '#selectedEmail';
  var CHANGE_SEL        = '#modalChange';
  var ACTIVATE_SEL      = '.activeBtn';
  var GMAIL_RE          = /@gmail\.com\s*$/i;
  var POLL_MS           = 200;
  var CHANGE_WAIT_FIRST = 10000; // ожидание после первого нажатия Change (через прокси/Censor Tracker бывает небыстро)
  var CHANGE_WAIT_NEXT  = 7000;  // ожидание после последующих нажатий Change
  var MODAL_WAIT_MS     = 10000; // сколько ждём появления окна/кнопки Change
  var MAX_CHANGES       = 40;    // предохранитель от бесконечного цикла
  var MAX_ACTIVATIONS   = 3;     // предохранитель от повторных нажатий Activate
  var ACK_RETRY_DELAYS   = [600, 1500, 3000, 5000];

  var CAPTCHA_URL_RE = /(challenges\.cloudflare\.com|cdn-cgi\/challenge|__cf_chl)/i;
  var CAPTCHA_SELECTORS = [
    '.cf-turnstile',
    '#cf-challenge-running',
    '#challenge-stage',
    '#challenge-running',
    'iframe[src*="challenges.cloudflare.com"]',
    'iframe[src*="recaptcha"]',
    'iframe[src*="hcaptcha"]',
    'iframe[src*="captcha"]',
    '[id*="turnstile"]'
  ];
  var CAPTCHA_PHRASES = [
    'verify you are human',
    'just a moment',
    'checking your browser',
    'attention required',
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
    'err_connection_',
    'err_timed_out'
  ];

  function sleep(ms) {
    return new Promise(function (resolve) { window.setTimeout(resolve, ms); });
  }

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
      if (document.body && document.body.innerText && document.body.innerText.length < 5000) {
        sample += document.body.innerText;
      }
      var low = sample.toLowerCase();
      for (var k = 0; k < CAPTCHA_PHRASES.length; k++) {
        if (low.indexOf(CAPTCHA_PHRASES[k]) !== -1) { return true; }
      }
    } catch (e) {}
    return false;
  }

  function isModalOpen() {
    var input = document.querySelector(EMAIL_SEL);
    return !!(input && isVisible(input));
  }

  function modalOffered() {
    return isModalOpen() || !!document.querySelector(CHANGE_SEL);
  }

  function isPageReady() {
    try {
      if (document.readyState === 'loading') { return false; }
      if (hasCaptcha()) { return false; }
      if (document.querySelector(EMAIL_SEL) || document.querySelector(CHANGE_SEL)) {
        return true;
      }
      var bodyText = (document.body && document.body.innerText) ? document.body.innerText.trim() : '';
      if (bodyText.length < 30) { return false; }
      if (bodyText.length < 1500) {
        var low = ((document.title || '') + '\n' + bodyText).toLowerCase();
        for (var k = 0; k < ERROR_PHRASES.length; k++) {
          if (low.indexOf(ERROR_PHRASES[k]) !== -1) { return false; }
        }
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  // --- надёжная отправка готовности с подтверждением (ack) ---
  var readyAcked = false;
  var readyRetryIdx = 0;
  var readyRetryTimer = null;
  var lastCaptchaState = null;
  var finished = false;

  function clearReadyRetry() {
    if (readyRetryTimer !== null) {
      clearTimeout(readyRetryTimer);
      readyRetryTimer = null;
    }
  }

  function sendReadyOnce() {
    if (readyAcked || hasCaptcha() || !isPageReady()) { return; }
    clearReadyRetry();
    sendMsg({ type: 'qh-ready', url: location.href }, function (acked) {
      if (acked) {
        readyAcked = true;
        clearReadyRetry();
        return;
      }
      if (readyRetryIdx < ACK_RETRY_DELAYS.length) {
        var delay = ACK_RETRY_DELAYS[readyRetryIdx++];
        readyRetryTimer = window.setTimeout(sendReadyOnce, delay);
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

  // --- постоянное наблюдение за капчей (не трогаем watchdog, пока видна капча) ---
  function syncCaptchaState() {
    var cap = hasCaptcha();
    if (cap !== lastCaptchaState) {
      lastCaptchaState = cap;
      sendMsg({ type: 'qh-captcha', active: cap, url: location.href });
      if (!cap) {
        sendReadyOnce();
      }
    }
  }

  var initialCaptcha = hasCaptcha();
  lastCaptchaState = initialCaptcha;
  sendMsg({ type: 'qh-captcha', active: initialCaptcha, url: location.href });
  if (!initialCaptcha) {
    sendReadyOnce();
  }

  window.addEventListener('pageshow', function () {
    readyAcked = false;
    readyRetryIdx = 0;
    sendReadyOnce();
  });

  if (typeof MutationObserver !== 'undefined') {
    try {
      var capObs = new MutationObserver(syncCaptchaState);
      capObs.observe(document.documentElement || document.body, {
        childList: true,
        subtree: true,
        attributes: true
      });
      // Когда автоматика полностью завершилась, через 2 минуты отключаем наблюдатель
      window.setTimeout(function () {
        if (finished) { try { capObs.disconnect(); } catch (e) {} }
      }, 120000);
    } catch (e) {}
  }
  window.setInterval(function () {
    if (!finished) { syncCaptchaState(); }
  }, 1000);

  // Ждём указанное число мс, не засчитывая время, пока на экране капча
  async function waitForCaptchaClear() {
    while (hasCaptcha()) {
      syncCaptchaState();
      await sleep(500);
    }
  }

  async function waitWithCaptchaPause(ms) {
    var remaining = ms;
    while (remaining > 0) {
      await waitForCaptchaClear();
      var step = remaining > POLL_MS ? POLL_MS : remaining;
      await sleep(step);
      remaining -= step;
    }
  }

  async function waitFor(fn, timeoutMs) {
    var deadline = Date.now() + timeoutMs;
    while (true) {
      await waitForCaptchaClear();
      var res = fn();
      if (res) { return res; }
      if (Date.now() >= deadline) { return null; }
      await sleep(POLL_MS);
    }
  }

  async function main() {
    await waitForCaptchaClear();
    await waitFor(isPageReady, 10000);
    sendReadyOnce();

    var changeBtn = document.querySelector(CHANGE_SEL);
    var emailEl   = document.querySelector(EMAIL_SEL);

    // 1) Ждём появления кнопки Change или поля с адресом
    if (!changeBtn && !emailEl) {
      await waitFor(modalOffered, MODAL_WAIT_MS);
      changeBtn = document.querySelector(CHANGE_SEL);
      emailEl   = document.querySelector(EMAIL_SEL);
    }

    // 2) Если поле уже видно, но адрес ещё подгружается — подождём
    if (emailEl && !(emailEl.value || '').trim()) {
      await waitFor(function () {
        var el = document.querySelector(EMAIL_SEL);
        return el && (el.value || '').trim();
      }, 10000);
    }

    // 3) Если адрес не @gmail.com — открываем Change и жмём кнопку смены, пока не выпадет @gmail.com
    var currentEmail = emailEl ? (emailEl.value || '').trim() : '';
    if (!GMAIL_RE.test(currentEmail)) {
      if (!isModalOpen() && changeBtn) {
        try { changeBtn.click(); } catch (e) {}
        await waitFor(isModalOpen, 4000);
      }

      for (var attempt = 0; attempt < MAX_CHANGES; attempt++) {
        await waitForCaptchaClear();

        var input = document.querySelector(EMAIL_SEL);
        var cur   = input ? (input.value || '').trim() : '';
        if (GMAIL_RE.test(cur)) { break; }

        var btn = document.querySelector(CHANGE_SEL);
        if (!btn) { break; }

        try { btn.click(); } catch (e) {}
        var waitMs = attempt === 0 ? CHANGE_WAIT_FIRST : CHANGE_WAIT_NEXT;
        var gotGmail = await waitFor(function () {
          var el = document.querySelector(EMAIL_SEL);
          return el && GMAIL_RE.test((el.value || '').trim());
        }, waitMs);
        if (gotGmail) { break; }
      }
    }

    // 4) Жмём «Activate» (если она ещё не нажата)
    await waitWithCaptchaPause(1000);
    for (var act = 0; act < MAX_ACTIVATIONS; act++) {
      await waitForCaptchaClear();
      var actBtn = document.querySelector(ACTIVATE_SEL);
      if (!actBtn) { break; }
      try { actBtn.click(); } catch (e) {}
      await waitWithCaptchaPause(1500);
      if (!document.querySelector(ACTIVATE_SEL)) { break; }
    }

    finished = true;
  }

  main();
})();
