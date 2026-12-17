/*
 * RAVE launcher 2: the script of its pages (plain JavaScript, no library).
 *
 * - The sidebar toggle (body.sidebar-collapsed; on a narrow window
 *   body.sidebar-open) and the theme toggle (body.dark-mode, and
 *   data-bs-theme="dark" on <html>), both kept in localStorage.
 * - /state/ every 3 s while the page is visible: the status bar, the
 *   Terminal button's badge, the toasts, the terminal panel's list of logs,
 *   and on Apps the two tables. A table is drawn again only when its HTML
 *   changed and no "Delete?" in it waits for its second click.
 * - Toasts: Done, Note, Warning or Error. An Error stays until it is closed;
 *   the others go after 6 s. The id of the last toast is kept in
 *   sessionStorage for a minute, so the tab's next page goes on from it.
 * - Buttons with data-launcher-action: Stop, Delete, Open folder and Restart
 *   POST with the X-CSRFToken header; New session and Start open the start
 *   dialog; Show log opens the terminal panel on that log. A button with
 *   aria-disabled="true" does nothing. With data-launcher-confirm, the first
 *   click shows that text in place of the button's label, and a second click
 *   within 4 s does it.
 * - The start dialog (<dialog id="launcher_start">): filled from the button's
 *   data; Start POSTs it; an error shows in it and keeps it open.
 * - The terminal panel: open or closed (kept in localStorage). While open, it
 *   reads its log from /logs/<kind>/<id>/ every 1 s from its offset, follows
 *   the bottom (unless scrolled up), and keeps at most 2,000,000 characters.
 * - The Profile page: the menu at the top right opens another profile (after
 *   asking, when fields changed) or, with [new profile], the import dialog.
 *   Validate and Validate & Save post the changed fields (field:<name>);
 *   Revert puts back the values the page was loaded with; Save As opens its
 *   dialog. A save, a copy or an import that worked opens the saved profile;
 *   problems show under the fields, or in the dialog. Leaving with changed
 *   fields asks first.
 * - A response that is the login page (the sign-in ended) reloads the page.
 */
