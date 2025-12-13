# Local Gallery — Progress (Iteration 1)

## What we have now

- New Flutter app scaffolded (`local_gallery/`) targeting Android + iOS.
- Fully offline/local gallery using native-backed indexing + thumbnails via `photo_manager`.
- Permission flow with graceful denial handling + “Open settings”.
- Paging indexer (`MediaRepository`) to avoid loading huge libraries all at once.
- Smooth, known-extent, sliver-based grid:
  - Row virtualization via `SliverFixedExtentList` (fixed row height).
  - “Grid size” slider + pinch-to-scale tile size.
  - Tuned `cacheExtent` to reduce decode churn.
- Efficient thumbnail pipeline:
  - Requests device thumbnails sized to tile (`thumbnailDataWithSize`), not full-res.
  - In-flight request de-dupe to avoid duplicate work during fast scroll.
  - Two-level cache: small in-memory LRU + disk cache in app cache dir.
  - Uses a custom `ImageProvider` so Flutter’s `ImageCache` can reuse decoded results.
- Viewer:
  - Photos: `photo_view` zoom/pan with hero transition.
  - Videos: basic `video_player` playback (tap to play/pause + scrubber).
- Instrumentation overlay:
  - Thumb requests, cache hits/misses, in-flight count.
  - Average build/raster frame timing from `FrameTiming`.

## Key files

- App shell + theme + perf overlay: `lib/app/app.dart`, `lib/app/theme.dart`
- Media model + repo + thumbnail pipeline: `lib/media/media_item.dart`, `lib/media/media_repository.dart`, `lib/media/thumbnail_cache.dart`, `lib/media/thumbnail_provider.dart`
- Screens: `lib/ui/gallery/gallery_screen.dart`, `lib/ui/permissions/permissions_screen.dart`, `lib/ui/viewer/viewer_screen.dart`
- Perf overlay: `lib/perf/perf_stats.dart`, `lib/perf/perf_overlay.dart`

## Platform setup done

- Android: `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_EXTERNAL_STORAGE (maxSdk=32)` in `android/app/src/main/AndroidManifest.xml`
- iOS: `NSPhotoLibraryUsageDescription` in `ios/Runner/Info.plist`

## How to run

```bash
cd local_gallery
flutter run
```

## Next to do

1. **Cache limits (disk thumbnails + entity LRU)**
   Our thumbnail disk cache currently grows without bound and should be capped to prevent storage bloat over time. Implement a simple on-startup eviction pass in `lib/media/thumbnail_cache.dart` that scans the cache directory, sums bytes, sorts by last-modified, and deletes oldest files until under a configured cap (e.g., 256–1024MB). Make sure reads/writes “touch” the file (update last-modified) so eviction approximates LRU, and run the scan asynchronously (after first frame) to avoid blocking gallery startup.
   In `lib/media/media_repository.dart`, `_entitiesById` should also be bounded (e.g., an LRU of a few thousand entries) since `AssetEntity` objects can retain native resources. Switching `_entitiesById` to a `LinkedHashMap` LRU (remove oldest when over limit; move-to-end on access) is enough, because the app can always re-fetch an entity by id for the viewer when needed.

2. **Library change notifications (keep the grid in sync)**
   Today the gallery updates only on manual refresh; it should react to photo/video adds and deletes. In `lib/media/media_repository.dart`, start notifications during `init()` with `PhotoManager.startChangeNotify()` and register a `PhotoManager.addChangeCallback` handler; store and remove the callback on dispose/shutdown. Changes often arrive in bursts, so debounce with a `Timer` (e.g., 250–750ms) and then refresh in a single pass.
   For the simplest correct behavior, implement a `refresh()` method that re-reads `_assetCount`, resets paging state (`_nextRangeStart = 0`), clears `_entitiesById`, and reloads the first few pages. Once stable, optimize to incremental updates by removing missing ids from `itemsNotifier` and only paging in new items at the front.

3. **Thumbnail prefetch + request scheduling/cancellation**
   Fast fling smoothness improves when thumbnails are warmed ahead of the viewport. Use scroll metrics in `lib/ui/gallery/gallery_screen.dart` to compute a visible row range and a prefetch window (e.g., current ±2 screens), then prefetch ids for that range. The most native-friendly path is `PhotoCachingManager.requestCacheAssetsWithIds` at the same `ThumbnailSize` used for the grid so iOS/Android can populate their internal thumbnail caches.
   Keep prefetch work bounded: add a small concurrency limit (e.g., 4–8) for disk-cache writes and avoid issuing duplicate prefetches for the same `(id, sizePx)` by reusing the existing in-flight map in `lib/media/media_repository.dart`. If you add cancellation, prefer canceling only *prefetch* requests (not on-screen tiles) and use `PMCancelToken` on iOS/macOS; on Android, focus on concurrency limiting since cancellation support is more limited.

4. **iOS “Limited Photos” picker flow**
   When `permissionState == PermissionState.limited`, users expect an in-app way to expand the selection. Add a visible CTA (e.g., in `PermissionsScreen` and/or the gallery app bar overflow) that calls `PhotoManager.presentLimited(type: RequestType.common)` and then triggers a repository refresh. After the picker returns, re-check permission state and re-index so newly allowed assets appear without restarting the app.
   Keep “Open settings” as the fallback, and gate the picker CTA to iOS only so Android doesn’t show dead controls.

5. **Viewer robustness (progressive load + edge cases)**
   The viewer should feel instant: start with the same hero thumbnail used in the grid, then progressively swap to a higher-quality source once available. A practical approach is to show the hero thumb immediately and, in parallel, load `AssetEntity.file`/`originFile` (or a platform URL) and fade to `FileImage` for the final render; keep failure modes explicit (missing file, unsupported format, iCloud-only asset).
   For videos, consider using `AssetEntity.getMediaUrl()` where available to avoid costly exports/copies, and fall back to file-based playback when needed. Also handle lifecycle: pause video when app backgrounding and avoid reinitializing controllers on every rebuild by keeping them in state and disposing reliably.

## Not implemented yet

- **Media library change handling:** listen for add/delete/move and refresh incrementally (today it’s manual refresh only).
- **iOS “Limited Photos” UX:** in-app “Select more photos…” (`presentLimited`) plus clearer limited-state messaging.
- **Cache hygiene:**
  - Disk thumbnail cache eviction/size cap (today it only grows).
  - Entity cache bounds (`_entitiesById`) so memory doesn’t grow linearly with scroll.
  - Debug actions: clear thumb disk cache, clear Flutter `ImageCache`, call `PhotoManager.clearFileCache()`/`releaseCache()` if needed.
- **Thumbnail prefetch + cancellation:** warm thumbnails for near-future rows and keep background requests bounded/cancelable.
- **Viewer robustness/quality:**
  - Progressive load (thumb → higher quality) for photos.
  - Better handling of iCloud-only assets (avoid infinite spinners; show clear offline messaging).
  - More resilient video playback strategy (use media URL fallbacks where appropriate).
- **Small, high-value UX:** basic filters (photos/videos), optional date grouping (sticky day headers), duration overlay for videos, scroll-to-top, nicer loading/empty states.
- **Instrumentation upgrades:** p95 frame times, thumbnail latency histograms, image cache stats, memory pressure logging.
- **Tests:** unit tests for thumb cache and a simple integration smoke test (permission → grid → viewer).
- **Future performance headroom:** Aves-style custom `RenderSliverMultiBoxAdaptor`/layout precomputation (only if the current fixed-row sliver approach hits limits on extremely large libraries).
