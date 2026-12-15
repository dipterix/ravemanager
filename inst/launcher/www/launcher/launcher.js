/*
 * The RAVE launcher's own script, on the frame and on every module page.
 *
 * - window.raveNative: the bridge to RAVE.app's window. chooseFolder(inputId)
 *   and chooseFile(inputId) ask the app for a folder or a file (they post
 *   {type: "chooseFolder" or "chooseFile", inputId} to
 *   webkit.messageHandlers.rave) and return true; the app answers with
 *   Shiny.setInputValue(inputId, path, {priority: "event"}) in the frame that
 *   asked. Outside RAVE.app they return false, and the page shows a text field
 *   instead (body.rave-native is set only inside RAVE.app).
 * - Buttons with data-launcher-choose ("file" or "folder") ask the app for
 *   one, for the input named by data-launcher-input.
 * - Buttons with data-launcher-action send {action, id, nonce} to the input
 *   named by data-launcher-input; one with aria-disabled="true" sends nothing.
 *   With data-launcher-confirm, the first click shows that text in place of
 *   the button's label or icon, and a second click within 4 s does it.
 * - Elements with data-launcher-tooltip show their title as a Bootstrap
 *   tooltip, made on the first hover (shiny draws rows again, so they cannot
 *   be made once at load). A tooltip whose element has gone is removed.
 *   Without Bootstrap's script, the title stays the browser's own tooltip.
 * - On the frame: the terminal panel, the Terminal button's badge (the
 *   sessions and the commands running; its title says what runs and waits),
 *   the status bar and the profile menu, driven by the frame's server. Inside RAVE.app,
 *   the frame also reports the window's size ({width, height} to the input
 *   launcher_window_size) once a resize has ended, and the frame's server
 *   keeps it in user-settings.dcf for the app's next start.
 */
