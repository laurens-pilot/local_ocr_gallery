import 'package:shared_preferences/shared_preferences.dart';

enum GalleryViewMode { continuous, day, week, month }

class LocalSettings {
  LocalSettings._(this._prefs);

  final SharedPreferences _prefs;

  static const _kGalleryTileExtent = 'gallery.tileExtent';
  static const _kGallerySpacing = 'gallery.spacing';
  static const _kGalleryAlbumIds = 'gallery.albumIds';
  static const _kGalleryAlbumIdLegacy = 'gallery.albumId';
  static const _kGalleryViewMode = 'gallery.viewMode';

  static const galleryAlbumAll = '__all__';

  static Future<LocalSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return LocalSettings._(prefs);
  }

  double? get galleryTileExtent => _prefs.getDouble(_kGalleryTileExtent);

  double? get gallerySpacing => _prefs.getDouble(_kGallerySpacing);

  GalleryViewMode get galleryViewMode {
    final raw = _prefs.getString(_kGalleryViewMode);
    for (final mode in GalleryViewMode.values) {
      if (mode.name == raw) return mode;
    }
    return GalleryViewMode.continuous;
  }

  bool get hasGalleryAlbumSelection =>
      _prefs.containsKey(_kGalleryAlbumIds) ||
      _prefs.containsKey(_kGalleryAlbumIdLegacy);

  List<String>? get galleryAlbumIdsOrAll {
    final list = _prefs.getStringList(_kGalleryAlbumIds);
    if (list != null) return list;

    final legacy = _prefs.getString(_kGalleryAlbumIdLegacy);
    if (legacy != null) return [legacy];
    return null;
  }

  Future<void> setGalleryTileExtent(double value) async {
    await _prefs.setDouble(_kGalleryTileExtent, value);
  }

  Future<void> setGallerySpacing(double value) async {
    await _prefs.setDouble(_kGallerySpacing, value);
  }

  Future<void> setGalleryViewMode(GalleryViewMode value) async {
    await _prefs.setString(_kGalleryViewMode, value.name);
  }

  Future<void> setGalleryAlbumAll() async {
    await _prefs.setStringList(_kGalleryAlbumIds, [galleryAlbumAll]);
  }

  Future<void> setGalleryAlbumIds(Iterable<String> ids) async {
    await _prefs.setStringList(_kGalleryAlbumIds, ids.toList(growable: false));
  }

  Future<void> clearGalleryAlbumSelection() async {
    await _prefs.remove(_kGalleryAlbumIds);
    await _prefs.remove(_kGalleryAlbumIdLegacy);
  }
}
