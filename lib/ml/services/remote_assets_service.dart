import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

class RemoteAssetsService {
  static final _logger = Logger('RemoteAssetsService');

  RemoteAssetsService._privateConstructor();

  static final RemoteAssetsService instance =
      RemoteAssetsService._privateConstructor();

  Future<File> getAsset(String remotePath, {bool refetch = false}) async {
    final path = await _getLocalPath(remotePath);
    final file = File(path);
    if (file.existsSync() && !refetch) {
      return file;
    }

    final dir = file.parent;
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }

    final tempFile = File('$path.temp');
    if (tempFile.existsSync()) {
      tempFile.deleteSync();
    }
    await _downloadFile(remotePath, tempFile.path);
    if (file.existsSync()) {
      file.deleteSync();
    }
    tempFile.renameSync(path);
    return File(path);
  }

  Future<String> getAssetPath(String remotePath, {bool refetch = false}) async {
    final file = await getAsset(remotePath, refetch: refetch);
    return file.path;
  }

  Future<bool> hasAsset(String remotePath) async {
    final path = await _getLocalPath(remotePath);
    return File(path).exists();
  }

  Future<String> _getLocalPath(String remotePath) async {
    final supportDir = await getApplicationSupportDirectory();
    return '${supportDir.path}/assets/${_urlToFileName(remotePath)}';
  }

  String _urlToFileName(String url) {
    String fileName = url
        .replaceAll(RegExp(r'https?://'), '')
        .replaceAll(RegExp(r'[^\w\.]'), '_');
    fileName = fileName.replaceAll('.', '_');
    return fileName;
  }

  Future<void> _downloadFile(String url, String savePath) async {
    _logger.info('Downloading $url');
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Failed to download $url (status ${response.statusCode})',
        );
      }
      final bytesBuilder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        bytesBuilder.add(chunk);
      }
      final Uint8List bytes = bytesBuilder.takeBytes();
      await File(savePath).writeAsBytes(bytes, flush: true);
    } finally {
      client.close(force: true);
    }
    _logger.info('Downloaded $url');
  }

  Future<void> cleanupSelectedModels(List<String> remoteModelPaths) async {
    for (final remotePath in remoteModelPaths) {
      final localPath = await _getLocalPath(remotePath);
      final file = File(localPath);
      if (file.existsSync()) {
        _logger.info('Removing cached model ${remotePath.split('/').last}');
        await file.delete();
      }
    }
  }
}
