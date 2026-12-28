'use strict';

// ---------------------------------------------------------------------------
// chat.qwen.ai — сразу жмём кнопку «Зарегистрироваться» в шапке:
//   <button type="button" class="... header-right-auth-button">
//     <span class="qwen-chat-v2-btn-content">Зарегистрироваться</span>
//   </button>
// ---------------------------------------------------------------------------

(function () {
  // watchdog: сообщаем фону, что страница загрузилась
  try {
    chrome.runtime.sendMessage({ type: 'qh-ready', url: location.href }, function () { void chrome.runtime.lastError; });
  } catch (e) {}

  var BUTTON_SEL = 'button.header-right-auth-button';
  var SIGNUP_WORDS = ['зарегистрироваться', 'sign up', 'signup', '注册', '登録'];

  var clicked = false;
  var retryLeft = 3;
  var lastPath = '';
  var observer = null;
  var pollTimer = null;

  function textOf(el) {
    return String((el && el.textContent) || '').replace(/\s+/g, ' ').trim().toLowerCase();
  }

  function isSignupButton(el) {
    if (!el || el.tagName !== 'BUTTON' || !el.classList) { return false; }
    if (!el.classList.contains('header-right-auth-button')) { return false; }
    var t = textOf(el);
    for (var i = 0; i < SIGNUP_WORDS.length; i++) {
      if (t.indexOf(SIGNUP_WORDS[i]) >= 0) { return true; }
    }
    return false;
  }

  function isVisible(el) {
    if (!el) { return false; }
    if (!el.getClientRects || el.getClientRects().length === 0) { return false; }
    var st = window.getComputedStyle(el);
    if (!st) { return true; }
    return st.display !== 'none' && st.visibility !== 'hidden';
  }

  function findSignupButton() {
    var list = document.querySelectorAll(BUTTON_SEL);
    for (var i = 0; i < list.length; i++) {
      var el = list[i];
      if (isSignupButton(el) && isVisible(el) && !el.disabled) { return el; }
    }
    return null;
  }

  function stopWaiting() {
    if (pollTimer) { window.clearInterval(pollTimer); pollTimer = null; }
    if (observer) { try { observer.disconnect(); } catch (e) {} observer = null; }
  }

  // После клика проверяем, что SPA действительно ушла на страницу регистрации.
  // Если кнопка осталась и адрес не изменился (приложение ещё не «проснулось») — жмём ещё раз.
  function checkAfterClick() {
    if ((location.pathname + location.search) !== lastPath) { return; }
    var btn = findSignupButton();
    if (!btn) { return; }
    if (retryLeft <= 0) { return; }
    retryLeft--;
    try { btn.click(); } catch (e) {}
    window.setTimeout(checkAfterClick, 2000);
  }

  function clickButton(btn) {
    clicked = true;
    lastPath = location.pathname + location.search;
    stopWaiting();
    try { btn.click(); } catch (e) {}
    window.setTimeout(checkAfterClick, 2000);
  }

  function tick() {
    if (clicked) { return; }
    var btn = findSignupButton();
    if (btn) { clickButton(btn); }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', tick, { once: true });
  }
  tick();

  // ждём кнопку: наблюдатель за DOM + редкий опрос (на случай перерисовки SPA)
  try {
    observer = new MutationObserver(function () { if (!clicked) { tick(); } });
    observer.observe(document.documentElement, { childList: true, subtree: true });
  } catch (e) {}

  var polls = 0;
  pollTimer = window.setInterval(function () {
    polls++;
    if (!clicked) { tick(); }
    if (clicked || polls > 240) { stopWaiting(); }   // 240 * 250 мс = 60 секунд
  }, 250);
})();
