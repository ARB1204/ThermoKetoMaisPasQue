# ThermoKeto Blazor WASM + Radzen + IndexedDB + Google Drive Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build an idiomatic, highly readable `.NET 11` Blazor WebAssembly + Radzen offline-first PWA for ThermoKeto with IndexedDB persistence, bidirectional conflict-free Google Drive sync (including synchronized shopping list and PWA photo uploads), and a Mac Python sync CLI.

**Architecture:** One standalone Blazor WASM project (`blazor/ThermoKeto.Web`) plus one xUnit/bUnit test project (`blazor/ThermoKeto.Web.Tests`) coexisting cleanly alongside the existing Python extraction pipeline. All business logic (filtering, scaling, shopping list, TM6 timers, Google Drive REST v3 calls, deterministic sync merging) lives in clean C# services, while two minimal ES2019 JS modules bridge IndexedDB, dual-mode OAuth (GIS popup + iOS standalone redirect), Canvas image compression, Wake Lock, and Web Audio.

**Tech Stack:** `.NET 11.0` (SDK `11.0.100`), Blazor WebAssembly, `Radzen.Blazor`, `xUnit`, `bUnit`, IndexedDB, Google Drive API v3, Python 3 (`sync_google_drive.py` + `pytest`), GitHub Actions (GitHub Pages).

