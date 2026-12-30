# ThermoKeto — PWA Blazor WebAssembly + Radzen + IndexedDB + Google Drive

Application web autonome (.NET 11, Blazor WebAssembly, `Radzen.Blazor`) conçue pour une lisibilité maximale en C# pur, 100 % hors-ligne via IndexedDB et synchronisée avec Google Drive sans serveur.

## Démarrage local (Mac)

```bash
dotnet run --project blazor/ThermoKeto.Web/ThermoKeto.Web.csproj --urls http://127.0.0.1:5088
```

Puis ouvrez `http://127.0.0.1:5088`.

## Lancer les tests (.NET 11 + xUnit + bUnit)

```bash
dotnet test blazor/ThermoKeto.slnx
```

## Synchroniser vos recettes & photos Mac vers Google Drive

1. Créez un projet gratuit dans **Google Cloud Console** et activez **Google Drive API**.
2. Créez un identifiant OAuth **Application Web** (pour la PWA — renseignez *Origines JavaScript autorisées* **et** *URI de redirection autorisés*) puis copiez son `Client ID` dans la page **Paramètres** (`/parametres`).
3. Dans le **même projet Google Cloud**, créez un identifiant OAuth **Application de bureau**, téléchargez le JSON sous `gdrive_credentials.json` à la racine du dépôt (ignoré par Git), puis lancez :

```bash
.venv/bin/python sync_google_drive.py --dry-run
.venv/bin/python sync_google_drive.py
```

Le script pousse uniquement `recipes-base.json`, `photos-manifest.json` et les nouvelles images WebP dans `ThermoKeto/photos/` sans jamais écraser vos éditions, suppressions, favoris, liste de courses (`recipes-changes.json`) ni vos photos prises sur iPhone (`user-photos/`).

## Déploiement gratuit sur GitHub Pages

Activez **Settings → Pages → Source: GitHub Actions** sur votre dépôt GitHub : le workflow `.github/workflows/deploy-blazor-pages.yml` teste, publie et déploie automatiquement la PWA Blazor avec le bon `<base href="/<repo>/" />` et `404.html`.