(function () {
  'use strict';

  var URLS = {
    state: '/state/',
    start: '/apps/start/',
    stop: '/apps/stop/',
    'delete': '/apps/delete/',
    reveal: '/apps/reveal/',
    restart: '/settings/restart/',
    logs: '/logs/',
    profile: '/profile/',
    profileCheck: '/profile/check/',
    profileSave: '/profile/save/',
    profileSaveAs: '/profile/save-as/',
    profileImport: '/profile/import/'
  };
  var STATE_MS = 3000;
  var SOON_MS = 1000;
  var LOG_MS = 1000;
  var CONFIRM_MS = 4000;
  var TOAST_MS = 6000;
  var TOASTS_SHOWN = 8;
  var AFTER_MS = 60000;
  var MAX_CHARS = 2000000;
  var NARROW_PX = 992;
  var NO_ANSWER = 'The launcher does not answer.';
  var TITLES = { success: 'Done', info: 'Note', warning: 'Warning', danger: 'Error' };
  var AGE_TITLES = {
    green: 'RAVE was updated less than 91 days ago.',
    yellow: 'RAVE was last updated 91 or more days ago.',
    red: 'RAVE was last updated 182 or more days ago.'
  };
  var KEYS = {
    sidebar: 'launcher2.sidebar',
    theme: 'launcher2.theme',
    terminal: 'launcher2.terminal',
    log: 'launcher2.terminal.log',
    after: 'launcher2.toast_after'
  };

  function logError(error) {
    if (window.console && window.console.error) {
      window.console.error(error);
    }
  }

  // ---- storage (a private window may refuse it) ----------------------------

  function load(storage, key) {
    try {
      return window[storage].getItem(key);
    } catch (e) {
      return null;
    }
  }

  function save(storage, key, value) {
    try {
      window[storage].setItem(key, value);
    } catch (e) {
      // not kept: the page works without it
    }
  }

  // ---- requests -------------------------------------------------------------

  function csrfToken() {
    var meta = document.querySelector('meta[name="csrf-token"]');
    return meta ? meta.getAttribute('content') || '' : '';
  }

  function statusText(status) {
    return 'The launcher answered with status ' + status + '.';
  }

  // The login page: where the launcher sends a request whose sign-in ended
  function isLoginPage(response) {
    var login = document.body.getAttribute('data-launcher-login');
    if (!login || !response.url) {
      return false;
    }
    try {
      return new URL(response.url, window.location.href).pathname === login;
    } catch (e) {
      return false;
    }
  }

  // Resolves to {ok, status, data}, `data` the JSON answer ({error} when it
  // is not JSON); rejects when the launcher does not answer. The login page
  // reloads this page instead, and never resolves. `fields` is an object, or
  // a FormData for a file.
  function request(method, url, fields) {
    var options = {
      method: method,
      credentials: 'same-origin',
      cache: 'no-store',
      headers: { Accept: 'application/json' }
    };
    if (method === 'POST') {
      options.headers['X-CSRFToken'] = csrfToken();
      options.body = fields instanceof FormData ? fields : new URLSearchParams(fields || {});
    }
    return fetch(url, options).then(function (response) {
      if (isLoginPage(response)) {
        window.location.reload();
        return new Promise(function () {});
      }
      var refused = { ok: false, status: response.status, data: { error: statusText(response.status) } };
      var type = response.headers.get('Content-Type') || '';
      if (type.indexOf('application/json') !== 0) {
        return refused;
      }
      return response.json().then(function (data) {
        if (!data || typeof data !== 'object') {
          return refused;
        }
        return { ok: response.ok, status: response.status, data: data };
      }, function () {
        return refused;
      });
    });
  }

  // ---- toasts ---------------------------------------------------------------

  function removeNode(node) {
    if (node && node.parentNode) {
      node.parentNode.removeChild(node);
    }
  }

  function showToast(level, text) {
    var box = document.getElementById('launcher_toasts');
    if (!box || !text) {
      return;
    }
    if (!Object.prototype.hasOwnProperty.call(TITLES, level)) {
      level = 'info';
    }
    var toast = document.createElement('div');
    toast.className = 'toast show text-bg-' + level;
    toast.setAttribute('role', level === 'danger' ? 'alert' : 'status');
    var head = document.createElement('div');
    head.className = 'toast-header';
    var title = document.createElement('strong');
    title.className = 'me-auto';
    title.textContent = TITLES[level];
    var close = document.createElement('button');
    close.type = 'button';
    close.className = 'btn-close';
    close.setAttribute('aria-label', 'Close');
    close.addEventListener('click', function () {
      removeNode(toast);
    });
    head.appendChild(title);
    head.appendChild(close);
    var body = document.createElement('div');
    body.className = 'toast-body';
    body.textContent = String(text);
    toast.appendChild(head);
    toast.appendChild(body);
    box.appendChild(toast);
    while (box.childElementCount > TOASTS_SHOWN) {
      box.removeChild(box.firstElementChild);
    }
    if (level !== 'danger') {
      setTimeout(function () {
        removeNode(toast);
      }, TOAST_MS);
    }
  }

  // ---- the status bar and the Terminal button's badge ---------------------

  var itemsDrawn = '';

  function plural(n, word) {
    return n + ' ' + word + (n === 1 ? '' : 's');
  }

  function showPollError(text) {
    var error = document.getElementById('launcher_poll_error');
    if (error && error.textContent !== text) {
      error.textContent = text;
      error.title = text;
    }
  }

  function showStatusbar(bar) {
    var items = document.querySelector('#launcher_statusbar .launcher-status-items');
    var signature = JSON.stringify([bar.items, bar.age]);
    if (items && Array.isArray(bar.items) && signature !== itemsDrawn) {
      itemsDrawn = signature;
      items.textContent = '';
      bar.items.forEach(function (text) {
        var item = document.createElement('span');
        item.className = 'launcher-status-item';
        item.textContent = String(text);
        if (AGE_TITLES[bar.age] && String(text).indexOf('RAVE ') === 0) {
          var dot = document.createElement('span');
          dot.className = 'launcher-age-dot launcher-age-' + bar.age;
          dot.title = AGE_TITLES[bar.age];
          item.appendChild(dot);
        }
        items.appendChild(item);
      });
    }
    showPollError(bar.error ? String(bar.error) : '');
    var sessions = Number(bar.sessions_running) || 0;
    var jobs = Number(bar.jobs_running) || 0;
    var running = document.getElementById('launcher_sessions_running');
    if (running) {
      running.textContent = plural(sessions, 'session') + ' running';
    }
    var count = document.getElementById('launcher_terminal_count');
    if (count) {
      count.textContent = String(sessions + jobs);
      count.title = plural(sessions, 'session') + ' and ' + plural(jobs, 'other job') + ' running';
    }
  }

  // ---- the tables (Apps) ------------------------------------------------------

  var tablesDrawn = {};

  function showTable(id, html) {
    var box = document.getElementById(id);
    if (!box || typeof html !== 'string' || tablesDrawn[id] === html) {
      return;
    }
    // A "Delete?" that waits for its second click: drawn at a later poll
    if (box.querySelector('.launcher-confirming')) {
      return;
    }
    box.innerHTML = html;
    tablesDrawn[id] = html;
    if (id === 'launcher_jobs') {
      var card = document.getElementById('launcher_jobs_card');
      if (card) {
        card.hidden = !html.trim();
      }
    }
  }

  // ---- /state/ ----------------------------------------------------------------

  var stateTimer = null;
  var stateBusy = false;
  var toastAfter = null;

  // The tab's last toast id, when its last /state/ was less than a minute ago
  function loadAfter() {
    var parts = (load('sessionStorage', KEYS.after) || '').split(':');
    var id = parseInt(parts[0], 10);
    var time = parseInt(parts[1], 10);
    if (isNaN(id) || id < 0 || isNaN(time) || Date.now() - time > AFTER_MS) {
      return null;
    }
    return id;
  }

  function scheduleState(delay) {
    if (stateTimer !== null) {
      clearTimeout(stateTimer);
    }
    stateTimer = setTimeout(pollState, delay);
  }

  // After an action: its toast comes sooner
  function pollSoon() {
    if (!stateBusy) {
      scheduleState(SOON_MS);
    }
  }

  function applyState(data) {
    if (Array.isArray(data.toasts)) {
      data.toasts.forEach(function (toast) {
        showToast(toast.level, toast.text);
      });
    }
    if (typeof data.toast_after === 'number') {
      toastAfter = data.toast_after;
      save('sessionStorage', KEYS.after, toastAfter + ':' + Date.now());
    }
    if (data.statusbar && typeof data.statusbar === 'object') {
      showStatusbar(data.statusbar);
    }
    if (Array.isArray(data.logs)) {
      showLogList(data.logs);
    }
    showTable('launcher_sessions', data.sessions_html);
    showTable('launcher_jobs', data.jobs_html);
  }

  function pollState() {
    stateTimer = null;
    if (stateBusy || document.visibilityState !== 'visible') {
      return;
    }
    stateBusy = true;
    var query = [];
    if (toastAfter !== null) {
      query.push('after=' + toastAfter);
    }
    if (document.getElementById('launcher_sessions')) {
      query.push('tables=1');
    }
    request('GET', URLS.state + (query.length ? '?' + query.join('&') : '')).then(function (answer) {
      if (answer.ok) {
        applyState(answer.data);
      } else {
        showPollError(answer.data.error || statusText(answer.status));
      }
    }, function () {
      showPollError(NO_ANSWER);
    }).catch(logError).then(function () {
      stateBusy = false;
      scheduleState(STATE_MS);
    });
  }

  // ---- the terminal panel -----------------------------------------------------

  var terminal = null;
  var logs = [];
  var logsDrawn = '';
  var current = null;
  var logTimer = null;
  var logBusy = false;
  var shown = 0;

  function isOpen() {
    return document.body.classList.contains('launcher-terminal-open');
  }

  function keyOf(kind, id) {
    return kind + '/' + id;
  }

  function listed(kind, id) {
    for (var i = 0; i < logs.length; i++) {
      if (logs[i].kind === kind && logs[i].id === id) {
        return logs[i];
      }
    }
    return null;
  }

  function showPath(text) {
    terminal.path.textContent = text;
    terminal.path.title = text;
  }

  function clearOutput() {
    terminal.output.textContent = '';
    shown = 0;
  }

  function scheduleLog(delay) {
    if (logTimer !== null) {
      clearTimeout(logTimer);
    }
    logTimer = setTimeout(pollLog, delay);
  }

  // Shows the log of a job or a session: `file` is the one /state/ names (a
  // job's start_log until it has a log), else log
  function choose(kind, id) {
    var entry = listed(kind, id);
    current = { kind: kind, id: id, file: entry && entry.file ? entry.file : 'log', offset: 0, gone: false };
    save('localStorage', KEYS.log, keyOf(kind, id));
    clearOutput();
    showPath('');
    terminal.select.value = keyOf(kind, id);
    scheduleLog(0);
  }

  // The log chosen last time when it is listed, else the newest one
  function chooseDefault() {
    var stored = load('localStorage', KEYS.log) || '';
    var cut = stored.indexOf('/');
    if (cut > 0 && listed(stored.slice(0, cut), stored.slice(cut + 1))) {
      choose(stored.slice(0, cut), stored.slice(cut + 1));
    } else if (logs.length) {
      choose(logs[0].kind, logs[0].id);
    }
  }

  function setOpen(open) {
    if (!terminal) {
      return;
    }
    document.body.classList.toggle('launcher-terminal-open', open);
    terminal.panel.setAttribute('aria-hidden', open ? 'false' : 'true');
    terminal.toggle.setAttribute('aria-expanded', open ? 'true' : 'false');
    save('localStorage', KEYS.terminal, open ? 'open' : 'closed');
    if (open) {
      if (!current) {
        chooseDefault();
      }
      scheduleLog(0);
    }
  }

  function showLog(kind, id) {
    if (!terminal || !id) {
      return;
    }
    choose(kind, id);
    setOpen(true);
  }

  function showLogList(list) {
    if (!terminal) {
      return;
    }
    logs = list.filter(function (entry) {
      return entry && typeof entry.kind === 'string' && typeof entry.id === 'string';
    });
    var signature = JSON.stringify(logs);
    if (signature !== logsDrawn) {
      logsDrawn = signature;
      var select = terminal.select;
      select.textContent = '';
      logs.forEach(function (entry) {
        var option = document.createElement('option');
        option.value = keyOf(entry.kind, entry.id);
        option.textContent = entry.label || entry.id;
        select.appendChild(option);
      });
      select.value = current ? keyOf(current.kind, current.id) : '';
    }
    if (current) {
      var entry = listed(current.kind, current.id);
      // A job's log, once it has one, in place of its start log
      if (entry && entry.file && entry.file !== current.file) {
        current.file = entry.file;
        current.offset = 0;
        current.gone = false;
        clearOutput();
        scheduleLog(0);
      }
    } else if (isOpen()) {
      chooseDefault();
    }
  }

  function atBottom(output) {
    return output.scrollHeight - output.scrollTop - output.clientHeight < 8;
  }

  function appendLog(data) {
    var output = terminal.output;
    var follow = atBottom(output);
    if (data.reset) {
      clearOutput();
    }
    var text = typeof data.text === 'string' ? data.text : '';
    if (text) {
      output.appendChild(document.createTextNode(text));
      shown += text.length;
      if (shown > MAX_CHARS) {
        output.textContent = output.textContent.slice(-MAX_CHARS / 2);
        shown = output.textContent.length;
      }
    }
    showPath(typeof data.path === 'string' ? data.path : '');
    if (follow) {
      output.scrollTop = output.scrollHeight;
    }
  }

  function pollLog() {
    logTimer = null;
    if (logBusy || !terminal || !current || current.gone || !isOpen() ||
        document.visibilityState !== 'visible') {
      return;
    }
    logBusy = true;
    var reading = current;
    var file = reading.file;
    var url = URLS.logs + encodeURIComponent(reading.kind) + '/' + encodeURIComponent(reading.id) +
      '/?file=' + encodeURIComponent(file) + '&offset=' + reading.offset;
    request('GET', url).then(function (answer) {
      // Another log, or another file of it, was chosen meanwhile
      if (reading !== current || file !== reading.file) {
        return;
      }
      if (!answer.ok) {
        showPath(answer.data.error || statusText(answer.status));
        // Gone (deleted) or refused: not read again until chosen again
        if (answer.status === 400 || answer.status === 404) {
          reading.gone = true;
        }
        return;
      }
      appendLog(answer.data);
      if (typeof answer.data.offset === 'number') {
        reading.offset = answer.data.offset;
      }
    }, function () {
      // The launcher does not answer: the next read tries again
    }).catch(logError).then(function () {
      logBusy = false;
      scheduleLog(LOG_MS);
    });
  }

  function copyByCommand(text) {
    var area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.position = 'fixed';
    area.style.opacity = '0';
    document.body.appendChild(area);
    area.select();
    try {
      document.execCommand('copy');
    } catch (e) {
      // not copied: nothing else to try
    }
    document.body.removeChild(area);
  }

  // The clipboard API needs https or localhost; plain http elsewhere uses
  // the older copy command
  function copyOutput() {
    var text = terminal.output.textContent;
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).catch(function () {
        copyByCommand(text);
      });
      return;
    }
    copyByCommand(text);
  }

  function initTerminal() {
    var panel = document.getElementById('launcher_terminal');
    var toggle = document.getElementById('launcher_terminal_toggle');
    var output = document.getElementById('launcher_terminal_output');
    if (!panel || !toggle || !output) {
      return;
    }
    terminal = {
      panel: panel,
      toggle: toggle,
      output: output,
      select: panel.querySelector('.launcher-terminal-select'),
      path: panel.querySelector('.launcher-terminal-path')
    };
    toggle.addEventListener('click', function () {
      setOpen(!isOpen());
    });
    panel.querySelector('.launcher-terminal-close').addEventListener('click', function () {
      setOpen(false);
    });
    terminal.select.addEventListener('change', function () {
      var value = terminal.select.value;
      var cut = value.indexOf('/');
      if (cut > 0) {
        choose(value.slice(0, cut), value.slice(cut + 1));
      }
    });
    panel.querySelector('.launcher-terminal-copy').addEventListener('click', copyOutput);
    if (load('localStorage', KEYS.terminal) === 'open') {
      setOpen(true);
    }
  }

  // ---- dialogs ----------------------------------------------------------------

  function closeDialog(dialog) {
    if (typeof dialog.close === 'function') {
      dialog.close();
    } else {
      dialog.removeAttribute('open');
    }
  }

  function openDialog(dialog) {
    if (typeof dialog.showModal === 'function') {
      if (!dialog.open) {
        dialog.showModal();
      }
    } else {
      dialog.setAttribute('open', '');
    }
  }

  // The error box of a dialog: empty hides it
  function setDialogError(dialog, text) {
    var box = dialog ? dialog.querySelector('.launcher-dialog-error') : null;
    if (box) {
      box.textContent = text;
      box.hidden = !text;
    }
  }

  // ---- the start dialog -------------------------------------------------------

  function showDialogError(text) {
    setDialogError(document.getElementById('launcher_start'), text);
  }

  function selectValue(select, wanted) {
    var index = 0;
    for (var i = 0; i < select.options.length; i++) {
      if (select.options[i].value === wanted) {
        index = i;
        break;
      }
    }
    select.selectedIndex = select.options.length ? index : -1;
  }

  // New session (`session` empty) or Start of a session: its profile as text,
  // and its last host and port first
  function openStart(button, session) {
    var dialog = document.getElementById('launcher_start');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    var restart = session !== '';
    form.elements.namedItem('session').value = session;
    dialog.querySelector('.launcher-dialog-title').textContent =
      restart ? 'Start ' + session : 'New RAVE session';
    var parts = dialog.querySelectorAll('[data-launcher-new]');
    for (var i = 0; i < parts.length; i++) {
      parts[i].hidden = restart;
    }
    var own = dialog.querySelector('[data-launcher-restart]');
    if (own) {
      own.hidden = !restart;
      own.textContent = restart ? button.getAttribute('data-launcher-profile') || '' : '';
    }
    var profile = form.elements.namedItem('profile');
    if (profile) {
      profile.disabled = restart;
    }
    var host = form.elements.namedItem('host');
    if (host && host.options) {
      selectValue(host, restart ? button.getAttribute('data-launcher-host') || '' : '');
    }
    form.elements.namedItem('port').value = restart ? button.getAttribute('data-launcher-port') || '' : '';
    showDialogError('');
    openDialog(dialog);
  }

  function initDialog() {
    var dialog = document.getElementById('launcher_start');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    form.addEventListener('submit', function (evt) {
      evt.preventDefault();
      var fields = {
        session: form.elements.namedItem('session').value,
        port: form.elements.namedItem('port').value.trim()
      };
      var profile = form.elements.namedItem('profile');
      if (profile && !profile.disabled) {
        fields.profile = profile.value;
      }
      var host = form.elements.namedItem('host');
      if (host) {
        fields.host = host.value;
      }
      var submit = form.querySelector('button[type="submit"]');
      submit.disabled = true;
      showDialogError('');
      request('POST', URLS.start, fields).then(function (answer) {
        if (answer.ok) {
          closeDialog(dialog);
          showToast('info', answer.data.text);
          pollSoon();
        } else {
          showDialogError(answer.data.error || statusText(answer.status));
        }
      }, function () {
        showDialogError(NO_ANSWER);
      }).catch(logError).then(function () {
        submit.disabled = false;
      });
    });
  }

  // ---- buttons ----------------------------------------------------------------

  var waiting = new WeakMap();

  function restoreLabel(button, label) {
    waiting['delete'](button);
    button.classList.remove('launcher-confirming');
    button.innerHTML = label;
  }

  // True when the button may act: it asks nothing, or this is the second
  // click within 4 s. The first click shows its question in place of its
  // label (an icon's markup comes back afterwards).
  function confirmed(button) {
    var question = button.getAttribute('data-launcher-confirm');
    if (!question) {
      return true;
    }
    var pending = waiting.get(button);
    if (pending) {
      clearTimeout(pending.timer);
      restoreLabel(button, pending.label);
      return true;
    }
    var label = button.innerHTML;
    button.classList.add('launcher-confirming');
    button.textContent = question;
    waiting.set(button, {
      label: label,
      timer: setTimeout(function () {
        restoreLabel(button, label);
      }, CONFIRM_MS)
    });
    return false;
  }

  function send(url, fields) {
    request('POST', url, fields).then(function (answer) {
      if (answer.ok) {
        showToast('info', answer.data.text);
        pollSoon();
      } else {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  // A row's buttons name the session, and its job when it has one; the view
  // stops or deletes a session through its job
  function act(button) {
    var action = button.getAttribute('data-launcher-action');
    var job = button.getAttribute('data-launcher-job') || '';
    var session = button.getAttribute('data-launcher-session') || '';
    if (action === 'new') {
      openStart(button, '');
    } else if (action === 'start') {
      openStart(button, session);
    } else if (action === 'browse') {
      var url = button.getAttribute('data-launcher-url');
      if (url) {
        window.open(url, '_blank', 'noopener');
      }
    } else if (action === 'log') {
      showLog(job ? 'job' : 'session', job || session);
    } else if (action === 'stop' || action === 'delete') {
      send(URLS[action], session ? { session: session } : { job: job });
    } else if (action === 'reveal') {
      send(URLS.reveal, { session: session });
    } else if (action === 'restart') {
      send(URLS.restart, {});
    }
  }

  // ---- the Profile page ---------------------------------------------------------

  var LEAVE_TEXT = 'The changes to this profile are not saved. Leave them?';
  var NO_FILE_TEXT = 'Choose a profile file to import.';
  var profile = null;

  // The name a file's name suggests, as `rave profile import` makes it: the
  // base name without ".dcf", what a name cannot hold made "-", starting
  // with a letter or a digit
  function nameFromFile(fileName) {
    var name = String(fileName || '').replace(/\\/g, '/').split('/').pop().trim();
    if (/\.dcf$/i.test(name)) {
      name = name.slice(0, -4);
    }
    return name.replace(/[^A-Za-z0-9._-]+/g, '-').replace(/^[^A-Za-z0-9]+/, '');
  }

  function profileInputs() {
    return profile.form ? profile.form.querySelectorAll('[data-launcher-field]') : [];
  }

  function initialValue(input) {
    return input.getAttribute('data-launcher-initial') || '';
  }

  // The fields whose value is not the page's, as field:<name> keys
  function changedFields() {
    var fields = {};
    var inputs = profileInputs();
    for (var i = 0; i < inputs.length; i++) {
      if (inputs[i].value !== initialValue(inputs[i])) {
        fields['field:' + inputs[i].getAttribute('data-launcher-field')] = inputs[i].value;
      }
    }
    return fields;
  }

  function hasChanges() {
    return Object.keys(changedFields()).length > 0;
  }

  function markChanged() {
    var inputs = profileInputs();
    for (var i = 0; i < inputs.length; i++) {
      inputs[i].classList.toggle('launcher-changed', inputs[i].value !== initialValue(inputs[i]));
    }
  }

  function withPath(fields) {
    fields.path = profile.path;
    return fields;
  }

  function problemsOf(data) {
    return Array.isArray(data.problems) ? data.problems.map(String) : [];
  }

  // The answer under the fields: a line, and the problems as a list; no
  // text hides it
  function showResult(level, text, problems) {
    var box = profile.result;
    if (!box) {
      showToast(level, [text].concat(problems || []).join('\n'));
      return;
    }
    box.textContent = '';
    box.hidden = !text;
    if (!text) {
      return;
    }
    box.className = 'launcher-profile-result alert alert-' + level;
    var line = document.createElement('div');
    line.textContent = String(text);
    box.appendChild(line);
    if (problems && problems.length) {
      var list = document.createElement('ul');
      list.className = 'mb-0';
      problems.forEach(function (problem) {
        var item = document.createElement('li');
        item.textContent = problem;
        list.appendChild(item);
      });
      box.appendChild(list);
    }
  }

  // The page's buttons wait while a request runs: false when one runs
  function setBusy(busy) {
    if (busy && profile.busy) {
      return false;
    }
    profile.busy = busy;
    var buttons = profile.card.querySelectorAll('[data-launcher-profile]');
    for (var i = 0; i < buttons.length; i++) {
      buttons[i].disabled = busy;
    }
    return true;
  }

  function endWork() {
    if (!profile.leaving) {
      setBusy(false);
    }
  }

  // A save, a copy or an import worked: its page (with the message "Saved")
  function openSaved(data) {
    profile.leaving = true;
    window.location.assign(data.redirect || URLS.profile);
  }

  function checkProfile() {
    if (!setBusy(true)) {
      return;
    }
    showResult('', '');
    request('POST', URLS.profileCheck, withPath(changedFields())).then(function (answer) {
      if (!answer.ok) {
        showResult('danger', answer.data.error || statusText(answer.status));
        return;
      }
      var problems = problemsOf(answer.data);
      showResult(problems.length ? 'warning' : 'success', answer.data.text, problems);
    }, function () {
      showResult('danger', NO_ANSWER);
    }).catch(logError).then(endWork);
  }

  // A profile this account cannot write: its button says why, and Save As
  // saves a copy
  function saveProfile(button) {
    if (button.getAttribute('aria-disabled') === 'true') {
      showResult('warning', button.title);
      return;
    }
    if (!setBusy(true)) {
      return;
    }
    showResult('', '');
    request('POST', URLS.profileSave, withPath(changedFields())).then(function (answer) {
      if (!answer.ok) {
        showResult('danger', answer.data.error || statusText(answer.status));
        return;
      }
      if (answer.data.saved === true) {
        openSaved(answer.data);
        return;
      }
      var problems = problemsOf(answer.data);
      showResult(problems.length ? 'warning' : 'info', answer.data.text, problems);
    }, function () {
      showResult('danger', NO_ANSWER);
    }).catch(logError).then(endWork);
  }

  function revertProfile() {
    var inputs = profileInputs();
    for (var i = 0; i < inputs.length; i++) {
      if (inputs[i].tagName === 'SELECT') {
        selectValue(inputs[i], initialValue(inputs[i]));
      } else {
        inputs[i].value = initialValue(inputs[i]);
      }
    }
    markChanged();
    showResult('', '');
  }

  function checkedValue(form, name) {
    var input = form.querySelector('input[name="' + name + '"]:checked');
    return input ? input.value : '';
  }

  // Posts a dialog's fields: saved opens the profile; otherwise the dialog
  // stays open and says why
  function sendDialog(dialog, url, fields) {
    var submit = dialog.querySelector('button[type="submit"]');
    if (submit.disabled) {
      return;
    }
    submit.disabled = true;
    setDialogError(dialog, '');
    request('POST', url, fields).then(function (answer) {
      if (!answer.ok) {
        setDialogError(dialog, answer.data.error || statusText(answer.status));
      } else if (answer.data.saved === true) {
        openSaved(answer.data);
      } else {
        setDialogError(dialog, [answer.data.text].concat(problemsOf(answer.data)).join('\n'));
      }
    }, function () {
      setDialogError(dialog, NO_ANSWER);
    }).catch(logError).then(function () {
      if (!profile.leaving) {
        submit.disabled = false;
      }
    });
  }

  function openProfileDialog(dialog, focus) {
    if (!dialog) {
      return;
    }
    setDialogError(dialog, '');
    openDialog(dialog);
    var input = dialog.querySelector(focus);
    if (input) {
      input.focus();
      if (typeof input.select === 'function' && input.type === 'text') {
        input.select();
      }
    }
  }

  // Save As: the changes on the page go into the copy
  function submitSaveAs(evt) {
    evt.preventDefault();
    var dialog = profile.saveAs;
    var form = dialog.querySelector('form');
    var fields = withPath(changedFields());
    fields.name = form.elements.namedItem('name').value.trim();
    fields.to = checkedValue(form, 'to') || 'user';
    if (form.elements.namedItem('overwrite').checked) {
      fields.overwrite = '1';
    }
    sendDialog(dialog, URLS.profileSaveAs, fields);
  }

  // An import opens the new profile: changes on this page are left, after
  // asking
  function submitImport(evt) {
    evt.preventDefault();
    var dialog = profile.importer;
    var form = dialog.querySelector('form');
    var file = form.elements.namedItem('file');
    if (!file.files || !file.files.length) {
      setDialogError(dialog, NO_FILE_TEXT);
      return;
    }
    if (hasChanges() && !window.confirm(LEAVE_TEXT)) {
      return;
    }
    var fields = new FormData();
    fields.append('file', file.files[0]);
    fields.append('name', form.elements.namedItem('name').value.trim());
    fields.append('to', checkedValue(form, 'to') || 'user');
    sendDialog(dialog, URLS.profileImport, fields);
  }

  // The import dialog's name follows the file's until it is typed over
  function initImportDialog() {
    var dialog = profile.importer;
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    var file = form.elements.namedItem('file');
    var name = form.elements.namedItem('name');
    var suggested = '';
    file.addEventListener('change', function () {
      if (!name.value.trim() || name.value === suggested) {
        suggested = file.files && file.files.length ? nameFromFile(file.files[0].name) : '';
        name.value = suggested;
      }
    });
    form.addEventListener('submit', submitImport);
  }

  // The menu shows this page's profile until another one opens; [new
  // profile] opens the import dialog
  function chooseProfile() {
    var select = profile.select;
    var option = select.options[select.selectedIndex];
    var wanted = select.value;
    if (option && option.hasAttribute('data-launcher-new-profile')) {
      selectValue(select, profile.chosen);
      openProfileDialog(profile.importer, 'input[name="file"]');
      return;
    }
    if (hasChanges() && !window.confirm(LEAVE_TEXT)) {
      selectValue(select, profile.chosen);
      return;
    }
    profile.leaving = true;
    window.location.assign(URLS.profile + '?path=' + encodeURIComponent(wanted));
  }

  function initProfile() {
    var card = document.getElementById('launcher_profile');
    if (!card) {
      return;
    }
    profile = {
      card: card,
      path: card.getAttribute('data-launcher-path') || '',
      chosen: card.getAttribute('data-launcher-chosen') || '',
      select: document.getElementById('launcher_profile_choose'),
      form: document.getElementById('launcher_profile_form'),
      result: card.querySelector('.launcher-profile-result'),
      saveAs: document.getElementById('launcher_profile_save_as'),
      importer: document.getElementById('launcher_profile_import'),
      busy: false,
      leaving: false
    };
    if (profile.select) {
      profile.select.addEventListener('change', chooseProfile);
    }
    if (profile.form) {
      profile.form.addEventListener('input', markChanged);
      profile.form.addEventListener('change', markChanged);
      profile.form.addEventListener('submit', function (evt) {
        evt.preventDefault();
      });
    }
    if (profile.saveAs) {
      profile.saveAs.querySelector('form').addEventListener('submit', submitSaveAs);
    }
    initImportDialog();
    card.addEventListener('click', function (evt) {
      var button = evt.target && typeof evt.target.closest === 'function'
        ? evt.target.closest('[data-launcher-profile]') : null;
      if (!button || button.disabled) {
        return;
      }
      var what = button.getAttribute('data-launcher-profile');
      if (what === 'check') {
        checkProfile();
      } else if (what === 'save') {
        saveProfile(button);
      } else if (what === 'revert') {
        revertProfile();
      } else if (what === 'save-as') {
        openProfileDialog(profile.saveAs, 'input[name="name"]');
      } else if (what === 'import') {
        openProfileDialog(profile.importer, 'input[name="file"]');
      }
    });
    window.addEventListener('beforeunload', function (evt) {
      if (!profile.leaving && hasChanges()) {
        evt.preventDefault();
        evt.returnValue = '';
      }
    });
  }

  // ---- the sidebar and the theme ------------------------------------------------

  function narrow() {
    return window.innerWidth < NARROW_PX;
  }

  function applySidebar(open) {
    var body = document.body;
    body.classList.toggle('sidebar-open', open);
    body.classList.toggle('sidebar-collapsed', !open && !narrow());
  }

  function toggleSidebar() {
    var body = document.body;
    var open = narrow() ? !body.classList.contains('sidebar-open')
      : body.classList.contains('sidebar-collapsed');
    applySidebar(open);
    if (!narrow()) {
      save('localStorage', KEYS.sidebar, open ? 'open' : 'collapsed');
    }
  }

  function applyTheme(dark) {
    document.body.classList.toggle('dark-mode', dark);
    document.documentElement.setAttribute('data-bs-theme', dark ? 'dark' : 'light');
    var icons = document.querySelectorAll('[data-launcher-toggle="theme"] i');
    for (var i = 0; i < icons.length; i++) {
      icons[i].classList.toggle('fa-moon', !dark);
      icons[i].classList.toggle('fa-sun', dark);
    }
  }

  function toggleTheme() {
    var dark = !document.body.classList.contains('dark-mode');
    applyTheme(dark);
    save('localStorage', KEYS.theme, dark ? 'dark' : 'light');
  }

  // ---- one click listener for the page --------------------------------------------

  document.addEventListener('click', function (evt) {
    var target = evt.target;
    if (!target || typeof target.closest !== 'function') {
      return;
    }
    var toggle = target.closest('[data-launcher-toggle]');
    if (toggle) {
      evt.preventDefault();
      if (toggle.getAttribute('data-launcher-toggle') === 'sidebar') {
        toggleSidebar();
      } else if (toggle.getAttribute('data-launcher-toggle') === 'theme') {
        toggleTheme();
      }
      return;
    }
    var closer = target.closest('[data-launcher-dialog-close]');
    if (closer) {
      var dialog = closer.closest('dialog');
      if (dialog) {
        closeDialog(dialog);
      }
      return;
    }
    var button = target.closest('[data-launcher-action]');
    if (!button) {
      return;
    }
    evt.preventDefault();
    if (button.disabled || button.getAttribute('aria-disabled') === 'true') {
      return;
    }
    if (confirmed(button)) {
      act(button);
    }
  });

  function init() {
    applyTheme(load('localStorage', KEYS.theme) === 'dark');
    if (!document.body.classList.contains('launcher-frame')) {
      return;
    }
    // A narrow window starts with the sidebar closed; a wide one as it was left
    applySidebar(!narrow() && load('localStorage', KEYS.sidebar) !== 'collapsed');
    initTerminal();
    initDialog();
    initProfile();
    toastAfter = loadAfter();
    document.addEventListener('visibilitychange', function () {
      if (document.visibilityState === 'visible') {
        scheduleState(0);
        scheduleLog(0);
      }
    });
    scheduleState(0);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
