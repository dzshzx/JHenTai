# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Fork rules

This repository is `dzshzx/JHenTai`, a public fork of `jiangtian616/JHenTai`. Most of the code belongs to upstream; these rules keep it that way.

- Never act on upstream (`jiangtian616/JHenTai`): no issues, PRs, comments, reviews, or stars unless the owner explicitly asks for that specific action.
- Keep fork-owned changes small and listed in the customization inventory below. Change upstream code only for a fork feature or fix the owner asked for; no reformatting, lint sweeps, renames, or dependency bumps of upstream code, because every such hunk becomes a merge conflict when syncing upstream `master`.
- When a fix also exists upstream, take upstream's version instead of keeping a fork variant.
- Commits, releases, and issues here are public: no local paths, hostnames, credentials, or personal data.
- Upstream sync and releases follow `docs/adr/0002-automated-upstream-sync.md`; resolve conflicts on an `upstream-sync/<baseline>` branch (ADR 0001) and fast-forward `master` after the build passes.

### Customization inventory

Fork-owned changes on top of upstream; update this list in the same commit that adds or removes one.

- In-app update check and update dialog read this fork's releases (`lib/src/consts/fork_consts.dart`, `isNewerForkBuild` in `lib/src/utils/version_util.dart`).
- Mobile layout uses `CupertinoScrollbar` (`lib/src/config/ui_config.dart`) and pauses animations on hidden tabs in `MobileLayoutPageV2`.
- Large download libraries use deferred, coordinated gallery and archive recovery, indexed archive lookup, per-group sorting snapshots, lazy grids, and fixed-height rows for large groups (`lib/src/service/download_restore.dart`, `ArchiveDownloadService`, `GalleryDownloadService`, `SuperResolutionService`, `lib/src/pages/download/`, `GroupedList`).
- Archive bot JHenTai proxy switch (`useProxyServer`, `resolvedApiAddress`) and readiness that only needs an API key (`lib/src/setting/archive_bot_setting.dart`, `lib/src/widget/eh_archive_bot_setting_dialog.dart`).
- Android Gradle repositories: domestic mirrors locally, official repositories when `CI=true` (`android/build.gradle`, `android/settings.gradle`).
- Workflows `fork-build.yml` and `sync-upstream.yml`; upstream's `build_publish.yml` is disabled in GitHub, not edited beyond action version bumps.
- Agent workflow overlay (`.trellis/`, `.agents/`, `.codex/`, `docs/`, `CONTEXT.md`, this file) and `test/` additions.
- Direct comic archive reading (ZIP/CBZ random access + bundled read-only `libarchive`/`liblzma` FFI plugin for 7Z/CB7, RAR/CBR, TAR/CBT), default-on no-unpack archive download setting (`readArchiveWithoutUnpacking`) that moves the finished `.zip` into the archive's own `Archive - {gid} - {title}/` folder as `archive.zip` next to `ametadata` (`ArchiveGalleryLayout`), local gallery archive scanning, in-app archive picker, and Android/iOS system "Open With" handling (`packages/comic_archive_ffi/`, `lib/src/service/comic_archive/`, minimal hooks in `GalleryImage`, `EHImage`, `ArchiveDownloadService`, the archive third-party viewer path, `LocalGalleryService`, `DownloadSetting`, `MainActivity.kt`, `AppDelegate.swift`).

## Project overview

JHenTai is a Flutter app for browsing E-Hentai / EXHentai, targeting Android, iOS, Windows, macOS, and Linux. The version is in `pubspec.yaml`.

## Build & dev commands

```bash
# Get dependencies
flutter pub get

# Run code generation (Drift DB, etc.) — required after editing any @DriftDatabase tables/queries
dart run build_runner build

# Run code generation in watch mode during active DB work
dart run build_runner watch --delete-conflicting-outputs

# Run app on a connected device
flutter run

# Lint
flutter analyze

# Run tests
flutter test
```

`test/` holds unit tests; run them with `flutter test`.

