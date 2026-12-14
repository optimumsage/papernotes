# PaperNotes — Performance, UI & Optimization Plan (v0.13)

Review date: 2026-12-14 · Baseline: v0.12.1 (`flutter analyze` clean, 112/113 tests — the 1 failure is the
known single-instance port test that fails while the real app is running).

Three independent reviews (runtime performance, UI/UX, build/size/startup) fed this plan. Items are ranked by
impact ÷ risk. **✅ = done in v0.13**, **⏭ = deferred** (with the reason).

---

## 1. Performance

| # | Problem (evidence) | Fix | Status |
|---|---|---|---|
| P1 | Every write to `notes` re-maps **all** rows on the UI isolate: up to 4 AES-GCM decrypts + 2 JSON decodes per row (`database.dart _watchByStatus/_toModel`). With 1k encrypted notes ≈ 4k decrypts per keystroke-save. | Row→Note **memo cache** keyed by note id + row signature; unchanged rows reuse the previous `Note` instance. | ✅ |
| P2 | `EncryptionService` builds a new `Encrypter(AES(key))` on every call. | Cache one `Encrypter` per unlocked key. | ✅ |
| P3 | Sync-metadata writes (`setSyncMeta`, `driveFileId`, `dirty`) re-emit the full list → ~3 list rebuilds per editing pause. | `distinct` on the mapped list (identical instances ⇒ no emission) so sync-only writes don't rebuild the UI. | ✅ |
| P4 | Pull/push/emptyTrash/autoEmptyTrash/migrateEncryption write row-by-row with no transaction → one stream re-query per row (O(n²) at first sync). | Wrap bulk loops in `transaction` (one notification per commit); bounded-parallel Drive downloads in pull. | ✅ |
| P5 | Search filters on every keystroke and re-lowercases every note. | 200 ms debounce + cached lowercased haystack per note (id+updatedAt). | ✅ |
| P6 | Filter provider re-sorts even in default `updated` mode (DB already returns that order); title sort lowercases inside the comparator. | Skip sort for `updated`; precompute keys for title sort. | ✅ |
| P7 | Card preview passes the whole body to `Text` (full shaping of long notes). | Truncate preview to a bounded char count before layout. | ✅ |
| P8 | Startup awaits independent I/O sequentially (prefs, attachment store). | `Future.wait` the independent bootstrap steps. | ✅ |
| P9 | Checklist `FocusNode`s for removed rows are never disposed. | Dispose with their controllers. | ✅ |
| P10 | `NotesListScreen` watches the whole notes list just to read `isLoading`. | `.select((a) => a.isLoading)`. | ✅ |
| P11 | Checklist typing `setState`s the whole editor per keystroke. | Keep text in row controllers, commit on save. | ⏭ moderate risk to save/dirty logic; measure first |
| P12 | Full sync re-reads all raw rows 3–4×. | Load once per run. | ⏭ small win vs. sync-engine churn |

## 2. UI / UX

