/* ThermoKetoMaisPasQue Boot Diagnostic Guard (strict ES2019 — zero external dependencies) */
(function () {
  var errors = [];
  var shown = false;
  var bootDone = false;
  var timeoutId = null;

  function isBootActive() {
    if (bootDone) {
      return false;
    }
    var screen = document.querySelector("#app .tk-boot-screen");
    if (!screen) {
      bootDone = true;
      cleanup();
      return false;
    }
    return true;
  }

  function formatCapabilities() {
    var parts = [];
    var loadPct = "";
    try {
      loadPct = getComputedStyle(document.documentElement).getPropertyValue("--blazor-load-percentage").trim();
    } catch (e) { /* ignore */ }

    parts.push("URL: " + window.location.href);
    parts.push("SecureContext: " + String(!!window.isSecureContext));
    parts.push("WebAssembly: " + String(typeof WebAssembly !== "undefined"));
    parts.push("crypto.subtle: " + String(!!(window.crypto && window.crypto.subtle)));
    parts.push("indexedDB: " + String(typeof indexedDB !== "undefined"));
    parts.push("SW controller: " + String(!!(navigator.serviceWorker && navigator.serviceWorker.controller)));
    if (loadPct) {
      parts.push("Blazor load: " + loadPct);
    }
    parts.push("UA: " + (navigator.userAgent || "inconnu"));
    return parts.join("\n");
  }

  function buildHint(errorText) {
    if (!window.isSecureContext || !(window.crypto && window.crypto.subtle)) {
      return "Ce navigateur bloque crypto.subtle sur une adresse HTTP non locale. Ouvrez l'application en HTTPS ou via localhost.";
    }
    if (typeof WebAssembly === "undefined" || /WebAssembly|exnref|compileStreaming|instantiate/i.test(errorText)) {
      return "WebAssembly semble bloqué ou restreint par le navigateur (ex. sécurité renforcée Edge, extension ou version ancienne).";
    }
    return "Vérifiez votre connexion ou cliquez sur « Vider le cache et recharger ». Copiez le diagnostic ci-dessous si le problème persiste.";
  }

  function renderDiagnostic(isTimeout) {
    if (!isBootActive()) {
      return;
    }
    var box = document.getElementById("tk-boot-diag");
    var titleEl = document.getElementById("tk-boot-diag-title");
    var hintEl = document.getElementById("tk-boot-diag-hint");
    var logEl = document.getElementById("tk-boot-diag-log");
    if (!box || !titleEl || !hintEl || !logEl) {
      return;
    }

    var errorText = errors.length > 0 ? errors.join("\n") : "Aucune exception JS capturée avant expiration du délai (15 s).";
    titleEl.textContent = errors.length > 0
      ? "Le démarrage de l'application a échoué"
      : (isTimeout ? "Chargement inhabituellement long…" : "Diagnostic de démarrage");
    hintEl.textContent = buildHint(errorText);
    logEl.textContent = errorText + "\n\n" + formatCapabilities();
    box.hidden = false;
    shown = true;
  }

  function recordError(msg) {
    if (!isBootActive()) {
      return;
    }
    var text = String(msg || "Erreur inconnue");
    if (errors.indexOf(text) === -1) {
      errors.push(text);
    }
    renderDiagnostic(false);
  }

  function onError(event) {
    if (!isBootActive()) {
      return;
    }
    if (event && event.target && event.target !== window) {
      var tag = event.target.tagName || "RESSOURCE";
      var src = event.target.src || event.target.href || "";
      if (src && src.indexOf("accounts.google.com") !== -1) {
        return;
      }
      recordError("Échec de chargement (" + tag + ") : " + (src || "source inconnue"));
      return;
    }
    var msg = (event && event.message) ? event.message : "Erreur script";
    if (event && event.filename) {
      msg += " (" + event.filename + (event.lineno ? ":" + event.lineno : "") + ")";
    }
    recordError(msg);
  }

  function onUnhandledRejection(event) {
    if (!isBootActive()) {
      return;
    }
    var reason = event && event.reason;
    var msg = reason && reason.message ? reason.message : String(reason || "Promesse rejetée");
    recordError("Promise rejetée : " + msg);
  }

  function resetCacheAndReload() {
    var tasks = [];
    try {
      if (navigator.serviceWorker && navigator.serviceWorker.getRegistrations) {
        tasks.push(
          navigator.serviceWorker.getRegistrations().then(function (regs) {
            var p = [];
            for (var i = 0; i < regs.length; i++) {
              p.push(regs[i].unregister().catch(function () { }));
            }
            return Promise.all(p);
          }).catch(function () { })
        );
      }
      if (window.caches && caches.keys) {
        tasks.push(
          caches.keys().then(function (keys) {
            var p = [];
            for (var i = 0; i < keys.length; i++) {
              p.push(caches.delete(keys[i]).catch(function () { }));
            }
            return Promise.all(p);
          }).catch(function () { })
        );
      }
    } catch (e) { /* ignore */ }

    Promise.all(tasks).then(function () {
      window.location.reload();
    }, function () {
      window.location.reload();
    });
  }

  function bindButtons() {
    var retryBtn = document.getElementById("tk-boot-retry");
    if (retryBtn) {
      retryBtn.addEventListener("click", function () {
        window.location.reload();
      });
    }
    var clearBtn = document.getElementById("tk-boot-clear-cache");
    if (clearBtn) {
      clearBtn.addEventListener("click", resetCacheAndReload);
    }
  }

  function cleanup() {
    window.removeEventListener("error", onError, true);
    window.removeEventListener("unhandledrejection", onUnhandledRejection);
    if (timeoutId !== null) {
      clearTimeout(timeoutId);
      timeoutId = null;
    }
  }

  window.addEventListener("error", onError, true);
  window.addEventListener("unhandledrejection", onUnhandledRejection);

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", bindButtons);
  } else {
    bindButtons();
  }

  timeoutId = setTimeout(function () {
    if (!shown && isBootActive()) {
      renderDiagnostic(true);
    }
  }, 15000);
})();
