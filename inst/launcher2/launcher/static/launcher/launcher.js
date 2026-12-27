/*
 * RAVE launcher 2: the script of its pages (plain JavaScript, no library).
 *
 * - The theme (body.dark-mode, and data-bs-theme on <html>): the system's
 *   light or dark, followed when it changes. The theme button chooses the
 *   other one for this tab (sessionStorage), until the system's changes.
 *   _theme.html sets it before the first paint. RAVE sessions keep their
 *   own theme (shidashi's key is another).
 * - /state/ every 3 s while the page is visible: the status bar, the
 *   Terminal button's badge, the toasts, the terminal panel's list of logs,
 *   and on Apps the two tables. A table is drawn again only when its HTML
 *   changed and no "Delete?" in it waits for its second click.
 * - Toasts: Done, Note, Warning or Error. Done goes after 2 s, Note after
 *   5 s, Warning after 10 s; an Error stays until it is closed. One toast per
 *   thing: a toast's id names the job (or the action, until its job is
 *   known) it is about, and a newer toast about it takes its place; one
 *   about nothing takes the place of the same text. The id of the last
 *   toast of /state/ is kept in sessionStorage for a minute, so the tab's
 *   next page goes on from it.
 *   Everything the launcher says in answer to an action, and the messages of
 *   the page's own request (<script id="launcher_messages">), is a toast,
 *   never a line in the page. The toast box is a popover, so a toast shows
 *   above an open dialog; it moves into the dialog while the dialog is open,
 *   since a modal dialog makes everything outside it inert.
 * - Buttons with data-launcher-action: Stop, Stop all, Delete, Open folder
 *   and Restart POST with the X-CSRFToken header; New session and Start open
 *   the start dialog, New job the New job dialog; Show log opens the
 *   terminal panel on that log. A button with
 *   aria-disabled="true" does nothing (on Configuration and Admin Tools, its
 *   title shows in a toast). With data-launcher-confirm, the first click shows that text in
 *   place of the button's label, and a second click within 4 s does it.
 * - The start dialog (<dialog id="launcher_start">): filled from the button's
 *   data; Start POSTs it; an error is a toast, and the dialog stays open.
 * - The New job dialog (Apps, Background Jobs): the chosen type shows its
 *   fields (only those are sent) and the profile when the job is about one;
 *   Run POSTs /configuration/run/, as the Configuration page's buttons do.
 * - Restart of a failed job (a row of Background Jobs, or of Jobs on Admin
 *   Tools) POSTs /apps/restart-job/; for a job that changes packages while
 *   RAVE sessions run, the answer asks first, as for New job.
 * - Stop all and Delete inactive (the card Jobs of Settings, the owner's)
 *   POST /admin-tools/jobs/stop-all/ and /admin-tools/jobs/delete-inactive/:
 *   every person's jobs and sessions that run, or that have ended.
 * - Hide inactive, one in the header of each card of Apps: RAVE Sessions
 *   hides the sessions that neither run nor start, Background Jobs the jobs
 *   that have ended. A class of the card hides them, so it holds when the
 *   table is drawn again; each card's choice is kept in localStorage, and
 *   its button says how many rows it hides.
 * - Switch user (the status bar's first entry): its dialog POSTs a name and
 *   a password to /switch-user/; the page loads again as that person. When
 *   it fails, the person stays who they were, and the dialog says why.
 * - The terminal panel: open or closed (kept in localStorage). While open, it
 *   reads its log from /logs/<kind>/<id>/ every 1 s from its offset, follows
 *   the bottom (unless scrolled up), and keeps at most 2,000,000 characters.
 * - Admin Tools, the card RAVE Profile: the menu at the top right opens
 *   another profile (after asking, when fields changed) or, with
 *   [new profile], the import dialog.
 *   Validate and Validate & Save post the changed fields (field:<name>);
 *   Revert puts back the values the page was loaded with; Save As opens its
 *   dialog. A save, a copy or an import that worked opens the saved profile;
 *   problems are a toast, and a dialog stays open. Leaving with changed
 *   fields asks first.
 * - The Configuration page: each card with data-launcher-section reads its
 *   content from /configuration/section/<name>/?path=<profile>, all at once;
 *   what a list could not read is a toast, once. The owner's menu of
 *   profiles reads the profile's cards again (the address keeps ?path=).
 *   The cards' buttons and forms POST /configuration/run/ (Make default:
 *   /configuration/make-default/), and the job's toasts come through
 *   /state/; toasts from /state/ read the lists again, quietly, skipping a
 *   card that is being typed in.
 * - Admin Tools, the cards Users and Groups: Add and Edit open a dialog
 *   whose fields come from /admin-tools/user|group/<id or add>/; Save POSTs
 *   it there. Deactivate (Disable), Activate (Enable) and Delete POST at
 *   once (Delete asks first). An answer that saved draws both tables again;
 *   refused fields are marked and named in one toast, and the dialog stays
 *   open. The card Jobs is drawn again from /state/ (tables=admin); its
 *   buttons are Apps'. Launcher settings: Save POSTs the form, with the same
 *   marks. Its HTTPS part: Request and Update address open a dialog whose
 *   body comes from /admin-tools/https/; it POSTs the address chosen, and
 *   the toast of that action draws the HTTPS part again. Choosing HTTPS
 *   yes without a certificate opens the dialog too.
 * - The About page: the module buttons come from /about/modules/; a
 *   button opens the dialog Module Information with /about/module/<id>/.
 *   Open of Logs POSTs /about/open-logs/. What could not be read is a toast.
 * - The Comments page: the table comes from /comments/table/ (the launcher's
 *   index, not the comments' files) with the filters and the page; Update
 *   POSTs /comments/update/, which reads the comment folders first. With no
 *   filter set and the tab visible, the table is drawn again every minute.
 *   Ticks are kept by id across pages; "Select all" stands for every comment
 *   that matches the filters. A row opens the panel on the right with
 *   /comments/<id>/; its forms POST .../edit/ and .../reply/. Archive POSTs
 *   /comments/archive/; Export opens /comments/export/ (a zip); Report POSTs
 *   /comments/report/, and the toast of that action starts the download;
 *   Reproduce POSTs .../reproduce/, and the address of the new session stays
 *   on the page as a link once it runs. When the profile of the comment's
 *   session is not known (or not the person's) and the person has several,
 *   the answer is 409 {error, choices}: the dialog launcher_reproduce_profile
 *   asks, and Start posts again with the chosen `profile`.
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
    stopAll: '/apps/stop-all/',
    adminStopAll: '/admin-tools/jobs/stop-all/',
    adminDeleteInactive: '/admin-tools/jobs/delete-inactive/',
    restartJob: '/apps/restart-job/',
    restart: '/admin-tools/restart/',
    switchUser: '/switch-user/',
    logs: '/logs/',
    remoteLogs: '/logs/remote/',
    profile: '/tools/',
    profileCheck: '/profile/check/',
    profileSave: '/profile/save/',
    profileSaveAs: '/profile/save-as/',
    profileNew: '/profile/new/',
    profileImport: '/profile/import/',
    configuration: '/configuration/',
    configSection: '/configuration/section/',
    configRun: '/configuration/run/',
    configMakeDefault: '/configuration/make-default/',
    adminSettings: '/admin-tools/settings/',
    httpsStatus: '/admin-tools/https/',
    httpsRequest: '/admin-tools/https/request/',
    httpsUpdate: '/admin-tools/https/update-ip/',
    adminUser: '/admin-tools/user/',
    adminGroup: '/admin-tools/group/',
    toolsRemote: '/tools/remotes/',
    toolsToken: '/tools/tokens/',
    aboutModules: '/about/modules/',
    aboutModule: '/about/module/',
    aboutOpenLogs: '/about/open-logs/',
    // the comments of this Mac; a remote server's are under
    // /comments/remote/<name>/ (commentsBase())
    comments: '/comments/'
  };
  var STATE_MS = 3000;
  var SOON_MS = 1000;
  var LOG_MS = 1000;
  var REMOTE_LOG_MS = 5000;
  var CONFIRM_MS = 4000;
  // How long a toast shows, by level; an Error stays until it is closed
  var TOAST_MS = { success: 2000, info: 5000, warning: 10000 };
  var TOASTS_SHOWN = 8;
  var AFTER_MS = 60000;
  var MAX_CHARS = 2000000;
  var NO_ANSWER = 'The launcher does not answer.';
  var TITLES = { success: 'Done', info: 'Note', warning: 'Warning', danger: 'Error' };
  var AGE_TITLES = {
    green: 'RAVE was updated less than 91 days ago.',
    yellow: 'RAVE was last updated 91 or more days ago.',
    red: 'RAVE was last updated 182 or more days ago.'
  };
  var KEYS = {
    theme: 'launcher2.theme',
    terminal: 'launcher2.terminal',
    log: 'launcher2.terminal.log',
    after: 'launcher2.toast_after',
    sessionsInactive: 'launcher2.sessions.inactive',
    jobsInactive: 'launcher2.jobs.inactive'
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
      options.body = fields instanceof FormData || fields instanceof URLSearchParams
        ? fields : new URLSearchParams(fields || {});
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

  // The toast box is a popover (popover="manual"): shown again after a
  // dialog opens, it is above that dialog in the top layer, so a toast is
  // never under a dialog's backdrop. A browser without popovers shows the
  // box as a plain fixed box.
  function raiseToasts() {
    var box = document.getElementById('launcher_toasts');
    if (!box || typeof box.showPopover !== 'function') {
      return;
    }
    try {
      if (box.matches(':popover-open')) {
        box.hidePopover();
      }
      box.showPopover();
    } catch (e) {
      // not shown as a popover: it stays a fixed box
    }
  }

  var toastTimers = new WeakMap();

  function hashText(text) {
    var hash = 0;
    for (var i = 0; i < text.length; i++) {
      hash = (hash * 31 + text.charCodeAt(i)) | 0;
    }
    return (hash >>> 0).toString(36);
  }

  // A toast's id: launcher_toast_<key>, its key what it is about
  function toastId(key) {
    return 'launcher_toast_' + String(key).replace(/[^A-Za-z0-9_-]/g, '_');
  }

  // The toast shown about `key` (a job, an action) or one of `replaces`,
  // when there is one: the others about them go
  function shownToast(box, ids) {
    var shown = null;
    ids.forEach(function (id) {
      var found = document.getElementById(id);
      if (!found || found.parentNode !== box) {
        return;
      }
      if (shown) {
        removeNode(found);
      } else {
        shown = found;
      }
    });
    return shown;
  }

  // One toast per thing: a toast about `key` (a job: its id; an action:
  // action-<id>, until its job is known) takes the place of the toast shown
  // about it, or about one of `replaces` (the action a job's toast answers);
  // without a key, a toast takes the place of one with the same text. A
  // toast goes after TOAST_MS of its level; an Error stays.
  function showToast(level, text, key, replaces) {
    var box = document.getElementById('launcher_toasts');
    if (!box || !text) {
      return;
    }
    if (typeof box.showPopover === 'function' && !box.matches(':popover-open')) {
      raiseToasts();
    }
    if (!Object.prototype.hasOwnProperty.call(TITLES, level)) {
      level = 'info';
    }
    if (!key) {
      key = 'text-' + level + '-' + hashText(String(text));
    }
    // Each id once: an action's own toast has the action as its key and as
    // what it replaces, and shownToast() removes every id after the first
    var ids = [toastId(key)];
    (replaces || []).filter(Boolean).map(toastId).forEach(function (id) {
      if (ids.indexOf(id) < 0) {
        ids.push(id);
      }
    });
    var toast = document.createElement('div');
    toast.id = toastId(key);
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
    var shown = shownToast(box, ids);
    if (shown) {
      clearTimeout(toastTimers.get(shown));
      box.replaceChild(toast, shown);
    } else {
      box.appendChild(toast);
    }
    while (box.childElementCount > TOASTS_SHOWN) {
      box.removeChild(box.firstElementChild);
    }
    if (TOAST_MS[level]) {
      toastTimers.set(toast, setTimeout(function () {
        removeNode(toast);
      }, TOAST_MS[level]));
    }
  }

  // The key of the toast that answers a request which made an action
  function actionKey(data) {
    return data && typeof data.action === 'number' ? 'action-' + data.action : '';
  }

  // The messages of the page's request (a save that worked, a profile with
  // problems): [{level, text}] in <script id="launcher_messages">
  function showPageMessages() {
    var script = document.getElementById('launcher_messages');
    var list = null;
    try {
      list = JSON.parse(script ? script.textContent : '[]');
    } catch (e) {
      logError(e);
    }
    if (Array.isArray(list)) {
      list.forEach(function (message) {
        if (message && typeof message === 'object') {
          showToast(message.level, message.text);
        }
      });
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
    var jobs = Number(bar.jobs_active) || 0;
    var running = document.getElementById('launcher_sessions_running');
    if (running) {
      running.textContent = plural(sessions, 'session') + ' running';
    }
    var active = document.getElementById('launcher_jobs_active');
    if (active) {
      active.textContent = plural(jobs, 'job') + ' active';
    }
    var count = document.getElementById('launcher_terminal_count');
    if (count) {
      count.textContent = String(sessions + jobs);
      count.title = plural(sessions, 'session') + ' running and ' + plural(jobs, 'background job') + ' active';
    }
  }

  // ---- the tables (Apps, and Jobs of Admin Tools) ----------------------------------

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
  }

  // ---- Apps: Hide inactive -----------------------------------------------------------

  // The cards with a Hide inactive switch, by id: while a card has the class
  // launcher-hide-inactive, the rows of its table that are not active are
  // hidden (launcher.css). Each card keeps its own choice.
  var INACTIVE = {
    launcher_sessions_card: {
      key: KEYS.sessionsInactive,
      hide: 'Hide the RAVE sessions that neither run nor start',
      show: 'Show the RAVE sessions that neither run nor start again'
    },
    launcher_jobs_card: {
      key: KEYS.jobsInactive,
      hide: 'Hide the jobs that have ended: done, failed or stopped',
      show: 'Show the jobs that have ended again'
    }
  };
  var hideInactive = {};

  function showInactiveSwitch() {
    Object.keys(INACTIVE).forEach(function (id) {
      var card = document.getElementById(id);
      if (!card) {
        return;
      }
      var hide = Boolean(hideInactive[id]);
      card.classList.toggle('launcher-hide-inactive', hide);
      var button = card.querySelector('[data-launcher-action="toggle-inactive"]');
      if (!button) {
        return;
      }
      var hidden = card.querySelectorAll('tr.launcher-row-inactive').length;
      button.setAttribute('aria-pressed', hide ? 'true' : 'false');
      button.title = hide ? INACTIVE[id].show : INACTIVE[id].hide;
      var icon = button.querySelector('i');
      if (icon) {
        icon.className = 'fas ' + (hide ? 'fa-eye' : 'fa-eye-slash');
      }
      var label = button.querySelector('.launcher-inactive-label');
      if (label) {
        label.textContent = hide ? 'Show inactive (' + hidden + ')' : 'Hide inactive';
      }
    });
  }

  // The switch of the card `id`
  function toggleInactive(id) {
    if (!Object.prototype.hasOwnProperty.call(INACTIVE, id)) {
      return;
    }
    hideInactive[id] = !hideInactive[id];
    save('localStorage', INACTIVE[id].key, hideInactive[id] ? 'hide' : 'show');
    showInactiveSwitch();
  }

  function initInactive() {
    Object.keys(INACTIVE).forEach(function (id) {
      hideInactive[id] = load('localStorage', INACTIVE[id].key) === 'hide';
    });
    showInactiveSwitch();
  }

  // ---- /state/ ----------------------------------------------------------------

  var stateTimer = null;
  var stateBusy = false;
  var toastAfter = null;
  // action key -> what to do when the action's toast comes
  var actionDone = {};
  // recently arrived toasts (bounded), so a callback registered after an
  // action already finished during a concurrent /state/ poll still fires
  var RECENT_TOASTS = 20;
  var recentActionToasts = {};
  var recentActionOrder = [];
  var recentJobToasts = {};
  var recentJobOrder = [];

  function rememberToast(map, order, key, toast) {
    if (!key) {
      return;
    }
    if (!Object.prototype.hasOwnProperty.call(map, key)) {
      order.push(key);
      while (order.length > RECENT_TOASTS) {
        delete map[order.shift()];
      }
    }
    map[key] = toast;
  }

  function onActionDone(key, done) {
    if (!key) {
      return;
    }
    if (Object.prototype.hasOwnProperty.call(recentActionToasts, key)) {
      var toast = recentActionToasts[key];
      delete recentActionToasts[key];
      done(toast);
    } else {
      actionDone[key] = done;
    }
  }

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
        var action = actionKey(toast);
        showToast(toast.level, toast.text, toast.job || action, [action]);
        if (action) {
          if (actionDone[action]) {
            var done = actionDone[action];
            delete actionDone[action];
            done(toast);
          } else {
            rememberToast(recentActionToasts, recentActionOrder, action, toast);
          }
        }
        if (toast.job && (toast.level === 'success' || toast.level === 'danger' ||
            (toast.level === 'info' && /\bwas stopped\b/.test(String(toast.text || ''))))) {
          rememberToast(recentJobToasts, recentJobOrder, toast.job, toast);
        }
        commentsToast(toast);
      });
      // A job that started or ended may change Configuration's lists
      if (data.toasts.length) {
        refreshSoon();
      }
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
    showTable('launcher_admin_jobs', data.admin_jobs_html);
    showInactiveSwitch();
    if (Array.isArray(data.remote_servers)) {
      remoteServers = data.remote_servers;
      var startDlg = document.getElementById('launcher_start');
      if (startDlg && startDlg.open) {
        var sForm = startDlg.querySelector('form');
        var rSel = sForm && sForm.elements.namedItem('remote_profile');
        var rGroup = sForm && sForm.elements.namedItem('remote_group');
        var hRem = sForm && sForm.elements.namedItem('remote');
        var isRestart = sForm && sForm.elements.namedItem('session').value !== '';
        var srvInfo = hRem && hRem.value ? findRemoteServer(hRem.value) : null;
        var needProf = rSel && !rSel.value && rSel.options.length <= 1;
        var needGroup = rGroup && rGroup.disabled && srvInfo && srvInfo.ok && Array.isArray(srvInfo.groups);
        if (hRem && hRem.value && !isRestart && (needProf || needGroup)) {
          var prevProf = rSel ? rSel.value : '';
          var prevGroup = (rGroup && !rGroup.disabled) ? rGroup.value : null;
          syncStartServer(startDlg, false);
          if (rSel && prevProf) {
            selectValue(rSel, prevProf);
          }
          if (rGroup && prevGroup !== null && !rGroup.disabled) {
            selectValue(rGroup, prevGroup);
          }
        }
      }
    }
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
    } else if (document.getElementById('launcher_admin_jobs')) {
      query.push('tables=admin');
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

  function keyOf(kind, id, remote) {
    return remote ? ('remote:' + remote + '/' + kind + '/' + id) : (kind + '/' + id);
  }

  function parseLogKey(value) {
    if (!value) {
      return null;
    }
    if (value.indexOf('remote:') === 0) {
      var rest = value.slice(7);
      var first = rest.indexOf('/');
      if (first <= 0) {
        return null;
      }
      var remote = rest.slice(0, first);
      var tail = rest.slice(first + 1);
      var second = tail.indexOf('/');
      if (second <= 0) {
        return null;
      }
      return { remote: remote, kind: tail.slice(0, second), id: tail.slice(second + 1) };
    }
    var cut = value.indexOf('/');
    if (cut <= 0) {
      return null;
    }
    return { remote: '', kind: value.slice(0, cut), id: value.slice(cut + 1) };
  }

  function listed(kind, id, remote) {
    var wantRemote = remote || '';
    for (var i = 0; i < logs.length; i++) {
      if (logs[i].kind === kind && logs[i].id === id && (logs[i].remote || '') === wantRemote) {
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
      logTimer = null;
    }
    if (!isOpen()) {
      return;
    }
    logTimer = setTimeout(pollLog, delay);
  }

  // Shows the log of a job or a session: `file` is the one /state/ names (a
  // job's start_log until it has a log), else log
  function choose(kind, id, remote) {
    var r = remote || '';
    var entry = listed(kind, id, r);
    current = { kind: kind, id: id, remote: r, file: entry && entry.file ? entry.file : 'log', offset: 0, gone: false };
    save('localStorage', KEYS.log, keyOf(kind, id, r));
    clearOutput();
    showPath('');
    terminal.select.value = keyOf(kind, id, r);
    scheduleLog(0);
  }

  // The log chosen last time when it is listed, else the newest one
  function chooseDefault() {
    var parsed = parseLogKey(load('localStorage', KEYS.log) || '');
    if (parsed && listed(parsed.kind, parsed.id, parsed.remote)) {
      choose(parsed.kind, parsed.id, parsed.remote);
    } else if (logs.length) {
      choose(logs[0].kind, logs[0].id, logs[0].remote || '');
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
    } else if (logTimer !== null) {
      clearTimeout(logTimer);
      logTimer = null;
    }
  }

  function showLog(kind, id, remote) {
    if (!terminal || !id) {
      return;
    }
    choose(kind, id, remote || '');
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
        option.value = keyOf(entry.kind, entry.id, entry.remote || '');
        option.textContent = entry.label || entry.id;
        select.appendChild(option);
      });
      select.value = current ? keyOf(current.kind, current.id, current.remote || '') : '';
    }
    if (current) {
      var entry = listed(current.kind, current.id, current.remote || '');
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
    var isRemote = !!reading.remote;
    var url = isRemote
      ? URLS.remoteLogs + encodeURIComponent(reading.remote) + '/' +
        encodeURIComponent(reading.kind) + '/' + encodeURIComponent(reading.id) +
        '/?file=' + encodeURIComponent(file) + '&lines=1000'
      : URLS.logs + encodeURIComponent(reading.kind) + '/' + encodeURIComponent(reading.id) +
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
      if (!isRemote && typeof answer.data.offset === 'number') {
        reading.offset = answer.data.offset;
      }
    }, function () {
      // The launcher does not answer: the next read tries again
    }).catch(logError).then(function () {
      logBusy = false;
      scheduleLog(isRemote ? REMOTE_LOG_MS : LOG_MS);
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
      var parsed = parseLogKey(terminal.select.value);
      if (parsed) {
        choose(parsed.kind, parsed.id, parsed.remote);
      }
    });
    panel.querySelector('.launcher-terminal-copy').addEventListener('click', copyOutput);
    if (load('localStorage', KEYS.terminal) === 'open') {
      setOpen(true);
    }
  }

  // ---- dialogs ----------------------------------------------------------------

  var toastHome = null;
  var dialogsWatched = new WeakSet();

  // A modal dialog makes everything outside it inert, a popover too: a toast
  // would show above the dialog and its close button would not work. While
  // a dialog is open, the toast box is inside it; when the dialog closes
  // (Cancel, Escape), the box goes back. Moving the box hides the popover,
  // so it is shown again (raiseToasts), above the dialog.
  function placeToasts(dialog) {
    var box = document.getElementById('launcher_toasts');
    if (!box) {
      return;
    }
    if (!toastHome) {
      toastHome = { parent: box.parentNode, next: box.nextSibling };
    }
    if (dialog && dialog.open) {
      if (box.parentNode !== dialog) {
        dialog.appendChild(box);
      }
    } else if (box.parentNode !== toastHome.parent) {
      toastHome.parent.insertBefore(box, toastHome.next);
    }
    raiseToasts();
  }

  function closeDialog(dialog) {
    if (typeof dialog.close === 'function') {
      dialog.close();
    } else {
      dialog.removeAttribute('open');
      placeToasts(null);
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
    if (!dialogsWatched.has(dialog)) {
      dialogsWatched.add(dialog);
      dialog.addEventListener('close', function () {
        placeToasts(null);
      });
    }
    placeToasts(dialog);
  }

  // Why a dialog's request did not work: a toast (above the dialog), and the
  // dialog stays open. No text says nothing.
  function dialogError(text) {
    if (text) {
      showToast('danger', text);
    }
  }

  // ---- A package change while RAVE sessions run -----------------------------------

  // A job that changes packages (install, update) is refused while RAVE
  // runs, unless it is told what to do about it. While sessions run, POST
  // /configuration/run/ without the field `running` answers 409 {error,
  // running, choices}: the dialog launcher_running then asks, and its answer
  // ('stop' or 'ignore', one of `choices`) is posted again as that field.
  var runningAsked = null;

  // Sets a field of what request() posts: an object, FormData or
  // URLSearchParams
  function setField(fields, name, value) {
    if (fields instanceof FormData || fields instanceof URLSearchParams) {
      fields.set(name, value);
    } else {
      fields[name] = value;
    }
  }

  // True when `answer` asks the question: the dialog opens, and
  // `again(choice)` runs when a choice is made (never after Cancel)
  function askRunning(answer, again) {
    var dialog = document.getElementById('launcher_running');
    var choices = answer.data ? answer.data.choices : null;
    if (!dialog || answer.status !== 409 || !Array.isArray(choices)) {
      return false;
    }
    dialog.querySelector('.launcher-running-text').textContent = String(answer.data.error || '');
    var buttons = dialog.querySelectorAll('[data-launcher-running]');
    for (var i = 0; i < buttons.length; i++) {
      buttons[i].hidden = choices.indexOf(buttons[i].getAttribute('data-launcher-running')) < 0;
    }
    runningAsked = again;
    openDialog(dialog);
    if (!dialog.hasAttribute('data-launcher-watched')) {
      // After openDialog()'s own listener, which takes the toasts out of
      // every dialog: one that is still open under this one gets them back
      dialog.setAttribute('data-launcher-watched', '');
      dialog.addEventListener('close', function () {
        runningAsked = null;
        var below = document.querySelector('dialog.launcher-dialog[open]');
        if (below) {
          placeToasts(below);
        }
      });
    }
    return true;
  }

  function initRunning() {
    var dialog = document.getElementById('launcher_running');
    if (!dialog) {
      return;
    }
    dialog.addEventListener('click', function (evt) {
      var target = evt.target;
      var button = target && typeof target.closest === 'function'
        ? target.closest('[data-launcher-running]') : null;
      if (!button) {
        return;
      }
      var again = runningAsked;
      runningAsked = null;
      closeDialog(dialog);
      if (again) {
        again(button.getAttribute('data-launcher-running'));
      }
    });
  }

  // ---- the start dialog -------------------------------------------------------

  var remoteServers = [];

  function loadRemoteServers() {
    var script = document.getElementById('launcher_remote_servers');
    if (!script) {
      return;
    }
    try {
      var parsed = JSON.parse(script.textContent || '[]');
      if (Array.isArray(parsed)) {
        remoteServers = parsed;
      }
    } catch (e) {
      logError(e);
    }
  }

  function findRemoteServer(name) {
    for (var i = 0; i < remoteServers.length; i++) {
      if (remoteServers[i] && remoteServers[i].name === name) {
        return remoteServers[i];
      }
    }
    return null;
  }

  function syncStartServer(dialog, restart) {
    var form = dialog.querySelector('form');
    var serverSelect = form.elements.namedItem('server');
    var hiddenRemote = form.elements.namedItem('remote');
    var chosenRemote = restart
      ? (hiddenRemote ? hiddenRemote.value : '')
      : (serverSelect ? serverSelect.value : '');
    if (hiddenRemote) {
      hiddenRemote.value = chosenRemote;
    }
    var isRemote = chosenRemote !== '';
    var localFields = dialog.querySelector('[data-launcher-local-fields]');
    var localHost = dialog.querySelector('[data-launcher-local-host]');
    var remoteProfBox = dialog.querySelector('[data-launcher-remote-profile-box]');
    var remoteProfSelect = form.elements.namedItem('remote_profile');
    var localGroupBox = dialog.querySelector('[data-launcher-local-group-box]');
    var localGroupSelect = form.elements.namedItem('group');
    var remoteGroupBox = dialog.querySelector('[data-launcher-remote-group-box]');
    var remoteGroupSelect = form.elements.namedItem('remote_group');
    if (localFields) {
      localFields.hidden = isRemote && !restart;
    }
    if (localGroupBox) {
      localGroupBox.hidden = isRemote && !restart;
    }
    if (localHost) {
      localHost.hidden = isRemote;
    }
    if (remoteProfBox) {
      remoteProfBox.hidden = !(isRemote && !restart);
    }
    if (remoteGroupBox) {
      remoteGroupBox.hidden = !(isRemote && !restart);
    }
    var localProfile = form.elements.namedItem('profile');
    if (localProfile) {
      localProfile.disabled = restart || isRemote;
    }
    if (localGroupSelect) {
      localGroupSelect.disabled = restart || isRemote;
    }
    if (remoteProfSelect) {
      remoteProfSelect.disabled = !(isRemote && !restart);
      if (isRemote && !restart) {
        var srv = findRemoteServer(chosenRemote);
        var list = srv && Array.isArray(srv.profiles) ? srv.profiles : [];
        var defItem = null;
        for (var p = 0; p < list.length; p++) {
          if (list[p] && list[p]['default']) {
            defItem = list[p];
            break;
          }
        }
        if (!defItem && list.length === 1) {
          defItem = list[0];
        }
        remoteProfSelect.textContent = '';
        var defOpt = document.createElement('option');
        defOpt.value = '';
        if (list.length === 1 && defItem) {
          defOpt.textContent = (defItem.label || defItem.name) + ' (default)';
        } else if (defItem) {
          defOpt.textContent = 'Default \u2014 ' + (defItem.label || defItem.name);
        } else {
          defOpt.textContent = 'Default (server chooses)';
        }
        remoteProfSelect.appendChild(defOpt);
        if (list.length > 1) {
          list.forEach(function (item) {
            if (!item || !item.name || item === defItem || item['default']) {
              return;
            }
            var opt = document.createElement('option');
            opt.value = item.name;
            opt.textContent = item.label || item.name;
            remoteProfSelect.appendChild(opt);
          });
        }
      }
    }
    if (remoteGroupSelect) {
      if (isRemote && !restart) {
        var rSrv = findRemoteServer(chosenRemote);
        remoteGroupSelect.textContent = '';
        if (rSrv && rSrv.ok && Array.isArray(rSrv.groups)) {
          var noneOpt = document.createElement('option');
          noneOpt.value = '';
          noneOpt.textContent = 'None (only me)';
          remoteGroupSelect.appendChild(noneOpt);
          rSrv.groups.forEach(function (name) {
            if (!name) {
              return;
            }
            var gOpt = document.createElement('option');
            gOpt.value = name;
            gOpt.textContent = name;
            remoteGroupSelect.appendChild(gOpt);
          });
          selectValue(remoteGroupSelect, rSrv.default_group || '');
          remoteGroupSelect.disabled = false;
        } else {
          var waitOpt = document.createElement('option');
          waitOpt.value = '';
          waitOpt.textContent = 'Default (server chooses)';
          remoteGroupSelect.appendChild(waitOpt);
          remoteGroupSelect.disabled = true;
        }
      } else {
        remoteGroupSelect.disabled = true;
      }
    }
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
  function openStart(button, session, remote) {
    var dialog = document.getElementById('launcher_start');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    var restart = session !== '';
    var targetRemote = remote || '';
    form.elements.namedItem('session').value = session;
    var hiddenRemote = form.elements.namedItem('remote');
    if (hiddenRemote) {
      hiddenRemote.value = targetRemote;
    }
    dialog.querySelector('.launcher-dialog-title').textContent =
      restart ? ('Start ' + session + (targetRemote ? ' (' + targetRemote + ')' : '')) : 'New RAVE session';
    var parts = dialog.querySelectorAll('[data-launcher-new]');
    for (var i = 0; i < parts.length; i++) {
      parts[i].hidden = restart;
    }
    var own = dialog.querySelector('[data-launcher-restart]');
    if (own) {
      own.hidden = !restart;
      own.textContent = restart ? button.getAttribute('data-launcher-profile') || '' : '';
    }
    var groupSelect = form.elements.namedItem('group');
    if (groupSelect && !restart) {
      selectValue(groupSelect, groupSelect.getAttribute('data-launcher-default') || '');
    }
    var restartGroup = dialog.querySelector('[data-launcher-restart-group]');
    if (restartGroup) {
      restartGroup.hidden = !restart;
      restartGroup.textContent = restart ? (button.getAttribute('data-launcher-group') || 'None (only me)') : '';
    }
    var groupHelp = dialog.querySelector('[data-launcher-group-help]');
    if (groupHelp) {
      groupHelp.textContent = restart
        ? 'The session keeps this group.'
        : 'Members of this enabled group can view, open and start this session; only you can stop or delete it.';
    }
    var serverSelect = form.elements.namedItem('server');
    if (serverSelect && !restart) {
      var firstEnabled = 0;
      for (var s = 0; s < serverSelect.options.length; s++) {
        if (!serverSelect.options[s].disabled) {
          firstEnabled = s;
          break;
        }
      }
      serverSelect.selectedIndex = firstEnabled;
    }
    var host = form.elements.namedItem('host');
    if (host && host.options) {
      selectValue(host, restart ? button.getAttribute('data-launcher-host') || '' : '');
    }
    form.elements.namedItem('port').value = restart ? button.getAttribute('data-launcher-port') || '' : '';
    syncStartServer(dialog, restart);
    openDialog(dialog);
  }

  function initDialog() {
    loadRemoteServers();
    var dialog = document.getElementById('launcher_start');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    var serverSelect = form.elements.namedItem('server');
    if (serverSelect) {
      serverSelect.addEventListener('change', function () {
        syncStartServer(dialog, form.elements.namedItem('session').value !== '');
      });
    }
    form.addEventListener('submit', function (evt) {
      evt.preventDefault();
      var fields = {
        session: form.elements.namedItem('session').value,
        port: form.elements.namedItem('port').value.trim()
      };
      var hiddenRemote = form.elements.namedItem('remote');
      var chosenRemote = hiddenRemote ? hiddenRemote.value : '';
      if (chosenRemote) {
        fields.remote = chosenRemote;
        var rProf = form.elements.namedItem('remote_profile');
        if (rProf && !rProf.disabled && rProf.value) {
          fields.profile = rProf.value;
        }
        var rGroup = form.elements.namedItem('remote_group');
        if (rGroup && !rGroup.disabled && !fields.session) {
          fields.group = rGroup.value;
        }
      } else {
        var profile = form.elements.namedItem('profile');
        if (profile && !profile.disabled) {
          fields.profile = profile.value;
        }
        var group = form.elements.namedItem('group');
        if (group && !group.disabled && !fields.session) {
          fields.group = group.value;
        }
        var host = form.elements.namedItem('host');
        if (host) {
          fields.host = host.value;
        }
      }
      var submit = form.querySelector('button[type="submit"]');
      submit.disabled = true;
      request('POST', URLS.start, fields).then(function (answer) {
        if (answer.ok) {
          closeDialog(dialog);
          showToast('info', answer.data.text, actionKey(answer.data));
          pollSoon();
        } else {
          dialogError(answer.data.error || statusText(answer.status));
        }
      }, function () {
        dialogError(NO_ANSWER);
      }).catch(logError).then(function () {
        submit.disabled = false;
      });
    });
  }

  // ---- the New job dialog (Apps, Background Jobs) -----------------------------------

  // Shows the parts of `root` whose `attribute` is `value`, and disables the
  // fields of the others, so a form sends only what is shown
  function showOnly(root, attribute, value) {
    var parts = root.querySelectorAll('[' + attribute + ']');
    for (var i = 0; i < parts.length; i++) {
      var shown = parts[i].getAttribute(attribute) === value;
      parts[i].hidden = !shown;
      if (parts[i].tagName === 'FIELDSET') {
        parts[i].disabled = !shown;
      } else {
        var inputs = parts[i].querySelectorAll('input, select, textarea');
        for (var j = 0; j < inputs.length; j++) {
          inputs[j].disabled = !shown;
        }
      }
    }
  }

  // The chosen type's fields, its method's fields (Add a subject), and the
  // profile when the job is about one
  function showJobType(form) {
    var type = form.querySelector('[data-launcher-job-type]');
    if (!type) {
      return;
    }
    showOnly(form, 'data-launcher-job-fields', type.value);
    var method = form.querySelector('[data-launcher-job-method]');
    if (method && !method.disabled) {
      showOnly(form, 'data-launcher-job-method-fields', method.value);
    }
    var option = type.options[type.selectedIndex];
    var aboutProfile = !option || option.getAttribute('data-launcher-profile') !== 'no';
    var profile = form.querySelector('[data-launcher-job-profile]');
    if (profile) {
      profile.hidden = !aboutProfile;
      var inputs = profile.querySelectorAll('input, select');
      for (var i = 0; i < inputs.length; i++) {
        inputs[i].disabled = !aboutProfile;
      }
    }
  }

  function openNewJob() {
    var dialog = document.getElementById('launcher_new_job');
    if (!dialog) {
      return;
    }
    showJobType(dialog.querySelector('form'));
    openDialog(dialog);
    var first = dialog.querySelector('fieldset:not([disabled]) input:not([disabled])');
    if (first) {
      first.focus();
    }
  }

  function initNewJob() {
    var dialog = document.getElementById('launcher_new_job');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    showJobType(form);
    form.addEventListener('change', function (evt) {
      var target = evt.target;
      if (target && (target.hasAttribute('data-launcher-job-type') ||
                     target.hasAttribute('data-launcher-job-method'))) {
        showJobType(form);
      }
    });
    form.addEventListener('submit', function (evt) {
      evt.preventDefault();
      var submit = form.querySelector('button[type="submit"]');
      if (submit.disabled) {
        return;
      }
      // FormData leaves out the disabled fields: the hidden types' and
      // methods', and the profile of a job that is about none
      postNewJob(dialog, form, submit, new FormData(form));
    });
  }

  // Posts the New job form's `fields`; when RAVE sessions run and the job
  // changes packages, once more with the choice of the dialog that asks
  // (askRunning())
  function postNewJob(dialog, form, submit, fields) {
    submit.disabled = true;
    request('POST', URLS.configRun, fields).then(function (answer) {
      if (answer.ok) {
        closeDialog(dialog);
        showToast('info', answer.data.text, actionKey(answer.data));
        var inputs = form.querySelectorAll('fieldset input[type="text"]');
        for (var i = 0; i < inputs.length; i++) {
          inputs[i].value = '';
        }
        pollSoon();
      } else if (!askRunning(answer, function (choice) {
        setField(fields, 'running', choice);
        postNewJob(dialog, form, submit, fields);
      })) {
        dialogError(answer.data.error || statusText(answer.status));
      }
    }, function () {
      dialogError(NO_ANSWER);
    }).catch(logError).then(function () {
      submit.disabled = false;
    });
  }

  // ---- Switch user ---------------------------------------------------------------

  function openSwitch() {
    var dialog = document.getElementById('launcher_switch');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    form.reset();
    markInvalid(form, false);
    openDialog(dialog);
    form.elements.namedItem('username').focus();
  }

  function markInvalid(form, invalid) {
    var password = form.elements.namedItem('password');
    password.classList.toggle('is-invalid', invalid);
    password.setAttribute('aria-invalid', invalid ? 'true' : 'false');
  }

  function initSwitch() {
    var dialog = document.getElementById('launcher_switch');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    form.addEventListener('submit', function (evt) {
      evt.preventDefault();
      var submit = form.querySelector('button[type="submit"]');
      if (submit.disabled) {
        return;
      }
      var fields = {
        username: form.elements.namedItem('username').value.trim(),
        password: form.elements.namedItem('password').value
      };
      submit.disabled = true;
      request('POST', URLS.switchUser, fields).then(function (answer) {
        if (answer.ok) {
          // The page of the new person; its toast says who it is. The last
          // toast id was the other person's: the new page starts afresh
          try {
            window.sessionStorage.removeItem(KEYS.after);
          } catch (e) {
            // nothing kept, nothing to forget
          }
          window.location.reload();
          return;
        }
        form.elements.namedItem('password').value = '';
        markInvalid(form, true);
        dialogError(answer.data.error || statusText(answer.status));
      }, function () {
        dialogError(NO_ANSWER);
      }).catch(logError).then(function () {
        submit.disabled = false;
      });
    });
    form.elements.namedItem('password').addEventListener('input', function () {
      markInvalid(form, false);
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
        showToast('info', answer.data.text, actionKey(answer.data));
        pollSoon();
      } else {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  // Restart of a failed job: its toast says it is restarting, and the new
  // job's own toast comes through /state/. A job that changes packages while
  // RAVE sessions run gets the question first (askRunning()). The button
  // does nothing more until the answer has come.
  function restartJob(button, fields) {
    button.disabled = true;
    request('POST', URLS.restartJob, fields).then(function (answer) {
      if (answer.ok) {
        showToast('info', answer.data.text, actionKey(answer.data));
        pollSoon();
      } else if (!askRunning(answer, function (choice) {
        setField(fields, 'running', choice);
        restartJob(button, fields);
      })) {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError).then(function () {
      button.disabled = false;
    });
  }

  // A row's buttons name the session, and its job when it has one; the view
  // stops or deletes a session through its job
  function act(button) {
    var action = button.getAttribute('data-launcher-action');
    var job = button.getAttribute('data-launcher-job') || '';
    var session = button.getAttribute('data-launcher-session') || '';
    var remote = button.getAttribute('data-launcher-remote') || '';
    if (action === 'new') {
      openStart(button, '', '');
    } else if (action === 'new-job') {
      openNewJob();
    } else if (action === 'stop-all') {
      send(URLS.stopAll, { what: button.getAttribute('data-launcher-what') || '' });
    } else if (action === 'stop-everything') {
      send(URLS.adminStopAll, {});
    } else if (action === 'delete-inactive') {
      send(URLS.adminDeleteInactive, {});
    } else if (action === 'toggle-inactive') {
      var card = button.closest('.card');
      toggleInactive(card ? card.id : '');
    } else if (action === 'restart-job') {
      restartJob(button, { job: job });
    } else if (action === 'start') {
      openStart(button, session, remote);
    } else if (action === 'browse') {
      var url = button.getAttribute('data-launcher-url');
      if (url) {
        window.open(url, '_blank', 'noopener');
      }
    } else if (action === 'log') {
      showLog(job ? 'job' : 'session', job || session, remote);
    } else if (action === 'stop' || action === 'delete') {
      var payload = session ? { session: session } : { job: job };
      if (remote) {
        payload.remote = remote;
      }
      send(URLS[action], payload);
    } else if (action === 'reveal') {
      send(URLS.reveal, { session: session });
    } else if (action === 'restart') {
      send(URLS.restart, {});
    }
  }

  // ---- the Profile page ---------------------------------------------------------

  var LEAVE_TEXT = 'The changes to this profile are not saved. Leave them?';
  var NO_FILE_TEXT = 'Choose a profile file to import.';
  var NO_NAME_TEXT = 'Type a name for the profile.';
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

  // An answer of the page (Validate, Validate & Save): a toast with its
  // line and its problems, one a line. No text says nothing.
  function showResult(level, text, problems) {
    if (text) {
      showToast(level, [text].concat(problems || []).join('\n'));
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
    request('POST', url, fields).then(function (answer) {
      if (!answer.ok) {
        dialogError(answer.data.error || statusText(answer.status));
      } else if (answer.data.saved === true) {
        openSaved(answer.data);
      } else {
        dialogError([answer.data.text].concat(problemsOf(answer.data)).join('\n'));
      }
    }, function () {
      dialogError(NO_ANSWER);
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

  // What the New profile dialog starts from: a profile file (true), or
  // the default profile, which the page offers first when it is listed
  function startsFromFile(form) {
    return checkedValue(form, 'source') !== 'default';
  }

  // The file box of the New profile dialog shows only for a profile file
  function showProfileSource(dialog) {
    var block = dialog.querySelector('[data-launcher-profile-file]');
    if (block) {
      block.hidden = !startsFromFile(dialog.querySelector('form'));
    }
  }

  // A new profile, a copy of the default profile or of a profile file, opens
  // once it is made: changes on this page are left, after asking. A copy of
  // the default profile needs a name; a file's copy takes the file's.
  function submitImport(evt) {
    evt.preventDefault();
    var dialog = profile.importer;
    var form = dialog.querySelector('form');
    var fromFile = startsFromFile(form);
    var file = form.elements.namedItem('file');
    var name = form.elements.namedItem('name').value.trim();
    if (fromFile && (!file.files || !file.files.length)) {
      dialogError(NO_FILE_TEXT);
      return;
    }
    if (!fromFile && !name) {
      dialogError(NO_NAME_TEXT);
      return;
    }
    if (hasChanges() && !window.confirm(LEAVE_TEXT)) {
      return;
    }
    var fields = new FormData();
    if (fromFile) {
      fields.append('file', file.files[0]);
    }
    fields.append('name', name);
    fields.append('to', checkedValue(form, 'to') || 'user');
    sendDialog(dialog, fromFile ? URLS.profileImport : URLS.profileNew, fields);
  }

  // The New profile dialog: its name follows the file's until it is typed
  // over, and its file box follows "Start from"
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
    form.addEventListener('change', function (evt) {
      if (evt.target && evt.target.name === 'source') {
        showProfileSource(dialog);
      }
    });
    form.addEventListener('submit', submitImport);
  }

  // Opens the New profile dialog on what it needs first: the name for a copy
  // of the default profile, the file for a profile file
  function openNewProfile() {
    var dialog = profile.importer;
    if (!dialog) {
      return;
    }
    // a browser may bring back an earlier choice of "Start from"
    showProfileSource(dialog);
    openProfileDialog(dialog, startsFromFile(dialog.querySelector('form'))
      ? 'input[name="file"]' : 'input[name="name"]');
  }

  // The menu shows this page's profile until another one opens; [new
  // profile] opens the New profile dialog
  function chooseProfile() {
    var select = profile.select;
    var option = select.options[select.selectedIndex];
    var wanted = select.value;
    if (option && option.hasAttribute('data-launcher-new-profile')) {
      selectValue(select, profile.chosen);
      openNewProfile();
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
        openNewProfile();
      }
    });
    window.addEventListener('beforeunload', function (evt) {
      if (!profile.leaving && hasChanges()) {
        evt.preventDefault();
        evt.returnValue = '';
      }
    });
  }

  // ---- the Configuration page -----------------------------------------------------

  var REFRESH_MS = 1500;
  var NOT_READ_TEXT = 'The list could not be read.';
  var config = null;

  // The cards whose content comes from /configuration/section/<name>/; with
  // `aboutProfile`, only those about the chosen profile
  function configSections(aboutProfile) {
    return config.root.querySelectorAll(aboutProfile
      ? '[data-launcher-section][data-launcher-about-profile]' : '[data-launcher-section]');
  }

  // A note (a list that could not be read in full) is said once for its
  // card and profile, not at each refresh
  function showNotes(name, notes) {
    if (!Array.isArray(notes)) {
      return;
    }
    notes.forEach(function (text) {
      var key = name + '\n' + config.path + '\n' + text;
      if (text && !config.noted[key]) {
        config.noted[key] = true;
        showToast('warning', text);
      }
    });
  }

  function fieldKey(input) {
    return input.id || input.name || '';
  }

  // The values in a card's fields, to put back when it is drawn again
  function typedValues(body) {
    var values = {};
    var inputs = body.querySelectorAll('input, select');
    for (var i = 0; i < inputs.length; i++) {
      var key = fieldKey(inputs[i]);
      if (key && inputs[i].type !== 'checkbox' && inputs[i].type !== 'radio') {
        values[key] = inputs[i].value;
      }
    }
    return values;
  }

  function restoreValues(body, values) {
    var inputs = body.querySelectorAll('input, select');
    for (var i = 0; i < inputs.length; i++) {
      var key = fieldKey(inputs[i]);
      if (!key || !Object.prototype.hasOwnProperty.call(values, key)) {
        continue;
      }
      if (inputs[i].tagName === 'SELECT') {
        for (var j = 0; j < inputs[i].options.length; j++) {
          if (inputs[i].options[j].value === values[key]) {
            inputs[i].selectedIndex = j;
            break;
          }
        }
      } else if (inputs[i].type !== 'checkbox' && inputs[i].type !== 'radio') {
        inputs[i].value = values[key];
      }
    }
  }

  // Add new subjects: only the fields of the chosen method show and are sent
  function showMethod(form) {
    var select = form ? form.querySelector('[data-launcher-method-select]') : null;
    if (!select) {
      return;
    }
    var groups = form.querySelectorAll('[data-launcher-method]');
    for (var i = 0; i < groups.length; i++) {
      var shown = groups[i].getAttribute('data-launcher-method') === select.value;
      groups[i].hidden = !shown;
      var inputs = groups[i].querySelectorAll('input, select');
      for (var j = 0; j < inputs.length; j++) {
        inputs[j].disabled = !shown;
      }
    }
  }

  function drawSection(body, html) {
    var values = typedValues(body);
    body.innerHTML = html;
    restoreValues(body, values);
    var select = body.querySelector('[data-launcher-method-select]');
    if (select) {
      showMethod(select.form);
    }
  }

  // Not while a field in it is being typed in, a button waits for its second
  // click, or a request of its buttons runs
  function canRefresh(body) {
    var active = document.activeElement;
    if (active && body.contains(active) && /^(INPUT|SELECT|TEXTAREA)$/.test(active.tagName)) {
      return false;
    }
    return !body.querySelector('.launcher-confirming, button:disabled');
  }

  function notRead(body, text) {
    body.textContent = '';
    var line = document.createElement('div');
    line.className = 'small text-muted';
    line.textContent = NOT_READ_TEXT;
    body.appendChild(line);
    showToast('danger', text);
  }

  // Reads a card's content. `quiet` (a refresh): the card keeps its content
  // while it is read, and keeps it when the read fails; else it shows the
  // loading line, and a failure says why in a toast. The answer of an older
  // read of the card is dropped.
  function loadSection(body, quiet) {
    var name = body.getAttribute('data-launcher-section');
    var token = (config.tokens[name] || 0) + 1;
    config.tokens[name] = token;
    if (!quiet) {
      body.innerHTML = config.loading;
    }
    var url = URLS.configSection + encodeURIComponent(name) + '/?path=' +
      encodeURIComponent(config.path);
    request('GET', url).then(function (answer) {
      if (config.tokens[name] !== token || (quiet && !canRefresh(body))) {
        return;
      }
      if (answer.ok && typeof answer.data.html === 'string') {
        drawSection(body, answer.data.html);
        showNotes(name, answer.data.notes);
      } else if (!quiet) {
        notRead(body, answer.data.error || statusText(answer.status));
      }
    }, function () {
      if (config.tokens[name] === token && !quiet) {
        notRead(body, NO_ANSWER);
      }
    }).catch(logError);
  }

  function reloadSection(name) {
    var body = config.root.querySelector('[data-launcher-section="' + name + '"]');
    if (body) {
      loadSection(body, true);
    }
  }

  // After toasts of /state/ (a job started or ended): the lists are read
  // again, once the toasts stop coming for a moment
  function refreshSoon() {
    if (!config) {
      return;
    }
    if (config.refreshTimer !== null) {
      clearTimeout(config.refreshTimer);
    }
    config.refreshTimer = setTimeout(function () {
      config.refreshTimer = null;
      var bodies = configSections(false);
      for (var i = 0; i < bodies.length; i++) {
        if (canRefresh(bodies[i])) {
          loadSection(bodies[i], true);
        }
      }
    }, REFRESH_MS);
  }

  // Another profile: its cards are read again, and the address names it
  function chooseConfigProfile() {
    config.path = config.select.value;
    config.root.setAttribute('data-launcher-path', config.path);
    try {
      window.history.replaceState(null, '', URLS.configuration + '?path=' +
        encodeURIComponent(config.path) + window.location.hash);
    } catch (e) {
      // the address stays; the page works without it
    }
    var bodies = configSections(true);
    for (var i = 0; i < bodies.length; i++) {
      loadSection(bodies[i], false);
    }
  }

  // Posts an action that starts a job: its toast says it is starting; the
  // job's own toast comes through /state/
  function startJob(fields, button, done) {
    button.disabled = true;
    request('POST', URLS.configRun, fields).then(function (answer) {
      if (answer.ok) {
        showToast('info', answer.data.text, actionKey(answer.data));
        if (done) {
          done();
        }
        pollSoon();
      } else if (!askRunning(answer, function (choice) {
        setField(fields, 'running', choice);
        startJob(fields, button, done);
      })) {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError).then(function () {
      button.disabled = false;
    });
  }

  // Make default: `rave profile set` answers in the request; the templates
  // are read again
  function makeDefault(button) {
    button.disabled = true;
    var fields = { path: config.path, name: button.getAttribute('data-launcher-name') || '' };
    request('POST', URLS.configMakeDefault, fields).then(function (answer) {
      if (!answer.ok) {
        showToast('danger', answer.data.error || statusText(answer.status));
      } else if (answer.data.saved === true) {
        showToast('success', answer.data.text);
      } else {
        showToast('warning', [answer.data.text].concat(problemsOf(answer.data)).join('\n'));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError).then(function () {
      button.disabled = false;
      reloadSection('templates');
    });
  }

  // A card's button (data-launcher-config="<action>")
  function configButton(button) {
    if (!confirmed(button)) {
      return;
    }
    var action = button.getAttribute('data-launcher-config');
    if (action === 'make_default') {
      makeDefault(button);
      return;
    }
    var fields;
    if (action === 'reinstall') {
      fields = new URLSearchParams();
      fields.append('action', action);
      fields.append('path', config.path);
      (button.getAttribute('data-launcher-names') || '').split(/\s+/).forEach(function (name) {
        if (name) {
          fields.append('name', name);
        }
      });
    } else {
      fields = { action: action, path: config.path };
      if (button.hasAttribute('data-launcher-name')) {
        fields.name = button.getAttribute('data-launcher-name');
      }
      if (button.hasAttribute('data-launcher-kind')) {
        fields.kind = button.getAttribute('data-launcher-kind');
      }
    }
    startJob(fields, button);
  }

  // A card's form (data-launcher-config-form="<action>"): its named fields
  // that are not disabled; a start that worked empties its package names
  function submitConfigForm(form) {
    var submit = form.querySelector('button[type="submit"]');
    if (!submit || submit.disabled) {
      return;
    }
    if (submit.getAttribute('aria-disabled') === 'true') {
      showToast('warning', submit.title);
      return;
    }
    var fields = { action: form.getAttribute('data-launcher-config-form'), path: config.path };
    for (var i = 0; i < form.elements.length; i++) {
      var input = form.elements[i];
      if (input.name && !input.disabled && input.tagName !== 'BUTTON') {
        fields[input.name] = input.value;
      }
    }
    startJob(fields, submit, function () {
      var names = form.elements.namedItem('names');
      if (names) {
        names.value = '';
      }
    });
  }

  // A button that does not apply (aria-disabled) says why in a toast: its
  // title. Restart (data-launcher-action) is done by the page's listener.
  function clickConfig(evt) {
    var target = evt.target;
    var button = target && typeof target.closest === 'function' ? target.closest('button') : null;
    if (!button) {
      return;
    }
    if (button.getAttribute('aria-disabled') === 'true') {
      evt.preventDefault();
      if (button.title) {
        showToast('warning', button.title);
      }
      return;
    }
    if (!button.disabled && button.hasAttribute('data-launcher-config')) {
      evt.preventDefault();
      configButton(button);
    }
  }

  function initConfiguration() {
    var root = document.getElementById('launcher_configuration');
    if (!root) {
      return;
    }
    var first = root.querySelector('[data-launcher-section]');
    config = {
      root: root,
      path: root.getAttribute('data-launcher-path') || '',
      select: document.getElementById('launcher_config_profile'),
      loading: first ? first.innerHTML : '',
      tokens: {},
      noted: {},
      refreshTimer: null
    };
    if (config.select) {
      config.select.addEventListener('change', chooseConfigProfile);
    }
    root.addEventListener('click', clickConfig);
    root.addEventListener('change', function (evt) {
      var target = evt.target;
      if (target && typeof target.hasAttribute === 'function' &&
          target.hasAttribute('data-launcher-method-select')) {
        showMethod(target.form);
      }
    });
    root.addEventListener('submit', function (evt) {
      var form = evt.target;
      if (form.hasAttribute('data-launcher-config-form')) {
        evt.preventDefault();
        submitConfigForm(form);
      }
    });
    var bodies = configSections(false);
    for (var i = 0; i < bodies.length; i++) {
      loadSection(bodies[i], false);
    }
  }

  // ---- Admin Tools -----------------------------------------------------------------

  var admin = null;

  function fieldLabel(form, name) {
    var input = form.elements.namedItem(name);
    var label = input && input.id ? form.querySelector('label[for="' + input.id + '"]') : null;
    return label ? label.textContent.trim() : name;
  }

  function clearMarks(form) {
    var marked = form.querySelectorAll('[aria-invalid="true"]');
    for (var i = 0; i < marked.length; i++) {
      marked[i].removeAttribute('aria-invalid');
    }
  }

  // What a form's POST refused, as one toast's text: the answer's error,
  // then a line a problem; the fields it names are marked
  function refusedText(form, data, status) {
    var lines = [data.error || statusText(status)];
    var errors = data.errors && typeof data.errors === 'object' ? data.errors : {};
    Object.keys(errors).forEach(function (name) {
      var input = form.elements.namedItem(name);
      if (input && typeof input.setAttribute === 'function') {
        input.setAttribute('aria-invalid', 'true');
      }
      [].concat(errors[name]).forEach(function (text) {
        lines.push(name === '__all__' ? String(text) : fieldLabel(form, name) + ': ' + text);
      });
    });
    return lines.join('\n');
  }

  // Launcher settings: Save posts the form
  function saveSettings(form) {
    var submit = form.querySelector('button[type="submit"]');
    if (!submit || submit.disabled) {
      return;
    }
    clearMarks(form);
    submit.disabled = true;
    request('POST', URLS.adminSettings, new FormData(form)).then(function (answer) {
      if (answer.ok) {
        showToast('success', answer.data.text);
        if (httpsUi) {
          refreshHttps();
        }
      } else {
        showToast('danger', refusedText(form, answer.data, answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError).then(function () {
      submit.disabled = false;
    });
  }

  // Users, Groups, Remote Servers and API Tokens after a change
  function showPeople(data) {
    var parts = {
      launcher_users: data.users_html,
      launcher_groups: data.groups_html,
      launcher_remotes: data.remotes_html,
      launcher_tokens: data.tokens_html
    };
    Object.keys(parts).forEach(function (id) {
      var box = document.getElementById(id);
      if (box && typeof parts[id] === 'string') {
        box.innerHTML = parts[id];
      }
    });
  }

  function showTokenReveal(rawToken, tokenName) {
    var dialog = document.getElementById('launcher_token_reveal');
    var input = document.getElementById('launcher_token_reveal_value');
    var title = document.getElementById('launcher_token_reveal_title');
    if (!dialog || !input) {
      return;
    }
    if (title) {
      title.textContent = tokenName ? ('API token: ' + tokenName) : 'New API token';
    }
    input.value = rawToken;
    openDialog(dialog);
    input.focus();
    input.select();
  }

  // The dialog of Add or Edit: it opens once its fields are there; the
  // answer of an older click is dropped
  function openAdminDialog(url) {
    var token = ++admin.token;
    request('GET', url).then(function (answer) {
      if (token !== admin.token) {
        return;
      }
      if (!answer.ok || typeof answer.data.html !== 'string') {
        showToast('danger', answer.data.error || statusText(answer.status));
        return;
      }
      admin.title.textContent = answer.data.title || '';
      admin.body.innerHTML = answer.data.html;
      admin.submit.textContent = answer.data.submit || 'Save';
      admin.url = answer.data.url || url;
      openDialog(admin.dialog);
      var first = admin.body.querySelector('input[type="text"], input:not([type]), select');
      if (first) {
        first.focus();
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  function submitAdminDialog(evt) {
    evt.preventDefault();
    var form = admin.form;
    if (admin.submit.disabled || !admin.url) {
      return;
    }
    clearMarks(form);
    admin.submit.disabled = true;
    request('POST', admin.url, new FormData(form)).then(function (answer) {
      if (answer.ok) {
        closeDialog(admin.dialog);
        showPeople(answer.data);
        showToast('success', answer.data.text);
        if (typeof answer.data.raw_token === 'string' && answer.data.raw_token) {
          showTokenReveal(answer.data.raw_token, answer.data.token_name || '');
        }
      } else {
        showToast('danger', refusedText(form, answer.data, answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError).then(function () {
      admin.submit.disabled = false;
    });
  }

  // Deactivate, Activate, Disable, Enable and Delete: at once
  function changePeople(url, fields) {
    request('POST', url, fields).then(function (answer) {
      if (answer.ok) {
        showPeople(answer.data);
        showToast('success', answer.data.text);
      } else {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  function adminButton(button) {
    var what = button.getAttribute('data-launcher-admin');
    var id = button.getAttribute('data-launcher-id') || '';
    var value = { value: button.getAttribute('data-launcher-value') || '' };
    if (what === 'user-add') {
      openAdminDialog(URLS.adminUser + 'add/');
    } else if (what === 'group-add') {
      openAdminDialog(URLS.adminGroup + 'add/');
    } else if (what === 'user-edit') {
      openAdminDialog(URLS.adminUser + id + '/');
    } else if (what === 'group-edit') {
      openAdminDialog(URLS.adminGroup + id + '/');
    } else if (what === 'user-active') {
      changePeople(URLS.adminUser + id + '/active/', value);
    } else if (what === 'group-enabled') {
      changePeople(URLS.adminGroup + id + '/enabled/', value);
    } else if (what === 'user-delete' && confirmed(button)) {
      changePeople(URLS.adminUser + id + '/delete/', {});
    } else if (what === 'group-delete' && confirmed(button)) {
      changePeople(URLS.adminGroup + id + '/delete/', {});
    } else if (what === 'remote-add') {
      openAdminDialog(URLS.toolsRemote + 'add/');
    } else if (what === 'remote-edit') {
      openAdminDialog(URLS.toolsRemote + encodeURIComponent(id) + '/');
    } else if (what === 'remote-test') {
      changePeople(URLS.toolsRemote + encodeURIComponent(id) + '/test/', {});
    } else if (what === 'remote-delete' && confirmed(button)) {
      changePeople(URLS.toolsRemote + encodeURIComponent(id) + '/delete/', {});
    } else if (what === 'token-add') {
      openAdminDialog(URLS.toolsToken + 'add/');
    } else if (what === 'token-revoke' && confirmed(button)) {
      changePeople(URLS.toolsToken + encodeURIComponent(id) + '/revoke/', {});
    }
  }

  function initAdminTools() {
    var root = document.getElementById('launcher_admin_tools');
    var dialog = document.getElementById('launcher_admin_dialog');
    if (!root || !dialog) {
      return;
    }
    admin = {
      dialog: dialog,
      form: dialog.querySelector('form'),
      title: document.getElementById('launcher_admin_dialog_title'),
      body: dialog.querySelector('[data-launcher-admin-body]'),
      submit: dialog.querySelector('button[type="submit"]'),
      url: '',
      token: 0
    };
    admin.form.addEventListener('submit', submitAdminDialog);
    root.addEventListener('click', function (evt) {
      var target = evt.target;
      var button = target && typeof target.closest === 'function'
        ? target.closest('[data-launcher-admin]') : null;
      if (!button) {
        return;
      }
      evt.preventDefault();
      if (button.getAttribute('aria-disabled') === 'true') {
        if (button.title) {
          showToast('warning', button.title);
        }
        return;
      }
      if (!button.disabled) {
        adminButton(button);
      }
    });
    var settingsForm = document.getElementById('launcher_settings_form');
    if (settingsForm) {
      settingsForm.addEventListener('submit', function (evt) {
        evt.preventDefault();
        saveSettings(settingsForm);
      });
    }
    var copyToken = document.querySelector('[data-launcher-copy-token]');
    if (copyToken) {
      copyToken.addEventListener('click', function () {
        var input = document.getElementById('launcher_token_reveal_value');
        if (!input || !input.value) {
          return;
        }
        var text = input.value;
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(text).then(function () {
            showToast('success', 'Copied API token.');
          }, function () {
            copyByCommand(text);
            showToast('success', 'Copied API token.');
          });
        } else {
          copyByCommand(text);
          showToast('success', 'Copied API token.');
        }
      });
    }
  }

  // ---- HTTPS (Admin Tools, Launcher settings) ----------------------------------

  var httpsUi = null;
  var HTTPS_MODES = {
    request: { title: 'Request an HTTPS certificate', submit: 'Request',
      url: URLS.httpsRequest },
    'update-ip': { title: 'Point the name at another address', submit: 'Update',
      url: URLS.httpsUpdate }
  };

  function showHttps(data) {
    var box = document.getElementById('launcher_https');
    if (box && typeof data.html === 'string') {
      box.innerHTML = data.html;
    }
  }

  function refreshHttps() {
    request('GET', URLS.httpsStatus).then(function (answer) {
      if (answer.ok) {
        showHttps(answer.data);
      }
    }, function () {}).catch(logError);
  }

  // The dialog opens once its body is there; the answer of an older click
  // is dropped
  function openHttps(mode) {
    var token = ++httpsUi.token;
    request('GET', URLS.httpsStatus).then(function (answer) {
      if (token !== httpsUi.token) {
        return;
      }
      if (!answer.ok || typeof answer.data.dialog !== 'string') {
        showToast('danger', answer.data.error || statusText(answer.status));
        return;
      }
      showHttps(answer.data);
      httpsUi.mode = HTTPS_MODES[mode] ? mode : 'request';
      httpsUi.title.textContent = HTTPS_MODES[httpsUi.mode].title;
      httpsUi.submit.textContent = HTTPS_MODES[httpsUi.mode].submit;
      httpsUi.body.innerHTML = answer.data.dialog;
      httpsUi.submit.disabled = !httpsUi.body.querySelector('select[name="address"]');
      openDialog(httpsUi.dialog);
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  function submitHttps(evt) {
    evt.preventDefault();
    if (httpsUi.submit.disabled) {
      return;
    }
    httpsUi.submit.disabled = true;
    request('POST', HTTPS_MODES[httpsUi.mode].url, new FormData(httpsUi.form)).then(function (answer) {
      if (answer.ok) {
        closeDialog(httpsUi.dialog);
        var key = actionKey(answer.data);
        showToast('info', answer.data.text, key);
        if (key) {
          actionDone[key] = refreshHttps;
        }
        pollSoon();
      } else {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      showToast('danger', NO_ANSWER);
    }).catch(logError).then(function () {
      httpsUi.submit.disabled = false;
    });
  }

  function initHttps() {
    var dialog = document.getElementById('launcher_https_dialog');
    var box = document.getElementById('launcher_https');
    if (!dialog || !box) {
      return;
    }
    httpsUi = {
      dialog: dialog,
      form: dialog.querySelector('form'),
      title: document.getElementById('launcher_https_dialog_title'),
      body: dialog.querySelector('[data-launcher-https-body]'),
      submit: dialog.querySelector('button[type="submit"]'),
      mode: 'request',
      token: 0
    };
    httpsUi.form.addEventListener('submit', submitHttps);
    box.addEventListener('click', function (evt) {
      var target = evt.target;
      var button = target && typeof target.closest === 'function'
        ? target.closest('[data-launcher-https]') : null;
      if (button) {
        evt.preventDefault();
        openHttps(button.getAttribute('data-launcher-https'));
      }
    });
    var select = document.querySelector('#launcher_settings_form select[name="HTTPS"]');
    if (select) {
      select.addEventListener('change', function () {
        var state = box.querySelector('[data-launcher-https-valid]');
        if (select.value === 'yes' && state &&
            state.getAttribute('data-launcher-https-valid') !== '1') {
          openHttps('request');
        }
      });
    }
  }

  // ---- the About page ----------------------------------------------------------

  // The module buttons come from /about/modules/; a button's dialog from
  // /about/module/<id>/. The dialog opens once its content is there; the
  // answer of an older click is dropped.
  var about = null;

  function loadModules(body) {
    request('GET', URLS.aboutModules).then(function (answer) {
      if (answer.ok && typeof answer.data.html === 'string') {
        body.innerHTML = answer.data.html;
        (Array.isArray(answer.data.notes) ? answer.data.notes : []).forEach(function (text) {
          if (text) {
            showToast('warning', text);
          }
        });
      } else {
        notRead(body, answer.data.error || statusText(answer.status));
      }
    }, function () {
      notRead(body, NO_ANSWER);
    }).catch(logError);
  }

  function showModule(button) {
    var ident = button.getAttribute('data-launcher-module');
    var token = ++about.token;
    button.setAttribute('aria-busy', 'true');
    request('GET', URLS.aboutModule + encodeURIComponent(ident) + '/').then(function (answer) {
      button.removeAttribute('aria-busy');
      if (token !== about.token) {
        return;
      }
      if (answer.ok && typeof answer.data.html === 'string') {
        about.body.innerHTML = answer.data.html;
        openDialog(about.dialog);
      } else {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      button.removeAttribute('aria-busy');
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  function openLogs() {
    request('POST', URLS.aboutOpenLogs, {}).then(function (answer) {
      showToast(answer.ok ? 'success' : 'danger',
        answer.data.text || answer.data.error || statusText(answer.status), 'open-logs');
    }, function () {
      showToast('danger', NO_ANSWER, 'open-logs');
    }).catch(logError);
  }

  function initAbout() {
    var root = document.getElementById('launcher_about');
    var dialog = document.getElementById('launcher_module');
    if (!root || !dialog) {
      return;
    }
    about = {
      dialog: dialog,
      body: dialog.querySelector('[data-launcher-module-body]'),
      token: 0
    };
    root.addEventListener('click', function (evt) {
      var target = evt.target;
      if (!target || typeof target.closest !== 'function') {
        return;
      }
      var button = target.closest('[data-launcher-module]');
      if (button) {
        evt.preventDefault();
        showModule(button);
      } else if (target.closest('[data-launcher-open-logs]')) {
        evt.preventDefault();
        openLogs();
      }
    });
    var modules = root.querySelector('[data-launcher-about-modules]');
    if (modules) {
      loadModules(modules);
    }
  }

  // ---- the Comments page ----------------------------------------------------------

  // The table comes from the launcher's index of comments (/comments/table/),
  // never from the comments' files. It is drawn again when a filter or the
  // page changes, after Update (which reads the comment folders first) and
  // after an action that changed it; and by itself every minute, but only
  // while no filter is set and the tab is visible. Ticked rows are kept by
  // id across pages and redraws; "Select all N matching" stands for every
  // comment that matches the filters, on all pages: the launcher applies the
  // filters again itself. A change of the filters unticks everything, so a
  // bulk action never takes a row that is no longer shown. The Server menu
  // shows the comments of a remote server instead: the same requests, under
  // /comments/remote/<name>/, which this Mac's launcher passes on to it.
  var REDRAW_MS = 60000;
  var commentsUi = null;

  // Where the comments are read from: this Mac's, or those of the remote
  // server the Server menu chose
  function commentsBase() {
    return commentsUi.server
      ? URLS.comments + 'remote/' + encodeURIComponent(commentsUi.server) + '/'
      : URLS.comments;
  }

  function commentFilters() {
    var params = new URLSearchParams();
    var form = commentsUi.form;
    ['from', 'to', 'subject'].forEach(function (name) {
      var value = form.elements.namedItem(name).value;
      if (value) {
        params.append(name, value);
      }
    });
    var tags = form.querySelectorAll('input[name="tag"]:checked');
    for (var i = 0; i < tags.length; i++) {
      params.append('tag', tags[i].value);
    }
    if (form.elements.namedItem('archived').checked) {
      params.append('archived', '1');
    }
    return params;
  }

  // What a bulk action is about: the ticked ids, or the filters with all=1
  function commentSelection() {
    var params;
    if (commentsUi.allMatching) {
      params = commentFilters();
      params.append('all', '1');
    } else {
      params = new URLSearchParams();
      params.append('ids', Object.keys(commentsUi.ticked).join(','));
    }
    return params;
  }

  function showTagCount() {
    var count = commentsUi.form.querySelectorAll('input[name="tag"]:checked').length;
    commentsUi.tagCount.textContent = count ? '(' + count + ')' : '';
  }

  function markOpenComment() {
    var rows = commentsUi.box.querySelectorAll('tr[data-launcher-comment]');
    for (var i = 0; i < rows.length; i++) {
      rows[i].classList.toggle('table-active',
        rows[i].getAttribute('data-launcher-comment') === commentsUi.open);
    }
  }

  // The ticks of the rows shown, the count of ticked comments, and whether
  // the bulk buttons apply
  function syncComments() {
    var all = commentsUi.allMatching;
    var rows = commentsUi.box.querySelectorAll('[data-launcher-comment-tick]');
    var onPage = 0;
    for (var i = 0; i < rows.length; i++) {
      var on = all || !!commentsUi.ticked[rows[i].value];
      rows[i].checked = on;
      rows[i].disabled = all;
      if (on) {
        onPage++;
      }
    }
    var pageTick = commentsUi.box.querySelector('[data-launcher-comments-tick-page]');
    if (pageTick) {
      pageTick.checked = rows.length > 0 && onPage === rows.length;
      pageTick.disabled = all;
    }
    commentsUi.all.checked = all;
    commentsUi.all.disabled = commentsUi.count === 0;
    commentsUi.total.textContent = String(commentsUi.count);
    var number = all ? commentsUi.count : Object.keys(commentsUi.ticked).length;
    commentsUi.tickedText.textContent = number ? plural(number, 'comment') + ' ticked' : '';
    var buttons = commentsUi.root.querySelectorAll(
      '[data-launcher-comments="archive"], [data-launcher-comments="unarchive"], ' +
      '[data-launcher-comments="export"], [data-launcher-comments="report"]');
    for (var j = 0; j < buttons.length; j++) {
      buttons[j].disabled = number === 0;
    }
    var reportMenu = commentsUi.root.querySelector('[data-launcher-comments-report-menu]');
    if (reportMenu) {
      reportMenu.classList.toggle('launcher-menu-disabled', number === 0);
      var summary = reportMenu.querySelector('summary');
      if (summary) {
        summary.setAttribute('aria-disabled', number === 0 ? 'true' : 'false');
        summary.tabIndex = number === 0 ? -1 : 0;
      }
      if (number === 0) {
        reportMenu.removeAttribute('open');
      }
    }
  }

  function showLastReport(url) {
    var link = commentsUi.lastReport;
    if (typeof url !== 'string' || !link) {
      return;
    }
    link.hidden = !url;
    link.setAttribute('href', url);
  }

  // The tags and subjects the filters offer, when they changed; a ticked
  // tag or a chosen subject that is no longer offered stays, so that it can
  // be taken away
  function showCommentMenus(tags, subjects) {
    var form = commentsUi.form;
    if (Array.isArray(tags)) {
      var ticked = {};
      var boxes = form.querySelectorAll('input[name="tag"]:checked');
      for (var i = 0; i < boxes.length; i++) {
        ticked[boxes[i].value] = true;
      }
      var names = tags.filter(function (tag) {
        return typeof tag === 'string';
      });
      Object.keys(ticked).forEach(function (tag) {
        if (names.indexOf(tag) < 0) {
          names.push(tag);
        }
      });
      var signature = JSON.stringify(names);
      if (signature !== commentsUi.tagsDrawn) {
        commentsUi.tagsDrawn = signature;
        var list = commentsUi.tagList;
        list.textContent = '';
        if (!names.length) {
          var none = document.createElement('span');
          none.className = 'small text-muted';
          none.textContent = 'No comment has a tag yet.';
          list.appendChild(none);
        }
        names.forEach(function (tag) {
          var label = document.createElement('label');
          label.className = 'form-check';
          var box = document.createElement('input');
          box.type = 'checkbox';
          box.className = 'form-check-input';
          box.name = 'tag';
          box.value = tag;
          box.checked = !!ticked[tag];
          var text = document.createElement('span');
          text.className = 'form-check-label';
          text.textContent = tag;
          label.appendChild(box);
          label.appendChild(text);
          list.appendChild(label);
        });
      }
    }
    if (Array.isArray(subjects)) {
      var select = form.elements.namedItem('subject');
      var chosen = select.value;
      var chosenLabel = select.selectedIndex >= 0 ? select.options[select.selectedIndex].text : '';
      var items = subjects.filter(function (item) {
        return item && typeof item.key === 'string';
      });
      if (chosen && !items.some(function (item) { return item.key === chosen; })) {
        items.push({ key: chosen, label: chosenLabel });
      }
      var drawn = JSON.stringify(items);
      if (drawn !== commentsUi.subjectsDrawn) {
        commentsUi.subjectsDrawn = drawn;
        select.textContent = '';
        [{ key: '', label: 'All' }].concat(items).forEach(function (item) {
          var option = document.createElement('option');
          option.value = item.key;
          option.textContent = String(item.label || item.key);
          select.appendChild(option);
        });
        select.value = chosen;
      }
    }
    showTagCount();
  }

  function drawComments(data) {
    commentsUi.box.innerHTML = data.html;
    commentsUi.page = typeof data.page === 'number' ? data.page : 1;
    commentsUi.count = typeof data.count === 'number' ? data.count : 0;
    commentsUi.drawn = Date.now();
    if (typeof data.updated === 'string') {
      commentsUi.updated.textContent = data.updated || 'not yet';
    }
    showLastReport(data.last_report);
    showCommentMenus(data.tags, data.subjects);
    if (!commentsUi.count) {
      commentsUi.allMatching = false;
      commentsUi.ticked = {};
    } else if (commentsUi.page === 1) {
      var shown = commentsUi.box.querySelectorAll('[data-launcher-comment-tick]');
      if (shown.length >= commentsUi.count) {
        var present = {};
        for (var i = 0; i < shown.length; i++) {
          present[shown[i].value] = true;
        }
        Object.keys(commentsUi.ticked).forEach(function (id) {
          if (!present[id]) {
            delete commentsUi.ticked[id];
          }
        });
      }
    }
    markOpenComment();
    syncComments();
  }

  // Draws the table again: `page` (else the one shown); `update` reads the
  // comment folders first (Update); `quiet` says nothing when it fails (the
  // redraw of every minute, or one that follows an action's own answer)
  function loadComments(options) {
    options = options || {};
    var token = ++commentsUi.token;
    commentsUi.loading++;
    var params = commentFilters();
    params.append('page', String(options.page || commentsUi.page));
    var asked = options.update
      ? request('POST', commentsBase() + 'update/', params)
      : request('GET', commentsBase() + 'table/?' + params.toString());
    return asked.then(function (answer) {
      commentsUi.loading--;
      if (options.update && answer.ok && answer.data.text) {
        showToast('success', answer.data.text, 'comments-update');
      }
      // A newer request counts: the filters changed meanwhile
      if (token !== commentsUi.token) {
        // The scan just finished: redraw once so the newer view sees it
        if (options.update && answer.ok) {
          loadComments({ quiet: true });
        }
        return;
      }
      if (answer.ok && typeof answer.data.html === 'string') {
        drawComments(answer.data);
      } else if (!options.quiet) {
        showToast('danger', answer.data.error || statusText(answer.status), 'comments-table');
      }
    }, function () {
      commentsUi.loading--;
      if (!options.quiet) {
        showToast('danger', NO_ANSWER, 'comments-table');
      }
    }).catch(logError);
  }

  function scheduleCommentRedraw() {
    if (commentsUi.timer !== null) {
      clearTimeout(commentsUi.timer);
    }
    commentsUi.timer = setTimeout(redrawComments, REDRAW_MS);
  }

  // Every minute: only with no filter set, never in a background tab
  // (commentsVisible() draws it when the tab shows again), and not while
  // the table is being read (its answer would be dropped for this one)
  function redrawComments() {
    commentsUi.timer = null;
    if (document.visibilityState === 'visible' && commentFilters().toString() === '' &&
        !commentsUi.loading) {
      loadComments({ quiet: true });
    }
    scheduleCommentRedraw();
  }

  function commentsVisible() {
    if (commentsUi && Date.now() - commentsUi.drawn >= REDRAW_MS) {
      redrawComments();
    }
  }

  function filtersChanged() {
    commentsUi.ticked = {};
    commentsUi.allMatching = false;
    showTagCount();
    loadComments({ page: 1 });
  }

  // Another choice in the Server menu ("" for this Mac): its comments from
  // the first page, with no filter set, nothing ticked and the panel
  // closed. The rows shown go at once: a click on one of them would open
  // the comment of the same number on the other server. The address keeps
  // the choice (?server=), so that a reload stays on it.
  function switchServer(name) {
    commentsUi.server = name;
    try {
      var address = new URL(window.location.href);
      if (name) {
        address.searchParams.set('server', name);
      } else {
        address.searchParams.delete('server');
      }
      window.history.replaceState(window.history.state, '',
        address.pathname + address.search + address.hash);
    } catch (e) {
      logError(e);
    }
    setCommentOpen(false);
    commentsUi.form.reset();
    showLastReport('');
    commentsUi.box.textContent = '';
    var note = document.createElement('p');
    note.className = 'text-muted my-1';
    note.setAttribute('data-launcher-comments-note', '');
    note.textContent = name ? 'Reading the comments of ' + name + '...' : 'Reading the comments...';
    commentsUi.box.appendChild(note);
    commentsUi.count = 0;
    commentsUi.page = 1;
    filtersChanged();
    syncComments();
  }

  // -- the panel of one comment

  function setCommentOpen(open) {
    document.body.classList.toggle('launcher-comment-open', open);
    commentsUi.drawer.setAttribute('aria-hidden', open ? 'false' : 'true');
    if (!open) {
      // a closed panel shows no comment: its buttons and forms do nothing
      commentsUi.open = null;
      // the answer of a comment still being read is dropped
      commentsUi.openToken++;
      markOpenComment();
    }
  }

  // The panel's content. commentsUi.open is the comment the panel shows,
  // read from the content itself: the one its buttons and forms act on,
  // never a comment that was asked for and could not be shown.
  function showComment(data) {
    commentsUi.body.innerHTML = data.html;
    var root = commentsUi.body.querySelector('[data-launcher-comment-id]');
    commentsUi.title.textContent = (root && root.getAttribute('data-launcher-comment-title')) || 'Comment';
    commentsUi.open = root ? root.getAttribute('data-launcher-comment-id') : null;
    markOpenComment();
  }

  // Opens the panel on a comment, or reads it again (`keep`: where the panel
  // was scrolled to stays). Until the answer is shown, the panel and
  // commentsUi.open stay on the comment shown before.
  function openComment(id, keep) {
    var token = ++commentsUi.openToken;
    request('GET', commentsBase() + encodeURIComponent(id) + '/').then(function (answer) {
      if (token !== commentsUi.openToken) {
        return;
      }
      if (answer.ok && typeof answer.data.html === 'string') {
        var top = commentsUi.body.scrollTop;
        showComment(answer.data);
        commentsUi.body.scrollTop = keep ? top : 0;
        setCommentOpen(true);
      } else {
        // gone, or no longer the person's to see: the table says the same
        showToast('danger', answer.data.error || statusText(answer.status));
        setCommentOpen(false);
        loadComments({ quiet: true });
      }
    }, function () {
      // the panel keeps the comment it shows
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  // A POST about comments: `done(data)` when it worked, else a toast
  // `refused(answer)`, when given, sees an answer that is not ok first: true
  // when it took care of it (no toast then)
  function commentPost(url, fields, button, done, refused) {
    if (button) {
      button.disabled = true;
    }
    var restore = function () {
      if (button) {
        button.disabled = false;
        if (commentsUi && commentsUi.root.contains(button)) {
          syncComments();
        }
      }
    };
    request('POST', url, fields).then(function (answer) {
      restore();
      if (answer.ok) {
        done(answer.data);
      } else if (!(refused && refused(answer))) {
        showToast('danger', answer.data.error || statusText(answer.status));
      }
    }, function () {
      restore();
      showToast('danger', NO_ANSWER);
    }).catch(logError);
  }

  // Edit of the comment or of a reply: its form in place of its text
  function toggleCommentForm(part, editing) {
    var form = part.querySelector('[data-launcher-comment-form]');
    if (!form) {
      return;
    }
    var text = part.querySelector('.launcher-comment-text');
    var button = part.querySelector('[data-launcher-comment-do="edit"]');
    form.hidden = !editing;
    if (text) {
      text.hidden = editing;
    }
    if (button) {
      button.hidden = editing;
    }
    if (editing) {
      var area = form.querySelector('textarea');
      if (area) {
        area.focus();
      }
    } else {
      form.reset();
    }
  }

  // Save of the comment's form (edit) or of a reply's (reply): the answer
  // is the panel again
  function submitComment(form) {
    var id = commentsUi.open;
    var kind = form.getAttribute('data-launcher-comment-form');
    if (!id || (kind !== 'edit' && kind !== 'reply')) {
      return;
    }
    var submit = form.querySelector('[type="submit"]');
    if (submit && submit.disabled) {
      return;
    }
    var base = commentsBase();
    var url = base + encodeURIComponent(id) + '/' + kind + '/';
    commentPost(url, new URLSearchParams(new FormData(form)), submit,
      function (data) {
        // the panel still shows that comment (the same number on another
        // server is another comment)
        if (commentsUi.open === id && commentsBase() === base && typeof data.html === 'string') {
          var top = commentsUi.body.scrollTop;
          showComment(data);
          commentsUi.body.scrollTop = top;
        }
        showToast('success', data.text, 'comment-saved');
        loadComments({ quiet: true });
      });
  }

  function archiveComments(params, archive, button, done) {
    params.append('archive', archive ? '1' : '0');
    commentPost(commentsBase() + 'archive/', params, button, function (data) {
      showToast('success', data.text, 'comments-archive');
      done();
    });
  }

  // The browser opens the zip's address: the page stays, the download starts
  function exportComments(params) {
    window.location.assign(commentsBase() + 'export/?' + params.toString());
  }

  // A report is made in the background: its toast (of /state/) says when it
  // is ready, and then its download starts, if this page is still open
  function reportComments(params, format, button) {
    params.append('format', format);
    var base = commentsBase();
    commentPost(base + 'report/', params, button, function (data) {
      var key = actionKey(data);
      showToast('info', data.text, key);
      if (key && typeof data.url === 'string') {
        onActionDone(key, function (toast) {
          if (toast && toast.level === 'success') {
            // the link is of the comments shown: those of the same server
            if (commentsUi && commentsBase() === base) {
              showLastReport(data.url);
            }
            window.location.assign(data.url);
          }
        });
      }
      pollSoon();
    });
  }

  // Reproduce: the launcher starts a session; the toast of that action
  // names its job, and the job's toast, once the session runs, where
  // (commentsToast()). A 409 with choices asks for the profile first
  // (askReproduceProfile()), and the choice is posted to the same address.
  function reproduceComment(button, url, profile) {
    url = url || commentsBase() + encodeURIComponent(commentsUi.open) + '/reproduce/';
    var fields = profile ? { profile: profile } : {};
    var refused = function (answer) {
      return askReproduceProfile(answer, function (choice) {
        reproduceComment(button, url, choice);
      });
    };
    commentPost(url, fields, button, function (data) {
      var key = actionKey(data);
      showToast('info', data.text, key);
      if (key) {
        onActionDone(key, function (toast) {
          if (toast && toast.job && toast.level !== 'danger') {
            commentsUi.jobs[toast.job] = true;
            if (Object.prototype.hasOwnProperty.call(recentJobToasts, toast.job)) {
              var finished = recentJobToasts[toast.job];
              delete recentJobToasts[toast.job];
              commentsToast(finished);
            }
          }
        });
      }
      pollSoon();
    }, refused);
  }

  // The profile of a Reproduce: the function `again(name)` that
  // askReproduceProfile() was given, while its dialog is open
  var reproduceAsked = null;

  // True when `answer` (409 {error, choices}) asks which profile: the dialog
  // lists the choices, the person's default selected, and Start runs
  // `again(name)`; Cancel runs nothing
  function askReproduceProfile(answer, again) {
    var dialog = document.getElementById('launcher_reproduce_profile');
    var choices = answer.data ? answer.data.choices : null;
    if (!dialog || answer.status !== 409 || !Array.isArray(choices) || !choices.length) {
      return false;
    }
    dialog.querySelector('[data-launcher-reproduce-profile-text]').textContent =
      String(answer.data.error || '');
    var select = dialog.querySelector('select');
    select.textContent = '';
    for (var i = 0; i < choices.length; i++) {
      var item = choices[i] || {};
      var name = String(item.name || '');
      if (!name) {
        continue;
      }
      var option = document.createElement('option');
      option.value = name;
      option.textContent = String(item.label || name);
      option.selected = item['default'] === true;
      select.appendChild(option);
    }
    if (!select.options.length) {
      return false;
    }
    reproduceAsked = again;
    openDialog(dialog);
    select.focus();
    return true;
  }

  function initReproduceProfile() {
    var dialog = document.getElementById('launcher_reproduce_profile');
    if (!dialog) {
      return;
    }
    var form = dialog.querySelector('form');
    form.addEventListener('submit', function (evt) {
      evt.preventDefault();
      var again = reproduceAsked;
      var choice = form.querySelector('select').value;
      reproduceAsked = null;
      closeDialog(dialog);
      if (again && choice) {
        again(choice);
      }
    });
    dialog.addEventListener('close', function () {
      reproduceAsked = null;
    });
  }

  // The notice is in the card and in the panel, which covers part of the
  // card while it is open: both say the same, and close together
  function showCommentNotice(text, url) {
    var notices = document.querySelectorAll('[data-launcher-comments-notice]');
    for (var i = 0; i < notices.length; i++) {
      var notice = notices[i];
      if (url) {
        notice.querySelector('[data-launcher-comments-notice-text]').textContent = text;
        var link = notice.querySelector('[data-launcher-comments-notice-link]');
        link.textContent = url;
        link.setAttribute('href', url);
      }
      notice.hidden = !url;
    }
  }

  // Every toast of /state/ passes here. The session that Reproduce started
  // runs: its toast goes after 2 s, so the page keeps the address, as a link,
  // until it is closed.
  function commentsToast(toast) {
    if (!commentsUi || !toast || !toast.job || !commentsUi.jobs[toast.job]) {
      return;
    }
    if (toast.level === 'danger' ||
        (toast.level === 'info' && /\bwas stopped\b/.test(String(toast.text || '')))) {
      delete commentsUi.jobs[toast.job];
      return;
    }
    var found = /https?:\/\/[^\s<>"]+/.exec(String(toast.text || ''));
    if (toast.level !== 'success' || !found) {
      return;
    }
    delete commentsUi.jobs[toast.job];
    showCommentNotice('The new session runs with the comment\'s settings:',
      found[0].replace(/[.,;:!?)\]]+$/, ''));
  }

  // -- clicks and changes

  // The buttons of the card: Update, Clear filters, the bulk actions
  function commentsButton(button) {
    var what = button.getAttribute('data-launcher-comments');
    var afterBulk = function () {
      commentsUi.ticked = {};
      commentsUi.allMatching = false;
      syncComments();
      loadComments();
      if (commentsUi.open) {
        openComment(commentsUi.open, true);
      }
    };
    if (what === 'update') {
      button.disabled = true;
      loadComments({ update: true }).then(function () {
        button.disabled = false;
      });
    } else if (what === 'clear') {
      commentsUi.form.reset();
      filtersChanged();
    } else if (what === 'archive' || what === 'unarchive') {
      archiveComments(commentSelection(), what === 'archive', button, afterBulk);
    } else if (what === 'export') {
      exportComments(commentSelection());
    } else if (what === 'report') {
      reportComments(commentSelection(), button.getAttribute('data-launcher-format') || 'html', button);
      var menu = button.closest('details');
      if (menu) {
        menu.removeAttribute('open');
      }
    } else if (what === 'notice-close') {
      showCommentNotice('', '');
    }
  }

  function clickComments(evt) {
    var target = evt.target;
    if (!target || typeof target.closest !== 'function') {
      return;
    }
    var button = target.closest('[data-launcher-comments]');
    if (button) {
      evt.preventDefault();
      if (!button.disabled) {
        commentsButton(button);
      }
      return;
    }
    var page = target.closest('[data-launcher-comments-goto]');
    if (page) {
      var number = parseInt(page.getAttribute('data-launcher-comments-goto'), 10);
      if (!isNaN(number)) {
        loadComments({ page: number });
      }
      return;
    }
    // A tick, a link, a menu: not a click on the row
    if (target.closest('input, a, button, label, summary')) {
      return;
    }
    var row = target.closest('tr[data-launcher-comment]');
    if (row) {
      openComment(row.getAttribute('data-launcher-comment'));
    }
  }

  function changeComments(evt) {
    var target = evt.target;
    if (!target || typeof target.matches !== 'function') {
      return;
    }
    if (target.matches('[data-launcher-comment-tick]')) {
      if (target.checked) {
        commentsUi.ticked[target.value] = true;
      } else {
        delete commentsUi.ticked[target.value];
      }
      syncComments();
    } else if (target.matches('[data-launcher-comments-tick-page]')) {
      var rows = commentsUi.box.querySelectorAll('[data-launcher-comment-tick]');
      for (var i = 0; i < rows.length; i++) {
        if (target.checked) {
          commentsUi.ticked[rows[i].value] = true;
        } else {
          delete commentsUi.ticked[rows[i].value];
        }
      }
      syncComments();
    } else if (target === commentsUi.all) {
      commentsUi.allMatching = target.checked;
      commentsUi.ticked = {};
      syncComments();
    } else if (commentsUi.form.contains(target)) {
      filtersChanged();
    }
  }

  // The buttons of the panel
  function clickComment(evt) {
    var target = evt.target;
    if (!target || typeof target.closest !== 'function') {
      return;
    }
    if (target.closest('[data-launcher-comment-close]')) {
      setCommentOpen(false);
      return;
    }
    if (target.closest('[data-launcher-comments="notice-close"]')) {
      showCommentNotice('', '');
      return;
    }
    var button = target.closest('[data-launcher-comment-do]');
    var id = commentsUi.open;
    if (!button || !id) {
      return;
    }
    evt.preventDefault();
    if (button.getAttribute('aria-disabled') === 'true') {
      showToast('info', button.getAttribute('title') || '');
      return;
    }
    var what = button.getAttribute('data-launcher-comment-do');
    var part = button.closest('[data-launcher-comment-part]');
    var one = new URLSearchParams();
    one.append('ids', id);
    if (what === 'edit' && part) {
      toggleCommentForm(part, true);
    } else if (what === 'cancel' && part) {
      toggleCommentForm(part, false);
    } else if (what === 'archive' || what === 'unarchive') {
      archiveComments(one, what === 'archive', button, function () {
        delete commentsUi.ticked[id];
        loadComments({ quiet: true });
        if (commentsUi.open === id) {
          openComment(id, true);
        }
      });
    } else if (what === 'export') {
      exportComments(one);
    } else if (what === 'report') {
      reportComments(one, 'html', button);
    } else if (what === 'reproduce') {
      reproduceComment(button);
    }
  }

  // A menu (<details class="launcher-menu">) closes at a click outside it
  function closeMenus(evt) {
    var menus = document.querySelectorAll('details.launcher-menu[open]');
    for (var i = 0; i < menus.length; i++) {
      if (!menus[i].contains(evt.target)) {
        menus[i].removeAttribute('open');
      }
    }
  }

  function initComments() {
    var root = document.getElementById('launcher_comments');
    var box = document.getElementById('launcher_comments_table');
    var drawer = document.getElementById('launcher_comment');
    if (!root || !box || !drawer) {
      return;
    }
    var foot = box.querySelector('[data-launcher-comments-count]');
    commentsUi = {
      root: root,
      box: box,
      drawer: drawer,
      form: root.querySelector('[data-launcher-comments-filters]'),
      all: root.querySelector('[data-launcher-comments-all]'),
      total: root.querySelector('[data-launcher-comments-total]'),
      tickedText: root.querySelector('[data-launcher-comments-ticked]'),
      tagList: root.querySelector('[data-launcher-comments-tag-list]'),
      tagCount: root.querySelector('[data-launcher-comments-tag-count]'),
      updated: root.querySelector('[data-launcher-comments-updated]'),
      lastReport: root.querySelector('[data-launcher-comments-last-report]'),
      title: drawer.querySelector('[data-launcher-comment-title]'),
      body: drawer.querySelector('[data-launcher-comment-body]'),
      // the ids of the ticked comments, on any page
      ticked: {},
      allMatching: false,
      page: foot ? parseInt(foot.getAttribute('data-launcher-comments-page'), 10) || 1 : 1,
      count: foot ? parseInt(foot.getAttribute('data-launcher-comments-count'), 10) || 0 : 0,
      drawn: Date.now(),
      token: 0,
      // the table requests on their way
      loading: 0,
      // the id of the comment in the panel
      open: null,
      openToken: 0,
      timer: null,
      // the jobs of the sessions Reproduce started, until they run
      jobs: {},
      tagsDrawn: '',
      subjectsDrawn: '',
      // the remote server whose comments are shown ("" for this Mac's)
      server: ''
    };
    // A page that the browser brings back (Back) keeps its form's values
    commentsUi.form.reset();
    // The Server menu shows what the page was drawn for (?server=), not a
    // choice the browser kept from before a reload
    var serverMenu = root.querySelector('[data-launcher-comments-server]');
    if (serverMenu) {
      for (var k = 0; k < serverMenu.options.length; k++) {
        if (serverMenu.options[k].defaultSelected) {
          serverMenu.value = serverMenu.options[k].value;
        }
      }
      commentsUi.server = serverMenu.value;
      serverMenu.addEventListener('change', function () {
        switchServer(serverMenu.value);
      });
    }
    root.addEventListener('click', clickComments);
    root.addEventListener('change', changeComments);
    root.addEventListener('keydown', function (evt) {
      var row = evt.target && evt.target.matches && evt.target.matches('tr[data-launcher-comment]')
        ? evt.target : null;
      if (row && evt.key === 'Enter') {
        openComment(row.getAttribute('data-launcher-comment'));
      }
    });
    commentsUi.form.addEventListener('submit', function (evt) {
      evt.preventDefault();
    });
    drawer.addEventListener('click', clickComment);
    drawer.addEventListener('submit', function (evt) {
      evt.preventDefault();
      submitComment(evt.target);
    });
    // Escape closes the panel, but not while typing in one of its forms:
    // what was typed would be lost
    document.addEventListener('keydown', function (evt) {
      var typing = evt.target && evt.target.matches && evt.target.matches('textarea, input, select');
      if (evt.key === 'Escape' && commentsUi.open && !typing && !document.querySelector('dialog[open]')) {
        setCommentOpen(false);
      }
    });
    document.addEventListener('click', closeMenus);
    initReproduceProfile();
    syncComments();
    showTagCount();
    scheduleCommentRedraw();
    // a server's comments are read once the page shows
    if (commentsUi.server) {
      loadComments({ page: 1 });
    }
  }

  // ---- the theme ------------------------------------------------------------------

  function applyTheme(dark) {
    document.body.classList.toggle('dark-mode', dark);
    document.documentElement.setAttribute('data-bs-theme', dark ? 'dark' : 'light');
    var icons = document.querySelectorAll('[data-launcher-toggle="theme"] i');
    for (var i = 0; i < icons.length; i++) {
      icons[i].classList.toggle('fa-moon', !dark);
      icons[i].classList.toggle('fa-sun', dark);
    }
  }

  var systemTheme = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;

  // This tab's choice, else the system's
  function darkTheme() {
    var chosen = load('sessionStorage', KEYS.theme);
    if (chosen === 'dark' || chosen === 'light') {
      return chosen === 'dark';
    }
    return !!(systemTheme && systemTheme.matches);
  }

  function toggleTheme() {
    var dark = !document.body.classList.contains('dark-mode');
    applyTheme(dark);
    save('sessionStorage', KEYS.theme, dark ? 'dark' : 'light');
  }

  // A change of the system's theme wins over the tab's choice
  function followSystemTheme() {
    if (!systemTheme) {
      return;
    }
    var follow = function (evt) {
      try {
        window.sessionStorage.removeItem(KEYS.theme);
      } catch (e) {
        // nothing kept, nothing to forget
      }
      applyTheme(!!evt.matches);
    };
    if (typeof systemTheme.addEventListener === 'function') {
      systemTheme.addEventListener('change', follow);
    } else if (typeof systemTheme.addListener === 'function') {
      systemTheme.addListener(follow);
    }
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
      if (toggle.getAttribute('data-launcher-toggle') === 'theme') {
        toggleTheme();
      }
      return;
    }
    if (target.closest('[data-launcher-switch]')) {
      evt.preventDefault();
      openSwitch();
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
    applyTheme(darkTheme());
    followSystemTheme();
    if (!document.body.classList.contains('launcher-frame')) {
      return;
    }
    showPageMessages();
    initTerminal();
    initDialog();
    initNewJob();
    initInactive();
    initRunning();
    initSwitch();
    initProfile();
    initConfiguration();
    initAbout();
    initAdminTools();
    initHttps();
    initComments();
    toastAfter = loadAfter();
    document.addEventListener('visibilitychange', function () {
      if (document.visibilityState === 'visible') {
        scheduleState(0);
        scheduleLog(0);
        commentsVisible();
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
