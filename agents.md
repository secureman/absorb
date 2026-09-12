# agents.md — Absorb read-along transcription

> Purpose: records the original feature request and exactly how it was
> implemented, so any agent (or human) can pick up where this left off.
> Update it when the read-along feature, its endpoints, or its conventions
> change.

## 1. Original request

Add per-book and per-chapter transcription (backed by a self-hosted
transcription server) plus a read-along / follow-along transcript view with
a fullscreen reading mode, ported from a second Flutter app (Transcriber)
into this fork of Absorb (`github.com/pounat/absorb`).

Three repos were involved (all checked out locally, no cloning needed):

| Repo | Local path (relative to this fork root) |
| --- | --- |
| `absorb` (this fork) | `.` |
| `audiobook-server` (transcription backend) | `../audiobook-server` |
| `Transcriber` (read-along reference app) | `../E-READER` |

Only two pieces of Transcriber were in scope: the follow-along transcript
widget (`lib/features/player/widgets/reading_view.dart`) and the fullscreen
reading mode (`fullscreenReader` + `_FullscreenProgressStrip` in
`lib/features/player/player_screen.dart`). Its player controls, library
screen, download manager, etc. were explicitly out of scope.

Two hard constraints from the request:

1. **State management mismatch** — Transcriber is Riverpod
   (`ConsumerStatefulWidget`, `ref.watch(playerProvider)`); Absorb uses
   `provider`/`ChangeNotifier` (`AudioPlayerService`). Every `ref.watch` /
   `ref.read` had to be translated to the `provider` equivalent. Riverpod
   was NOT added to this app.
2. **Naming collision** — Absorb already has an unrelated on-device Whisper
   feature named "transcription" (`lib/services/transcription_service.dart`,
   bookmark voice notes). The new client is called `ReadAlongService` /
   `ReadAlongApiClient` (`lib/services/readalong_api_client.dart`), never
   `TranscriptionService`, and stays separate in naming, files, and settings.

Plus: Absorb passes chapters as untyped `List<dynamic>` /
`Map<String, dynamic>` (raw Audiobookshelf JSON) — no parallel typed
`Chapter` class was introduced.

## 2. Grounding — real audiobook-server API contract

Read before writing the client (`../audiobook-server`: `main.py`,
`routers/`, `models.py`, `transcription_models.py`). The briefing doc's
endpoint guesses were close but wrong about the path prefix: **every route
is mounted under `/api`** (`main.py` includes each router with
`prefix="/api"`). Real contract:

- `POST /api/transcribe` — body `{abs_item_id, mode: full|chapter|range|custom,
  chapter_index?, from_chapter?, count?, chapters?}`. Returns
  `{book_id, enqueued, already_done, job_ids}`. `full` = bulk priority 0;
  explicit chapter/range/custom = priority 10 (jumps the queue).
- `GET /api/jobs/book/{abs_item_id}` — `{book_id, chapters: [{chapter_index,
  status, progress, priority, started_at, finished_at, error_message,
  vtt_url?}]}`. Backs the progress-bar overlay + chapter-sheet status.
  Only ever-queued chapters appear; the rest are implicitly "not started".
- `GET /api/jobs/{job_id}` — single job status (`JobStatus`).
- `GET /api/jobs/active` — currently-processing jobs across all books.
- `GET /api/vtt/{abs_item_id}/{chapter_index}` — `200 text/vtt` when done
  (or when an on-disk file exists even if the job row errored); `202
  {"status":"processing","progress":0..1}` while running (progress is
  already 0..1 — do NOT divide by 100); `404` never queued; `500` failed.

**Real server bug found while grounding** (not worked around, just noted):
`_resolve_indices()` in `routers/transcribe.py` returns unconditionally at
the end of the `custom` branch, so the `range` handling below it is dead
code — `mode=range` falls into custom validation. The client only sends
`full`/`chapter`, so this doesn't bite us.

