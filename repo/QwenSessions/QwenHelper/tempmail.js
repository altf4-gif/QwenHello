'use strict';

// ---------------------------------------------------------------------------
// temporary-mail.net — подбор gmail-адреса в окне «Your Temp Email is Ready»:
//   • пока в поле <input id="selectedEmail"> не появится адрес @gmail.com —
//     жмём <button id="modalChange"> (рандом);
//   • затем жмём «Activate» (.activeBtn), чтобы адрес стал активным ящиком
//     (сайт сам перезагрузит страницу после успешной активации).
// ---------------------------------------------------------------------------

(function () {
  // watchdog: сообщаем фону, что страница загрузилась
  try {
    chrome.runtime.sendMessage({ type: 'qh-ready', url: location.href }, function () { void chrome.runtime.lastError; });
  } catch (e) {}

  var GMAIL_RE       = /@gmail\.com$/i;
  var MAX_CHANGES    = 60;   // максимум нажатий «Change»
  var MAX_STALLS     = 4;    // столько раз адрес не сменился — прекращаем
  var MAX_ACTIVATIONS = 3;   // максимум нажатий «Activate» (защита от зацикливания)
  var KEY_CHANGES    = 'qh_tm_changes';
  var KEY_ACTS       = 'qh_tm_activations';

  function sleep(ms) { return new Promise(function (r) { window.setTimeout(r, ms); }); }

  function storeGet(key, def) {
    try {
      var v = window.sessionStorage.getItem(key);
      return v === null ? def : (parseInt(v, 10) || 0);
    } catch (e) { return def; }
  }

  function storeSet(key, val) {
    try { window.sessionStorage.setItem(key, String(val)); } catch (e) {}
  }

  function byId(id) { return document.getElementById(id); }

  function val(el) {
    return (el && typeof el.value === 'string') ? el.value.trim() : '';
  }

  // Сервер пометил data-show-modal="true" (модалка откроется) или она уже открыта
  function modalOffered() {
    var m = byId('emailActivationModal');
    if (!m) { return false; }
    if (m.getAttribute('data-show-modal') === 'true') { return true; }
    return !!(m.classList && m.classList.contains('show'));
  }

  async function waitFor(fn, timeoutMs, stepMs) {
    var end = Date.now() + timeoutMs;
    while (Date.now() < end) {
      var v = fn();
      if (v) { return v; }
      await sleep(stepMs || 150);
    }
    return null;
  }

  async function main() {
    // Модалка не предусмотрена (почта уже активирована) — ничего не делаем
    var offered = await waitFor(function () { return modalOffered() ? true : null; }, 5000, 150);
    if (!offered) { return; }

    var haveInput = await waitFor(function () {
      return (byId('selectedEmail') && val(byId('selectedEmail'))) ? true : null;
    }, 10000, 150);
    if (!haveInput) { return; }

    // Крутим «Change», пока в поле не появится @gmail.com
    var changes = storeGet(KEY_CHANGES, 0);
    var stalls = 0;
    while (changes < MAX_CHANGES) {
      var cur = val(byId('selectedEmail'));
      if (GMAIL_RE.test(cur)) { break; }

      var changeBtn = byId('modalChange');
      if (!changeBtn) { return; }

      changeBtn.click();
      changes++;
      storeSet(KEY_CHANGES, changes);

      // ждём, пока сайт подставит новый адрес (первый раз — подольше:
      // страница могла ещё не успеть «проснуться»)
      var waitMs = (changes === 1) ? 10000 : 5000;
      var next = await waitFor(function () {
        var v = val(byId('selectedEmail'));
        return (v && v !== cur) ? v : null;
      }, waitMs, 100);

      if (!next) {
        stalls++;
        if (stalls >= MAX_STALLS) { return; }
      } else {
        stalls = 0;
      }
      await sleep(150);
    }

    if (!GMAIL_RE.test(val(byId('selectedEmail')))) { return; }   // gmail так и не появился

    // Этот же адрес уже активен — второй раз не активируем
    if (val(byId('active-mail')) === val(byId('selectedEmail'))) { return; }

    var acts = storeGet(KEY_ACTS, 0);
    if (acts >= MAX_ACTIVATIONS) { return; }

    var activateBtn = document.querySelector('.activeBtn');
    if (!activateBtn) { return; }

    storeSet(KEY_ACTS, acts + 1);
    try { activateBtn.click(); } catch (e) {}   // после успеха сайт перезагрузит страницу
  }

  main().catch(function () {});
})();