Fork builds run in GitHub Actions (`.github/workflows/fork-build.yml`, on pushes to `master` and `upstream-sync/**`): an Android arm64 APK signed with the fork's key from the repo secrets `ENCODED_KEYSTORE` and `KEY_PROPERTIES` (the original keystore and its password are in the owner's Bitwarden item 「JHenTai 签名密钥」), and an unsigned iOS IPA for sideloading. The build number is the commit count of the built branch. Releases are tagged `v<version>+<build>` and are published only when following a new upstream release or when the workflow is run manually on `master` with `release` checked (an interim release); the in-app update check (`ForkConsts`, `isNewerForkBuild`) reads these releases instead of upstream's. `.github/workflows/sync-upstream.yml` merges upstream `master` daily (see `docs/adr/0002-automated-upstream-sync.md`). The upstream `build_publish.yml` needs upstream's API secret and release setup and is disabled in this fork.

## Architecture

### Dependency framework: GetX
State management, routing, dependency injection, and i18n all use GetX. Widgets use `GetBuilder<T>` (manual `update()`), not reactive `.obs` streams. Pages use `.obs` for settings that must broadcast changes across views.

### Lifecycle: `JHLifeCircleBean` pattern

Every singleton service and setting implements `JHLifeCircleBean` from `lib/src/service/jh_service.dart`:

- `initBean()` — async init (called before `runApp`)
- `afterBeanReady()` — post-runApp setup
- `initDependencies` — list of other beans this one needs initialized first

All beans are registered in a topological-sorted list in `lib/src/main.dart` and initialized in order. **Adding a new service/setting requires inserting it into this list with the correct `initDependencies` ordering** — out-of-order registration will cause init failures. Three mixins simplify common patterns:
- `JHLifeCircleBeanErrorCatch` — wraps init/ready in try/catch with logging; subclasses override `doInitBean()` / `doAfterBeanReady()` instead
- `JHLifeCircleBeanWithConfigStorage` — adds JSON serialize/deserialize to the `local_config` DB table via `applyBeanConfig()` / `getBeanConfig()`
- Service beans live in `lib/src/service/`; settings singletons live in `lib/src/setting/`

### Logging

Uses the `logger` package via the global `log` singleton (`lib/src/service/log.dart`). Four tiered outputs:
- Console logger (dev: colored + method info; prod: plain with timestamp)
- Verbose file logger (trace-level, `verbose/`)
- Warning file logger (warn+, `warning/`)
- Download-specific file logger (`download/`)

Call `log.trace/debug/info/warn/error(msg, e, stack)`. Errors in `JHLifeCircleBeanErrorCatch` mixin are automatically logged.

### Supporting directories

- `lib/src/config/` — app-level configuration (theme, UI constants, Sentry, API secrets)
- `lib/src/enum/` — enums shared across the app (`EHNamespace`, `ConfigEnum`, `ConfigTypeEnum`)
- `lib/src/extension/` — extension methods on framework types (DioException, String, List, Directory, Widget, GetLogic)
- `lib/src/mixin/` — reusable page mixins: scroll-to-top, double-tap-refresh, login-required guard, animation, window-widget
- `lib/src/model/` — data classes: `Gallery`, `GalleryTag`, `GalleryImage`, `GalleryComment`, `SearchConfig`, `SearchHistory`, and per-endpoint response models in `model/jh_response/` and `model/archive_bot_response/`
- `lib/src/utils/` — 30+ utility files for parsing (eh_spider_parser, jh_spider_parser), IO, date, crypto, proxy, version, etc.
- `lib/src/exception/` — custom exception classes (`EHSiteException`, `NotUploadException`)

### Routing

All routes are defined in `lib/src/routes/routes.dart` as static const strings on `class Routes`. The `EHPage` class extends `GetPage` and adds:
- `side` — `left`/`right`/`fullScreen` (tablet layout uses left/right split)
- `offAllBefore` — whether previous right-side routes are popped

Nested settings routes use a `settingPrefix` convention (`/setting_*`).

