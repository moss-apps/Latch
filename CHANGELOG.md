# Changelog

Notable changes to Latch.

## 0.20.0-beta.1

### Desktop Backup
- **Large backups stream instead of buffering** — the phone hashes each vault
  file on a worker isolate and uploads directly from disk, so a big vault no
  longer runs the Dart heap out of memory during pairing. Files that change
  mid-backup fail with a retryable message, and a keepalive holds the pairing
  session open while a long preparation or upload runs.
- **Restores stream and verify** — restored blobs stream to staging files while
  SHA-256 is checked incrementally, and only verified bytes are published, so
  large files no longer buffer in memory.
- **Interrupted restores recover** — restore stages and verifies every blob,
  records a durable journal as the commit point, commits the merged index to
  both storage backends, and rolls forward on retry or restart. Cancellation,
  corrupt blobs, and failed writes no longer leave files and the index out of
  step; fresh installs keep a pending rewrap marker for the original credential.

### Unlock & Security
- **Faster unlock** — native PBKDF2-HMAC-SHA256 with an ARMv8
  crypto-extension fast path and platform fallback; key unwrapping overlaps
  credential verification, and a unified unlock coordinator serializes attempts
  and guards session commits. Theme and accent choices are cached to avoid a
  flash while unlocking.
- **Biometric quick unlock** — enable fingerprint unlock after PIN/password
  setup or from security settings, with availability guidance and fallback to
  the primary credential. PIN/password setup and change flows share
  verification components, including current-credential confirmation.
- **Loading and accessibility polish** — branded unlock placeholder and gallery
  skeleton replace bare spinners, security widgets expose screen-reader
  labels/headers/grouping, and opt-in timing marks
  (`--dart-define=LATCH_TIMING=true`) can measure startup and unlock stages.

### Gallery & Performance
- **Video thumbnails** — unencrypted and encrypted videos show thumbnails
  across the gallery, favorites, albums, tags, and smart collections. Black
  stored frames are regenerated automatically, and one shared thumbnail widget
  handles media while respecting hide-thumbnail settings.
- **Lighter startup** — nonessential startup work (auto-kill, screenshot
  protection, update checks, share intake, Recently Deleted maintenance) is
  deferred until after the first frame; vault initialization is split into
  critical and deferred phases; encrypted thumbnails decrypt only once scrolled
  into view; in-memory vault metadata caches clear on lock.
- **Slideshow timing** — slide duration is adjustable from 1–10 seconds with a
  slider.

### Notes, Autofill & Explorer
- **Notes** — grid/list layout toggle, folder selection when creating notes,
  save options for format/encryption/algorithm/KDF, redesigned note cards with
  previews and pin/delete actions, and mutations serialized through the file
  operation gate with atomic temp writes and rollback.
- **Autofill** — framework-managed pending-intent flow with website
  verification, cleaner field pairing, and inline feedback for mismatches,
  empty values, and decryption failures.
- **Password editor & explorer** — inline title validation and saving state,
  tag entry cancel, favorite-on-create, better autofill hints, an explorer
  overflow menu, a compact folder-path menu, and toolbar file-type filters.

### Reliability
- **What's New once per version** — highlights appear once when moving to a
  newer version; already-seen versions and downgrades are suppressed.
- **Shared pairing QR scanner** — backup and restore use one QR-only scanner
  widget with higher-resolution detection and auto-zoom.

### Release safety
- Corrected security/privacy disclosures: hiding is not encryption, backups
  preserve payload encryption choices, and HTTP pairing is not TLS. Legal
  version 2 requires renewed consent on mobile and desktop.
- Clarified existing-vault restore as merge/replace-by-ID, not wholesale wipe.
- Added fingerprinted native builds and release checks that reject missing or
  stale PocketBase payloads, including verification inside APK/AAB artifacts.
- Added an approval-gated, isolated hardware acceptance checklist. Build/check
  commands do not install applications or authorize release publication.
- Closed pairing sessions now drain idle keep-alive connections instead of
  leaving an accepted connection able to issue further requests.