Transcriber reference files studied: `reading_view.dart` (auto-scroll
guards `_scrollToCue`, `_autoFollowSuspended` / `_atEnd` /
`_autoScrollInFlight`), `player_screen.dart` (`fullscreenReader` flag,
`PopScope` back-exits-fullscreen-first, `WakelockPlus` held while active +
released in `dispose`, `_FullscreenProgressStrip` + painter),
`models/vtt_cue.dart`, `core/utils/vtt_parser.dart`, and the VTT
cache-first/poll/retry flow in `player_provider.dart`.

## 3. What was built, per phase (one commit each)

### Phase 1 — API client + transcribe buttons (`cb92bdc)

- `lib/services/readalong_api_client.dart` (new, ~300 lines) — `ReadAlongApiClient`,
  a singleton `ChangeNotifier` wrapping `POST /api/transcribe`,
  `GET /api/jobs/book/{id}`, `GET /api/vtt/{id}/{ch}`. Single setting
  (server URL, key `readAlongServerUrl`) stored via Absorb's existing
  `ScopedPrefs` — no second server-config flow. One shared polling loop
  (2 s) + per-book status cache (`statusFor(itemId)`); `startMonitoring` /
  `stopMonitoring` let sheets/cards share it, and the timer self-stops when
  no monitored book has active chapters. `ReadAlongChapterStatus`
  (`isDone`/`isActive`/`isError`), `ReadAlongVttResult`
  (ready/processing/notFound/error), `ReadAlongTranscribeResult`.
- `lib/models/vtt_cue.dart` + `lib/utils/vtt_parser.dart` (new) — verbatim
  port of Transcriber's `VttCue`/`VttWord`/`VttWordRef` and `VttParser`
  (karaoke `<ts><c>word</c>` parse, `flattenWords`, binary-search
  `findWordAt`, `parseTimestamp`).
- `lib/widgets/book_detail_sheet.dart` — per-book "transcribe whole book"
  action (`mode=full`).
- `lib/widgets/card_chapters_sheet.dart` — per-chapter transcribe action +
  inline status (queued / processing % / done / error), polling
  `GET /jobs/book/{id}` while anything is pending/processing, stopping when
  done or the sheet closes.
- `lib/widgets/readalong_config_sheet.dart` + `lib/widgets/readalong_status.dart`
  (new) — server-URL sheet and shared status widgets.
- l10n: new `readAlong*` keys in `app_en.arb` + regenerated localizations.

### Phase 2 — progress-bar transcription overlay (`7988f18`)

- `lib/widgets/card_progress_bar.dart` — `ChapterTranscriptionSegment` +
  `chapterTranscriptionSegments()` helper (chapter start/end → fractions of
  total duration, sourced from the shared `ReadAlongApiClient` cache) +
  `ChapterTranscriptionOverlayPainter` (green 0.30 = done, amber 0.45 =
  active, painted full bar height behind the fill) + `ChapterTranscriptionTrack`
  (thin strip above the book bar that `ListenableBuilder`-listens to the
  client and repaints live; `SizedBox.shrink` when nothing to show).
- `lib/widgets/card_edge_progress_bar.dart` — `_EdgeBarWithTranscriptionOverlay`
  + `_EdgeTranscriptionSpansPainter`: same segment source/colors, painted
  behind the edge fill via a `Stack`, so thin collapsed strip and expanded
  scrubber both show chapter ranges.
- No polling/state duplication — both variants consume Phase 1's shared
  cache. Only 2 files touched.

### Phase 3 — follow-along reader + fullscreen mode (`dda5f5b`)

