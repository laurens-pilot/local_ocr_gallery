import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

import '../local_settings.dart';
import '../perf/perf_stats.dart';
import 'media_item.dart';
import 'thumbnail_cache.dart';

class GalleryAlbum {
  const GalleryAlbum({required this.id, required this.name});

  final String id;
  final String name;
}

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
  final albumsNotifier = ValueNotifier<List<GalleryAlbum>>(const []);

  /// Raw persisted album selection:
  /// - `null` means "unset" (will resolve to a default on next reload).
  /// - A set containing [LocalSettings.galleryAlbumAll] means "All photos".
  /// - Any other values are treated as `AssetPathEntity.id` entries and can be combined.
  final albumSelectionNotifier = ValueNotifier<Set<String>?>(null);

  List<AssetPathEntity> _activePaths = const [];
  bool _isAllSelection = true;
  final _albumPathsById = <String, AssetPathEntity>{};
  Set<String>? _albumIdsOrAllSelection;
  int _nextRangeStart = 0;
  int _assetCount = 0;
  int _consumedFromPaths = 0;
  bool _initStarted = false;
  Future<void>? _loadMoreFuture;
  Future<void>? _reloadFuture;
  bool _reloadRequested = false;
  bool _reloadRequestsPermission = false;

  final _entitiesById = <String, AssetEntity>{};
  final _thumbInFlightByKey = <String, Future<Uint8List>>{};
  late final ThumbnailCache _thumbnailCache;
  Future<void>? _thumbnailCacheInitFuture;
  final _seenEntityIds = <String>{};

  final _pathBuffers = <String, List<AssetEntity>>{};
  final _pathBufferIndex = <String, int>{};
  final _pathNextOffset = <String, int>{};
  final _pathAssetCounts = <String, int>{};

  Timer? _changeDebounceTimer;
  bool _changeCallbackRegistered = false;
  bool _changeNotifyStarted = false;
  late final ValueChanged<MethodCall> _changeCallback = _onLibraryChanged;

  Future<void> init({List<String>? initialAlbumIdsOrAll}) async {
    if (_initStarted) return;
    _initStarted = true;
    _albumIdsOrAllSelection = initialAlbumIdsOrAll?.toSet();
    albumSelectionNotifier.value = _albumIdsOrAllSelection;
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

  Future<void> selectAlbumAll() =>
      _setAlbumSelection({LocalSettings.galleryAlbumAll});

  Future<void> setAlbumSelection(Set<String> albumIds) =>
      _setAlbumSelection(albumIds);

  Future<void> _setAlbumSelection(Set<String>? albumIdsOrAll) async {
    _albumIdsOrAllSelection = albumIdsOrAll;
    albumSelectionNotifier.value = albumIdsOrAll;
    await _reloadLibrary(requestPermission: false);
  }

  Future<void> loadMore() async {
    final reloadFuture = _reloadFuture;
    if (reloadFuture != null) return reloadFuture;

    final existing = _loadMoreFuture;
    if (existing != null) return existing;

    if (_assetCount == 0) return;
    if (_isAllSelection) {
      if (_nextRangeStart >= _assetCount) return;
    } else {
      if (_consumedFromPaths >= _assetCount) return;
    }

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

  Future<List<String>> deleteByIds(List<String> ids) async {
    if (ids.isEmpty) return const <String>[];
    return PhotoManager.editor.deleteWithIds(ids);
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

    final albumPaths = await _fetchAlbumPaths();
    _albumPathsById
      ..clear()
      ..addEntries(albumPaths.map((path) => MapEntry(path.id, path)));
    albumsNotifier.value = List.unmodifiable(
      albumPaths.map((path) => GalleryAlbum(id: path.id, name: path.name)),
    );

    final resolvedSelection = _resolveAlbumSelection(albumPaths: albumPaths);
    _albumIdsOrAllSelection = resolvedSelection;
    albumSelectionNotifier.value = resolvedSelection;

    _isAllSelection = resolvedSelection.contains(LocalSettings.galleryAlbumAll);
    _activePaths = _isAllSelection
        ? [allPath]
        : resolvedSelection
              .map((id) => _albumPathsById[id])
              .whereType<AssetPathEntity>()
              .toList(growable: false);

    final pathCounts = <String, int>{};
    for (final path in _activePaths) {
      pathCounts[path.id] = await path.assetCountAsync;
    }
    _pathAssetCounts
      ..clear()
      ..addAll(pathCounts);

    _assetCount = _isAllSelection
        ? await allPath.assetCountAsync
        : pathCounts.values.fold(0, (sum, v) => sum + v);
    _nextRangeStart = 0;
    _consumedFromPaths = 0;
    _entitiesById.clear();
    _seenEntityIds.clear();
    _pathBuffers.clear();
    _pathBufferIndex.clear();
    _pathNextOffset.clear();
    itemsNotifier.value = const [];

    for (var i = 0; i < _initialRefreshPages; i++) {
      final before = _isAllSelection ? _nextRangeStart : _consumedFromPaths;
      await _loadMorePage();
      if (_isAllSelection) {
        if (_nextRangeStart == before) break;
      } else {
        if (_consumedFromPaths == before) break;
      }
    }
  }

  Set<String> _resolveAlbumSelection({
    required List<AssetPathEntity> albumPaths,
  }) {
    final availableIds = albumPaths.map((e) => e.id).toSet();
    final current = _albumIdsOrAllSelection;
    if (current != null) {
      if (current.contains(LocalSettings.galleryAlbumAll)) {
        return {LocalSettings.galleryAlbumAll};
      }

      final filtered = current.where(availableIds.contains).toSet();
      if (filtered.isNotEmpty) return filtered;
    }

    final defaultAlbumId = _findDefaultAlbumId(albumPaths);
    if (defaultAlbumId != null) return {defaultAlbumId};

    return {LocalSettings.galleryAlbumAll};
  }

  String? _findDefaultAlbumId(List<AssetPathEntity> paths) {
    final targetNames = Platform.isAndroid
        ? const ['Camera']
        : Platform.isIOS
        ? const ['Recents', 'Recent']
        : const <String>[];

    for (final target in targetNames) {
      final normalizedTarget = _normalizeAlbumName(target);
      for (final path in paths) {
        if (_normalizeAlbumName(path.name) == normalizedTarget) return path.id;
      }
    }
    return null;
  }

  String _normalizeAlbumName(String name) => name.trim().toLowerCase();

  Future<AssetPathEntity?> _fetchAllPath() async {
    final paths = await PhotoManager.getAssetPathList(
      onlyAll: true,
      type: RequestType.common,
      filterOption: _allAssetsFilter,
    );
    if (paths.isEmpty) return null;
    return paths.first;
  }

  Future<List<AssetPathEntity>> _fetchAlbumPaths() async {
    return PhotoManager.getAssetPathList(
      hasAll: true,
      type: RequestType.common,
      filterOption: _allAssetsFilter,
    );
  }

  Future<void> _loadMorePage() async {
    if (_isAllSelection) {
      await _loadMoreForAll();
    } else {
      await _loadMoreForMultiple();
    }
  }

  Future<void> _loadMoreForAll() async {
    final activePath = _activePaths.isNotEmpty ? _activePaths.first : null;
    if (activePath == null) return;
    if (_nextRangeStart >= _assetCount) return;

    final start = _nextRangeStart;
    final end = min(start + _pageSize, _assetCount);

    try {
      final entities = await activePath.getAssetListRange(
        start: start,
        end: end,
      );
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

  Future<void> _loadMoreForMultiple() async {
    try {
      final newItems = <MediaItem>[];
      while (newItems.length < _pageSize) {
        final entity = await _takeNextEntityFromPaths();
        if (entity == null) break;
        _consumedFromPaths++;

        if (_seenEntityIds.add(entity.id)) {
          _entitiesById[entity.id] = entity;
          newItems.add(_toMediaItem(entity));
        }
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

  Future<AssetEntity?> _takeNextEntityFromPaths() async {
    if (_consumedFromPaths >= _assetCount) return null;

    final candidates = <String, AssetEntity>{};
    for (final path in _activePaths) {
      await _ensurePathBufferReady(path.id);
      final buffer = _pathBuffers[path.id];
      final index = _pathBufferIndex[path.id] ?? 0;
      if (buffer != null && index < buffer.length) {
        candidates[path.id] = buffer[index];
      }
    }

    if (candidates.isEmpty) return null;

    String bestPathId = candidates.keys.first;
    for (final entry in candidates.entries) {
      final current = candidates[bestPathId]!;
      if (entry.value.createDateTime.isAfter(current.createDateTime)) {
        bestPathId = entry.key;
      }
    }

    final bufferIndex = (_pathBufferIndex[bestPathId] ?? 0) + 1;
    _pathBufferIndex[bestPathId] = bufferIndex;

    return candidates[bestPathId];
  }

  Future<void> _ensurePathBufferReady(String pathId) async {
    final buffer = _pathBuffers[pathId];
    final bufferIndex = _pathBufferIndex[pathId] ?? 0;
    if (buffer != null && bufferIndex < buffer.length) return;

    final nextOffset = _pathNextOffset[pathId] ?? 0;
    final count = _pathAssetCounts[pathId] ?? 0;
    if (nextOffset >= count) return;

    final path = _albumPathsById[pathId];
    if (path == null) return;

    final end = min(nextOffset + _pageSize, count);
    final fetched = await path.getAssetListRange(start: nextOffset, end: end);
    _pathBuffers[pathId] = fetched;
    _pathBufferIndex[pathId] = 0;
    _pathNextOffset[pathId] = end;
  }

  void _clearLibraryState() {
    _activePaths = const [];
    _assetCount = 0;
    _nextRangeStart = 0;
    _consumedFromPaths = 0;
    _entitiesById.clear();
    _seenEntityIds.clear();
    _pathBuffers.clear();
    _pathBufferIndex.clear();
    _pathNextOffset.clear();
    _pathAssetCounts.clear();
    itemsNotifier.value = const [];
    albumsNotifier.value = const [];
    _albumPathsById.clear();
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
    albumsNotifier.dispose();
    albumSelectionNotifier.dispose();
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
      isLivePhoto: entity.isLivePhoto,
      hasMotionVideo:
          entity.isLivePhoto ||
          ((entity.type == AssetType.image || entity.type == AssetType.other) &&
              entity.duration > 0),
    );
  }
}