- Desktop release automation now publishes `0.*` and `1.*` app-version tags and
  marks any SemVer pre-release suffix (beta, rc) as a prerelease.

## 0.19.1-beta.2

### Gallery File Browsing
- **Browse documents and songs from the gallery** — opening a document or song
  now opens a pager with previous/next controls, swipe navigation, and a
  position indicator for files of the same kind.
- **Only the active page runs** — off-screen entries are not decrypted, played,
  or allowed to start document conversion, and prepared files are cleaned up
  when the browser closes.
- **Shared viewer context** — image/video, song, and document paging now use one
  helper that preserves gallery order and excludes virtual notes and passwords.
- **Swipe through documents** — the document viewer pages between files when it
  is not zoomed; a dedicated navigation strip keeps paging available for PDFs,
  whose pan gestures would otherwise capture the swipe.

### Reliability
- **Fixed stale open guard** — cancelling or failing a file-open no longer
  blocks the next file, and late results from a cancelled request are ignored.
- Cancelled decryptions remove their temporary files; viewers now check mounted
  state after async work to avoid updates after disposal.

### Maintenance
- The `versionF` sync workflow recreates the integration branch if it is missing
  and documents that it must not be auto-deleted.

## 0.19.0-beta.1

### Recovery & Product Polish
- **Recently Deleted** — local-only recovery with 30-day default retention,
  7/30/90-day or immediate-deletion choices, restore, and explicit permanent
  deletion. Expiry cleanup runs while unlocked and on unlock/resume.
- Durable recovery receipts protect interrupted operations, including note and
  password metadata; new ZIP/desktop backups exclude trash. WebDAV records local
  deletion intent for the next sync without erasing retained remote blobs.
- Bottom navigation keeps all categories reachable at narrow widths and large
  text sizes, with labeled scrolling tabs, selected semantics, and keyboard access.
- Gallery import coordination, drawer, thumbnails, and filtering extracted into
  focused components; display and selection now share structured filters.
- README/setup and recovery/sync policy documentation refreshed; device checks
  documented separately from automated verification.

### Sharing & Smart Collections
- **Share to Latch** — receive files shared from other apps, review the
  staged items, and import them into the vault in one flow.
- **Smart Collections** — save structured file filters as named
  collections with live counts, reachable from the gallery drawer.
- Search, gallery filtering, and smart collections now share a single
  file-filter model, including the consolidated filter sheet.

### Operation Progress
- Imports, deletions, and other vault mutations run through a shared
  operation gate that reports progress and prevents overlapping work.
- SnackBars replaced with a custom `ToastHost` overlay for consistent
  in-app feedback.

### Typography
- Replaced proprietary Product Sans with OFL-licensed **Google Sans Flex** in the
  app and latchd web UI. The four regular/italic/bold/bold-italic faces are
  self-hosted, and the font license appears under Open Source Libraries.

### Desktop Backup & Restore (latchd)
- **latchd desktop companion** — Go-based companion binary hosting the Latch web UI for pairing and encrypted vault backup over Wi-Fi or USB
- Pairing receiver with QR approval; web UI binds loopback only
- `backup` package for encrypted vault storage; `cryptoutil` mirrors the app's Dart crypto
- **Restore flow** — restore setup screen, restore pairing mode, keybundle install + rewrap logic, end-to-end tested
- **USB pairing** — `UsbLink` service, tap-to-approve handshake, USB connection modes in backup/restore screens, thumbnail display toggle
- `latchd` release workflow + installer script, version command with build-time version stamp
- Desktop backup spec; Argon2id params centralized; P6 pairing direction revised

### Performance
- Gallery replaced with **PageView** and image prefetch for smoother swiping
- Size-based duplicate checks and safe deletion during import
- Optimization plan docs (baseline + phase 1)

### Media Actions
- **Redesigned media hold action sheet** with new `SheetActionRow` widget
- Multi-select sheet flattened to a simple list
- Share action removed from the file grid

### Sync & Vault Consistency
- `mergeSyncedIntoCurrent` added to SyncService with tests
- PocketBase outage divergence handled in vault store; legacy divergence healed during vault init
- Vault store merge + PB fallback tests; refreshed files merged into live cache