- `lib/services/audio_player_service.dart` (+246) — cue-tracking state on
  the existing `ChangeNotifier` (no second state system):
  `VttReadAlongStatus {loading, ready, notFound, transcribing, error}`,
  `cues`/`flatWords`/`currentCueIndex`/`currentWordIndex`/`transcribeProgress`,
  `fullscreenReader` bool + `setFullscreenReader()`, `chapterIndexAt()`
  (reuses `ChapterLookup.indexAt` + `indexAtWithGrace` — no new lookup
  code), `currentChapterIndex`, chapter-relative `chapterPosition`
  (server VTTs start at 00:00 per chapter; `position` is book-absolute),
  `loadVttForCurrentChapter({force})` with same-chapter fast path +
  generation guard against stale fetches, one-shot 3 s VTT re-fetch chain
  while `processing`, `transcribeCurrentChapter()`,
  `seekToChapterPosition()` (tap-to-seek), `_syncVttWord()` (binary search,
  notifies only when the highlight moves — called on every position tick,
  seek, and chapter-boundary crossing which swaps the loaded VTT),
  `_resetReadAlongForNewItem()` (drops stale cues + clears fullscreen on
  item change; hooked into both load paths).
- `lib/widgets/readalong_view.dart` (new, ~650 lines) — `ReadingView`
  ported as `ReadAlongView(player: ...)`, consumed via `ListenableBuilder`
  on the player. Auto-scroll guards ported verbatim
  (`_autoFollowSuspended`, `_atEnd` with trailing-spacer detection,
  `_autoScrollInFlight` + `_pendingScrollCue` coalescing,
  `_lastScrolledCue` dedup, per-chapter reset on cue-count change,
  `ScrollablePositionedList` with 0.3 alignment). Word-tap seeks;
  resync-to-playhead FAB; loading/transcribing-%/error/empty-with-
  TRANSCRIBE-NOW-or-configure-server states. All strings via
  `AppLocalizations`.
- `lib/widgets/expanded_card.dart` (+392) — fullscreen chrome ported to
  where the expanded player card lives (NOT the unrelated full-screen
  *player* card setting): `PopScope(canPop: !fullscreenReader)` so Android
  back exits fullscreen first; `SystemChrome immersiveSticky` toggle +
  `WakelockPlus.enable/disable` on flag flip with `disable()` safety net in
  both dispose paths; fullscreen body = full-bleed `ReadAlongView` +
  `_FullscreenChapterStrip` (ported painter: rail + tip-anchored bright
  core, tap/drag-to-seek, `TweenAnimationBuilder` glide) + exit button;
  swipe-to-dismiss disabled in fullscreen; `_ReadAlongEntryButton` under the
  chapter scrubber opens the reader (with live green/amber status dot from
  client cache + player VTT state).
- `pubspec.yaml` — added `scrollable_positioned_list ^0.3.8` (index-based
  scroll to unmounted items) and `wakelock_plus ^1.2.8` (+ `pubspec.lock`).
- l10n: `readAlongEmptyTitle`, `readAlongTranscribingNow`,
  `readAlongTranscribeNow`, `readAlongRetry`, `readAlongResyncTip`,
  `readAlongStartReadAlong`, `readAlongExitFullscreen`,
  `readAlongLoadingTranscript`, `readAlongTranscriptionError`,
  `readAlongChapterProgress`, etc.

## 4. Verification + the one real bug fixed by this session

`flutter analyze` on the Phase-3 working tree failed with 8 errors, all one
root cause: the `_buildPlayerBody` extraction in `expanded_card.dart` left
a doubled Scaffold close (`),` + `);` at old lines 1173–1174). Fix was
deleting the extra `),` (one-line edit). After that:

- `flutter analyze lib/` → **No issues found!**
- (Full `flutter analyze` still reports pre-existing errors inside
  `packages/flutter_epub_viewer/example/` — untouched vendored code, not
  ours.)
- No `test/` directory exists in this repo, so `flutter test` was N/A.

Committed as `dda5f5b` ("Phase 3: follow-along read-along transcript +
fullscreen reader (absorb)"); working tree clean.

## 5. Deliberate deviations from Transcriber (not regressions to "fix" blindly)

- **No local VTT cache.** Transcriber's cache-first load (prefs
  `vtt_{item}_{ch}`), 45 s one-shot retry, and "server offline · showing
  cached transcript" banner were not ported — every chapter switch fetches
  from the server. Offline read-along is the main follow-up if wanted.
