/* ThermoKeto IndexedDB Bridge (strict ES2019 — no optional chaining or nullish coalescing) */
(function () {
  var DB_NAME = "thermoketo_blazor_v1";
  var DB_VERSION = 1;
  var dbPromise = null;
  var objectUrls = {};

  function openDb() {
    if (dbPromise) {
      return dbPromise;
    }
    dbPromise = new Promise(function (resolve, reject) {
      var req = indexedDB.open(DB_NAME, DB_VERSION);
      req.onupgradeneeded = function (event) {
        var db = event.target.result;
        if (!db.objectStoreNames.contains("baseRecipes")) {
          db.createObjectStore("baseRecipes", { keyPath: "id" });
        }
        if (!db.objectStoreNames.contains("changes")) {
          db.createObjectStore("changes", { keyPath: "key" });
        }
        if (!db.objectStoreNames.contains("photos")) {
          db.createObjectStore("photos", { keyPath: "cacheKey" });
        }
        if (!db.objectStoreNames.contains("meta")) {
          db.createObjectStore("meta", { keyPath: "key" });
        }
      };
      req.onsuccess = function () { resolve(req.result); };
      req.onerror = function () { reject(req.error); };
    });
    return dbPromise;
  }

  function runTx(storeName, mode, work) {
    return openDb().then(function (db) {
      return new Promise(function (resolve, reject) {
        var tx = db.transaction(storeName, mode);
        var store = tx.objectStore(storeName);
        var result;
        try {
          result = work(store, tx);
        } catch (err) {
          reject(err);
          return;
        }
        tx.oncomplete = function () {
          resolve(result && typeof result.result !== "undefined" ? result.result : result);
        };
        tx.onerror = function () { reject(tx.error); };
        tx.onabort = function () { reject(tx.error || new Error("Transaction IndexedDB interrompue.")); };
      });
    });
  }

  function reqToPromise(req) {
    return new Promise(function (resolve, reject) {
      req.onsuccess = function () { resolve(req.result); };
      req.onerror = function () { reject(req.error); };
    });
  }

  window.ThermoKetoIdb = {
    getBaseRecipesJson: function () {
      return openDb().then(function (db) {
        var tx = db.transaction("baseRecipes", "readonly");
        return reqToPromise(tx.objectStore("baseRecipes").getAll()).then(function (items) {
          return JSON.stringify(items || []);
        });
      });
    },

    putBaseRecipesJson: function (recipesJson) {
      var recipes = JSON.parse(recipesJson || "[]");
      return runTx("baseRecipes", "readwrite", function (store) {
        store.clear();
        for (var i = 0; i < recipes.length; i++) {
          store.put(recipes[i]);
        }
      });
    },

    getChangesJson: function () {
      return openDb().then(function (db) {
        var tx = db.transaction("changes", "readonly");
        return reqToPromise(tx.objectStore("changes").get("current")).then(function (rec) {
          return rec && rec.json ? rec.json : null;
        });
      });
    },

    putChangesJson: function (changesJson) {
      return runTx("changes", "readwrite", function (store) {
        store.put({ key: "current", json: changesJson });
      });
    },

    getMeta: function (key) {
      return openDb().then(function (db) {
        var tx = db.transaction("meta", "readonly");
        return reqToPromise(tx.objectStore("meta").get(key)).then(function (rec) {
          return rec && typeof rec.value === "string" ? rec.value : null;
        });
      });
    },

    putMeta: function (key, value) {
      return runTx("meta", "readwrite", function (store) {
        store.put({ key: key, value: value });
      });
    },

    getPhotoRecordMeta: function (cacheKey) {
      return openDb().then(function (db) {
        var tx = db.transaction("photos", "readonly");
        return reqToPromise(tx.objectStore("photos").get(cacheKey)).then(function (rec) {
          if (!rec) {
            return null;
          }
          return {
            cacheKey: rec.cacheKey,
            recipeId: rec.recipeId,
            source: rec.source,
            contentType: rec.contentType,
            kind: rec.kind,
            w: rec.w,
            h: rec.h,
            sha1: rec.sha1,
            pendingUpload: !!rec.pendingUpload
          };
        });
      });
    },

    getPhotoBytes: function (cacheKey) {
      return openDb().then(function (db) {
        var tx = db.transaction("photos", "readonly");
        return reqToPromise(tx.objectStore("photos").get(cacheKey)).then(function (rec) {
          if (!rec || !rec.blob) {
            return null;
          }
          return rec.blob.arrayBuffer().then(function (buf) {
            return new Uint8Array(buf);
          });
        });
      });
    },

    getPhotoObjectUrl: function (cacheKey) {
      return openDb().then(function (db) {
        var tx = db.transaction("photos", "readonly");
        return reqToPromise(tx.objectStore("photos").get(cacheKey)).then(function (rec) {
          if (!rec || !rec.blob) {
            return null;
          }
          if (objectUrls[cacheKey] && objectUrls[cacheKey].sha1 === rec.sha1) {
            return objectUrls[cacheKey].url;
          }
          if (objectUrls[cacheKey]) {
            URL.revokeObjectURL(objectUrls[cacheKey].url);
          }
          var url = URL.createObjectURL(rec.blob);
          objectUrls[cacheKey] = { sha1: rec.sha1, url: url };
          return url;
        });
      });
    },

    putPhotoBytes: function (meta, bytes) {
      var blob = new Blob([bytes], { type: meta.contentType || "image/webp" });
      if (objectUrls[meta.cacheKey]) {
        URL.revokeObjectURL(objectUrls[meta.cacheKey].url);
        delete objectUrls[meta.cacheKey];
      }
      return runTx("photos", "readwrite", function (store) {
        store.put({
          cacheKey: meta.cacheKey,
          recipeId: meta.recipeId,
          source: meta.source,
          contentType: meta.contentType,
          kind: meta.kind,
          w: meta.w,
          h: meta.h,
          sha1: meta.sha1,
          pendingUpload: !!meta.pendingUpload,
          blob: blob
        });
      });
    },

    getPendingPhotoMetas: function () {
      return openDb().then(function (db) {
        var tx = db.transaction("photos", "readonly");
        return reqToPromise(tx.objectStore("photos").getAll()).then(function (all) {
          var out = [];
          for (var i = 0; i < all.length; i++) {
            var rec = all[i];
            if (rec && rec.pendingUpload) {
              out.push({
                cacheKey: rec.cacheKey,
                recipeId: rec.recipeId,
                source: rec.source,
                contentType: rec.contentType,
                kind: rec.kind,
                w: rec.w,
                h: rec.h,
                sha1: rec.sha1,
                pendingUpload: true
              });
            }
          }
          return out;
        });
      });
    },

    markPhotoUploaded: function (cacheKey) {
      return openDb().then(function (db) {
        return new Promise(function (resolve, reject) {
          var tx = db.transaction("photos", "readwrite");
          var store = tx.objectStore("photos");
          var getReq = store.get(cacheKey);
          getReq.onsuccess = function () {
            var rec = getReq.result;
            if (rec) {
              rec.pendingUpload = false;
              store.put(rec);
            }
          };
          tx.oncomplete = function () { resolve(); };
          tx.onerror = function () { reject(tx.error); };
        tx.onabort = function () { reject(tx.error || new Error("Transaction IndexedDB interrompue.")); };
        });
      });
    },

    clearAll: function () {
      var keys = Object.keys(objectUrls);
      for (var i = 0; i < keys.length; i++) {
        URL.revokeObjectURL(objectUrls[keys[i]].url);
      }
      objectUrls = {};
      return openDb().then(function (db) {
        return new Promise(function (resolve, reject) {
          var tx = db.transaction(["baseRecipes", "changes", "photos", "meta"], "readwrite");
          tx.objectStore("baseRecipes").clear();
          tx.objectStore("changes").clear();
          tx.objectStore("photos").clear();
          tx.objectStore("meta").clear();
          tx.oncomplete = function () { resolve(); };
          tx.onerror = function () { reject(tx.error); };
        tx.onabort = function () { reject(tx.error || new Error("Transaction IndexedDB interrompue.")); };
        });
      });
    }
  };
})();