### Settings & UI
- **Hide unencrypted thumbnails** setting — replace previews with file-type icons for unencrypted files
- **Hide encrypted thumbnails** setting — skip decryption and show file-type icons for encrypted files
- Performance, local backup, and encryption settings screens simplified
- Unlock screen converted to Riverpod with key export support
- ProductSans font removed from sync settings

### Maintenance
- Android build tools and dependencies updated
- CI bumped to Flutter 3.47.2 (pdfrx requirement); pdfrx wasm CI step dropped
- Post-release smoke tests on Linux and Windows runners
- Sync manifest dates converted to UTC
- `extractNativeLibs` enabled in the manifest

### Vault Browsing
- **Tap to open media** — tapping a photo/video in the gallery or vault
  explorer now opens it directly in the viewer instead of showing the
  action sheet first; long-press still opens the action menu (hold
  without dragging in the gallery). Users who prefer the old behavior
  can turn it off in Settings → Appearance → "Tap to Open Media"

### Tags
- **Tag from the media viewer** — new tag button in the viewer's top
  bar (next to favorite/info) opens the add-tags sheet for the current
  file
- **Untagged view** — pinned "Untagged" card at the top of the Tags
  screen shows files without any tag
- **Fixed tag counts** — file counts on the Tags screen are now derived
  live from the vault instead of a stored counter, so untagging a file
  (or deleting it) correctly lowers the count

## 0.17.2-beta.3

### Desktop Backup (latchd web UI)
- **Drive-style browse shell** — full-width app bar with global search,
  sidebar type views (All files, Photos, Videos, Songs, Documents,
  Favorites) with counts, and a de-carded content area
- **File viewer** — full-screen preview for images, video, audio, PDF and
  text (≤2 MB), keyboard navigation, per-file download; office/unknown
  files offer download only. Images fit the whole frame (portrait-safe)
  with wheel zoom, drag pan, double-click magnification and an on-screen
  zoom bar with a fit reset
- **Server-side thumbnails** — `GET /api/thumb/<id>` decrypts and resizes
  image blobs on the fly (in-memory LRU, ETag-cached; nothing on disk)
- **Per-file serving** — `GET /api/file/<id>` with Range support and
  `?dl=1` download; legacy pre-GCM blobs answer 422 with an export hint
- Sortable list + grid layouts (Photos defaults to grid), incremental
  rendering replaces the 500-row cap
- Web UI rebuilt on React + Vite + Tailwind + shadcn (`latchd/web-src/`,
  dist committed; `make latchd-web` to rebuild) — phone-app tokens and
  accents carried over unchanged
- Manifest now surfaced with `dateAdded`/`dateModified`/`mimeType`
- **Fixed** — unencrypted vault files (manifest `isEncrypted: false`) are
  served/exported as stored instead of being rejected as legacy blobs

### Media Picker Enhancements
- **Slide-to-preview** — sliding over media shows a live preview card
- Hold preview state with position tracking and tests
- Tile rectangle cache for faster picker rendering

### Notes Improvements
- **Encryption toggle** in the note editor
- Decoy cache and migration in NoteService
- Selection mode toggle on NoteCard
- Refreshed note list and note folders screen UI
- Note service test suite

### Password Vault
- **Decoy password support** in password service
- `PasswordCard` refactored to `ListTile` with selection mode
- Simplified password list — tag filtering removed along with unused provider

### Error Handling
- `describeServerError` helper for readable sync/server errors
- Server error mapping tests
- Improved backup error messages
- Exception details stripped from user-facing errors, conversion errors, and file grid toasts

### UI & Settings
- **Open Source Libraries** tile in vault settings
- Server editor moved to a bottom sheet
- Authentication loading state with spinner during unlock

### Fixes & Maintenance
- Added missing `await` to GCM decryption; Flutter version pinned
- Deprecated `SecurityOption` enum removed
- Vault notifier dependency wired into unfiled files provider
- Standardized unlock screen key unlock calls

---

## 0.17.1-beta.2

