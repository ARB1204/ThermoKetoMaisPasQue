/* ThermoKeto Browser Bridge (strict ES2019 — OAuth dual-mode, Canvas resize, WakeLock, Audio, Theme) */
(function () {
  var AUDIO_CTX = null;
  var wakeLockSentinel = null;
  var wakeLockDesired = false;
  var loadMoreObserver = null;
  var OAUTH_STATE_KEY = "tk_oauth_state";
  var OAUTH_TOKEN_KEY = "tk_oauth_redirect_token";

  function isIosStandalone() {
    var ua = navigator.userAgent || "";
    var isIos = /iPad|iPhone|iPod/.test(ua) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
    var standalone = window.navigator.standalone === true ||
      (window.matchMedia && window.matchMedia("(display-mode: standalone)").matches);
    return !!(isIos && standalone);
  }

  function bufferToHex(buf) {
    var bytes = new Uint8Array(buf);
    var hex = "";
    for (var i = 0; i < bytes.length; i++) {
      var h = bytes[i].toString(16);
      hex += h.length === 1 ? "0" + h : h;
    }
    return hex;
  }

  function uint8ToBase64(bytes) {
    var binary = "";
    var chunkSize = 8192;
    for (var i = 0; i < bytes.length; i += chunkSize) {
      var slice = bytes.subarray(i, Math.min(i + chunkSize, bytes.length));
      binary += String.fromCharCode.apply(null, slice);
    }
    return btoa(binary);
  }

  function acquireWakeLock() {
    if (!wakeLockDesired || !navigator.wakeLock || !navigator.wakeLock.request) {
      return Promise.resolve(false);
    }
    return navigator.wakeLock.request("screen").then(function (sentinel) {
      wakeLockSentinel = sentinel;
      return true;
    }).catch(function () {
      return false;
    });
  }

  document.addEventListener("visibilitychange", function () {
    if (document.visibilityState === "visible" && wakeLockDesired) {
      acquireWakeLock();
    }
  });

  window.ThermoKetoBridge = {
    isIosStandalone: isIosStandalone,

    isCompactViewport: function () {
      return window.innerWidth <= 768;
    },

    consumeRedirectToken: function () {
      try {
        var raw = sessionStorage.getItem(OAUTH_TOKEN_KEY);
        if (!raw) {
          return null;
        }
        sessionStorage.removeItem(OAUTH_TOKEN_KEY);
        return JSON.parse(raw);
      } catch (e) {
        return null;
      }
    },

    requestGoogleToken: function (clientId, scope, interactive) {
      if (!clientId) {
        return Promise.resolve({ error: "Client ID Google manquant." });
      }

      if (isIosStandalone()) {
        if (!interactive) {
          return Promise.resolve({ error: "RECONNECT_REQUIRED" });
        }
        var nonce = Math.random().toString(36).slice(2) + Date.now().toString(36);
        sessionStorage.setItem(OAUTH_STATE_KEY, nonce);
        sessionStorage.setItem("tk_oauth_return_url", window.location.pathname + window.location.search);
        var redirectUri = new URL("./", document.baseURI).href.split("#")[0].split("?")[0];
        var authUrl = "https://accounts.google.com/o/oauth2/v2/auth"
          + "?client_id=" + encodeURIComponent(clientId)
          + "&redirect_uri=" + encodeURIComponent(redirectUri)
          + "&response_type=token"
          + "&scope=" + encodeURIComponent(scope)
          + "&include_granted_scopes=true"
          + "&state=" + encodeURIComponent(nonce);
        window.location.assign(authUrl);
        return Promise.resolve({ redirected: true });
      }

      if (!window.google || !window.google.accounts || !window.google.accounts.oauth2) {
        return Promise.resolve({ error: "Script Google Identity Services non chargé (vérifiez la connexion Internet)." });
      }

      return new Promise(function (resolve) {
        try {
          var settled = false;
          var tokenClient = window.google.accounts.oauth2.initTokenClient({
            client_id: clientId,
            scope: scope,
            callback: function (resp) {
              if (settled) { return; }
              settled = true;
              if (resp && resp.access_token) {
                resolve({
                  accessToken: resp.access_token,
                  expiresInSec: parseInt(resp.expires_in, 10) || 3500
                });
              } else {
                resolve({ error: (resp && resp.error) || "AUTH_FAILED" });
              }
            },
            error_callback: function (err) {
              if (settled) { return; }
              settled = true;
              resolve({ error: (err && err.type) || "POPUP_CLOSED" });
            }
          });
          tokenClient.requestAccessToken({ prompt: interactive ? "consent" : "" });
        } catch (ex) {
          resolve({ error: ex && ex.message ? ex.message : "OAUTH_ERROR" });
        }
      });
    },

    resizeImage: function (bytes, contentType, maxDimension) {
      var blob = new Blob([bytes], { type: contentType || "image/jpeg" });
      var url = URL.createObjectURL(blob);
      return new Promise(function (resolve, reject) {
        var img = new Image();
        img.onload = function () {
          URL.revokeObjectURL(url);
          var w = img.naturalWidth || img.width;
          var h = img.naturalHeight || img.height;
          var scale = Math.min(1, maxDimension / Math.max(w, h, 1));
          var tw = Math.max(1, Math.round(w * scale));
          var th = Math.max(1, Math.round(h * scale));

          var canvas = document.createElement("canvas");
          canvas.width = tw;
          canvas.height = th;
          var ctx = canvas.getContext("2d");
          ctx.drawImage(img, 0, 0, tw, th);

          function encode(mime) {
            return new Promise(function (res) {
              canvas.toBlob(function (outBlob) { res(outBlob); }, mime, 0.82);
            });
          }

          encode("image/webp").then(function (outBlob) {
            var chosenMime = "image/webp";
            if (!outBlob || outBlob.type !== "image/webp") {
              chosenMime = "image/jpeg";
              return encode("image/jpeg").then(function (jpegBlob) {
                return { blob: jpegBlob, mime: chosenMime };
              });
            }
            return { blob: outBlob, mime: chosenMime };
          }).then(function (packed) {
            return packed.blob.arrayBuffer().then(function (buf) {
              var u8 = new Uint8Array(buf);
              var b64 = uint8ToBase64(u8);
              if (window.crypto && window.crypto.subtle) {
                return window.crypto.subtle.digest("SHA-1", buf).then(function (hashBuf) {
                  resolve({
                    bytes: b64,
                    contentType: packed.mime,
                    width: tw,
                    height: th,
                    sha1: bufferToHex(hashBuf)
                  });
                });
              }
              resolve({
                bytes: b64,
                contentType: packed.mime,
                width: tw,
                height: th,
                sha1: String(Date.now())
              });
            });
          }).catch(reject);
        };
        img.onerror = function () {
          URL.revokeObjectURL(url);
          reject(new Error("Impossible de décoder l'image sélectionnée."));
        };
        img.src = url;
      });
    },

    downloadTextFile: function (fileName, content) {
      var blob = new Blob([content], { type: "application/json;charset=utf-8" });
      var url = URL.createObjectURL(blob);
      var a = document.createElement("a");
      a.href = url;
      a.download = fileName;
      document.body.appendChild(a);
      a.click();
      document.body.removeChild(a);
      setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
    },

    unlockAudio: function () {
      try {
        var Ctor = window.AudioContext || window.webkitAudioContext;
        if (!Ctor) { return; }
        if (!AUDIO_CTX) { AUDIO_CTX = new Ctor(); }
        if (AUDIO_CTX.state === "suspended") { AUDIO_CTX.resume(); }
        var buf = AUDIO_CTX.createBuffer(1, 1, 22050);
        var src = AUDIO_CTX.createBufferSource();
        src.buffer = buf;
        src.connect(AUDIO_CTX.destination);
        src.start(0);
      } catch (e) { /* ignore */ }
    },

    playTimerChime: function () {
      try {
        var Ctor = window.AudioContext || window.webkitAudioContext;
        if (!Ctor) { return; }
        if (!AUDIO_CTX) { AUDIO_CTX = new Ctor(); }
        if (AUDIO_CTX.state === "suspended") { AUDIO_CTX.resume(); }
        var notes = [880, 1174.66, 1318.51];
        var now = AUDIO_CTX.currentTime;
        for (var i = 0; i < notes.length; i++) {
          var osc = AUDIO_CTX.createOscillator();
          var gain = AUDIO_CTX.createGain();
          osc.type = "sine";
          osc.frequency.value = notes[i];
          gain.gain.setValueAtTime(0.001, now + i * 0.18);
          gain.gain.exponentialRampToValueAtTime(0.22, now + i * 0.18 + 0.03);
          gain.gain.exponentialRampToValueAtTime(0.001, now + i * 0.18 + 0.42);
          osc.connect(gain);
          gain.connect(AUDIO_CTX.destination);
          osc.start(now + i * 0.18);
          osc.stop(now + i * 0.18 + 0.45);
        }
      } catch (e) { /* ignore */ }
    },

    setWakeLock: function (enabled) {
      wakeLockDesired = !!enabled;
      if (!wakeLockDesired) {
        if (wakeLockSentinel && wakeLockSentinel.release) {
          return wakeLockSentinel.release().catch(function () { }).then(function () {
            wakeLockSentinel = null;
            return false;
          });
        }
        return Promise.resolve(false);
      }
      return acquireWakeLock();
    },

    getTheme: function () {
      return localStorage.getItem("tk_theme") || "auto";
    },

    isDarkThemeActive: function () {
      var val = localStorage.getItem("tk_theme") || "auto";
      if (val === "dark") { return true; }
      if (val === "light") { return false; }
      return !!(window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches);
    },

    setTheme: function (theme) {
      var val = theme === "light" || theme === "dark" ? theme : "auto";
      localStorage.setItem("tk_theme", val);
      var root = document.documentElement;
      if (val === "auto") {
        root.removeAttribute("data-theme");
      } else {
        root.setAttribute("data-theme", val);
      }
    },

    getLocalSetting: function (key) {
      return localStorage.getItem(key);
    },

    setLocalSetting: function (key, value) {
      if (value === null || typeof value === "undefined" || value === "") {
        localStorage.removeItem(key);
      } else {
        localStorage.setItem(key, String(value));
      }
    },

    observeLoadMore: function (element, dotNetRef) {
      if (loadMoreObserver) {
        loadMoreObserver.disconnect();
        loadMoreObserver = null;
      }
      if (!element || !dotNetRef || typeof IntersectionObserver === "undefined") {
        return;
      }
      loadMoreObserver = new IntersectionObserver(function (entries) {
        for (var i = 0; i < entries.length; i++) {
          if (entries[i].isIntersecting) {
            try {
              dotNetRef.invokeMethodAsync("OnLoadMoreIntersected").catch(function () { });
            } catch (e) { /* ignore */ }
            break;
          }
        }
      }, { rootMargin: "320px 0px" });
      loadMoreObserver.observe(element);
    },

    unobserveLoadMore: function () {
      if (loadMoreObserver) {
        loadMoreObserver.disconnect();
        loadMoreObserver = null;
      }
    }
  };
})();
