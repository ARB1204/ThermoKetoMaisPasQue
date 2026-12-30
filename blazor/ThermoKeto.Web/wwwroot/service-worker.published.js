/* ThermoKeto Blazor PWA Service Worker — Network-First (strict ES2019) */
self.importScripts("./service-worker-assets.js");

var CACHE_NAME = "thermoketo-blazor-v8";
var EXCLUDED_HOSTS = [
  "googleapis.com",
  "accounts.google.com",
  "www.googleapis.com"
];

function isExcludedHost(url) {
  for (var i = 0; i < EXCLUDED_HOSTS.length; i++) {
    if (url.hostname === EXCLUDED_HOSTS[i] || url.hostname.indexOf("." + EXCLUDED_HOSTS[i]) !== -1) {
      return true;
    }
  }
  return false;
}

self.addEventListener("install", function (event) {
  self.skipWaiting();
  event.waitUntil(
    caches.open(CACHE_NAME).then(function (cache) {
      var assets = (self.assetsManifest && self.assetsManifest.assets) || [];
      var urls = [];
      for (var i = 0; i < assets.length; i++) {
        if (assets[i] && assets[i].url) {
          urls.push(new Request(assets[i].url, { cache: "no-cache" }));
        }
      }
      return cache.addAll(urls).catch(function () { });
    })
  );
});

self.addEventListener("activate", function (event) {
  event.waitUntil(
    caches.keys().then(function (keys) {
      var deletions = [];
      for (var i = 0; i < keys.length; i++) {
        if (keys[i] !== CACHE_NAME) {
          deletions.push(caches.delete(keys[i]));
        }
      }
      return Promise.all(deletions);
    }).then(function () {
      return self.clients.claim();
    })
  );
});

self.addEventListener("fetch", function (event) {
  if (event.request.method !== "GET") {
    return;
  }

  var url = new URL(event.request.url);
  if (isExcludedHost(url)) {
    return;
  }

  event.respondWith(
    fetch(event.request).then(function (response) {
      if (response && response.status === 200 && url.origin === self.location.origin) {
        var copy = response.clone();
        caches.open(CACHE_NAME).then(function (cache) {
          cache.put(event.request, copy);
        });
      }
      return response;
    }).catch(function () {
      if (event.request.mode === "navigate") {
        return caches.match("./index.html").then(function (cachedIndex) {
          return cachedIndex || caches.match("index.html");
        });
      }
      return caches.match(event.request);
    })
  );
});