### Embedded PocketBase Sidecar
- **Native PocketBase runtime embedded** in the Android app for local metadata persistence
- Sidecar process lifecycle management with `PbHandshakeParser` handshake protocol
- Sidecar **HTTP client** for collection CRUD
- **Native library extraction** on Android with a PB channel exposing `nativeLibraryDir`
- Sidecar starts automatically after successful vault unlock
- Startup gated by vault settings; **enabled by default**
- P0 spike screen removed — sidecar now fully integrated

### PocketBase Persistence Backend
- `PocketBaseStore` for remote metadata persistence behind a `LocalStore` interface
- **Encrypted DAOs** for vault files, tags, folders, and albums (`PbDao` base class)
- `CipherCodec` for PB secret column encryption
- **Legacy migration** from secure storage to PocketBase with fallback
- File key cache for performance

### UI
- **Redesigned unlock screen** with cleaner layout and animation
- Simplified PIN input widget styling
- **Updated launcher icon** with adaptive + monochrome Android support

### Testing & Build
- Tests for PocketBase store, cipher codec, sync integration, and `PbHandshakeParser` runtime
- Embedded PocketBase docs updated (P0–P4 complete); `make pb-types` target for vendored JS editor types
- PocketBase binaries gitignored; `http` dependency added

---

## 0.17.0-beta.1

### Local Server Sync
- **Two-way sync with conflict detection** — keep your vault in sync across devices via WebDAV
- `WebDAVStore` remote blob transport with `RemoteStore` abstract interface
- **SyncService** with encrypted sync and manifest (`AES-256-GCM` wrapped manifest)
- **SyncProfile** model with `SyncDirection` enum, per-device ID, and secure profile CRUD
- Manifest schema bumped to **v2** with full restore metadata
- Push, pull, and tombstone sync scenarios with conflict detection
- **Multi-profile support** in the sync settings screen
- Sync result summary with duration in `SyncState`
- Server Sync option added to vault settings
- Sync fields added to `VaultedFile` and `VaultSettings` models
- Cleartext traffic allowed in network security config for NAS/local servers
- Generous WebDAV timeouts for NAS and cold server connections

### Sync Testing & Docs
- Comprehensive unit tests for sync reconcile, crypto, model serialization, and WebDAV store
- **Live WebDAV roundtrip integration tests** (env-gated)
- Updated `local_server_sync.md` plan — S0–S3 marked complete
- Embedded PocketBase local store design doc

### UI
- **FloatingCapsuleBottomBar** widget with curved diamond border, replacing the custom bottom bar
- Configurable import button side and gallery grid padding for the new bottom bar

### Vault Internals
- `VaultStore.getSubdirectory` refactored into static `subdirFor`
- `VaultStore` getter exposed on `VaultService` for shared access

---

## 0.16.2-beta.3

### Vault Service Refactoring
- **VaultService** refactored into a **facade** over split domain services:
  - `FileService` — full vault file operations
  - `FolderService` — CRUD and device import for folders
  - `AlbumService` — CRUD and file-album management
  - `TagService` — tag CRUD and favorite toggling
  - `SearchService` — basic and advanced file querying
  - `StatsService` — read-only file analytics
  - `SettingsService` — vault settings get/update
  - `VaultStore` — centralized state and persistence layer
  - `EncryptedThumbnailService` — caching and lazy thumbnail regeneration

### Import Flow Improvements
- **Per-file progress callback** for the import service
- Batch file import helper classes
- Progress sheet bottom modal replaces `setState` for import flow

### PDF Viewer
- **ClampingScrollPhysics** to prevent overscroll bounce
- **Scroll thumb overlay** for better document navigation

### Office Document Conversion
- Conversion moved to **isolate** to keep UI responsive
- **Font caching** added for repeated conversions

### Video Player
- **Orientation lock button** for video playback

### Bug Fixes & Build
- Added missing imports and improved async image compression
- Refactored cleanupTemp to use VaultService singleton
- Refactored encryption settings to use vault settings provider
- Fixed `removeFromFolder` to use `toJson`/`fromJson`
- Comprehensive unit tests for VaultService
- Merged subproject configurations in `build.gradle`

