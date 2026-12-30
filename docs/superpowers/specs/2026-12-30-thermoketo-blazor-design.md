# ThermoKeto Blazor WASM + Radzen + IndexedDB + Google Drive — Design Document

**Date** : 2026-12-30  
**Statut** : Approuvé par l'utilisateur (2026-12-30)  
**Cible** : Application personnelle ThermoKeto — 100 % français, macOS / iPhone / iPad, PWA hors-ligne hébergée sur GitHub Pages

---

## 1. Intention & Pourquoi

ThermoKeto dispose déjà d'une PWA fonctionnelle en HTML/CSS/JS vanilla (`index.html`, ~175 Ko monolithiques) et d'un pipeline Python local qui extrait automatiquement les recettes (`thermoketo_recipes.json`) et les photos (`photos/manifest.json` + `photos/*.webp`) depuis les livres PDF/EPUB.

**Pourquoi ce nouveau projet :** l'utilisateur souhaite avant tout **la lisibilité et la maintenabilité du code pour lui** — un code **C# / .NET idiomatique, fortement typé et découpé en petits fichiers clairs** avec les composants **Radzen Blazor**, tout en bénéficiant d'une **synchronisation automatique multi-appareils via Google Drive** (Mac ↔ iPhone ↔ iPad) sans serveur à héberger ni coût mensuel.

---

## 2. Objectifs, Non-Objectifs et Anti-Objectifs

