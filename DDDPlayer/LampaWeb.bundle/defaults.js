// LampaX Mobile's first-start defaults (Mobile.java onPageStarted), set before Lampa starts so they apply at once.
// The Docker image puts this into Lampa's index.html; every value but the server address stays the user's choice.
(function () {
  // MSX on Android hands Back to the page as a step back in its WebView's history, not as the remote's key: Lampa takes
  // a popstate for «previous screen» and leaves the player or a menu open over it, and once its screens run out Back left
  // Lampa for MSX. Opened from MSX (?msx=1, server/static.mjs), a popstate is the remote's Back: a new entry keeps
  // history ahead of the next one, and Lampa's own popstate handler is not run. Lampa's own history.back (its exit) passes
  if (/[?&]msx=1/.test(location.search)) try { sessionStorage.setItem('lx_msx', '1'); } catch (e) {}
  var msx = false;
  try { msx = sessionStorage.getItem('lx_msx') === '1'; } catch (e) {}
  if (msx) {
    var own = false;
    ['back', 'go'].forEach(function (m) {
      var o = history[m];
      history[m] = function () { own = true; setTimeout(function () { own = false; }, 1000); return o.apply(history, arguments); };
    });
    window.addEventListener('popstate', function (e) {
      if (own || !window.Lampa || !Lampa.Controller || !Lampa.Controller.back) return;
      e.stopImmediatePropagation();
      history.pushState(null, '', location.href);
      Lampa.Controller.back();
    }, true);
    // with no history left MSX sends Back as key 145 (ScrollLock), which Lampa does not know
    window.addEventListener('keydown', function (e) {
      if (e.keyCode !== 145 || !window.Lampa || !Lampa.Controller || !Lampa.Controller.back) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      Lampa.Controller.back();
    }, true);
  }
  var set = function (k, v) { if (!localStorage.getItem(k)) localStorage.setItem(k, v); };
  // The helper is this very server, whichever address (LAN or tunnel) the page was opened by.
  localStorage.setItem('online_mod_alloha_server', location.origin);
  // The server's TorBox key (TORBOX_KEY, put ahead of this file by server/static.mjs), in the TorBox plugin's own form
  // (torbox_api_key_b64): it replaces a key it gave before, never one the user typed in Settings → TorBox; taken off the
  // server, the key it gave goes from the device too
  var given = localStorage.getItem('lx_torbox_server') || '';
  var mine = localStorage.getItem('torbox_api_key_b64') || '';
  if (window.LX_TORBOX_KEY) {
    var b64 = btoa(window.LX_TORBOX_KEY);
    if (!mine || mine === given) { localStorage.setItem('torbox_api_key_b64', b64); localStorage.setItem('lx_torbox_server', b64); }
  } else if (given) {
    if (mine === given) localStorage.removeItem('torbox_api_key_b64');
    localStorage.removeItem('lx_torbox_server');
  }
  // Lampa's default hands HLS to the browser's own player, which fails on the helper's playlists; hls.js plays them.
  set('player_hls_method', 'hlsjs');
  // the film's own backdrop at 1280 px behind the billboard, as the TV app shows it; Lampa's default «simple» is a 200 px blur
  set('background_type', 'poster');
  // The external player only where there is one: Lampa opened inside an Android app.
  if (typeof AndroidJS !== 'undefined') set('player', 'android');
  // A phone turned sideways is wider than 1280 px and Lampa would take it for a TV; a TV or a PC keeps its navigation.
  // A TV's WebView (MSX on Android TV) also reports a coarse pointer but has no touch points: a phone always has some.
  // Touch set by this file on such a TV left the remote dead (no focus at all), so it is taken back there.
  var phone = navigator.maxTouchPoints > 0 && !!window.matchMedia && matchMedia('(pointer: coarse)').matches;
  console.log('lx defaults: touch points ' + navigator.maxTouchPoints + ', phone ' + phone);
  if (phone && !localStorage.getItem('navigation_type')) {
    localStorage.setItem('navigation_type', 'touch');
    localStorage.setItem('is_true_mobile', 'true');
  } else if (!phone && localStorage.getItem('navigation_type') === 'touch' && localStorage.getItem('is_true_mobile') === 'true') {
    localStorage.removeItem('navigation_type');
    localStorage.removeItem('is_true_mobile');
  }
  // The app's own fix: Lampa stretches every svg to its parent, which made the torrent cards of the TorBox plugin as high as the screen
  var style = document.createElement('style');
  style.textContent = '.torbox-item__icon svg { width:1em; height:1em; }' +
    // The torrent client is the app's own, its settings are in the app
    '[data-name="lx_ts_cache"],[data-name="lx_ts_preload"],[data-name="lx_ts_conns"],[data-name="lx_ts_builtin"] { display:none !important; }' +
    // «My torrents» is a list of TorrServer: of no use without the user's own one
    (localStorage.getItem('torrserver_url') || localStorage.getItem('torrserver_url_two') ? '' : '[data-action="mytorrents"] { display:none !important; }');
  document.head.appendChild(style);
  // The app's own: the code of Turbo's checkbox is for a phone, which cannot open this address. A TV gets its address in
  // the home network, a phone ticks the box right here and needs no code
  var wait = setInterval(function () {
    if (!window.Lampa || !Lampa.Utils || !Lampa.Utils.qrcode) return;
    clearInterval(wait);
    var qrcode = Lampa.Utils.qrcode;
    Lampa.Utils.qrcode = function (link, box, fail) {
      var at = location.origin + '/turbo/verify';
      if ((link + '').indexOf(at) !== 0) return qrcode.apply(this, arguments);
      if (phone) return fail && fail();
      // the frame with the same page opens the check, and until then there is no address
      fetch(link, { method: 'HEAD', redirect: 'manual' }).then(function () {
        return fetch(link.replace(at, location.origin + '/turbo/lan'));
      }).then(function (r) { return r.json(); }).then(function (r) { r.url ? qrcode(r.url, box, fail) : fail && fail(); }, function () { fail && fail(); });
    };
  }, 300);
})();