---

## 0.16.1-beta.2

### Encrypted Thumbnails
- **Encrypted thumbnail generation and caching** for images and videos
- Encrypted files now show an encrypted thumbnail instead of a generic icon
- Applied across gallery vault, favorites, albums, tags, and explorer screens
- `thumbnailIv` field added to `VaultedFile` model
- GCM encryption roundtrip tests for thumbnail invariants

### What's New Service
- Replaced hardcoded highlights map with **bundled asset lookup** using `rootBundle`
- Semver-based version comparison for more reliable version matching

### UI Polish
- `BackdropFilter` replaced with `AnimatedContainer` for smoother transitions
- Haptic feedback on interactive elements
- Close button added to import options sheet
- Accessibility label and larger tap target on dismiss button

### Backup
- Local backup screen refactored for visual consistency and progress tracking

### Fixes
- Fixed `ReorderableListView` reorder logic
- Added missing `final` modifier to `_pathStack` in folder import picker
- Fixed missing `await` on `highlightsFor` calls

### Infrastructure
- Graphify output directory added to `.gitignore`

---

## 0.16.0-beta.1

### Encryption Management
- **Encryption management screen** for batch encrypt/decrypt of vault files
- `encryptFileInPlace` and `decryptFileInPlace` with progress callbacks
- Decrypt and re-encrypt operations added to progress sheet
- **Search filter and select-all scoping** in the re-encrypt file picker
- Fixed magic-byte constants to match little-endian read order

### Explorer Redesign
- View modes renamed from sidebar/navigation to **list/grid**
- **List view mode** added to explorer file grid
- Removed sidebar view and resizer widget — simplified navigation

### Animated Latch Logo
- **Animated Latch logo widget** with staggered entrance animation
- Animated logo entrance on auth method selection screen
- Reduced animation duration and stagger span for snappier feel

### Performance Optimizations
- **Cancel token support** — cooperative cancellation for decrypt pipeline, file opening, and isolate operations
- Decrypted image cache switched from bytes to **File** to reduce memory pressure
- PDF viewer switched from bytes to **file path** to avoid ANR on large documents
- Encryption migrated to isolate pool; key derivation made async

### Update System
- **Skip version** option in update dialog
- Deduplicated update emission to prevent repeated prompts

### UI Polish
- Removed FAB elevation across all screens
- Removed default elevation and shadows from buttons
- Category filter bottom bar in gallery vault
- Theme-aware accent and success colors
- Context-based theming for AuthMethodCard
- Removed overlay transparency from container decoration

### Shared Components
- **FileInfoSheet** — reusable bottom sheet for file metadata and actions
- Extracted from multiple duplicated implementations into a single shared widget

### Cleanup
- Removed unused re-encryption feature
- Trimmed changelog; condensed README to core details
- Updated repository URLs and contributor info
- Added Google Play badge and transparency section to README

---

## 0.15.0-beta.1

### Password Vault & Autofill
- **Password vault** — store, edit, and organize credentials inside the encrypted vault
- **Password editor** with generator for strong random passwords
- **Password list** with search, domain filtering, and multi-select
- **Android Autofill service** — fill credentials in other apps and browsers
- Autofill credential toggle with security warning dialog
- Autofill support on PIN and password unlock inputs
- **Clipboard auto-clear** after pasting passwords
- Password index included in vault backups

### Crypto Overhaul
- **AEAD key-wrapping** for vault master key (AES-256-GCM wrapping)
- **Argon2id** key derivation alongside PBKDF2
- `HeaderCodec` for encrypted file format detection
- Stateless **AES-256-GCM** and **AES-256-CTR** cipher primitives
- **Key wrapping and biometric unlock** for master keys
- Encryption key **re-wrapping** after password/PIN change
- Constant-time string comparison for cryptographic operations
- **PBKDF2 iterations increased to 600,000** (from 100,000)
- Default encryption algorithm set to **AES-256-GCM**

### Update System Rework
- **GitHub-based updates** via `url_launcher` (non-Play Store installs)
- Install source detection — Play Store vs sideload vs GitHub
- Pre-release version ordering with `pub_semver`

