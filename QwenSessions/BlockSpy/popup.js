(function () {
  'use strict';

  var api = chrome;

  var statusEl = document.getElementById('status');
  var countEl = document.getElementById('count');
  var toggleBtn = document.getElementById('toggle');
  var copyBtn = document.getElementById('copyAll');
  var clearBtn = document.getElementById('clear');

  var tabId = null;
  var current = { active: false, capture: false, count: 0 };

  function setStatus(text, isError) {
    statusEl.textContent = text;
    statusEl.className = 'status' + (isError ? ' error' : '');
  }

  function queryTab(cb) {
    api.tabs.query({ active: true, currentWindow: true }, function (tabs) {
      cb(tabs && tabs.length ? tabs[0] : null);
    });
  }

  function send(msg, cb) {
    if (tabId === null) { cb(null, new Error('no tab')); return; }
    api.tabs.sendMessage(tabId, msg, function (resp) {
      var err = api.runtime.lastError;
      if (err) { cb(null, new Error(err.message || 'sendMessage failed')); return; }
      cb(resp || null, null);
    });
  }

  function render(st) {
    current = st;
    countEl.textContent = String(st.count || 0);
    toggleBtn.disabled = false;
    toggleBtn.textContent = st.active ? 'Выключить выбор блоков' : 'Включить выбор блоков';
    toggleBtn.className = 'btn primary' + (st.active ? ' on' : '');
    copyBtn.disabled = !st.count;
    clearBtn.disabled = !st.count;
    if (st.active) {
      setStatus(st.capture ? 'Режим выбора включён: кликайте по блокам.' : 'Режим выбора на паузе.');
    } else {
      setStatus('Режим выбора выключен.');
    }
  }

  function fail(text) {
    setStatus(text, true);
    toggleBtn.disabled = true;
    copyBtn.disabled = true;
    clearBtn.disabled = true;
    toggleBtn.textContent = 'Недоступно на этой странице';
  }

  queryTab(function (tab) {
    if (!tab || !tab.id || tab.id < 0) {
      fail('Нет активной вкладки.');
      return;
    }
    tabId = tab.id;
    send({ cmd: 'state' }, function (st, err) {
      if (err || !st) {
        fail('На этой странице расширение недоступно (служебные страницы браузера, chrome://, about:, файлы). Откройте обычный сайт.');
        return;
      }
      render(st);
    });
  });

  toggleBtn.addEventListener('click', function () {
    send({ cmd: 'toggle' }, function (st, err) {
      if (err || !st) { setStatus('Не удалось переключить режим.', true); return; }
      render(st);
    });
  });

  function copyFromPopup(text, count) {
    function done(ok) {
      if (ok) {
        setStatus('Скопировано блоков: ' + count + '. Вставьте в чат с ИИ.');
        return;
      }
      // последний шанс — пусть скопирует сама страница (панель BlockSpy на странице)
      send({ cmd: 'copyAll' }, function (resp, err) {
        if (err || !resp || !resp.ok) {
          setStatus('Не удалось скопировать. Откройте панель BlockSpy на странице и нажмите 📋.', true);
          return;
        }
        setStatus('Скопировано блоков: ' + count + '. Вставьте в чат с ИИ.');
      });
    }
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(function () { done(true); }, function () { done(false); });
    } else {
      done(false);
    }
  }

  copyBtn.addEventListener('click', function () {
    send({ cmd: 'getReport' }, function (resp, err) {
      if (err || !resp) { setStatus('Не удалось получить список блоков.', true); return; }
      if (!resp.ok || !resp.text) { setStatus('Список блоков пуст.', true); return; }
      copyFromPopup(resp.text, resp.count);
    });
  });

  clearBtn.addEventListener('click', function () {
    send({ cmd: 'clear' }, function (st, err) {
      if (err || !st) { setStatus('Не удалось очистить список.', true); return; }
      render(st);
      setStatus('Список очищен.');
    });
  });
})();