(function () {
  'use strict';

  function nativeHandler() {
    var w = window;
    if (w.webkit && w.webkit.messageHandlers && w.webkit.messageHandlers.rave) {
      return w.webkit.messageHandlers.rave;
    }
    return null;
  }

  // Asks RAVE.app for a folder or a file; false outside RAVE.app
  function askNative(type, inputId) {
    var handler = nativeHandler();
    if (!handler) {
      return false;
    }
    handler.postMessage({ type: type, inputId: inputId });
    return true;
  }

  window.raveNative = {
    available: function () {
      return nativeHandler() !== null;
    },
    chooseFolder: function (inputId) {
      return askNative('chooseFolder', inputId);
    },
    chooseFile: function (inputId) {
      return askNative('chooseFile', inputId);
    }
  };

  function setInput(id, value) {
    if (window.Shiny && typeof window.Shiny.setInputValue === 'function') {
      window.Shiny.setInputValue(id, value, { priority: 'event' });
    }
  }

  function onMessage(type, callback) {
    if (window.Shiny && typeof window.Shiny.addCustomMessageHandler === 'function') {
      window.Shiny.addCustomMessageHandler('ravelauncher.' + type, callback);
    }
  }

  // Bootstrap's Tooltip, or null without Bootstrap's script
  function tooltipClass() {
    var bs = window.bootstrap;
    return bs && bs.Tooltip ? bs.Tooltip : null;
  }

  function hideTooltip(el) {
    var Tooltip = tooltipClass();
    var tip = Tooltip ? Tooltip.getInstance(el) : null;
    if (tip) {
      tip.hide();
    }
  }

  // Removes the tooltips whose element has gone: a shown tooltip's element
  // has aria-describedby set to the tooltip's id
  function sweepTooltips() {
    var tips = document.querySelectorAll('.tooltip');
    for (var i = 0; i < tips.length; i++) {
      var tip = tips[i];
      if (!tip.id || !document.querySelector('[aria-describedby="' + tip.id + '"]')) {
        tip.parentNode.removeChild(tip);
      }
    }
  }

  document.addEventListener('mouseover', function (evt) {
    sweepTooltips();
    var el = evt.target.closest ? evt.target.closest('[data-launcher-tooltip]') : null;
    var Tooltip = tooltipClass();
    if (!el || !Tooltip || Tooltip.getInstance(el)) {
      return;
    }
    // Made now, after the mouse came in: Bootstrap shows it from the next
    // hover on, this time it is shown here
    new Tooltip(el, { trigger: 'hover focus' }).show();
  });

  // After shiny draws an output again (a row's element may have gone)
  if (window.jQuery) {
    window.jQuery(document).on('shiny:value', function () {
      setTimeout(sweepTooltips, 0);
    });
  }

  // Choose buttons, then row buttons (Apps and later pages): one listener
  document.addEventListener('click', function (evt) {
    var chooser = evt.target.closest('[data-launcher-choose]');
    if (chooser) {
      if (!chooser.disabled) {
        evt.preventDefault();
        var inputId = chooser.getAttribute('data-launcher-input');
        if (chooser.getAttribute('data-launcher-choose') === 'file') {
          window.raveNative.chooseFile(inputId);
        } else {
          window.raveNative.chooseFolder(inputId);
        }
      }
      return;
    }
    var button = evt.target.closest('[data-launcher-action]');
    if (!button || button.disabled || button.getAttribute('aria-disabled') === 'true') {
      return;
    }
    evt.preventDefault();
    hideTooltip(button);
    var confirmText = button.getAttribute('data-launcher-confirm');
    if (confirmText && !button.classList.contains('launcher-confirming')) {
      // The label may be an icon: its markup comes back after 4 s
      var label = button.innerHTML;
      button.classList.add('launcher-confirming');
      button.textContent = confirmText;
      setTimeout(function () {
        button.classList.remove('launcher-confirming');
        button.innerHTML = label;
      }, 4000);
      return;
    }
    setInput(button.getAttribute('data-launcher-input'), {
      action: button.getAttribute('data-launcher-action'),
      id: button.getAttribute('data-launcher-id'),
      nonce: Date.now()
    });
  });

  function initFrame() {
    var panel = document.getElementById('launcher_terminal');
    if (!panel) {
      return;
    }
    var output = document.getElementById('launcher_terminal_output');
    var select = panel.querySelector('.launcher-terminal-select');
    var pathLabel = panel.querySelector('.launcher-terminal-path');
    var toggle = document.getElementById('launcher_terminal_toggle');
    var current = '';
    var maxChars = 2000000;

    function isOpen() {
      return document.body.classList.contains('launcher-terminal-open');
    }
    function setOpen(open, report) {
      document.body.classList.toggle('launcher-terminal-open', open);
      panel.setAttribute('aria-hidden', open ? 'false' : 'true');
      if (report) {
        setInput('launcher_terminal_state', { open: open, nonce: Date.now() });
      }
    }
    function atBottom() {
      return output.scrollHeight - output.scrollTop - output.clientHeight < 8;
    }

    toggle.addEventListener('click', function () {
      setOpen(!isOpen(), true);
    });
    panel.querySelector('.launcher-terminal-close').addEventListener('click', function () {
      setOpen(false, true);
    });
    select.addEventListener('change', function () {
      setInput('launcher_terminal_state', { path: select.value, nonce: Date.now() });
    });
    panel.querySelector('.launcher-terminal-copy').addEventListener('click', function () {
      var text = output.textContent;
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).catch(function () {});
        return;
      }
      var area = document.createElement('textarea');
      area.value = text;
      document.body.appendChild(area);
      area.select();
      try { document.execCommand('copy'); } catch (e) { /* nothing to do */ }
      document.body.removeChild(area);
    });
    panel.querySelector('.launcher-terminal-reveal').addEventListener('click', function () {
      setInput('launcher_terminal_reveal', { path: current, nonce: Date.now() });
    });

    onMessage('terminal_show', function (msg) {
      current = msg.path || '';
      output.textContent = '';
      pathLabel.textContent = current;
      pathLabel.title = current;
      select.value = current;
      setOpen(!!msg.open, false);
    });
    onMessage('terminal_append', function (msg) {
      if (msg.path !== current) {
        return;
      }
      var follow = atBottom();
      if (msg.reset) {
        output.textContent = '';
      }
      output.appendChild(document.createTextNode(msg.text || ''));
      if (output.textContent.length > maxChars) {
        output.textContent = output.textContent.slice(-maxChars / 2);
      }
      if (follow) {
        output.scrollTop = output.scrollHeight;
      }
    });
    onMessage('terminal_logs', function (msg) {
      select.innerHTML = '';
      (msg.logs || []).forEach(function (log) {
        var option = document.createElement('option');
        option.value = log.path;
        option.textContent = log.label;
        select.appendChild(option);
      });
      select.value = current;
    });
    onMessage('status', function (msg) {
      var count = document.getElementById('launcher_terminal_count');
      if (count) {
        var running = msg.sessions || 0;
        var commands = msg.commands || 0;
        count.textContent = String(msg.badge || 0);
        count.title = running + (running === 1 ? ' session' : ' sessions') + ' running, ' +
          commands + (commands === 1 ? ' command' : ' commands') + ' running, ' +
          (msg.queued || 0) + ' waiting';
      }
      var sessions = document.getElementById('launcher_sessions_running');
      if (sessions) {
        var n = msg.sessions || 0;
        sessions.textContent = n + (n === 1 ? ' session running' : ' sessions running');
      }
    });
    onMessage('profiles', function (msg) {
      var menu = document.getElementById('launcher_profile');
      if (!menu || !msg.profiles || !msg.profiles.length) {
        return;
      }
      menu.innerHTML = '';
      msg.profiles.forEach(function (profile) {
        var option = document.createElement('option');
        option.value = profile.path;
        option.textContent = profile.label;
        menu.appendChild(option);
      });
      menu.value = msg.active;
      // After a change that failed, shiny learns the menu's value too, so
      // choosing that profile again is sent (shiny sends only a new value)
      if (msg.reset && window.Shiny && typeof window.Shiny.setInputValue === 'function') {
        window.Shiny.setInputValue('launcher_profile', msg.active);
      }
    });

    // Inside RAVE.app, the window's size goes to the frame's server 500 ms
    // after the last resize event, so a drag sends one report
    if (window.raveNative.available()) {
      var sizeTimer = null;
      window.addEventListener('resize', function () {
        if (sizeTimer !== null) {
          clearTimeout(sizeTimer);
        }
        sizeTimer = setTimeout(function () {
          sizeTimer = null;
          setInput('launcher_window_size', {
            width: Math.round(window.innerWidth),
            height: Math.round(window.innerHeight)
          });
        }, 500);
      });
    }
  }

  function init() {
    if (window.raveNative.available()) {
      document.body.classList.add('rave-native');
    }
    initFrame();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