### Testing & Infrastructure
- **CI workflow** for versionF branch
- Unit tests: AES-256-GCM, CTR, crypto hygiene, password strength, PBKDF2 isolates, Argon2id KWK + key wrapping

### UI Polish
- Tooltips on song player, media viewer, and password editor buttons
- SnackBar margin/shape/elevation styling
- Search and sort actions moved to overflow menu
- GestureDetector replaced with IconButton (accessibility)
- `forceReload` parameter on vault cache loaders

### Security Hardening
- App backup disabled
- Network security config for cleartext traffic policy
- ProGuard minification on release builds; rules for Flutter, crypto, and autofill service

### Cleanup
- Firebase dependencies removed from Android Gradle config
- Deprecated compression services and widgets removed
- Redundant file-existence checks removed
- Unused UI components, imports, and platform stubs removed
- `cupertino_icons` and `encrypt` replaced with `device_info_plus`

---

## 0.14.4-beta.5

### Security
- **Constant-time credential comparison** (`secure_compare.dart`) in AuthService and DecoyService verify paths; legacy SHA-256 branch padded with dummy PBKDF2 work
- **Decoy PIN minimum 4 → 6 digits**
- **Password-strength enforcement** — `minPasswordLength = 8` + `validatePasswordStrength()` centralized in AuthService
- **Plaintext temp wiped** — re-encryption/rotation intermediates written to app-private temp and `secureDelete`d
- **iOS Keychain accessibility** set to `unlocked_this_device` (Android-only app, low-impact but correct)
- Raw `$e` removed from all crypto/UI exception strings; detail kept in `debugPrint`

### Architecture
- **Crypto module split** — `encryption_service.dart` split into pure, tested modules under `lib/crypto/`: `AesGcmCipher`, `AesCtrCipher`, `KeyDerivation`, `HeaderCodec`, `KeyWrap`. `EncryptionService` is now a behavior-preserving facade. +33 round-trip/auth tests.
- **Vault cache-NPE fix** — `refresh()` swaps caches atomically instead of nulling first, closing the crash vector where an in-flight mutation could NPE on a nulled cache. Full repository split deferred.

### UI & Cleanup
- **Password vault integration** — open/create password entries from the gallery screen
- **Search and sort** moved into the overflow menu
- **Centralized toasts** (`ToastUtils` via global `navigatorKey`); `fluttertoast` dropped
- **Centralized paths** (`PathUtils.getDownloadsDirectory()` + `androidSourceRoots`)
- **FileTypeColors** map added to `app_colors.dart`
- **Dead code purge** — deleted `OptimizedScrollView`, `OptimizedGridView`, `OptimizedThumbnail`, `PerformanceOverlayWidget`, `CompactPermissionWarning`, `showOperationProgressSheet`, `compression_options_dialog`, dead `locker_logo_512.png`, dead `_importFromDocuments`
- **Vestigial Firebase removed** — `google-services` plugin, `firebase-bom`, `google-services.json` (no Dart Firebase consumed)
- **`.metadata` cleanup** — removed ios/linux/macos/web/windows platform entries

### Platform & Tooling
- **CI workflow** (`github/workflows/ci.yml`) — pub get / analyze / test on push
- **ProGuard rules** for Flutter, crypto, and autofill service
- **AndroidManifest** — `allowBackup="false"` + `dataExtractionRules` + `networkSecurityConfig`
- **Release builds** — `minifyEnabled` / `shrinkResources` / `proguardFiles`
- `permission_service.dart` hardcoded SDK 33 → `device_info_plus`
- Dropped unused deps `encrypt`, `cupertino_icons`; `fluttertoast` removed

### Fixes
- `media_viewer_screen.dart` delete-from-viewer no longer mutates the caller's file list (operates on a local copy)
- `gallery_vault_screen.dart` `mounted` guards on 8 `setState`-after-await sites
- `note_editor_screen.dart` folder-picker tautology bug fixed
- `TextEditingController`s now disposed in dialogs/sheets (10 sites)
- Sub-48px tap targets replaced with `IconButton`
- `main.dart` update-check `StreamSubscription` stored + cancelled in `dispose()`

