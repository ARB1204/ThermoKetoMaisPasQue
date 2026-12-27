/* ThermoKeto — Service Worker (Network-First offline cache)
 * Copyright (c) 2026 Arnaud B. — Licence GNU GPL-3.0
 */

var CACHE_NAME = 'thermoketo-pwa-v5';
var PRECACHE_URLS = [
  './',
  './index.html',
  './manifest.webmanifest',
  './thermoketo_recipes.json',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './icons/apple-touch-icon.png',
  './images/plat.jpg',
  './images/soupe.jpg',
  './images/poisson.jpg',
  './images/crevettes.jpg',
  './images/viande.jpg',
  './images/porc.jpg',
  './images/volaille.jpg',
  './images/oeufs.jpg',
  './images/legumes.jpg',
  './images/cake.jpg',
  './images/chocolat.jpg',
  './images/millefeuille.jpg',
  './images/pain.jpg',
  './images/beurre.jpg'
];

self.addEventListener('install', function (event) {
  event.waitUntil(
    caches.open(CACHE_NAME).then(function (cache) {
      return cache.addAll(PRECACHE_URLS);
    }).then(function () {
      return self.skipWaiting();
    })
  );
});

self.addEventListener('activate', function (event) {
  event.waitUntil(
    caches.keys().then(function (keys) {
      return Promise.all(
        keys.map(function (key) {
          if (key !== CACHE_NAME) {
            return caches.delete(key);
          }
          return Promise.resolve();
        })
      );
    }).then(function () {
      return self.clients.claim();
    })
  );
});

self.addEventListener('fetch', function (event) {
  var req = event.request;
  if (req.method !== 'GET') {
    return;
  }

  var url = new URL(req.url);
  if (url.origin !== self.location.origin) {
    return;
  }

  // Network-First strategy: fresh UI & recipes when online, full offline fallback when disconnected.
  event.respondWith(
    fetch(req).then(function (networkResponse) {
      if (networkResponse && networkResponse.status === 200) {
        var copy = networkResponse.clone();
        caches.open(CACHE_NAME).then(function (cache) {
          cache.put(req, copy);
        });
      }
      return networkResponse;
    }).catch(function () {
      return caches.match(req).then(function (cached) {
        if (cached) {
          return cached;
        }
        if (req.mode === 'navigate') {
          return caches.match('./index.html');
        }
        return new Response('Hors ligne', { status: 503, statusText: 'Offline' });
      });
    })
  );
});
