import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

import '../perf/perf_stats.dart';
import 'media_item.dart';
import 'thumbnail_cache.dart';

class MediaRepository {
  MediaRepository({required this.perfStats});

  static const _pageSize = 300;
  static const _thumbnailQuality = 85;
  static const _thumbnailMemoryBytes = 64 << 20;

  final PerfStats perfStats;

  final permissionState = ValueNotifier<PermissionState>(
    PermissionState.notDetermined,
  );
  final itemsNotifier = ValueNotifier<List<MediaItem>>(const []);
  final isLoadingNotifier = ValueNotifier<bool>(false);
  final isLoadingMoreNotifier = ValueNotifier<bool>(false);
  final errorNotifier = ValueNotifier<String?>(null);

  AssetPathEntity? _allPath;
  int _nextRangeStart = 0;
  int _assetCount = 0;
  bool _initStarted = false;
  bool _loadingMore = false;

  final _entitiesById = <String, AssetEntity>{};
  final _thumbInFlightByKey = <String, Future<Uint8List>>{};
  late final ThumbnailCache _thumbnailCache;

  Future<void> init() async {
    if (_initStarted) return;
    _initStarted = true;

    isLoadingNotifier.value = true;
    errorNotifier.value = null;

    try {
      await _initThumbnailCache();

      final state = await PhotoManager.requestPermissionExtend(
        requestOption: const PermissionRequestOption(
          androidPermission: AndroidPermission(
            type: RequestType.common,
            mediaLocation: false,
          ),
        ),
      );
      permissionState.value = state;

      if (!_hasAccess(state)) {
        itemsNotifier.value = const [];
        return;
      }

      final paths = await PhotoManager.getAssetPathList(
        onlyAll: true,
        type: RequestType.common,
        filterOption: FilterOptionGroup(
          orders: const [
            OrderOption(type: OrderOptionType.createDate, asc: false),
          ],
        ),
      );
      if (paths.isEmpty) {
        _allPath = null;
        itemsNotifier.value = const [];
        return;
      }

      _allPath = paths.first;
      _assetCount = await _allPath!.assetCountAsync;
      _nextRangeStart = 0;
      itemsNotifier.value = const [];

      await loadMore();
    } catch (e) {
      errorNotifier.value = '$e';
    } finally {
      isLoadingNotifier.value = false;
    }
  }

  bool get hasAccess => _hasAccess(permissionState.value);

  int get totalAssetCount => _assetCount;

  int get loadedAssetCount => itemsNotifier.value.length;

  Future<void> requestPermissionAgain() async {
    _initStarted = false;
    await init();
  }

  Future<void> openSettings() => PhotoManager.openSetting();

  Future<void> loadMore() async {
    final allPath = _allPath;
    if (allPath == null) return;
    if (_loadingMore) return;
    if (_nextRangeStart >= _assetCount) return;

    _loadingMore = true;
    isLoadingMoreNotifier.value = true;
    try {
      final start = _nextRangeStart;
      final end = min(start + _pageSize, _assetCount);

      final entities = await allPath.getAssetListRange(start: start, end: end);
      _nextRangeStart = end;

      final newItems = <MediaItem>[];
      for (final entity in entities) {
        _entitiesById[entity.id] = entity;
        newItems.add(_toMediaItem(entity));
      }

      if (newItems.isEmpty) return;
      itemsNotifier.value = List.unmodifiable([
        ...itemsNotifier.value,
        ...newItems,
      ]);
    } catch (e) {
      errorNotifier.value = '$e';
    } finally {
      _loadingMore = false;
      isLoadingMoreNotifier.value = false;
    }
  }

  AssetEntity? entityForId(String id) => _entitiesById[id];

  Future<Uint8List> getThumbnailBytes(String id, {required int sizePx}) async {
    final key = '$id@$sizePx';
    perfStats.thumbRequestStarted();

    try {
      final existing = _thumbInFlightByKey[key];
      if (existing != null) {
        perfStats.thumbRequestFinished(
          result: ThumbRequestResult.joined,
          memoryBytes: _thumbnailCache.memoryBytes,
        );
        return await existing;
      }

      final future = _loadThumbnailBytes(id: id, sizePx: sizePx, key: key);
      _thumbInFlightByKey[key] = future;
      try {
        return await future;
      } finally {
        if (identical(_thumbInFlightByKey[key], future)) {
          _thumbInFlightByKey.remove(key);
        }
      }
    } finally {
      perfStats.thumbRequestCompleted();
    }
  }

  Future<Uint8List> _loadThumbnailBytes({
    required String id,
    required int sizePx,
    required String key,
  }) async {
    final memBytes = _thumbnailCache.getFromMemory(key);
    if (memBytes != null) {
      perfStats.thumbRequestFinished(
        result: ThumbRequestResult.memoryHit,
        memoryBytes: _thumbnailCache.memoryBytes,
      );
      return memBytes;
    }

    final diskBytes = await _thumbnailCache.getFromDisk(key);
    if (diskBytes != null) {
      final stable = Uint8List.fromList(diskBytes);
      await _thumbnailCache.put(key, stable);
      perfStats.thumbRequestFinished(
        result: ThumbRequestResult.diskHit,
        memoryBytes: _thumbnailCache.memoryBytes,
      );
      return stable;
    }

    final entity = _entitiesById[id] ?? await AssetEntity.fromId(id);
    if (entity == null) {
      final missing = Uint8List(0);
      await _thumbnailCache.put(key, missing);
      perfStats.thumbRequestFinished(
        result: ThumbRequestResult.miss,
        memoryBytes: _thumbnailCache.memoryBytes,
      );
      return missing;
    }

    _entitiesById[id] = entity;

    Uint8List? bytes;
    try {
      bytes = await entity.thumbnailDataWithSize(
        ThumbnailSize.square(sizePx),
        quality: _thumbnailQuality,
      );
    } catch (_) {
      bytes = null;
    }

    if (bytes == null || bytes.isEmpty) {
      final missing = Uint8List(0);
      await _thumbnailCache.put(key, missing);
      perfStats.thumbRequestFinished(
        result: ThumbRequestResult.miss,
        memoryBytes: _thumbnailCache.memoryBytes,
      );
      return missing;
    }

    await _thumbnailCache.put(key, bytes);
    perfStats.thumbRequestFinished(
      result: ThumbRequestResult.miss,
      memoryBytes: _thumbnailCache.memoryBytes,
    );
    return bytes;
  }

  Future<void> _initThumbnailCache() async {
    final cacheDir = await getApplicationCacheDirectory();
    final thumbsDir = Directory('${cacheDir.path}/thumbs');
    _thumbnailCache = ThumbnailCache(
      directory: thumbsDir,
      maxMemoryBytes: _thumbnailMemoryBytes,
    );
    await _thumbnailCache.ensureReady();
  }

  static bool _hasAccess(PermissionState state) =>
      state == PermissionState.authorized || state == PermissionState.limited;

  static MediaItem _toMediaItem(AssetEntity entity) {
    return MediaItem(
      id: entity.id,
      type: entity.type == AssetType.video
          ? MediaItemType.video
          : MediaItemType.photo,
      width: entity.width,
      height: entity.height,
      creationDate: entity.createDateTime,
      duration: entity.type == AssetType.video ? entity.videoDuration : null,
    );
  }
}
