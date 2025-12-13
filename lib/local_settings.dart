import 'package:shared_preferences/shared_preferences.dart';

class LocalSettings {
  LocalSettings._(this._prefs);

  final SharedPreferences _prefs;

  static const _kGalleryTileExtent = 'gallery.tileExtent';
  static const _kGallerySpacing = 'gallery.spacing';

  static Future<LocalSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return LocalSettings._(prefs);
  }

  double? get galleryTileExtent => _prefs.getDouble(_kGalleryTileExtent);

  double? get gallerySpacing => _prefs.getDouble(_kGallerySpacing);

  Future<void> setGalleryTileExtent(double value) async {
    await _prefs.setDouble(_kGalleryTileExtent, value);
  }

  Future<void> setGallerySpacing(double value) async {
    await _prefs.setDouble(_kGallerySpacing, value);
  }
}