- **User-scroll detection** uses `UserScrollNotification(direction != idle)`
  instead of Transcriber's `ScrollStartNotification(dragDetails != null)`.
  Same effect (programmatic `scrollTo` doesn't suspend auto-follow),
  arguably cleaner since programmatic scrolls never produce user-scroll
  notifications.
- **VTT polling** is a one-shot 3 s re-fetch chain (`Timer`, re-armed per
  fetch while `processing`, generation- + chapter-guarded) rather than
  `Timer.periodic` — equivalent behavior, no overlapping requests.
- **No reader themes / font-size / Arabic RTL.** Absorb has no reader-theme
  system; highlight colors derive from `ColorScheme.primary`, body is fixed
  19sp, `TextAlign.justify`, no `isArabic` branch.
- **Fullscreen strip has no saved-position tick** (Transcriber drew one from
  its playback-progress store); Absorb never wired an equivalent source.
- **Empty-parse VTT** surfaces as `error` here vs `notFound` in Transcriber.
  Trivial; change in `_fetchVttOnce` if the distinction matters.
- **No `ShaderMask` edge fade** on the transcript list (Transcriber's soft
  top/bottom vignette) — visual only.

## 6. Conventions for future work in this area

- Name everything `readAlong*` / `ReadAlong*` — never `Transcription*`
  (collides with the on-device bookmark Whisper feature).
- Chapters stay untyped (`Map` with `start`/`end` in whole-book seconds);
  cue timestamps are chapter-relative — always convert via
  `currentChapterStart` (see `chapterPosition` / `seekToChapterPosition`).
- All read-along surfaces share `ReadAlongApiClient().statusFor(itemId)` —
  don't add per-widget polling loops.
- User-facing strings need `app_en.arb` entries + regenerated
  `app_localizations_*.dart` (l10n workflow, Crowdin in `crowdin.yml`).
- `flutter analyze lib/` must stay clean before committing.

## 11. Speed-adjusted-time More-menu toggle (2026-09-12, branch `dev`)

The time math already existed (`CardDualProgressBar` divides book/chapter
elapsed+remaining by the live speed when `PlayerSettings`
`speedAdjustedTime` is on; setting + Settings switch pre-date this). Added
only the quick option, no strip changes: new `speedtime` card button id
(config def + default-order tail → More overflow; grid + More-menu cases
via `_SpeedTimeToggle` / `_SpeedTimeToggleMenuItem`, highlighted/filled
timer icon when on). Flips the same setting every card already observes
via `settingsChanged`, so the whole-book top remaining and the chapter
remaining rescale the moment it's tapped.

## 10. Read-along smoothness — E-READER parity (2026-09-12, branch `dev`)

Symptom: highlight advanced in chunks ("sentence by sentence"). Root cause:
Absorb's vendored just_audio 0.9.46 `positionStream` ticks every 500ms–1s
(`packages/just_audio/lib/just_audio.dart:637-646`), while E-READER
(`just_audio ^0.10.6`) syncs words every ~90ms
(`player_provider.dart:_startSyncListener`). Parser/rendering were already
identical (server VTTs carry karaoke word tags; verified against a real
cached chapter).

- `AudioPlayerService`: 90ms `_vttTicker` calling `_syncVttWord()` (cheap
  binary search, notifies only on highlight moves) while `fullscreenReader`
  is open; started/stopped in `setFullscreenReader`, `_resetReadAlongForNewItem`,
  `dispose`. The slow shared positionStream is untouched (battery/background).
- `ReadAlongView`: ported E-READER's `ShaderMask` top/bottom edge fade
  (`dstIn`, stops 0/0.06/0.92/1) and the `isDark`-aware cue-gradient alphas
  (0.22/0.06 dark, 0.16/0.05 light).

## 9. Dev branch: Android-only, Lora reader font, offline VTT (2026-09-12)

All on branch `dev` (main stays cross-platform):

- **Android-only tree.** Deleted `ios/` (only non-Android platform dir
  present). `fastlane/` + `fdroid/` kept but unused. Local release recipe
  is `scripts/build-local-apk` → `flutter build apk --release --flavor dev`
  (dev installs beside stable via `.dev` suffix; debug-keystore fallback in
  `android/app/build.gradle.kts` means zero signing setup).
- **Reader font.** `google_fonts` dependency added; `ReadAlongView`
  cue text uses `GoogleFonts.lora(size 19, height 1.9)` like Transcriber's
  `AppTheme.readingStyle` (Transcriber defaults to 22sp; Absorb keeps 19sp
  for its denser layout).
- **Offline VTT.** New `lib/services/readalong_vtt_cache.dart` (per-book
  files under `<support>/readalong_vtt/<itemId>/<n>.vtt`: save/read/has/
  count/delete + sequential `downloadAll` with progress + cancel).
  `AudioPlayerService` saves every fetched VTT and falls back to cache
  when the server is unconfigured/unreachable (`_applyCachedVtt`,
  generation-guarded). New `lib/widgets/readalong_download.dart`:
  `downloadTranscriptsForBook` (progress dialog + summary toast) and
  silent `prefetchTranscriptsForBook`. New `transcripts` card button id
  (config + default order tail → lands in "... More" overflow; grid +
  More-menu cases; disabled without chapters); book audio download from
  the card also fires the silent prefetch. l10n `readAlongDownload*` /
  `readAlongTranscripts*` keys + regen. `flutter analyze lib/` clean.

## 8. Task phases 1/2/4 completion (2026-09-12, commits on top of dda5f5b)

Grounding corrections vs the briefing (§2): every route lives under `/api`
(`POST /api/transcribe`, `GET /api/jobs/book/{id}`, `GET /api/vtt/...`,
`GET /api/health`); `mode=range` is dead code server-side
(`routers/transcribe.py` returns before its from_chapter/count block), so
multi-chapter queueing uses `mode=custom` + `chapters`; in-flight progress
is 0..1 but stored as 100.0 on done (client normalizes `>1` by /100);
transcribe/jobs/VTT need no auth header.

- Phase 1 (`ReadAlongSettings` + settings screen): new
  `lib/services/readalong_settings.dart` (static get/set over ScopedPrefs
  key `readAlongServerUrl`, same pattern as `PlayerSettings`);
  `ReadAlongApiClient` now persists/reads through it (plus new
  `checkHealth()` probing `GET /api/health`); new
  `lib/screens/readalong_server_settings_screen.dart` (URL field,
  Save, Test connection, no-login note); entry ListTile in
  `settings_screen.dart` Advanced section after the Whisper entry +
  `settings_search_index.dart` entry; l10n `readAlongSettings*` /
  `readAlongServer*` keys + regenerated localizations.
- Phase 2 (multi-chapter): `transcribeChapters()` (`mode=custom`) in the
  client; `card_chapters_sheet.dart` content became stateful
  `_ChaptersSheetBody` with Select mode (header Select/Cancel button +
  long-press to select, checkboxes, Select-all + `Transcribe {n}` bottom
  bar); single-tap transcribe, seek/confirm-play rows unchanged.
- Phase 4 (Aa + themes): `CardPlaybackControls.showReadAlongButton`
  (default false; expanded card passes `_isActive && chapters.isNotEmpty`)
  renders a Pressable "Aa" matching the row's real convention (the file
  never used ActionPill — briefing inaccuracy, same class as the missing
  `/api` prefix); opens the chapter VTT in fullscreen. Reader themes
  ported verbatim (colors) as `lib/models/reader_theme.dart` +
  `ChangeNotifier` singleton `lib/services/reader_theme_service.dart`
  (ScopedPrefs `reader_theme`, default dusk, loaded in `main()`
  `_initServices` post-scope) + `lib/widgets/reader_theme_sheet.dart`
  picker; `ReadAlongView` + fullscreen chrome/strip read theme colors and
  rebuild via `ListenableBuilder` (font stays Absorb's — no google_fonts
  dep). `flutter analyze lib/` clean; no `test/` dir exists.