**Spec:** [2026-12-30-thermoketo-blazor-design.md](file:///Users/arnaud/Documents/Dev/TMX/docs/superpowers/specs/2026-12-30-thermoketo-blazor-design.md)

## Global Constraints

- Target framework: `net11.0` (SDK `11.0.100` installed locally). Run `dotnet` commands with `DOTNET_CLI_HOME=/tmp/dotnet-home` inside sandbox (and `BypassSandbox: true` only for `dotnet restore` when NuGet network access is required).
- Strict 16-key JSON compatibility with `thermoketo_recipes.json`: `id`, `title`, `category`, `tags`, `source`, `isKeto`, `isVaroma`, `illustration`, `servings`, `prepTimeMin`, `cookTimeMin`, `restTimeMin`, `difficulty`, `nutrition` (`calories`, `netCarbsG`, `fatG`, `proteinG`), `ingredients` (`section`, `name`, `qty`, `unit`), `steps` (`instruction`, `timeSec`, `temp`, `speed`, `reverse`).
- Exact category enums: `Soupes & Potages`, `Poissons & Varoma`, `Plats Cétogènes`, `Gâteaux & Desserts Classiques`, `Pains & Pâtes`, `Autres`.
- Exact illustration enums: `plat`, `soupe`, `poisson`, `cake`, `chocolat`, `millefeuille`, `pain`, `beurre`.
- Verrière Botanique theme palette: light `#F8F5F1` / `#822F50` / `#4C7434` / `#2F6F94`; dark `#131013` / `#D66C95` / `#83B85D` / `#63ACD6`.
- Footer copy MUST be strictly `ThermoKeto — 100 % local & hors-ligne` (no license mention, no `Arnaud B.` mention in the web UI; GPL-3.0 `LICENSE` stays at repo root).
- All custom JS (`indexedDb.js`, `browserBridge.js`, `service-worker*.js`) MUST be strict ES2019 (no `?.` or `??`) and syntax-checked with `/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc`.
- Never modify `extract_recipes.py`, `extract_photos.py`, `serve_thermoketo.py`, `index.html`, or commit `thermoketo_recipes.json`, `photos/`, `.gdrive_token.json`, or `gdrive_credentials.json`.
- Zero over-engineering: no MediatR, no CQRS, no EF Core, no multi-layer project sprawl.

## Review Focus

1. **Malformed or partial recipe JSON on import or Drive sync** (null `nutrition`, missing `ingredients`/`steps`/`tags`, invalid JSON) → must normalize missing collections safely and report a clear French error without crashing (pinned in Task 1 `RecipeJsonTests`).
2. **Expired Google OAuth token (`401 Unauthorized`) while local edits or user photos wait to upload** → must preserve all IndexedDB state and `hasPendingPush = true`, switch status to `NeedsReconnect`, and flush cleanly once re-authenticated (pinned in Task 5 `GoogleDriveSyncServiceTests`).
3. **Concurrent edits or edit-vs-delete conflicts with equal or skewed UTC timestamps** → `SyncMerger.Merge` must be commutative and deterministic (upsert wins exact timestamp tie over delete) so Mac and iPhone converge identically (pinned in Task 3 `SyncMergerTests`).
4. **Zero/negative servings or unquantified ingredients (`qty == 0`, e.g. `"Sel"`, `"QS"`)** → `ServingsScaler` must never divide by zero or print `"0 g"`, keeping qualitative ingredients intact (pinned in Task 2 `ServingsScalerTests`).
5. **User replaces or removes a Mac book photo, then Mac re-syncs `photos-manifest.json`** → `UserPhotos[id]` (active replacement or `IsDeleted = true`) must always take precedence over `PhotoManifest[id]` and never be reverted by a Mac sync (pinned in Task 3 `SyncMergerTests` and Task 5 `PhotoCacheServiceTests`).

---

## File Map

| Area | Files | Responsibility |
| :--- | :--- | :--- |
| Config & Git | `.gitignore`, `.github/workflows/deploy-blazor-pages.yml` | Ignore `.NET` build outputs & OAuth secrets; publish Blazor PWA to GitHub Pages with `<base href="/<repo>/" />` + `404.html` |
| Solution & Projects | `blazor/ThermoKeto.slnx`, `blazor/ThermoKeto.Web/ThermoKeto.Web.csproj`, `blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj` | `.NET 11` Blazor WASM + `Radzen.Blazor` app and `xUnit` + `bUnit` test project |
| Models | `blazor/ThermoKeto.Web/Models/*.cs` | 16-key `Recipe` model, enums/constants, `PhotoManifestEntry`, `UserPhotoEntry`, `ShoppingItem`, `RecipeChangeSet`, `RecipeFilter`, `SyncStatus` |
| Core C# Services | `blazor/ThermoKeto.Web/Services/*.cs` | Pure C# JSON exchange, filtering, scaling, shopping list, TM6 timer, `SyncMerger`, IndexedDB repository, state container, Google OAuth, Drive REST v3 client, sync orchestrator, lazy photo cache, browser bridge |
| JS Bridges & PWA Assets | `blazor/ThermoKeto.Web/wwwroot/**` | `index.html`, `404.html`, `manifest.webmanifest`, `service-worker*.js`, `css/theme-verriere.css`, `js/indexedDb.js`, `js/browserBridge.js`, `icons/` |
| UI (Radzen) | `blazor/ThermoKeto.Web/Layout/MainLayout.razor`, `Pages/*.razor`, `Components/*.razor` | Layout, Catalog (`Home`), `RecipeDetail`, `ShoppingList` (`/courses`), `Settings` (`/parametres`), cards, photo banner, SVG illustrations, filter sidebar, editor dialog with photo upload, TM6 cooking mode dialog, sync badge |
| Mac Sync CLI | `sync_google_drive.py`, `tests/test_sync_google_drive.py` | Incremental Mac → Google Drive uploader for `recipes-base.json`, `photos-manifest.json`, and `photos/*.webp` respecting `recipes_file_lock` |

---

### Task 1: Solution Scaffold, Strict 16-Key Models & JSON Exchange

**Files:**
- Modify: `.gitignore`
- Create: `blazor/ThermoKeto.slnx`
- Create: `blazor/ThermoKeto.Web/ThermoKeto.Web.csproj`
- Create: `blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj`
- Create: `blazor/ThermoKeto.Web/Models/Recipe.cs`
- Create: `blazor/ThermoKeto.Web/Models/RecipeCategories.cs`
- Create: `blazor/ThermoKeto.Web/Models/PhotoManifestEntry.cs`
- Create: `blazor/ThermoKeto.Web/Models/ShoppingItem.cs`
- Create: `blazor/ThermoKeto.Web/Models/RecipeChangeSet.cs`
- Create: `blazor/ThermoKeto.Web/Models/RecipeFilter.cs`
- Create: `blazor/ThermoKeto.Web/Models/SyncStatus.cs`
- Create: `blazor/ThermoKeto.Web/Services/RecipeJsonExchangeService.cs`
- Copy: `icons/*` → `blazor/ThermoKeto.Web/wwwroot/icons/`
- Test: `blazor/ThermoKeto.Web.Tests/RecipeJsonTests.cs`

**Interfaces:**
- Produces:
  - `Recipe`, `Ingredient`, `RecipeStep`, `NutritionInfo` (exact JSON property names matching the 16-key schema, `System.Text.Json`)
  - `RecipeCategories.All`, `RecipeCategories.Illustrations`, `RecipeCategories.Difficulties`
  - `PhotoManifestEntry(string File, string Kind, int W, int H, string? Sha1 = null)` and `UserPhotoEntry` (`FileName`, `ContentType`, `Kind`, `W`, `H`, `Sha1`, `UpdatedAtUtc`, `IsDeleted`)
  - `ShoppingItem` (`Id`, `Name`, `Qty`, `Unit`, `RecipeId`, `RecipeTitle`, `IsChecked`, `UpdatedAtUtc`, `IsDeleted`)
  - `RecipeChangeSet` (`SchemaVersion`, `Upserts`, `Deletes`, `Favorites`, `UserPhotos`, `ShoppingItems`, `HasPendingPush`)
  - `RecipeFilter` (`SearchQuery`, `Category`, `KetoOnly`, `VaromaOnly`, `WithPhotoOnly`, `FavoritesOnly`, `MaxNetCarbsG`, `SourceBook`, `SortBy`)
  - `SyncStatus` (`State`: `Idle | Syncing | Synced | Offline | NeedsReconnect | Error`, `LastSyncUtc`, `PendingChangesCount`, `Message`)
  - `RecipeJsonExchangeService.DeserializeRecipes(string json) -> RecipeImportResult` (`IReadOnlyList<Recipe> Recipes`, `string? Error`)
  - `RecipeJsonExchangeService.SerializeRecipes(IEnumerable<Recipe> recipes) -> string`
  - `RecipeJsonExchangeService.GenerateSlug(string title) -> string`

- [ ] **Step 1: Update `.gitignore` and scaffold solution, `.csproj` files, and PWA icons**

Append `.NET` build artifacts and Google Drive credential/token ignores to `.gitignore`:
`blazor/**/bin/`, `blazor/**/obj/`, `.gdrive_token.json`, `gdrive_credentials.json`.
Create `blazor/ThermoKeto.slnx`, `blazor/ThermoKeto.Web/ThermoKeto.Web.csproj` (`net11.0`, `Microsoft.NET.Sdk.BlazorWebAssembly`, `Microsoft.AspNetCore.Components.WebAssembly`, `Microsoft.AspNetCore.Components.WebAssembly.DevServer`, `Radzen.Blazor`, `ServiceWorkerAssetsManifest` for published PWA), and `blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj` (`net11.0`, `Microsoft.NET.Test.Sdk`, `xunit`, `xunit.runner.visualstudio`, `bunit`). Copy `icons/*.png` to `blazor/ThermoKeto.Web/wwwroot/icons/`.
Restore NuGet packages (`dotnet restore blazor/ThermoKeto.slnx`, using `BypassSandbox: true` only for restore if needed).

- [ ] **Step 2: Write the failing tests in `blazor/ThermoKeto.Web.Tests/RecipeJsonTests.cs`**

```csharp
public class RecipeJsonTests
{
    [Fact]
    public void DeserializeAndSerialize_PreservesExact16Keys_FromRealSample()
    {
        // Uses a verbatim recipe JSON from thermoketo_recipes.json; verifies all 16 JSON keys exist after round-trip and no extra keys are added.
    }

    [Fact]
    public void DeserializeRecipes_NormalizesMissingOptionalCollectionsAndNutrition()
    {
        // Recipe JSON missing tags, ingredients, steps, nutrition -> deserializes with empty lists and zeroed NutritionInfo without throwing.
    }

    [Fact]
    public void DeserializeRecipes_ReturnsFrenchError_OnMalformedJson()
    {
        var result = RecipeJsonExchangeService.DeserializeRecipes("{ invalid json");
        Assert.NotNull(result.Error);
        Assert.Empty(result.Recipes);
    }

    [Theory]
    [InlineData("Crème brûlée à l'huile d'olive!", "creme-brulee-a-l-huile-d-olive")]
    [InlineData("   Bœuf Bourguignon — TM6  ", "boeuf-bourguignon-tm6")]
    public void GenerateSlug_RemovesAccentsAndNormalizes(string title, string expected)
    {
        Assert.Equal(expected, RecipeJsonExchangeService.GenerateSlug(title));
    }
}
```

- [ ] **Step 3: Run test to verify it fails**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
Expected: FAIL (types `Recipe`, `RecipeJsonExchangeService` do not exist).

- [ ] **Step 4: Implement `Models/*.cs` and `Services/RecipeJsonExchangeService.cs`**

Create all 7 model files under `blazor/ThermoKeto.Web/Models/` with `[JsonPropertyName]` matching the exact 16 keys and `DataAnnotations` on `Recipe` (`[Required]` title/category). Implement `RecipeJsonExchangeService` with `Normalize(Recipe)` ensuring non-null collections/nutrition/defaults and exact 16-key serialization.

- [ ] **Step 5: Run test to verify it passes**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
Expected: PASS (4/4 tests green).

- [ ] **Step 6: Commit**

```bash
git add .gitignore blazor/ThermoKeto.slnx blazor/ThermoKeto.Web/ blazor/ThermoKeto.Web.Tests/
git commit -m "feat(blazor): scaffold .NET 10 Blazor WASM + Radzen solution and strict recipe models"
```

---

### Task 2: Pure C# Domain Services (Filtering, Servings Scaling, Shopping List, TM6 Timer)

**Files:**
- Create: `blazor/ThermoKeto.Web/Services/RecipeFilterService.cs`
- Create: `blazor/ThermoKeto.Web/Services/ServingsScaler.cs`
- Create: `blazor/ThermoKeto.Web/Services/ShoppingListService.cs`
- Create: `blazor/ThermoKeto.Web/Services/CookingTimerService.cs`
- Test: `blazor/ThermoKeto.Web.Tests/RecipeFilterServiceTests.cs`
- Test: `blazor/ThermoKeto.Web.Tests/ServingsScalerTests.cs`
- Test: `blazor/ThermoKeto.Web.Tests/ShoppingListServiceTests.cs`
- Test: `blazor/ThermoKeto.Web.Tests/CookingTimerServiceTests.cs`

**Interfaces:**
- Consumes: `Recipe`, `RecipeFilter`, `RecipeCategories`, `ShoppingItem`, `Ingredient` from Task 1.
- Produces:
  - `RecipeFilterService.Apply(IReadOnlyList<Recipe> recipes, RecipeFilter filter, IReadOnlySet<string> photoIds, IReadOnlySet<string> favoriteIds) -> IReadOnlyList<Recipe>`
  - `RecipeFilterService.CountByCategory(IReadOnlyList<Recipe> recipes) -> IReadOnlyDictionary<string, int>`
  - `RecipeFilterService.GetDistinctSources(IReadOnlyList<Recipe> recipes) -> IReadOnlyList<string>`
  - `ServingsScaler.ScaleQuantity(double qty, int baseServings, int targetServings) -> double`
  - `ServingsScaler.FormatQuantity(double qty) -> string` (French formatting: `""` when `<= 0`, `"½"`, `"¼"`, `"¾"`, `"1,5"`, integers without decimals)
  - `ShoppingListService.BuildItemsFromRecipe(Recipe recipe, int targetServings, DateTimeOffset nowUtc) -> IReadOnlyList<ShoppingItem>`
  - `ShoppingListService.CreateManualItem(string name, double qty, string unit, DateTimeOffset nowUtc) -> ShoppingItem`
  - `CookingTimerService` (`RemainingSeconds`, `TotalSeconds`, `IsRunning`, `IsCompleted`, `Load(int seconds)`, `Start()`, `Pause()`, `Reset()`, `AddSeconds(int delta)`, `Tick()`, `event Action? OnTick`, `event Action? OnCompleted`)

- [ ] **Step 1: Write the failing unit tests**

Create the 4 test files covering:
- `RecipeFilterServiceTests`: accent/case-insensitive search across title/ingredients/tags/source; combined filters (`Category`, `KetoOnly`, `VaromaOnly`, `WithPhotoOnly`, `FavoritesOnly`, `MaxNetCarbsG`, `SourceBook`); category counts; sorting (`TitleAsc`, `TotalTimeAsc`, `NetCarbsAsc`).
- `ServingsScalerTests`: proportional scaling, French fractions (`0.5 -> "½"`, `1.5 -> "1,5"`, `250.0 -> "250"`), **Review Focus #4**: `qty == 0` returns `0` and formats to `""`, and `baseServings <= 0` safely falls back to factor `1.0` without dividing by zero.
- `ShoppingListServiceTests`: building scaled items from a recipe (preserving `RecipeId`, `RecipeTitle`, scaled `Qty`), manual item creation with trimmed name and deterministic GUID id.
- `CookingTimerServiceTests`: `Load(90)` → `Start()` → `Tick()` decrements, `AddSeconds(30)`, `Pause()` stops decrementing, reaching `0` stops timer and fires `OnCompleted` exactly once.

- [ ] **Step 2: Run tests to verify they fail**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
Expected: FAIL (services not defined).

- [ ] **Step 3: Implement the 4 pure C# domain services**

Implement `RecipeFilterService` (using `FormD` diacritic stripping for fast French search), `ServingsScaler`, `ShoppingListService`, and `CookingTimerService` (keeping `Tick()` directly callable for deterministic unit tests alongside a `PeriodicTimer` or `Timer` wrapper for live UI).

- [ ] **Step 4: Run tests to verify they pass**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
Expected: PASS (all tests green).

- [ ] **Step 5: Commit**

```bash
git add blazor/ThermoKeto.Web/Services/ blazor/ThermoKeto.Web.Tests/
git commit -m "feat(blazor): add filtering, servings scaling, shopping list, and TM6 timer services"
```

---

### Task 3: Deterministic Conflict-Free Sync Merger (`SyncMerger`)

**Files:**
- Create: `blazor/ThermoKeto.Web/Services/SyncMerger.cs`
- Test: `blazor/ThermoKeto.Web.Tests/SyncMergerTests.cs`

**Interfaces:**
- Consumes: `Recipe`, `RecipeChangeSet`, `RecipeUpsert`, `FavoriteEntry`, `UserPhotoEntry`, `ShoppingItem` from Task 1.
- Produces:
  - `SyncMerger.Merge(RecipeChangeSet local, RecipeChangeSet remote) -> SyncMergeResult` (`RecipeChangeSet Merged`, `bool DiffersFromRemote`, `bool DiffersFromLocal`)
  - `SyncMerger.MaterializeRecipes(IReadOnlyList<Recipe> baseRecipes, RecipeChangeSet changes) -> IReadOnlyList<Recipe>`
  - `SyncMerger.GetActiveFavorites(RecipeChangeSet changes) -> HashSet<string>`
  - `SyncMerger.GetActiveShoppingItems(RecipeChangeSet changes) -> IReadOnlyList<ShoppingItem>`

- [ ] **Step 1: Write the failing tests in `blazor/ThermoKeto.Web.Tests/SyncMergerTests.cs`**

Cover:
1. Mac adds new recipe in `baseRecipes` while iPhone edited another recipe in `changes` → `MaterializeRecipes` contains both.
2. iPhone deletes recipe `X` → `MaterializeRecipes` excludes `X` even when Mac re-imports `X` in `baseRecipes`.
3. Re-creating/editing recipe `X` with `UpdatedAtUtc > DeletedAtUtc` resurrects `X`; deleting with `DeletedAtUtc > UpdatedAtUtc` hides `X`.
4. **Review Focus #3**: Exact timestamp tie between upsert and delete → upsert wins deterministically; `Merge(a, b)` and `Merge(b, a)` produce identical `Merged` state (commutativity).
5. Concurrent edits on same recipe across two devices → newer `UpdatedAtUtc` wins; edits on distinct recipes both survive.
6. Favorites LWW merge (`IsFavorite = false` with newer timestamp clears older `true`).
7. **Review Focus #5**: `UserPhotos` merge preserves custom photo replacement and `IsDeleted = true` tombstone (newer timestamp wins).
8. `ShoppingItems` merge preserves checked state, additions from both devices, and `IsDeleted = true` tombstones.

- [ ] **Step 2: Run tests to verify they fail**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --filter SyncMergerTests --no-restore`
Expected: FAIL (`SyncMerger` not defined).

- [ ] **Step 3: Implement `Services/SyncMerger.cs`**

Implement deterministic LWW per-key merging across `Upserts`/`Deletes`, `Favorites`, `UserPhotos`, and `ShoppingItems`, plus `MaterializeRecipes` (applying active upserts and filtering out active deletes over `baseRecipes`) and structural comparison for `DiffersFromRemote`/`DiffersFromLocal`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add blazor/ThermoKeto.Web/Services/SyncMerger.cs blazor/ThermoKeto.Web.Tests/SyncMergerTests.cs
git commit -m "feat(blazor): add deterministic conflict-free SyncMerger for recipes, photos, and shopping list"
```

---

### Task 4: ES2019 Browser Bridges, IndexedDB Repository & In-Memory State Container

**Files:**
- Create: `blazor/ThermoKeto.Web/wwwroot/js/indexedDb.js`
- Create: `blazor/ThermoKeto.Web/wwwroot/js/browserBridge.js`
- Create: `blazor/ThermoKeto.Web/Services/IRecipeRepository.cs`
- Create: `blazor/ThermoKeto.Web/Services/IndexedDbStore.cs`
- Create: `blazor/ThermoKeto.Web/Services/RecipeRepository.cs`
- Create: `blazor/ThermoKeto.Web/Services/BrowserBridgeService.cs`
- Create: `blazor/ThermoKeto.Web/Services/RecipeStateService.cs`
- Test: `blazor/ThermoKeto.Web.Tests/RecipeStateServiceTests.cs`

**Interfaces:**
- Consumes: Task 1 models, Task 2 `ShoppingListService`, Task 3 `SyncMerger`.
- Produces:
  - `IRecipeRepository`: `LoadBaseRecipesAsync()`, `SaveBaseRecipesAsync(IReadOnlyList<Recipe>)`, `LoadChangesAsync()`, `SaveChangesAsync(RecipeChangeSet)`, `LoadMetaAsync(string key)`, `SaveMetaAsync(string key, string value)`, `GetPhotoBlobAsync(string cacheKey)`, `SavePhotoBlobAsync(CachedPhotoRecord)`, `GetPendingPhotoUploadsAsync()`, `MarkPhotoUploadedAsync(string cacheKey)`, `ClearAllAsync()`.
  - `RecipeStateService`: `Recipes`, `BaseRecipes`, `Changes`, `PhotoManifest`, `FavoriteIds`, `ShoppingItems`, `IsInitialized`, `event Action? OnChange`, `InitializeAsync()`, `UpsertRecipeAsync(Recipe, PendingUserPhoto?)`, `DeleteRecipeAsync(string id)`, `RemoveCustomPhotoAsync(string recipeId)`, `ToggleFavoriteAsync(string recipeId)`, `AddRecipeToShoppingListAsync(Recipe, int servings)`, `AddManualShoppingItemAsync(string name, double qty, string unit)`, `ToggleShoppingItemAsync(string itemId)`, `RemoveShoppingItemAsync(string itemId)`, `ClearCheckedShoppingItemsAsync()`, `ClearAllShoppingItemsAsync()`, `ReplaceBaseRecipesAsync(IReadOnlyList<Recipe>)`, `ApplyMergedChangesAsync(RecipeChangeSet, bool markPendingPush)`, `UpdatePhotoManifestAsync(Dictionary<string, PhotoManifestEntry>)`.
  - `BrowserBridgeService`: `DetectIosStandaloneAsync()`, `StartGoogleAuthAsync(string clientId, string scope, bool interactive)`, `ConsumeRedirectTokenAsync()`, `ResizeImageAsync(byte[] bytes, string contentType, int maxDimension)`, `DownloadTextFileAsync(string fileName, string content)`, `PlayTimerChimeAsync()`, `UnlockAudioAsync()`, `SetWakeLockAsync(bool enabled)`, `GetThemeAsync()`, `SetThemeAsync(string theme)`, `GetLocalSettingAsync(string key)`, `SetLocalSettingAsync(string key, string value)`.

- [ ] **Step 1: Write the failing tests in `blazor/ThermoKeto.Web.Tests/RecipeStateServiceTests.cs`**

Using an in-memory `FakeRecipeRepository : IRecipeRepository`, assert:
- `InitializeAsync` loads base recipes + merges changes + loads photo manifest.
- `UpsertRecipeAsync` creates/updates recipe, sets `HasPendingPush = true`, persists to repository, and raises `OnChange`.
- `UpsertRecipeAsync` with a `PendingUserPhoto` stores the photo record with `PendingUpload = true` and adds `UserPhotos[recipe.Id]`.
- `DeleteRecipeAsync` removes recipe from `Recipes` and records a tombstone in `Changes.Deletes`.
- `ToggleFavoriteAsync` flips favorite state and persists.
- `AddRecipeToShoppingListAsync`, `ToggleShoppingItemAsync`, `ClearCheckedShoppingItemsAsync` update `ShoppingItems` and set `HasPendingPush = true`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --filter RecipeStateServiceTests --no-restore`
Expected: FAIL (`IRecipeRepository` / `RecipeStateService` not defined).

- [ ] **Step 3: Implement `indexedDb.js`, `browserBridge.js`, and C# repository/bridge/state services**

- `indexedDb.js` (strict ES2019, `window.ThermoKetoIdb`): opens `thermoketo_blazor_v1` with stores `baseRecipes`, `changes`, `photos`, `meta`; provides clean Promise wrappers (`getAllBaseRecipes`, `putBaseRecipes`, `getChanges`, `putChanges`, `getMeta`, `putMeta`, `getPhotoObjectUrl`, `getPhotoBytes`, `putPhotoBytes`, `getPendingPhotos`, `markPhotoUploaded`, `clearAll`).
- `browserBridge.js` (strict ES2019, `window.ThermoKetoBridge`): dual-mode Google OAuth (`initTokenClient` popup on desktop/regular browsers + `accounts.google.com/o/oauth2/v2/auth?response_type=token` redirect on iOS standalone PWA with CSRF `state` validation via `sessionStorage`), Canvas resize/compress (`max 960px`, WebP with JPEG fallback + WebCrypto SHA-1), Wake Lock + `visibilitychange`, Web Audio 3-tone chime + iOS unlock, theme class toggle, JSON file download, `localStorage` helpers.
- Implement `IRecipeRepository`, `IndexedDbStore`, `RecipeRepository`, `BrowserBridgeService`, `RecipeStateService`.

- [ ] **Step 4: Run tests and ES2019 JS syntax verification**

Run:
`DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
`/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc -e "checkSyntax(read('blazor/ThermoKeto.Web/wwwroot/js/indexedDb.js')); checkSyntax(read('blazor/ThermoKeto.Web/wwwroot/js/browserBridge.js')); print('JS_OK');"`
Expected: All C# tests PASS and `JS_OK` printed with exit code 0.

- [ ] **Step 5: Commit**

```bash
git add blazor/ThermoKeto.Web/wwwroot/js/ blazor/ThermoKeto.Web/Services/ blazor/ThermoKeto.Web.Tests/RecipeStateServiceTests.cs
git commit -m "feat(blazor): add ES2019 IndexedDB/browser bridges, repository, and RecipeStateService"
```

---

### Task 5: Google Drive Auth, Drive REST v3 Client, Sync Orchestrator & Lazy Photo Cache

**Files:**
- Create: `blazor/ThermoKeto.Web/Services/IGoogleAuthService.cs`
- Create: `blazor/ThermoKeto.Web/Services/GoogleIdentityAuthService.cs`
- Create: `blazor/ThermoKeto.Web/Services/IGoogleDriveClient.cs`
- Create: `blazor/ThermoKeto.Web/Services/GoogleDriveClient.cs`
- Create: `blazor/ThermoKeto.Web/Services/GoogleDriveSyncService.cs`
- Create: `blazor/ThermoKeto.Web/Services/PhotoCacheService.cs`
- Test: `blazor/ThermoKeto.Web.Tests/GoogleDriveClientTests.cs`
- Test: `blazor/ThermoKeto.Web.Tests/GoogleDriveSyncServiceTests.cs`
- Test: `blazor/ThermoKeto.Web.Tests/PhotoCacheServiceTests.cs`

**Interfaces:**
- Consumes: Task 1 models, Task 3 `SyncMerger`, Task 4 `IRecipeRepository`, `RecipeStateService`, `BrowserBridgeService`.
- Produces:
  - `IGoogleAuthService`: `bool IsConfigured`, `bool IsSignedIn`, `event Action? OnAuthStateChanged`, `Task<string?> GetClientIdAsync()`, `Task SetClientIdAsync(string clientId)`, `Task<string?> GetAccessTokenAsync(bool interactive)`, `Task InvalidateTokenAsync()`, `Task SignOutAsync()`.
  - `IGoogleDriveClient`: `EnsureFolderAsync(string token, string folderName, string? parentId = null) -> Task<string>`, `ListFilesInFolderAsync(string token, string folderId) -> Task<IReadOnlyList<DriveFileInfo>>`, `DownloadTextAsync(string token, string fileId) -> Task<string>`, `DownloadBytesAsync(string token, string fileId) -> Task<byte[]>`, `UploadFileAsync(string token, string folderId, string fileName, string contentType, byte[] content, string? existingFileId = null) -> Task<DriveFileInfo>`.
  - `GoogleDriveSyncService`: `SyncStatus Status`, `event Action? OnStatusChanged`, `Task<SyncStatus> SyncAsync(bool interactive = false, CancellationToken ct = default)`, `Task PushPendingChangesAsync(CancellationToken ct = default)`.
  - `PhotoCacheService`: `Task<ResolvedPhoto?> GetDisplayPhotoAsync(string recipeId, CancellationToken ct = default)`, `Task<int> PrefetchAllMissingPhotosAsync(IProgress<PhotoPrefetchProgress>? progress, CancellationToken ct = default)`, `HashSet<string> GetAllRecipeIdsWithPhoto()`.

- [ ] **Step 1: Write the failing tests**

Create:
- `GoogleDriveClientTests.cs` (using fake `HttpMessageHandler`): folder search/creation, file listing with `md5Checksum`/`modifiedTime`, multipart upload for new file vs `PATCH` update for existing file, throwing `GoogleDriveUnauthorizedException` on HTTP `401`.
- `GoogleDriveSyncServiceTests.cs`:
  - Skips downloading `recipes-base.json` when remote `md5Checksum` matches cached meta.
  - Downloads `recipes-base.json` when checksum changes and merges remote `recipes-changes.json` with local edits without data loss.
  - Uploads pending user photos to `user-photos/` BEFORE pushing `recipes-changes.json`, then marks photos uploaded.
  - **Review Focus #2**: HTTP `401` during sync preserves all local edits and pending photos (`HasPendingPush` remains `true`), invalidates token, sets `Status.State == SyncState.NeedsReconnect`, and succeeds cleanly on subsequent sync with fresh token.
- `PhotoCacheServiceTests.cs`:
  - **Review Focus #5**: Active `UserPhotos[id]` takes priority over `PhotoManifest[id]`; `UserPhotos[id].IsDeleted == true` hides book photo (returns `null` → SVG fallback) even after Mac manifest refresh.
  - Cache hit in IndexedDB returns immediately without calling `IGoogleDriveClient`.
  - SHA-1 mismatch triggers re-download from Drive and updates IndexedDB cache.
  - Offline / no token returns `null` cleanly instead of throwing.

- [ ] **Step 2: Run tests to verify they fail**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --filter "GoogleDrive|PhotoCache" --no-restore`
Expected: FAIL.

- [ ] **Step 3: Implement the 6 Google Drive & Photo Cache service files**

Implement clean C# `HttpClient` calls against `https://www.googleapis.com/drive/v3` and `https://www.googleapis.com/upload/drive/v3`, `GoogleIdentityAuthService` delegating popup/redirect to `BrowserBridgeService`, `GoogleDriveSyncService` orchestrating `ThermoKeto/` (`recipes-base.json`, `recipes-changes.json`, `photos-manifest.json`, `photos/`, `user-photos/`), and `PhotoCacheService` resolving priority + lazy caching + cancellable offline prefetch.

- [ ] **Step 4: Run tests to verify they pass**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add blazor/ThermoKeto.Web/Services/ blazor/ThermoKeto.Web.Tests/
git commit -m "feat(blazor): add dual-mode Google Drive auth, REST v3 sync orchestrator, and lazy photo cache"
```

---

### Task 6: Verrière Botanique Radzen Theme, PWA Shell, MainLayout & Catalog (`Home.razor`)

**Files:**
- Create: `blazor/ThermoKeto.Web/Program.cs`
- Create: `blazor/ThermoKeto.Web/App.razor`
- Create: `blazor/ThermoKeto.Web/_Imports.razor`
- Create: `blazor/ThermoKeto.Web/wwwroot/index.html`
- Create: `blazor/ThermoKeto.Web/wwwroot/404.html`
- Create: `blazor/ThermoKeto.Web/wwwroot/manifest.webmanifest`
- Create: `blazor/ThermoKeto.Web/wwwroot/service-worker.js`
- Create: `blazor/ThermoKeto.Web/wwwroot/service-worker.published.js`
- Create: `blazor/ThermoKeto.Web/wwwroot/css/theme-verriere.css`
- Create: `blazor/ThermoKeto.Web/Layout/MainLayout.razor`
- Create: `blazor/ThermoKeto.Web/Components/DishIllustration.razor`
- Create: `blazor/ThermoKeto.Web/Components/RecipePhotoBanner.razor`
- Create: `blazor/ThermoKeto.Web/Components/RecipeCard.razor`
- Create: `blazor/ThermoKeto.Web/Components/FilterSidebar.razor`
- Create: `blazor/ThermoKeto.Web/Components/SyncStatusBadge.razor`
- Create: `blazor/ThermoKeto.Web/Pages/Home.razor`
- Test: `blazor/ThermoKeto.Web.Tests/CatalogComponentsTests.cs`

**Interfaces:**
- Consumes: Task 1–5 models & services.
- Produces:
  - `RecipePhotoBanner` parameters: `[Parameter] public Recipe Recipe`, `[Parameter] public bool Compact` (renders full-bleed for `kind == "full"`, right-half split preserving dish background for `kind == "thumb"`, or `DishIllustration` SVG fallback).
  - `RecipeCard` parameters: `[Parameter] public Recipe Recipe`, `[Parameter] public bool IsFavorite`, `[Parameter] public EventCallback<string> OnOpen`, `[Parameter] public EventCallback<string> OnToggleFavorite`.
  - `FilterSidebar` parameters: `[Parameter] public RecipeFilter Filter`, `[Parameter] public IReadOnlyDictionary<string, int> CategoryCounts`, `[Parameter] public IReadOnlyList<string> Sources`, `[Parameter] public int TotalCount`, `[Parameter] public int PhotoCount`, `[Parameter] public EventCallback OnFilterChanged`.
  - `SyncStatusBadge` component displaying live `GoogleDriveSyncService.Status` and triggering interactive reconnect/sync.
  - `Home.razor` at `@page "/"` displaying stats bar, `<Virtualize>` or paginated `RadzenDataList` of `RecipeCard`, and guided empty-state onboarding (Connect Google Drive or Import JSON).

- [ ] **Step 1: Write the failing bUnit tests in `blazor/ThermoKeto.Web.Tests/CatalogComponentsTests.cs`**

Register Radzen services (`AddRadzenComponents()`) + test fakes in bUnit context and assert:
- `RecipePhotoBanner` renders `.tk-photo-full` for `kind == "full"`, `.tk-photo-thumb-split` (keeping dish gradient background + right-half thumbnail) for `kind == "thumb"`, and SVG `DishIllustration` when no photo is cached.
- `RecipeCard` renders recipe title, Keto/Varoma badges, prep+cook time, and invokes `OnOpen` when clicked.
- `FilterSidebar` renders all 6 exact categories with their live counts, switches (`Cétogène`, `Varoma`, `Avec photo`, `Favoris`), `Glucides nets max`, and `Livre source`.
- `MainLayout` footer renders exact text `ThermoKeto — 100 % local & hors-ligne` and contains neither `GPL` nor `Arnaud B.`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --filter CatalogComponentsTests --no-restore`
Expected: FAIL.

- [ ] **Step 3: Implement PWA shell, Verrière Botanique CSS, `Program.cs`, `MainLayout`, and catalog components**

- `index.html`: `<base href="/" />`, iOS PWA meta tags (`viewport-fit=cover`, `apple-mobile-web-app-capable`), Verrière Botanique `theme-color`, Radzen CSS + `css/theme-verriere.css`, synchronous pre-Blazor script handling both SPA `?p=` restoration from `404.html` and OAuth `#access_token=...` capture for iOS standalone mode, GIS `https://accounts.google.com/gsi/client` (`async defer`), `js/indexedDb.js`, `js/browserBridge.js`.
- `service-worker.published.js`: strict ES2019, **Network-First** strategy with `CACHE_NAME = 'thermoketo-blazor-v1'`, bypassing `googleapis.com` and `accounts.google.com`.
- `theme-verriere.css`: Radzen CSS variables (`--rz-primary: #822F50`, light/dark tokens matching `#F8F5F1`/`#131013`, safe-area padding, `.tk-photo-full`, `.tk-photo-thumb-split` right-half layout, responsive grid).
- `MainLayout.razor`, `DishIllustration.razor` (all 8 illustration keys + dish-specific SVG variants), `RecipePhotoBanner.razor`, `RecipeCard.razor`, `FilterSidebar.razor`, `SyncStatusBadge.razor`, `Home.razor`.

- [ ] **Step 4: Run tests and ES2019 Service Worker syntax check**

Run:
`DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
`/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc -e "checkSyntax(read('blazor/ThermoKeto.Web/wwwroot/service-worker.published.js')); checkSyntax(read('blazor/ThermoKeto.Web/wwwroot/service-worker.js')); print('SW_OK');"`
Expected: All bUnit & xUnit tests PASS and `SW_OK`.

- [ ] **Step 5: Commit**

```bash
git add blazor/ThermoKeto.Web/ blazor/ThermoKeto.Web.Tests/CatalogComponentsTests.cs
git commit -m "feat(blazor): add Verriere Botanique Radzen theme, PWA shell, layout, and catalog"
```

---

### Task 7: Recipe Detail, TM6 Cooking Mode, Recipe Editor (with Photo Upload), Shopping List & Settings

**Files:**
- Create: `blazor/ThermoKeto.Web/Pages/RecipeDetail.razor`
- Create: `blazor/ThermoKeto.Web/Components/CookingModeDialog.razor`
- Create: `blazor/ThermoKeto.Web/Components/RecipeEditorDialog.razor`
- Create: `blazor/ThermoKeto.Web/Pages/ShoppingList.razor`
- Create: `blazor/ThermoKeto.Web/Pages/Settings.razor`
- Test: `blazor/ThermoKeto.Web.Tests/InteractivePagesTests.cs`

**Interfaces:**
- Consumes: All models, services, and components from Tasks 1–6.
- Produces:
  - `@page "/recette/{Id}"` (`RecipeDetail.razor`): servings `-`/`+` scaling, favorite toggle, add scaled ingredients to shopping list, launch `CookingModeDialog`, open `RecipeEditorDialog`, delete with `DialogService.Confirm`.
  - `CookingModeDialog.razor`: step-by-step TM6 view, temp/speed/reverse badges, live `CookingTimerService` controls, Web Audio unlock + chime, Wake Lock switch.
  - `RecipeEditorDialog.razor`: tabbed Radzen editor (*Général & Photo*, *Nutrition*, *Ingrédients*, *Étapes TM6*), `<InputFile accept="image/*" />` triggering `BrowserBridgeService.ResizeImageAsync`, preview & remove custom photo button, `DataAnnotations` validation returning `RecipeEditorResult(Recipe, PendingUserPhoto?, bool RemoveCustomPhoto)`.
  - `@page "/courses"` (`ShoppingList.razor`): manual item input, check/uncheck items, recipe source chip, remove item, clear checked, clear all.
  - `@page "/parametres"` (`Settings.razor`): Google Cloud OAuth Client ID input + built-in French setup guide (including both JS Origins and iOS Redirect URI), Connect/Sync/Disconnect buttons, offline photo prefetcher with `RadzenProgressBar` + Cancel, JSON import (`<InputFile accept=".json" />`) & strict 16-key export, theme selector (Auto/Clair/Sombre), reset local cache with confirmation.

- [ ] **Step 1: Write the failing bUnit tests in `blazor/ThermoKeto.Web.Tests/InteractivePagesTests.cs`**

Assert:
- `RecipeDetail` scales ingredient quantities when servings change and adds scaled ingredients to `RecipeStateService.ShoppingItems` when clicking « Ajouter aux courses ».
- `RecipeEditorDialog` blocks submission when title is empty (validation message visible) and emits a valid 16-key `Recipe` on valid submit.
- `ShoppingList` renders active items, allows adding a manual item, toggling checked state, and clearing checked items.
- `Settings` displays Google Drive setup section, persists Client ID via `IGoogleAuthService`, and renders JSON export/import controls.

- [ ] **Step 2: Run tests to verify they fail**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --filter InteractivePagesTests --no-restore`
Expected: FAIL.

- [ ] **Step 3: Implement the 5 interactive pages/dialogs**

Implement `RecipeDetail.razor`, `CookingModeDialog.razor`, `RecipeEditorDialog.razor`, `ShoppingList.razor`, and `Settings.razor` using clean, idiomatic Radzen components and wire `+ Nouvelle recette` in `MainLayout` / `Home` to open `RecipeEditorDialog`.

- [ ] **Step 4: Run full `.NET` test suite**

Run: `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.Web.Tests/ThermoKeto.Web.Tests.csproj --no-restore`
Expected: PASS (all unit + bUnit tests green).

- [ ] **Step 5: Commit**

```bash
git add blazor/ThermoKeto.Web/ blazor/ThermoKeto.Web.Tests/InteractivePagesTests.cs
git commit -m "feat(blazor): add recipe detail, TM6 cooking mode, editor with photo upload, shopping list, and settings"
```

---

### Task 8: Mac Google Drive Sync CLI (`sync_google_drive.py`)

**Files:**
- Create: `sync_google_drive.py`
- Test: `tests/test_sync_google_drive.py`

**Interfaces:**
- Consumes: `recipes_file_lock` from `extract_recipes.py`, `thermoketo_recipes.json`, `photos/manifest.json`, `photos/*.webp`.
- Produces:
  - `build_enriched_photo_manifest(manifest_path: Path, photos_dir: Path) -> dict[str, dict]` (adds `sha1` to each entry whose file exists).
  - `compute_photo_upload_diff(local_manifest: dict, remote_manifest: dict) -> list[str]` (returns only recipe IDs with new or changed `sha1`).
  - `sync_to_drive(recipes_path, photos_dir, drive_client, dry_run=False) -> SyncSummary` (reads `thermoketo_recipes.json` under `recipes_file_lock`, uploads `recipes-base.json`, `photos-manifest.json`, and changed `photos/*.webp` only; never writes `recipes-changes.json` or `user-photos/`).
  - CLI entrypoint: `.venv/bin/python sync_google_drive.py [--credentials gdrive_credentials.json] [--token .gdrive_token.json] [--dry-run]`, using Python stdlib (`urllib`, `http.server` local OAuth loopback flow, `hashlib`) so **zero extra pip dependencies** are required.

- [ ] **Step 1: Write the failing pytest tests in `tests/test_sync_google_drive.py`**

```python
def test_build_enriched_photo_manifest_adds_sha1(tmp_path): ...
def test_compute_photo_upload_diff_skips_unchanged_sha1(): ...
def test_sync_to_drive_uploads_only_base_and_changed_photos_and_never_touches_user_files(tmp_path): ...
def test_sync_to_drive_dry_run_makes_zero_uploads(tmp_path): ...
```

- [ ] **Step 2: Run pytest to verify it fails**

Run: `.venv/bin/python -m pytest tests/test_sync_google_drive.py -v`
Expected: FAIL (`ModuleNotFoundError: No module named 'sync_google_drive'`).

- [ ] **Step 3: Implement `sync_google_drive.py`**

Implement stdlib-only Google Drive API v3 client (desktop OAuth loopback flow storing refresh token in `.gdrive_token.json`), `recipes_file_lock` safe read of `thermoketo_recipes.json`, incremental SHA-1 photo diffing, and clean French CLI progress summary.

- [ ] **Step 4: Run pytest to verify it passes**

Run: `.venv/bin/python -m pytest tests/test_sync_google_drive.py -v`
Expected: PASS (4/4 green).

- [ ] **Step 5: Commit**

```bash
git add sync_google_drive.py tests/test_sync_google_drive.py
git commit -m "feat(sync): add stdlib Mac-to-Google-Drive incremental sync CLI"
```

---

### Task 9: GitHub Pages Workflow & Full End-to-End Verification

**Files:**
- Create: `.github/workflows/deploy-blazor-pages.yml`
- Create: `blazor/README.md` (concise French dev, Google Cloud OAuth setup, and GitHub Pages guide)

**Interfaces:**
- Produces: GitHub Actions workflow publishing `blazor/ThermoKeto.Web` (`Release`) to GitHub Pages with dynamic `<base href="/${{ github.event.repository.name }}/" />`, matching `404.html` path segment count (`1`), and `.nojekyll`.

- [ ] **Step 1: Create `.github/workflows/deploy-blazor-pages.yml` and `blazor/README.md`**

Workflow uses `actions/checkout@v4`, `actions/setup-dotnet@v4` (`11.0.x`), `dotnet test`, `dotnet publish blazor/ThermoKeto.Web/ThermoKeto.Web.csproj -c Release -o release`, rewrites `<base href="/" />` to `<base href="/${{ github.event.repository.name }}/" />` in `release/wwwroot/index.html`, sets `pathSegmentsToKeep = 1` in `release/wwwroot/404.html`, adds `.nojekyll`, and deploys via `actions/upload-pages-artifact@v3` + `actions/deploy-pages@v4`.

- [ ] **Step 2: Run full verification suite (`.NET` + `Release` publish + JS ES2019 + Python pytest)**

Run:
1. `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet test blazor/ThermoKeto.slnx --no-restore -v normal`
2. `DOTNET_CLI_HOME=/tmp/dotnet-home dotnet publish blazor/ThermoKeto.Web/ThermoKeto.Web.csproj -c Release --no-restore -o /tmp/thermoketo-blazor-pub`
3. Verify `index.html`, `404.html`, `manifest.webmanifest`, `service-worker.js`, `css/theme-verriere.css`, `js/indexedDb.js`, `js/browserBridge.js`, and `_framework/blazor.webassembly.js` exist in `/tmp/thermoketo-blazor-pub/wwwroot` and check all custom JS files with `jsc`.
4. `.venv/bin/python -m pytest tests/ -k "not (extracts_real_pdf_page or reports_out_of_range)" -v`
Expected: 100% PASS across `.NET` tests, Release publish, JS syntax checks, and all Python tests.

- [ ] **Step 3: Smoke-test live Blazor app locally**

Start `dotnet run --project blazor/ThermoKeto.Web/ThermoKeto.Web.csproj --no-build --urls http://127.0.0.1:5088` briefly, verify HTTP `200 OK` on `/`, stop the smoke-test process, and clean up `/tmp/thermoketo-blazor-pub`.

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/deploy-blazor-pages.yml blazor/README.md
git commit -m "ci(blazor): add GitHub Pages deployment workflow and setup guide"
```
