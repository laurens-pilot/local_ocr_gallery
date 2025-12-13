# Local Gallery (minimal)

Offline-first, fully local photo/video gallery.

## Why these packages

- `photo_manager`: native-backed media indexing + device thumbnails (MediaStore / Photos).
- `photo_view`: lightweight zoom/pan viewer for photos.
- `video_player`: optional, minimal video playback.
- `path_provider` + `crypto`: tiny disk thumbnail cache (stable filenames).

## Architecture (1-day scope)

- `lib/media/media_repository.dart`: permission + indexing + paging + thumbnail bytes API.
- `lib/media/thumbnail_cache.dart`: small LRU memory cache + disk cache.
- `lib/media/thumbnail_provider.dart`: `ImageProvider` keyed by `(id, sizePx)` for Flutter `ImageCache` reuse.
- `lib/ui/gallery/gallery_screen.dart`: sliver-based row virtualization (known extent) + pinch/slider sizing.
- `lib/ui/viewer/viewer_screen.dart`: photo zoom + basic video playback.
- `lib/perf/perf_overlay.dart`: thumb/cache/frame timing overlay.

## Run

```bash
cd local_gallery
flutter run
```