---

## 0.14.4-beta.4

### Notes System
- **Encrypted note management** — create, edit, and organize secure notes inside the vault
- **Note editor screen** with rich text editing
- **Note folders** with CRUD operations for hierarchical organization
- **Note list screen** with search, folder browsing, and multi-select
- **NoteCard widget** with selection support and formatted date display
- **Riverpod providers** for reactive note state management
- **Async PBKDF2 key derivation** using isolates for note encryption
- Notes integration in gallery vault and vault explorer navigation

### Audio Recording
- **Audio recorder screen** with real-time amplitude visualization
- Recording preview and save-to-vault functionality
- Integrated into the gallery vault screen

### UI & Design
- **Adaptive logo widget** — automatically switches between light and dark variants
- SVG logo replaced with `AdaptiveLogo` across all screens
- **Resizable sidebar** in vault explorer
- Checkmark icons on selected encryption algorithm chips
- Dynamic accent color for slider thumb and track
- Redesigned password setup and change security screens; gradients removed

### Architecture
- **Centralized `FileOpenService`** — all vault file opening routed through a single service
- Refactored file grid to use the new service

### Platform Cleanup
- Removed Windows, Linux, macOS, iOS, and web platform stubs — app is now explicitly Android-only

### Fixes
- Fixed import options sheet layout and scrolling
- Removed extra card margin in performance settings screen

---

## 0.14.3-beta.4

### Always Up-to-Date Content
- **"What's New"** highlights and **full changelog** fetch from GitHub on launch with ETag caching — release notes propagate without an APK update
- Bundled assets serve as instant offline fallback

### Video Player
- **Video load phases** with cancellation support and progress tracking

### Encryption Reliability
- **CTR decryption** writes to a temporary file and renames on success, preventing data loss on failure
- **Progress callback** added to `getVaultedFile` for better UX during decryption

### Per-File Encryption
- **Per-file encryption configuration** — each file can have its own encryption algorithm and KDF settings
- **Encryption settings prompt** on every import flow, letting users choose per-file options
- **Re-encrypt file picker screen** with selection UI and progress tracking, replacing the old dialog
- **`derivedKey` parameter** for per-file key derivation
- `encryptionAlgorithm` and `kdfIterations` fields added to `VaultedFile`
- Optional `fileFilter` parameter added to `reEncryptVault`

### Bug Fixes
- Fixed `Uint8List.view` shared buffer issue in encryption workers — prevents corrupted output when iterating across views

---

## 0.14.2-beta.3

### What's New & Changelog
- **"What's New" bottom sheet** — in-app version highlights shown on first launch after update
- **Changelog screen** accessible from vault settings
- **WhatsNewService** for delivering version-specific feature highlights

### Theming & Visual Consistency
- Hardcoded light theme colors replaced with **context-aware theme colors** across the app
- Document viewer colors migrated to theme context
- File overlay badges unified into a single container
- File names and **type-specific icons** shown in grid thumbnails for all file types
- **AnimatedSwitcher** for smooth view-mode transitions

### Encryption Reliability
- **Crash recovery** added to re-encryption journal — interrupted re-encryption operations resume safely
- Encrypt output written to a **temp file** and renamed on success, preventing corrupt vaulted files on failure
- Temp file cleanup on re-encryption success
- **Non-empty final block** handling in GCM decryption worker

### Settings
- **Permission warning** setting added to vault settings

---

## 0.14.1-beta.2

### Encryption & Crypto Hardening
- **AES-256-GCM v2** authenticated encryption format with crypto isolate pool support
- **Isolate-based crypto worker pool** for AES encryption/decryption, offloading heavy crypto from the UI thread
- **PBKDF2 hashing** moved entirely to Dart isolates — no more direct Pointy Castle dependency on the main thread
- **Dynamic KDF iterations** for password and PIN hashing, stored per-credential with rotation on config changes
- **Decoy credential migration**: KDF iteration counts stored per credential, rotate when vault settings change
- **Re-encryption warning dialog**: detailed risk explanations shown before the confirmation dialog
- **`needsMigration`** field added to `VaultedFile` for tracking files needing re-encryption

