import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class ThumbnailCache {
  ThumbnailCache({required Directory directory, required int maxMemoryBytes})
    : _directory = directory,
      _maxMemoryBytes = maxMemoryBytes;

  final Directory _directory;
  final int _maxMemoryBytes;

  final _memory = <String, Uint8List>{};
  int _memoryBytes = 0;

  Future<void> ensureReady() async {
    if (await _directory.exists()) return;
    await _directory.create(recursive: true);
  }

  int get memoryBytes => _memoryBytes;

  Uint8List? getFromMemory(String key) {
    final bytes = _memory.remove(key);
    if (bytes == null) return null;
    _memory[key] = bytes;
    return bytes;
  }

  Future<Uint8List?> getFromDisk(String key) async {
    final file = File(_pathForKey(key));
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  Future<void> put(String key, Uint8List bytes) async {
    _putInMemory(key, bytes);
    await ensureReady();
    final file = File(_pathForKey(key));
    if (await file.exists()) return;
    await file.writeAsBytes(bytes, flush: false);
  }

  void _putInMemory(String key, Uint8List bytes) {
    final existing = _memory.remove(key);
    if (existing != null) {
      _memoryBytes -= existing.lengthInBytes;
    }

    _memory[key] = bytes;
    _memoryBytes += bytes.lengthInBytes;

    while (_memoryBytes > _maxMemoryBytes && _memory.isNotEmpty) {
      final oldestKey = _memory.keys.first;
      final removed = _memory.remove(oldestKey);
      if (removed != null) {
        _memoryBytes -= removed.lengthInBytes;
      }
    }
  }

  String _pathForKey(String key) {
    final hashed = sha1.convert(utf8.encode(key)).toString();
    return '${_directory.path}/$hashed.bin';
  }
}