## 7. Build fixes (2026-09-12, low-RAM Linux: 7.5 GB RAM, 4 cores)

- **OOM killer was the real build failure.** `flutter build apk --release`
  (no `--flavor`) runs `assembleRelease` = all 4 flavors (github, playstore,
  dev, fdroid) at once, and `android/gradle.properties` asked for
  `-Xmx8G + MaxMetaspaceSize=4G` on a 7.5 GB machine. Kernel log confirmed:
  `Out of memory: Killed process 3996 (java) ... anon-rss:4456684kB`.
  Fix: heap lowered to `-Xmx3G`, metaspace to `1G`, plus
  `org.gradle.workers.max=2`, `org.gradle.caching=true`,
  `kotlin.daemon.jvmargs=-Xmx1G`. Always build one flavor locally, e.g.
  `flutter build apk --release --flavor github` (see
  `scripts/build-github-apks` for the release recipe); close other apps
  first and run `./gradlew --stop` (in `android/`) before retrying.
- **ICU plural warnings from Crowdin.** `app_de.arb` (7 keys) and
  `app_fr.arb` (`adminTasksRunning`) had `one {}=1{...}` — the empty `one`
  clause is overridden by the explicit `=1` and warns on every `pub get` /
  `gen-l10n`. Fixed to match `app_en.arb` (`=1{...} other{...}`, and
  `=0{...} =1{...} other{...}` for `upcomingReleasesChipMissing`). Keys:
  `legacyDownloadsNotice`, `adminTasksRunning`, `adminLibraryIssues`,
  `adminMissingRemovedMany`, `upcomingReleasesChipMissing`,
  `adminUploadSelectedFiles`, `libFolderCount`. Re-check with
  `rg 'one \{\}' lib/l10n/*.arb` (should print nothing) and
  `flutter gen-l10n` (exit 0, no warnings).
