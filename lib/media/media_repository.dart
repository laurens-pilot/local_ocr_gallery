import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  static const _thumbnailSizeStepPx = 32;
  static const _changeDebounceDuration = Duration(milliseconds: 500);
  static const _initialRefreshPages = 2;
  static const _permissionRequestOption = PermissionRequestOption(
    androidPermission: AndroidPermission(
      type: RequestType.common,
      mediaLocation: false,
    ),
  );
  static final _allAssetsFilter = FilterOptionGroup(
    orders: const [OrderOption(type: OrderOptionType.createDate, asc: false)],
  );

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
  Future<void>? _loadMoreFuture;
  Future<void>? _reloadFuture;
  bool _reloadRequested = false;
  bool _reloadRequestsPermission = false;

  final _entitiesById = <String, AssetEntity>{};
  final _thumbInFlightByKey = <String, Future<Uint8List>>{};
  late final ThumbnailCache _thumbnailCache;
  Future<void>? _thumbnailCacheInitFuture;

  Timer? _changeDebounceTimer;
  bool _changeCallbackRegistered = false;
  bool _changeNotifyStarted = false;
  late final ValueChanged<MethodCall> _changeCallback = _onLibraryChanged;

  Future<void> init() async {
    if (_initStarted) return;
    _initStarted = true;
    await requestPermissionAgain();
  }

  bool get hasAccess => _hasAccess(permissionState.value);

  int get totalAssetCount => _assetCount;

  int get loadedAssetCount => itemsNotifier.value.length;

  Future<void> requestPermissionAgain() async {
    await _reloadLibrary(requestPermission: true);
  }

  Future<void> openSettings() => PhotoManager.openSetting();

  Future<void> refresh() => _reloadLibrary(requestPermission: false);

  Future<void> loadMore() async {
    final reloadFuture = _reloadFuture;
    if (reloadFuture != null) return reloadFuture;

    final existing = _loadMoreFuture;
    if (existing != null) return existing;

    final allPath = _allPath;
    if (allPath == null) return;
    if (_nextRangeStart >= _assetCount) return;

    isLoadingMoreNotifier.value = true;
    final future = _loadMorePage();
    _loadMoreFuture = future;
    try {
      await future;
    } finally {
      if (identical(_loadMoreFuture, future)) {
        _loadMoreFuture = null;
      }
      isLoadingMoreNotifier.value = false;
    }
  }

  AssetEntity? entityForId(String id) => _entitiesById[id];

  Future<AssetEntity?> getEntity(String id) async {
    final cached = _entitiesById[id];
    if (cached != null) return cached;

    final entity = await AssetEntity.fromId(id);
    if (entity != null) {
      _entitiesById[id] = entity;
    }
    return entity;
  }

  Future<File?> getFileForId(String id) async {
    final entity = await getEntity(id);
    return entity?.file;
  }

  Future<Uint8List> getThumbnailBytes(String id, {required int sizePx}) async {
    final normalizedSizePx = _normalizeThumbSizePx(sizePx);
    final key = '$id@$normalizedSizePx';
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

      final future = _loadThumbnailBytes(
        id: id,
        sizePx: normalizedSizePx,
        key: key,
      );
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

  int _normalizeThumbSizePx(int sizePx) {
    final clamped = sizePx.clamp(64, 512);
    final rounded =
        ((clamped + _thumbnailSizeStepPx ~/ 2) ~/ _thumbnailSizeStepPx) *
        _thumbnailSizeStepPx;
    return rounded.clamp(64, 512);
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

  Future<void> _ensureThumbnailCacheReady() async {
    final existing = _thumbnailCacheInitFuture;
    if (existing != null) return existing;

    final future = _initThumbnailCache();
    _thumbnailCacheInitFuture = future;
    try {
      await future;
    } catch (_) {
      if (identical(_thumbnailCacheInitFuture, future)) {
        _thumbnailCacheInitFuture = null;
      }
      rethrow;
    }
  }

  Future<void> _initThumbnailCache() async {
    final cacheDir = await getApplicationCacheDirectory();
    final thumbsDir = Directory('${cacheDir.path}/thumbs');
    final cache = ThumbnailCache(
      directory: thumbsDir,
      maxMemoryBytes: _thumbnailMemoryBytes,
    );
    await cache.ensureReady();
    _thumbnailCache = cache;
  }

  Future<void> _ensureChangeNotificationsStarted() async {
    if (_changeNotifyStarted) return;

    if (!_changeCallbackRegistered) {
      PhotoManager.addChangeCallback(_changeCallback);
      _changeCallbackRegistered = true;
    }

    await PhotoManager.startChangeNotify();
    _changeNotifyStarted = PhotoManager.notifyingOfChange;
  }

  void _onLibraryChanged(MethodCall call) {
    if (call.method != 'change') return;
    if (!_hasAccess(permissionState.value)) return;

    _changeDebounceTimer?.cancel();
    _changeDebounceTimer = Timer(_changeDebounceDuration, () {
      unawaited(refresh());
    });
  }

  Future<void> _reloadLibrary({required bool requestPermission}) async {
    _reloadRequested = true;
    _reloadRequestsPermission = _reloadRequestsPermission || requestPermission;

    final existing = _reloadFuture;
    if (existing != null) {
      await existing;
      return;
    }

    final future = _runReloadLoop();
    _reloadFuture = future;
    await future;
  }

  Future<void> _runReloadLoop() async {
    try {
      isLoadingNotifier.value = true;

      while (_reloadRequested) {
        final requestPermission = _reloadRequestsPermission;
        _reloadRequested = false;
        _reloadRequestsPermission = false;
        await _reloadLibraryImpl(requestPermission: requestPermission);
      }
    } catch (e) {
      errorNotifier.value = '$e';
    } finally {
      isLoadingNotifier.value = false;
      _reloadFuture = null;
    }
  }

  Future<void> _reloadLibraryImpl({required bool requestPermission}) async {
    errorNotifier.value = null;

    final inFlightLoadMore = _loadMoreFuture;
    if (inFlightLoadMore != null) {
      await inFlightLoadMore;
    }

    await _ensureThumbnailCacheReady();

    if (requestPermission) {
      final state = await PhotoManager.requestPermissionExtend(
        requestOption: _permissionRequestOption,
      );
      permissionState.value = state;
    }

    if (!_hasAccess(permissionState.value)) {
      _clearLibraryState();
      return;
    }

    await _ensureChangeNotificationsStarted();

    final allPath = await _fetchAllPath();
    if (allPath == null) {
      _clearLibraryState();
      return;
    }

    _allPath = allPath;
    _assetCount = await allPath.assetCountAsync;
    _nextRangeStart = 0;
    _entitiesById.clear();
    itemsNotifier.value = const [];

    for (var i = 0; i < _initialRefreshPages; i++) {
      final before = _nextRangeStart;
      await _loadMorePage();
      if (_nextRangeStart == before) break;
    }
  }

  Future<AssetPathEntity?> _fetchAllPath() async {
    final paths = await PhotoManager.getAssetPathList(
      onlyAll: true,
      type: RequestType.common,
      filterOption: _allAssetsFilter,
    );
    if (paths.isEmpty) return null;
    return paths.first;
  }

  Future<void> _loadMorePage() async {
    final allPath = _allPath;
    if (allPath == null) return;
    if (_nextRangeStart >= _assetCount) return;

    final start = _nextRangeStart;
    final end = min(start + _pageSize, _assetCount);

    try {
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
    }
  }

  void _clearLibraryState() {
    _allPath = null;
    _assetCount = 0;
    _nextRangeStart = 0;
    _entitiesById.clear();
    itemsNotifier.value = const [];
  }

  void dispose() {
    _changeDebounceTimer?.cancel();

    if (_changeCallbackRegistered) {
      PhotoManager.removeChangeCallback(_changeCallback);
      _changeCallbackRegistered = false;
    }

    if (_changeNotifyStarted) {
      unawaited(PhotoManager.stopChangeNotify());
      _changeNotifyStarted = false;
    }

    permissionState.dispose();
    itemsNotifier.dispose();
    isLoadingNotifier.dispose();
    isLoadingMoreNotifier.dispose();
    errorNotifier.dispose();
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