### Page pattern

Pages follow a consistent GetX structure in `lib/src/pages/`:

- `*_page.dart` — Widget
- `*_logic.dart` — `GetxController` subclass (business logic)
- `*_state.dart` — Mutable state object

The base class is `BasePageLogic` (`pages/base/base_page_logic.dart`) which handles gallery-list pages: pull-to-refresh, pagination (prev/next gid), search config persistence, and tag blocking/filtering. Subclasses override `getGalleryPage()` to provide page-specific API calls.

### Network layer (`lib/src/network/`)

Uses a custom Dio fork (`dio` from `jiangtian616/dio` at `append-mode` ref). Main request classes:
- `EHRequest` — all E-Hentai API calls, with cookie management, caching, domain fronting for EX
- `JHRequest` — backend API calls (tag translations, app update checks, built-in block lists)
- `ArchiveBotRequest` — archive.org resolution

Parsers for HTML responses live in `lib/src/utils/eh_spider_parser.dart`.

### Database (`lib/src/database/`)

Drift (SQLite) at schema version 24 with heavy migration chain. Tables in `database/table/`, DAOs in `database/dao/`. The global `appDb` singleton is declared at the bottom of `database.dart`. Generated code is in `database.g.dart` — re-run `dart run build_runner build` after any schema change and add a migration step in `MigrationStrategy.onUpgrade`.

### Services (`lib/src/service/`)

Independent singletons that manage core features:
- `gallery_download_service.dart` / `archive_download_service.dart` — download engine with parallel queue, resume, priority
- `tag_translation_service.dart` — fetches and caches tag translations from EhTagTranslation
- `local_block_rule_service.dart` — user-configured gallery blocking rules
- `cloud_service.dart` — config sync
- `storage_service.dart` — JSON/GetStorage NoSQL persistence
- `super_resolution_service.dart` — image upscaling metadata tracking
- `path_service.dart` — platform-aware directory resolution

### Settings (`lib/src/setting/`)

Each setting module is a standalone singleton (e.g., `ehSetting`, `styleSetting`, `preferenceSetting`) using `JHLifeCircleBeanWithConfigStorage`. Settings are serialized as JSON and stored in the `local_config` DB table. Reactive `.obs` values are used when settings need to trigger UI rebuilds across the app.

### Layout system (`lib/src/pages/layout/`)

Three layout modes:
- `mobile_v2` — bottom navigation bar with tab-style pages
- `tablet_v2` — master-detail split (left/right route sides)
- `desktop` — sidebar navigation with persistent detail panel

The home page (`home_page.dart`) selects the layout based on screen width.

### i18n (`lib/src/l18n/`)

Custom translation system via `LocaleText` (GetX `Translations`). One `.dart` file per language with key-value pairs. Adding a new language requires: the locale file, an entry in `locale_text.dart`, and an entry in `locale_consts.dart`.

### Widget library (`lib/src/widget/`)

Reusable widgets prefixed `eh_` — dialogs, cards, image components, tag displays, etc. The `app_manager.dart` widget wraps the entire app for global concerns. The `loading_state_indicator.dart` provides a standard loading/error/empty/idle state widget.

### Key dependencies (beyond Flutter standard)

- `get` 4.6.6 — state management, routing, i18n, NoSQL storage
- `dio` (custom fork) — HTTP client
- `drift` 2.21.0 — SQLite ORM
- `extended_image` — image loading with cache
- `photo_view` / `zoom_view` (custom forks) — reading page image viewer
- `desktop_webview_window` — desktop webview for cookie login

## Agent skills

### Issue tracker

Issues and PRDs are tracked as local markdown files under `.scratch/<feature-slug>/`; external PRs are not a triage surface. See `docs/agents/issue-tracker.md`.

### Triage labels

The canonical triage labels are `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

This is a single-context repo: read `CONTEXT.md` when present, then `docs/adr/index.md` when present before opening individual ADRs. See `docs/agents/domain.md`.