- **Version/outdated notices are not errors.** Gradle 8.14 / AGP 8.11.1 /
  Kotlin 2.2.20 warnings ("support will soon be dropped") are informational —
  do NOT upgrade to Gradle 9 / AGP 9 / Kotlin 2.3 on Flutter 3.47; bypass
  only with `--android-skip-build-dependency-validation` if needed. Likewise
  `116 packages have newer versions` + `palette_generator discontinued`
  after `flutter pub get` are informational; the resolve itself succeeds.
- **Local release signing.** `android/app/build.gradle.kts` points both
  `release` and `debug` at `android/key.properties`, which does not exist
  locally (CI creates it) — without it `:app:packageGithubRelease` fails
  with `SigningConfig "release" is missing required property "storeFile"`.
  Fixed 2026-09-12: `build.gradle.kts` now falls back to the `debug`
  signing config when `key.properties` is absent (`hasReleaseKey` check;
  CI always provides the file so release signing is unaffected), and a
  local `android/key.properties` (gitignored, points at
  `~/.android/debug.keystore` with `android`/`androiddebugkey` credentials)
  was created for on-device testing. Fresh checkouts without that file now
  build without manual setup. Validated with
  `./gradlew :app:assembleGithubDebug --dry-run` and
  `:app:assembleGithubRelease --dry-run` (both `BUILD SUCCESSFUL`).
- **Why release builds take so long.** `release` sets `isMinifyEnabled` +
  `isShrinkResources` (R8 + resource shrinking over the whole app plus
  ~100 plugins) — 9–10 min for one flavor on a 4-core/7.5 GB box is
  normal; the earlier 40 min was all 4 flavors at once plus swap thrash
  before the OOM kill. Later builds are faster (Gradle cache is warm).
  For local testing prefer the `dev` flavor in debug, which installs
  beside the stable app and skips R8:
  `flutter build apk --debug --flavor dev` (or just `flutter run
  --flavor dev`). Only use `--release --flavor github` when testing the
  actual shippable artifact.