### Objectifs
1. **Lisibilité maximale du code C#** : structure simple en 1 projet applicatif (`ThermoKeto.Web`, `.NET 10` LTS) + 1 projet de tests (`ThermoKeto.Web.Tests`), sans sur-ingénierie. Toute la logique métier (filtres, calcul de portions, liste de courses, minuteurs TM6, API REST Google Drive v3, fusion de conflits) est écrite en **C# pur**.
2. **UI moderne avec Radzen Blazor** dans la palette **Verrière Botanique** (mode clair `#F8F5F1` / `#822F50` et mode sombre `#131013` / `#D66C95`), fluide sur Mac, iPhone et iPad.
3. **100 % hors-ligne via IndexedDB** : recettes, modifications locales, liste de courses, favoris, métadonnées de synchro et photos mises en cache (ou ajoutées depuis l'appareil) sont stockés localement dans IndexedDB. L'application s'ouvre et fonctionne intégralement sans réseau.
4. **Synchronisation automatique bidirectionnelle via Google Drive** :
   - **Depuis le Mac** : un script Python dédié (`sync_google_drive.py`) pousse les recettes extraites (`thermoketo_recipes.json`) et les photos issues des livres (`photos/manifest.json` + WebP) vers un dossier privé `ThermoKeto/` sur le Google Drive de l'utilisateur.
   - **Depuis la PWA (Mac, iPhone, iPad)** : synchro différentielle automatique à l'ouverture et à chaque modification (création/édition/suppression de recette, photo personnalisée, favoris, liste de courses), avec file d'attente hors-ligne et fusion déterministe sans écrasement.
5. **Parité fonctionnelle complète avec ThermoKeto + création de recettes & photos utilisateur** :
   - Catalogue performant (pour 1 600 à 5 000+ recettes) avec recherche instantanée, filtres par catégorie (avec compteurs en direct), filtres **Cétogène**, **Varoma**, **Avec photo**, **Favoris**, **Glucides nets max**, **Livre source** et tri.
   - Fiche recette complète : adaptation dynamique des portions (recalcul des quantités), macros nutritionnelles, ingrédients groupés par section, étapes Thermomix TM6 (durée, température, vitesse, sens inverse), bouton **Ajouter à la liste de courses** (avec les quantités adaptées aux portions).
   - **Liste de courses synchronisée** (`/courses`) : ajout depuis une fiche recette ou en saisie libre, regroupement/affichage clair, cochage des articles achetés, suppression d'un article ou purge des articles cochés, synchronisée entre Mac, iPhone et iPad via Google Drive.
   - Affichage photos fidèle à la charte : photos HD (`kind: "full"`) en plein cadre, vignettes basse résolution (`kind: "thumb"`) affichées sur la moitié droite en conservant le fond coloré de la fiche, et illustrations SVG stylisées en repli.
   - **CRUD recettes + ajout/remplacement de photo depuis la PWA** : créer, éditer ou supprimer une recette ; joindre ou remplacer une photo depuis l'appareil photo ou la photothèque (iPhone/iPad/Mac), redimensionnée et compressée côté client avant stockage local et upload vers Google Drive.
   - Mode cuisson guidée TM6 : navigation étape par étape, minuteur intégré, sonnerie Web Audio (déverrouillée sur geste iOS), maintien d'écran actif (*Screen Wake Lock*).
   - Import / export manuel `thermoketo_recipes.json` (schéma strict 16 champs) en secours même sans Google Drive configuré.
6. **Cohabitation sans casse** : le projet Blazor vit dans `blazor/` au sein de `/Users/arnaud/Documents/Dev/TMX`, sans perturber l'extraction Python en cours ni la PWA vanilla `index.html`.

### Non-Objectifs
- Aucun serveur backend à héberger, aucune base cloud payante, aucun compte Apple Developer payant, aucune intégration iCloud/CloudKit.
- Pas de Cloudflare Worker en V1 (mais l'authentification est isolée derrière `IGoogleAuthService` pour pouvoir brancher un Worker ultérieurement sans toucher au reste).
- Pas d'EF Core ni de SQLite WASM.
- Pas de comptes multi-utilisateurs : l'application est strictement mono-utilisateur (usage personnel).

### Anti-Objectifs (ce qui ferait échouer le projet même s'il compile)
- **Sur-architecture C#** : interdiction d'introduire MediatR, CQRS, 5 projets de couches abstraites ou des abstractions génériques inutiles qui masquent la logique.
- **Logique cachée en JavaScript** : les fichiers JS (`indexedDb.js`, `browserBridge.js`) doivent rester de purs ponts techniques minimaux (ES2019 strict, zéro logique métier).
- **Écrasement silencieux des modifications** : une nouvelle extraction sur Mac ne doit jamais écraser les recettes créées/éditées/supprimées, la liste de courses, les favoris ou les photos ajoutées depuis l'iPhone ou l'iPad.
- **Téléchargement massif bloquant au démarrage** : ne jamais forcer le téléchargement de centaines de photos WebP avant d'afficher le catalogue.
- **Mentions non désirées** : ne pas afficher de mention de licence ni de nom d'auteur (`Arnaud B.`) dans le pied de page de l'interface web (le pied de page affiche uniquement `ThermoKeto — 100 % local & hors-ligne` ; le fichier `LICENSE` GPL-3.0 reste à la racine du dépôt).
- **Fuite de données privées dans Git** : ne jamais commiter les photos de livres (`photos/`), les jetons OAuth (`.gdrive_token.json`), ni les secrets client.

---

## 3. Contraintes techniques

- **SDK & Stack** : `.NET 10.0` (LTS, installé localement en `10.0.401`), Blazor WebAssembly standalone (`Microsoft.NET.Sdk.BlazorWebAssembly`), `Radzen.Blazor` (dernière version compatible `.NET 10`), tests `xUnit` + `bUnit`.
- **Déploiement GitHub Pages *(Arbitrage technique)* :**
  - Le dépôt garde `index.html` intact dans `main`. Le déploiement GitHub Pages de la PWA Blazor se fait via un workflow GitHub Actions dédié (`.github/workflows/deploy-blazor-pages.yml`) qui publie `blazor/ThermoKeto.Web` en :
    1. Injectant `<base href="/<repo>/" />` au moment du publish (en développement local `dotnet run`, `<base href="/" />` reste actif) ;
    2. Générant `404.html` configuré avec la profondeur de segments exacte (redirection SPA standard vers `index.html?p=...` restaurée par un petit script dans `index.html` avant le démarrage de Blazor, afin que le rafraîchissement de `/recette/<id>`, `/courses` ou `/parametres` fonctionne sans erreur 404) ;
    3. Conservant des chemins relatifs `./` dans `manifest.webmanifest` et une stratégie **Network-First** dans `service-worker.published.js` (excluant explicitement `googleapis.com` et `accounts.google.com`).
- **Compatibilité Safari iOS / iPadOS PWA** :
  - `viewport-fit=cover`, `apple-mobile-web-app-capable="yes"`, `apple-mobile-web-app-status-bar-style="black-translucent"`, `icons/apple-touch-icon.png` (réutilisées depuis `icons/`).
  - Respect de `env(safe-area-inset-top)` et `env(safe-area-inset-bottom)`.
  - Déverrouillage Web Audio au premier tap utilisateur ; ré-acquisition du *Screen Wake Lock* sur `visibilitychange`.
  - Syntaxe **ES2019 stricte** dans les petits scripts JS personnalisés et le Service Worker (pas de `?.` ni de `??`).
- **Compatibilité stricte du schéma recette (16 clés exactes)** avec `thermoketo_recipes.json` :
  - `id`, `title`, `category`, `tags`, `source`, `isKeto`, `isVaroma`, `illustration`, `servings`, `prepTimeMin`, `cookTimeMin`, `restTimeMin`, `difficulty`, `nutrition` (`calories`, `netCarbsG`, `fatG`, `proteinG`), `ingredients` (`section`, `name`, `qty`, `unit`), `steps` (`instruction`, `timeSec`, `temp`, `speed`, `reverse`).
  - Les 6 valeurs exactes de `category` : `Soupes & Potages`, `Poissons & Varoma`, `Plats Cétogènes`, `Gâteaux & Desserts Classiques`, `Pains & Pâtes`, `Autres`.
  - Les 8 valeurs exactes de `illustration` : `plat`, `soupe`, `poisson`, `cake`, `chocolat`, `millefeuille`, `pain`, `beurre`.
  - Format de `photos/manifest.json` : dictionnaire `<recipeId>` → `{ "file": "<id>.webp", "kind": "full" | "thumb", "w": int, "h": int }` (avec champ optionnel `sha1` ajouté côté synchro Drive pour la détection de changements).

---

## 4. Approches étudiées et choix retenu

| Approche | Principe | Compromis | Décision |
| :--- | :--- | :--- | :--- |
| **Approche A** *(Retenue)* | **1 projet Blazor WASM + Radzen + IndexedDB + Google Drive OAuth navigateur + script Python Mac** | 0 serveur, 0 compte tiers hors Google, déploiement 100 % GitHub Pages, code C# direct et très lisible. Après 1 h d'inactivité, la lecture hors-ligne dans IndexedDB reste instantanée mais la resynchro Drive peut demander 1 tap « Reconnecter Google ». | **Retenue par l'utilisateur** — meilleur équilibre simplicité, lisibilité C# et zéro infrastructure. `IGoogleAuthService` permet de passer à B sans refonte. |
| **Approche B** | Identique à A + micro Cloudflare Worker (~40 lignes JS) gérant le `refresh_token` OAuth Google | Synchro 100 % silencieuse sur iPhone sans jamais recliquer, mais impose un compte Cloudflare et un second déploiement JS à maintenir. | Écartée pour la V1 (évolution ultérieure possible derrière `IGoogleAuthService`). |
| **Approche C** | Blazor WASM + SQLite WASM / EF Core persisté dans IndexedDB, fichier `.db` synchronisé sur Google Drive | Requêtes EF Core familières, mais fichier binaire `.db` difficile à fusionner en cas d'éditions concurrentes Mac/iPhone, +3–5 Mo au démarrage, photos à gérer séparément de toute façon, et nécessite le workload `wasm-tools` (absent localement). | Écartée : LINQ sur `List<Recipe>` en mémoire (~1 ms pour 5 000 recettes) offre la même lisibilité sans friction. |

---

## 5. Architecture détaillée

### 5.1 Organisation des dossiers

```text
/Users/arnaud/Documents/Dev/TMX/
├── extract_recipes.py                 # Existant — inchangé
├── extract_photos.py                  # Existant — inchangé
├── thermoketo_recipes.json            # Existant — source maître Mac
├── photos/                            # Existant — ignoré par Git
├── sync_google_drive.py               # NOUVEAU — pousse base + photos livres vers Google Drive
├── tests/
│   └── test_sync_google_drive.py      # NOUVEAU — tests unitaires du script de synchro Mac
├── .github/workflows/
│   └── deploy-blazor-pages.yml        # NOUVEAU — déploiement GitHub Pages (<base href> + 404.html)
└── blazor/
    ├── ThermoKeto.slnx                # Solution .NET 10 (2 projets)
    ├── ThermoKeto.Web/                # PWA Blazor WASM + Radzen
    │   ├── Models/
    │   │   ├── Recipe.cs              # Schéma strict 16 champs + Ingredient, RecipeStep, NutritionInfo
    │   │   ├── RecipeCategories.cs    # Constantes catégories, difficultés, illustrations
    │   │   ├── PhotoManifestEntry.cs  # Entrée manifeste photo livre & photo utilisateur
    │   │   ├── ShoppingItem.cs        # Article de liste de courses synchronisé (avec tombstone)
    │   │   ├── RecipeChangeSet.cs     # Journal léger : upserts, deletes, favoris, userPhotos, shoppingItems
    │   │   ├── RecipeFilter.cs        # Critères complets (recherche, catégorie, Keto, Varoma, photo, favoris, glucides max, source, tri)
    │   │   └── SyncStatus.cs          # État courant de la synchro & métadonnées
    │   ├── Services/
    │   │   ├── IndexedDbStore.cs      # Pont C# typé vers indexedDb.js
    │   │   ├── RecipeRepository.cs    # Chargement/sauvegarde recettes, changements & courses dans IndexedDB
    │   │   ├── RecipeStateService.cs  # État en mémoire (recettes, favoris, courses) + événements UI
    │   │   ├── RecipeFilterService.cs # Filtrage LINQ (incl. glucides max & livre source), compteurs, tri
    │   │   ├── ServingsScaler.cs      # Recalcul lisible des quantités selon les portions
    │   │   ├── ShoppingListService.cs # Ajout depuis recette adaptée, ajout libre, cochage, purge
    │   │   ├── CookingTimerService.cs # Logique minuteur TM6 (démarrer, pause, fin, sonnerie)
    │   │   ├── IGoogleAuthService.cs  # Interface d'authentification (évolutive vers Approche B)
    │   │   ├── GoogleIdentityAuthService.cs # Double mode : GIS popup (desktop) + OAuth redirect (iOS standalone)
    │   │   ├── IGoogleDriveClient.cs  # Interface REST Google Drive v3
    │   │   ├── GoogleDriveClient.cs   # Appels HttpClient vers Drive API v3 (JSON & binaires WebP/JPEG)
    │   │   ├── SyncMerger.cs          # Fusion déterministe (recettes, favoris, userPhotos, shoppingItems)
    │   │   ├── GoogleDriveSyncService.cs # Orchestration synchro auto + file hors-ligne (JSON + photos utilisateur)
    │   │   ├── PhotoCacheService.cs   # Résolution priorité (userPhoto > livre Mac > SVG) + cache IndexedDB
    │   │   ├── RecipeJsonExchangeService.cs # Import/export JSON strict 16 champs
    │   │   └── BrowserBridgeService.cs # Pont C# vers OAuth, compression image, WakeLock, Audio, thème, download
    │   ├── Layout/
    │   │   └── MainLayout.razor       # RadzenLayout : en-tête, barre latérale, contenu, pied de page
    │   ├── Pages/
    │   │   ├── Home.razor             # Catalogue filtrable + statistiques + accès création
    │   │   ├── RecipeDetail.razor     # Fiche recette + portions + ajout courses + cuisson TM6 + éditer/supprimer
    │   │   ├── ShoppingList.razor     # Liste de courses synchronisée (/courses)
    │   │   └── Settings.razor         # Config Google Drive, synchro, cache photos, import/export, thème
    │   ├── Components/
    │   │   ├── FilterSidebar.razor    # Catégories + compteurs + Keto/Varoma/Photo/Favoris + Glucides max + Livre source
    │   │   ├── RecipeCard.razor       # Carte catalogue (photo HD / vignette droite / SVG + badges)
    │   │   ├── RecipePhotoBanner.razor # Rendu unifié HD plein cadre / vignette moitié droite / SVG
    │   │   ├── DishIllustration.razor # Illustrations SVG stylisées Verrière Botanique par plat
    │   │   ├── RecipeEditorDialog.razor # Création/édition recette + sélecteur photo/caméra + aperçu
    │   │   ├── CookingModeDialog.razor # Mode cuisson guidée TM6 étape par étape avec minuteur
    │   │   └── SyncStatusBadge.razor  # Indicateur discret d'état Drive + bouton synchro rapide
    │   └── wwwroot/
    │       ├── index.html             # Point d'entrée PWA + capture redirect SPA & OAuth + script GIS + métas iOS
    │       ├── 404.html               # Redirection SPA GitHub Pages
    │       ├── manifest.webmanifest   # Manifeste PWA chemins relatifs
    │       ├── service-worker.js      # Dev (minimal)
    │       ├── service-worker.published.js # Prod Network-First (excluant googleapis)
    │       ├── css/theme-verriere.css # Surcharge Radzen palette Verrière Botanique clair/sombre
    │       ├── js/indexedDb.js        # Pont minimal IndexedDB (~110 lignes ES2019)
    │       ├── js/browserBridge.js    # Pont minimal GIS/OAuth redirect + resize image + WakeLock + Audio (~160 lignes ES2019)
    │       └── icons/                 # Copie des icônes PWA existantes (192, 512, apple-touch-icon)
    └── ThermoKeto.Web.Tests/          # Tests unitaires & composants (xUnit + bUnit)
```

### 5.2 Modèle de données IndexedDB (base `thermoketo_blazor_v1`)
Quatre *object stores* simples, créés et gérés dans `wwwroot/js/indexedDb.js` :
1. `baseRecipes` (clé `id`) : les recettes issues du fichier de base (`recipes-base.json` de Drive ou d'un import JSON).
2. `changes` (clé unique `"current"`) : le document `RecipeChangeSet` contenant :
   - `upserts` : dictionnaire `recipeId` → `{ updatedAtUtc, recipe }` (recettes créées ou éditées).
   - `deletes` : dictionnaire `recipeId` → `deletedAtUtc` (tombstones des recettes supprimées).
   - `favorites` : dictionnaire `recipeId` → `{ isFavorite, updatedAtUtc }`.
   - `userPhotos` : dictionnaire `recipeId` → `{ fileName, contentType, kind, w, h, sha1, updatedAtUtc, isDeleted }` (photos ajoutées, remplacées ou explicitement retirées depuis la PWA).
   - `shoppingItems` : dictionnaire `itemId` → `ShoppingItem` (`id`, `name`, `qty`, `unit`, `recipeId`, `recipeTitle`, `isChecked`, `updatedAtUtc`, `isDeleted`).
   - `hasPendingPush` : booléen indiquant que des changements locaux attendent d'être envoyés vers Google Drive.
3. `photos` (clé `cacheKey`, ex. `"book:<id>"` ou `"user:<id>"`) : `{ cacheKey, recipeId, source, contentType, kind, w, h, sha1, blob, pendingUpload }` — images WebP/JPEG mises en cache localement sous forme de `Blob` binaire natif (zéro gonflement Base64).
4. `meta` (clé `key`) : métadonnées légères (`baseChecksum`, `changesModifiedTime`, `photoManifestChecksum`, `lastSyncUtc`, `driveFolderId`, `photoManifestJson`).

### 5.3 Architecture de synchronisation Google Drive (sans conflit)
Sur Google Drive, dans un dossier privé `ThermoKeto/` (à la racine du Drive de l'utilisateur) :

```text
Google Drive / ThermoKeto/
├── recipes-base.json          # Tableau JSON strict 16 champs (écrit uniquement par le Mac)
├── photos-manifest.json       # Manifeste des photos de livres avec sha1 (écrit uniquement par le Mac)
├── photos/                    # Photos de livres extraites sur Mac (écrit uniquement par le Mac)
│   └── agneau-roti-aux-herbes.webp
├── recipes-changes.json       # RecipeChangeSet léger (recettes éditées/créées, suppressions, favoris, userPhotos, courses — lu/écrit par la PWA)
└── user-photos/               # Photos ajoutées/remplacées depuis la PWA (iPhone/iPad/Mac)
    └── ma-recette-perso.webp
```

**Pourquoi cette séparation stricte des responsabilités garantit zéro conflit :**
- **Côté Mac (`sync_google_drive.py`)** : écrit uniquement `recipes-base.json`, `photos-manifest.json` et `photos/*.webp` (upload incrémental par `sha1`). Il ne modifie **jamais** `recipes-changes.json` ni `user-photos/`.
- **Côté PWA (iPhone / iPad / Mac)** :
  - **Édition / création / suppression de recette, favori ou liste de courses** : écriture immédiate dans IndexedDB (`changes` + `hasPendingPush = true`), puis envoi immédiat du petit fichier `recipes-changes.json` (quelques Ko) vers Drive si le jeton OAuth est actif et le réseau présent. Sinon, l'envoi se déclenche automatiquement au retour du réseau ou à la prochaine reconnexion.
  - **Ajout / remplacement de photo depuis la PWA (2A)** :
    1. L'utilisateur choisit ou prend une photo via `<InputFile accept="image/*" />` dans `RecipeEditorDialog`.
    2. `browserBridge.js` redimensionne l'image côté client (max `960 px` sur le grand côté) et l'encode en `image/webp` qualité `0.82` (avec repli automatique en `image/jpeg` si le navigateur ne supporte pas l'encodage WebP via Canvas).
    3. Le `Blob` (~40–120 Ko) est stocké immédiatement dans IndexedDB (`photos`, `cacheKey = "user:<id>"`, `pendingUpload = true`), et son entrée horodatée est ajoutée dans `RecipeChangeSet.UserPhotos`.
    4. À la synchronisation Drive, `GoogleDriveSyncService` uploade d'abord les `Blob` marqués `pendingUpload = true` vers `ThermoKeto/user-photos/<fileName>`, passe `pendingUpload = false`, puis publie `recipes-changes.json`.
  - **Récupération au lancement / sur clic Synchroniser** :
    1. Vérifie les `md5Checksum` / `modifiedTime` des 3 fichiers JSON sur Drive (1 appel `files.list`).
    2. Ne télécharge `recipes-base.json` que si son checksum a changé.
    3. Télécharge `recipes-changes.json` si sa date a changé, fusionne avec le `RecipeChangeSet` local via `SyncMerger.Merge(local, remote)` (règle déterministe Last-Write-Wins par clé via `updatedAtUtc` / `deletedAtUtc` pour `upserts`/`deletes`, `favorites`, `userPhotos` et `shoppingItems`), puis pousse les photos utilisateur en attente et le `RecipeChangeSet` fusionné si nécessaire.
    4. Met à jour `photos-manifest.json` en local sans bloquer l'affichage.
- **Priorité d'affichage et cache paresseux des photos (`PhotoCacheService`)** :
  1. Si `UserPhotos[id]` existe et `!isDeleted` → utilise la photo utilisateur (`user:<id>`, téléchargée depuis `user-photos/` si absente d'IndexedDB).
  2. Sinon, si `PhotoManifest[id]` existe (et non masquée par `UserPhotos[id].isDeleted`) → utilise la photo du livre Mac (`book:<id>`, téléchargée depuis `photos/` à la demande et mise en cache dans IndexedDB).
  3. Sinon (ou hors-ligne sans cache) → bascule instantanément sur `DishIllustration.razor` (illustration SVG stylisée).
  - Dans `/parametres`, un bouton **« Télécharger toutes les photos pour le hors-ligne »** permet de précharger en arrière-plan toutes les photos manquantes avec barre de progression et bouton Annuler.

### 5.4 Authentification Google Drive (Approche A — Double mode iOS PWA *(Arbitrage technique)*)
- **Pourquoi un double mode est indispensable** : sur iPhone/iPad installé en PWA « Sur l'écran d'accueil » (`display: standalone`), les popups `window.open` de Google Identity Services (`initTokenClient`) perdent souvent `window.opener` ou sont bloquées après un appel asynchrone Blazor.
- **Fonctionnement de `GoogleIdentityAuthService` + `browserBridge.js`** :
  1. **Navigateurs classiques (Mac, iPad Safari normal, Chrome/Edge)** : utilise le popup **Google Identity Services** (`google.accounts.oauth2.initTokenClient`, déclenché proprement côté JS sur clic utilisateur) avec le scope `https://www.googleapis.com/auth/drive.file`.
  2. **PWA autonome sur iOS / iPadOS (`navigator.standalone === true` ou `display-mode: standalone` sur WebKit iOS)** : bascule automatiquement sur le flux **OAuth 2.0 par redirection** (`https://accounts.google.com/o/oauth2/v2/auth?response_type=token&client_id=...&redirect_uri=...&scope=...&state=<nonce>`). Au retour, un script synchrone dans `index.html` (avant le démarrage de Blazor) vérifie le `state`, enregistre le jeton et son expiration dans `sessionStorage`, nettoie le fragment `#access_token=...` via `history.replaceState`, puis Blazor reprend la synchro automatiquement.
- **Configuration Google Cloud Console** (guide pas-à-pas affiché directement dans `/parametres`) :
  - Un seul projet Google Cloud gratuit (0 CB) avec Google Drive API activée :
    - Client ID **Application Web** pour la PWA (avec **Origines JavaScript autorisées** ET **URI de redirection autorisés** pour le mode standalone iOS), saisi une fois dans `/parametres` (stocké dans `localStorage`, jamais commité).
    - Client ID **Application de bureau** dans le **même projet Google Cloud** pour `sync_google_drive.py` sur Mac (les fichiers créés avec `drive.file` sont partagés entre les clients OAuth d'un même projet Google Cloud).
- **Expiration du jeton (1 h)** :
  - Si un appel Drive renvoie `401 Unauthorized`, aucune donnée locale n'est perdue : les changements restent dans IndexedDB (`hasPendingPush = true`), le badge affiche *« Reconnexion requise »* et un tap relance l'auth + la synchro.
- **Évolutivité vers Approche B** : `IGoogleAuthService` expose uniquement `GetAccessTokenAsync(bool interactive)`, `IsSignedIn`, `SignOutAsync()` et `OnAuthStateChanged`.

### 5.5 Ergonomie & Parcours utilisateur (100 % français)
- **Navigation** (`MainLayout.razor`) :
  - Barre haute épurée : logo/titre `ThermoKeto`, recherche globale, lien **Liste de courses** avec badge compteur d'articles non cochés, badge de synchro Google Drive (`SyncStatusBadge`), bouton `+ Nouvelle recette`, accès `/parametres`.
  - Barre latérale rétractable (`RadzenSidebar`) sur Mac/iPad (tiroir mobile sur iPhone) : catégories avec compteurs en direct, interrupteurs *Cétogène*, *Varoma*, *Avec photo*, *Favoris*, filtre **Glucides nets max** (g), filtre **Livre source** (liste déroulante), et tri (Titre A–Z, Temps total croissant, Glucides nets croissants).
  - Pied de page minimal : `ThermoKeto — 100 % local & hors-ligne`.
- **Catalogue (`Home.razor`)** :
  - Grille responsive de `RecipeCard` virtualisée/paginée pour rester fluide sur iPhone avec 1 600 à 5 000+ recettes.
  - Bandeau de synthèse : recettes affichées / total, nombre avec photo, bouton réinitialiser filtres.
  - Écran d'accueil guidé si IndexedDB est vide : **Connecter Google Drive** ou **Importer `thermoketo_recipes.json`**.
- **Fiche recette (`RecipeDetail.razor`)** :
  - Bannière `RecipePhotoBanner` (photo utilisateur / photo livre HD plein cadre / vignette droite sur fond dégradé / SVG stylisé).
  - Actions : Retour, Favori, **Ajouter aux courses** (ingrédients aux quantités adaptées), **Cuisine guidée TM6**, **Modifier**, **Supprimer** (avec confirmation).
  - Sélecteur de portions (`-` / `+`) recalculant dynamiquement les quantités (`ServingsScaler`, formatage français propre).
  - Macros, ingrédients groupés par section avec cases à cocher de préparation, étapes avec pastilles TM6 (durée, température, vitesse, sens inverse).
- **Liste de courses (`ShoppingList.razor`, `/courses`)** :
  - Saisie rapide d'un article libre (nom, quantité, unité), liste groupée ou filtrable (à acheter / cochés), origine recette affichée discrètement, boutons *Vider les articles cochés* et *Tout vider*, synchro automatique vers Drive.
- **Mode cuisson guidée TM6 (`CookingModeDialog.razor`)** :
  - Étape courante en grand format, pastilles TM6, minuteur interactif (Démarrer / Pause / Réinitialiser / +30 s), sonnerie Web Audio, interrupteur *Garder l'écran allumé* (Wake Lock).
- **Éditeur de recette (`RecipeEditorDialog.razor`)** :
  - Formulaire Radzen en onglets (*Général & Photo*, *Nutrition*, *Ingrédients*, *Étapes TM6*) avec validation C# (`DataAnnotations`) conforme au schéma strict 16 clés + sélecteur photo/caméra avec aperçu et suppression de photo personnalisée.

---

## 6. Stratégie de test & vérification

- **Tests C# (`ThermoKeto.Web.Tests`, xUnit + bUnit)** :
  - Sérialisation / désérialisation JSON stricte sur un échantillon réel de `thermoketo_recipes.json` (aller-retour sans perte des 16 clés).
  - `RecipeFilterService` : recherche insensible aux accents/casse, combinaisons catégorie + Keto + Varoma + Avec photo + Favoris + Glucides nets max + Livre source, compteurs, tris.
  - `ServingsScaler` & `ShoppingListService` : mise à l'échelle proportionnelle, ajout d'ingrédients adaptés aux courses, cochage, purge.
  - `SyncMerger` : fusion déterministe sans perte pour `upserts`/`deletes`, `favorites`, `userPhotos` (priorité et suppression), `shoppingItems`.
  - `GoogleDriveClient` & `GoogleDriveSyncService` : tests via `HttpMessageHandler` simulé (création dossier `ThermoKeto/` et `user-photos/`, synchro différentielle, upload de photo utilisateur en attente, gestion `401` sans perte locale, file hors-ligne).
  - Composants bUnit clés : `RecipeCard` (modes `full`, `thumb`, fallback SVG), `FilterSidebar`, `ShoppingList`, `RecipeEditorDialog` (validation).
- **Tests Python (`tests/test_sync_google_drive.py`)** :
  - Détection différentielle des photos par `sha1`, respect du verrou `recipes_file_lock` lors de la lecture de `thermoketo_recipes.json`, dry-run sans appel réseau, non-altération de `recipes-changes.json` et `user-photos/`.
- **Vérification JS & build** :
  - Contrôle syntaxe ES2019 sur `indexedDb.js`, `browserBridge.js`, `service-worker*.js`.
  - `dotnet build` et `dotnet test` verts.

---

## 7. Points laissés au choix du réalisateur (Builder)

- Choix du thème Radzen de base (`standard` ou `material`) servant de socle avant surcharge par `theme-verriere.css`.
- Choix exact du mécanisme de rendu du catalogue entre `<Virtualize>` Blazor et pagination `RadzenDataList` (tant que le défilement reste fluide sur iPhone avec 2 000+ recettes).
- Découpage précis des sous-composants internes d'édition des listes d'ingrédients et d'étapes.
- Structure exacte des classes de test et mocks `HttpMessageHandler`.
