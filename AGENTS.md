# AGENTS.md — Local Gallery (Flutter)

## Mission

Build a **fully local/offline** photo + video gallery for Android + iOS that feels **Aves-fast**:
fast scrolling, instant thumbnails, minimal jank on huge libraries.

Non-goals for this repo: accounts, network calls, cloud sync, editing, sharing, ML features (for now).
We do design the model/repo so ML metadata can be added later.

## Golden Rules (Performance + Scope)

- **Offline only:** no network calls, no sign-in, no remote APIs.
- **Use native indexing/thumbnails:** `photo_manager` (MediaStore / Photos) is the backbone.
- **Never decode full-res for the grid:** grid uses native thumbnails sized to the tile.
- **Keep tiles cheap:** avoid heavy per-cell widget trees and avoid unnecessary rebuilds.
- **Move work out of the scroll hot-path:** precompute layout where possible, limit async churn.
- **Prefer simple architecture:** `ValueNotifier`/`ValueListenableBuilder` over heavy state management.

## Commands (Do these when touching Dart/Flutter)

After editing any Dart/Flutter code, run:

```bash
dart format lib test
flutter analyze
```

Recommended checks before a PR:

```bash
flutter test
flutter run
```

## Repo Layout (What lives where)

- `lib/main.dart` — app entry; wires `MediaRepository` + `PerfStats`.
- `lib/app/`
  - `app.dart` — `MaterialApp` shell, sets `ImageCache` limits, mounts perf overlay.
  - `theme.dart` — dark Material 3 theme.
- `lib/media/`
  - `media_item.dart` — `MediaItem` model (future ML fields can be added here).
  - `media_repository.dart` — permissions, paging, indexing, thumbnail API.
  - `thumbnail_cache.dart` — in-memory LRU + disk cache for thumbnail bytes.
  - `thumbnail_provider.dart` — custom `ImageProvider` keyed by `(id, sizePx)`.
- `lib/ui/`
  - `gallery/` — sliver-based grid UI + pinch/slider scale controls.
  - `permissions/` — friendly empty/permission states + settings link.
  - `viewer/` — photo zoom/pan + basic video playback.
- `lib/perf/`
  - `perf_stats.dart` — counts thumbnail requests/hits and collects frame timings.
  - `perf_overlay.dart` — on-screen debug overlay (toggle from app bar).
- `docs/` — design notes and progress tracking.

## Engineering Choices (and why)

### Media indexing + thumbnails: `photo_manager`

- Provides native-backed indexing:
  - Android: MediaStore
  - iOS: Photos framework
- Provides device thumbnail bytes via `AssetEntity.thumbnailDataWithSize`, which avoids
  expensive full-resolution decoding for the grid.

### Grid virtualization: known-extent sliver rows (not `GridView`)

The grid uses a **fixed row extent** and builds only visible rows:
`SliverFixedExtentList` where each row is a cheap `Row` of tiles.

Why this approach:
- Predictable layout work (known extents).
- Tight coupling of build range to viewport.
- Easy to scale tile size without reloading the entire dataset.

This is a stepping stone toward the full Aves-style custom sliver/layout provider
pattern if/when the fixed-row approach hits limits.

### Thumbnail pipeline: sized requests + de-dupe + caching

- Requests thumbnails sized to the current tile in device pixels.
- De-dupes in-flight `(id, sizePx)` requests to prevent duplicate work during fast flings.
- Caches bytes in:
  - memory (small LRU; fast scroll reuse)
  - disk (app cache directory; survives restarts)
- Wraps the bytes pipeline in a custom `ImageProvider` so Flutter’s `ImageCache`
  can also reuse decoded images.

### Instrumentation: minimal but actionable

Perf overlay shows:
- thumbnail request counts + in-flight
- memory/disk hit rate
- avg build/raster frame timings

Keep instrumentation lightweight; don’t add heavy profiling dependencies.

## Platform Notes (Permissions)

- Android permissions live in `android/app/src/main/AndroidManifest.xml`.
- iOS photo permission string lives in `ios/Runner/Info.plist` (`NSPhotoLibraryUsageDescription`).

The app requests permissions at runtime via `PhotoManager.requestPermissionExtend`
and offers “Open settings” for denied/restricted states.

## Current Known Gaps / TODO Hotspots

If you’re continuing work, start here (in priority order):

1. Cache limits (disk cache eviction + bound `_entitiesById`).
2. Library change notifications (`PhotoManager.startChangeNotify` + debounce + refresh).
3. Thumbnail prefetch for near-viewport rows (bounded concurrency; optional cancel).
4. iOS limited-library picker flow (`PhotoManager.presentLimited`) + refresh.
5. Viewer robustness (progressive load thumb → full, iCloud-only cases, video URL fallbacks).

Details are tracked in `docs/local_gallery_progress.md`.

## Tooling Tips (Optional)

If validating iOS Simulator behavior, it’s acceptable to:
- run accessibility checks with `axe` CLI (when applicable)
- capture simulator screenshots via `xcrun simctl io booted screenshot`

Use these sparingly and stay aligned with the current task intent.