### Media Selection & UX
- New **hold-to-action** gesture: long-press triggers an action sheet instead of immediate selection
- **Media multi-select action bottom sheet** with batch operations
- Refactored selection mode with improved multi-select actions

### In-App Updates
- **In-app update service** with update state providers (Riverpod)
- **Update dialog** with in-app update support
- Vault settings auto-scan for update info on init
- `connectivity_plus` dependency for network availability checks

### Reliability & Error Handling
- Error handling for vault entry parsing and empty index saves
- Parallel file export refactored with improved progress tracking
- Type cast fix for `fileSize` and `viewCount`
- Removed unused loading state from unlock logic
- Removed redundant vault operation and diagnostic utilities

### Housekeeping
- README updated with closed beta sign-up info
- Removed outdated example files

---

## 0.14.0-beta.1

### Rebranding
- App renamed from **Locker** to **Latch**
- Package identifier changed from `com.ultraelectronica.locker` to `com.mossapps.locker`
- Updated app label, assets, and all internal references
- New launcher icons and logo assets

### Encryption Hardening
- Added **AES-256-GCM** encryption mode (authenticated encryption with integrity verification)
- Re-encryption support: migrate existing vault files between AES-256-CTR and AES-256-GCM
- **PBKDF2** key derivation for password/PIN hashing with configurable iteration count
- Migration of decoy credentials to PBKDF2 with salted hashing
- New **Encryption Settings** screen for algorithm selection and re-encryption management
- `EncryptionAlgorithm` enum with display names and descriptions

### Folder & Explorer Management
- **VaultFolder** model for hierarchical folder organization
- **Vault Explorer** screen with full folder management UI
- **Folder Detail** screen with file management features
- **Folders** screen with grid layout and folder import support
- **Breadcrumb** navigation widget for folder paths
- **Folder Tree** widget with expandable navigation
- **Explorer Toolbar** widget with view mode and sort controls
- **Explorer File Grid** widget with filter and selection support
- **Explorer state providers** (Riverpod) for reactive folder state
- File Explorer drawer item in gallery vault screen
- Folder import functionality in file import service

### Flick Audio Integration
- **Flick Player** integration for external audio playback handoff
- Flick integration service with deterministic package-targeted handoff
- `locker://return` contract for explicit "Back to Latch" return
- Song player with internal playback and Flick handoff support
- Audio handling in favorites, gallery, and tags screens
- Song directory support in vault and decoy modes
- Updated `onNewIntent` for new activity launches from Flick

### Performance Settings
- New **Performance Settings** screen with custom theming and layout
- Frame rate optimization and control
- Real-time performance overlay widget
- Performance state management with Riverpod

### Security Improvements
- **Auto-Kill** enhancements: improved background task removal
- **Screenshot Protection** service
- Backup credential fallback for biometric authentication
- Decoy mode password migration to PBKDF2 with salted hashing
- Temp file cleanup on player/viewer dispose

### UI / UX
- **Select All / Deselect All** buttons in album, favorites, and tags selection modes
- **Sliding selection** in gallery vault and media picker screens
- Original file names displayed instead of extensions throughout the app
- Media scanner integration with duplicate detection
- Privacy Policy screen with markdown rendering

### Build & Infrastructure
- **Release signing** configured (upload keystore)
- Android `minSdkVersion` bumped to **26**
- `in_app_update` and `package_info_plus` for Play Store update support
- Google Services plugin for Firebase
- Privacy policy markdown file added to assets
- Google services JSON added to `.gitignore`

### Documentation
- README updated with feature details and Flick ecosystem info
- `docs/architecture_media.md` — system architecture design
- `docs/flick_integration.md` — Flick Player integration guide

---

> **GitHub Releases Deprecated**
>
> Latch is distributed exclusively via **Google Play Closed Beta**. Join: `moss_apps@proton.me`. Old release APKs/tags kept for historical reference.