| # | Problem | Fix | Status |
|---|---|---|---|
| U1 | Inter is **downloaded at runtime** by `google_fonts` → font flash on launch, fallback font offline. | Bundle Inter as an asset font, drop `google_fonts`. | ✅ |
| U2 | In-app font-size setting **replaces** the OS accessibility text scale. | Multiply OS scale × app scale (clamped). | ✅ |
| U3 | Sync errors are invisible outside Settings (same class as the v0.12.1 silent stall). | Error badge on the sync button + snackbar with **Retry**. | ✅ |
| U4 | No desktop keyboard shortcuts. | Ctrl/⌘+N new note, Ctrl/⌘+F or `/` search, Esc close search/editor, Ctrl/⌘+S save, Ctrl/⌘+, settings. | ✅ |
| U5 | Global `InputBorder.none` makes dialog text fields (new folder, rename, PIN) borderless. | Scope borderless style to editor title/checklist/search only. | ✅ |
| U6 | Grid columns computed from full window width (includes the 280 px side panel). | `LayoutBuilder` content width. | ✅ |
| U7 | Last card hidden behind the stacked FABs / nav bar. | Bottom padding = FAB stack + system inset. | ✅ |
| U8 | Editor / settings stretch edge-to-edge on wide monitors. | Max readable width (`ConstrainedBox`). | ✅ |
| U9 | Missing semantics/tooltips on card status icons, color swatches, checklist remove; low-contrast `outline` text. | Labels + tooltips; `onSurfaceVariant` for secondary text. | ✅ |
| U10 | No haptics on long-press / swipe (Android). | `HapticFeedback`. | ✅ |
| U11 | Restore/unarchive give no feedback. | Snackbar with Undo (consistent with archive/trash). | ✅ |
| U12 | Android predictive back not enabled. | Manifest flag + predictive page transition. | ✅ |
| U13 | Card→editor Hero flies the whole editor Scaffold. | Shuttle builder / `OpenContainer`. | ⏭ visual rework; needs on-device tuning |
| U14 | Settings screen long & flat (OAuth fields always visible). | Collapse OAuth creds when connected, two-pane on desktop. | ⏭ larger restructure, next round |

## 3. Build / size / CI

| # | Problem | Fix | Status |
|---|---|---|---|
| B1 | One fat ~74 MB APK with all 3 ABIs. | Per-ABI APKs (arm64 29.6 MB) built with `--target-platform` + `-P pnAbi=<abi>` (packaging excludes drop other ABIs' plugin `.so`) **plus** the universal APK, uploaded first for already-installed updaters; the in-app updater picks the asset matching `Abi.current()`. **Not** `--split-per-abi`: it rewrites versionCode to `abi*1000+N`, which would make a later universal APK an uninstallable downgrade (verified with `aapt`). | ✅ |
| B2 | CI only builds on release tags → breakage found at release time. | New `build.yml`: analyze + test + build all 4 platforms, **manual dispatch only** (no push/PR triggers, to save Actions minutes — testing is local). | ✅ |
| B3 | No Gradle / pub caching in CI. | `cache: gradle` in setup-java; pub cache via flutter-action. | ✅ |
| B4 | Unused `cupertino_icons` dependency. | Remove. | ✅ |
| B5 | `--obfuscate --split-debug-info`. | ⏭ small gain; risk if any code relies on type names — evaluate separately. |
| B6 | R8 disabled (ML Kit reflection). | ⏭ only a few MB; needs on-device scanner test with keep rules. |
| B7 | Major dep upgrades (go_router 18, window_manager 0.7, tray_manager 0.9, local_auth 3, FLN 23, ML Kit scanner 0.7…). | ⏭ several are held by the win32 ^5/^6 clash; do one-at-a-time with platform verification. |
| B8 | Installers (MSIX/Inno, AppImage/.deb, notarized dmg). | ⏭ needs signing certificates. |
| B9 | `sqlite3_flutter_libs` likely a no-op with sqlite3 v3. | ⏭ removal must be runtime-verified on Android + Windows first. |

## 4. Issues caught in review (fixed before merge)

- Batched trash deletes ran `onChanged` inside the drift transaction, so the debounced sync `Timer` inherited the transaction zone and failed after commit ("transaction used after being closed"). Side effects now run after commit, and the sync timer is created in `Zone.root`. Regression test: `test/trash_transaction_test.dart`.
- Split-APK versionCode downgrade trap (see B1).
- Key auto-repeat fired shortcuts repeatedly; double Back/Esc during the exit save could pop the route under the editor (pre-existing). Now guarded.

## 5. Execution & verification

1. Implement ✅ items (perf data-layer by Opus; UI by Opus; CI/updater by Opus; mechanical edits by Sonnet).
2. `flutter analyze` clean, `flutter test` green (+ new tests for the row cache, updater ABI pick, textScaler).
3. Local builds: macOS release + Android release (split + universal).
4. Windows + Ubuntu can't be built on the Mac; they build via `release.yml` on the version tag (or `build.yml` run manually).
