import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'dart:math' as math show min, sqrt;

import 'package:flutter/services.dart' show PlatformException;
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

import '../db/ml_data_db.dart';
import '../models/ml/clip.dart';
import '../models/ml/face/face.dart';
import '../models/ml/ml_versions.dart';
import '../services/face_ml/face_recognition_service.dart';
import '../services/ml_exceptions.dart';
import '../services/ml_result.dart';
import '../services/semantic_search/semantic_search_service.dart';
import 'image_ml_util.dart';

final _logger = Logger('MlUtil');

enum MlAssetType { image, video }

class MlFile {
  final int fileID;
  final String assetId;
  final MlAssetType assetType;
  final DateTime createdAt;
  final String? title;

  const MlFile({
    required this.fileID,
    required this.assetId,
    required this.assetType,
    required this.createdAt,
    this.title,
  });

  bool get isVideo => assetType == MlAssetType.video;

  String get displayName => title ?? assetId;
}

class FileMLInstruction {
  final MlFile file;
  bool shouldRunFaces;
  bool shouldRunClip;

  FileMLInstruction({
    required this.file,
    required this.shouldRunFaces,
    required this.shouldRunClip,
  });

  bool get pendingML => shouldRunFaces || shouldRunClip;
}

Stream<List<FileMLInstruction>> buildIndexingInstructions(
  int yieldSize,
) async* {
  final filesToIndex = await getFilesForMlIndexing();
  for (var i = 0; i < filesToIndex.length; i += yieldSize) {
    yield filesToIndex.sublist(i, math.min(i + yieldSize, filesToIndex.length));
  }
}

Future<List<FileMLInstruction>> getFilesForMlIndexing() async {
  _logger.info('getFilesForMlIndexing called');
  final mlDataDB = MLDataDB.instance;

  final faceIndexedFileIDs = await mlDataDB.faceIndexedFileIds();
  final clipIndexedFileIDs = await mlDataDB.clipIndexedFileWithVersion();

  final assets = await _getAllAssets();
  final instructions = <FileMLInstruction>[];
  for (final entity in assets) {
    if (entity.type != AssetType.image && entity.type != AssetType.video) {
      continue;
    }
    final assetType = entity.type == AssetType.video
        ? MlAssetType.video
        : MlAssetType.image;
    final fileID = await mlDataDB.upsertAsset(
      assetId: entity.id,
      assetType: assetType.index,
      createdAtMs: entity.createDateTime.millisecondsSinceEpoch,
    );
    final mlFile = MlFile(
      fileID: fileID,
      assetId: entity.id,
      assetType: assetType,
      createdAt: entity.createDateTime,
      title: entity.title,
    );
    final shouldRunFaces = _shouldRunIndexing(
      fileID,
      faceIndexedFileIDs,
      faceMlVersion,
    );
    final shouldRunClip = _shouldRunIndexing(
      fileID,
      clipIndexedFileIDs,
      clipMlVersion,
    );
    if (!shouldRunFaces && !shouldRunClip) continue;

    instructions.add(
      FileMLInstruction(
        file: mlFile,
        shouldRunFaces: shouldRunFaces,
        shouldRunClip: shouldRunClip,
      ),
    );
  }
  return instructions;
}

Future<List<AssetEntity>> _getAllAssets() async {
  final paths = await PhotoManager.getAssetPathList(
    onlyAll: true,
    type: RequestType.common,
    filterOption: FilterOptionGroup(
      orders: const [OrderOption(type: OrderOptionType.createDate, asc: false)],
    ),
  );
  if (paths.isEmpty) return const [];
  final all = paths.first;
  final count = await all.assetCountAsync;
  const pageSize = 300;
  final result = <AssetEntity>[];
  for (int start = 0; start < count; start += pageSize) {
    final end = math.min(start + pageSize, count);
    final page = await all.getAssetListRange(start: start, end: end);
    result.addAll(page);
  }
  return result;
}

Future<String> getImagePathForML(MlFile file) async {
  final stopwatch = Stopwatch()..start();
  final entity = await AssetEntity.fromId(file.assetId);

  if (entity == null) {
    throw CouldNotRetrieveAnyFileData();
  }

  File? resolved;
  if (file.isVideo) {
    try {
      final bytes = await entity.thumbnailDataWithSize(
        const ThumbnailSize.square(512),
        quality: 90,
      );
      if (bytes == null || bytes.isEmpty) {
        throw CouldNotRetrieveAnyFileData();
      }
      final cacheDir = await getTemporaryDirectory();
      final thumbsDir = Directory('${cacheDir.path}/ml_video_thumbs');
      if (!thumbsDir.existsSync()) {
        thumbsDir.createSync(recursive: true);
      }
      final out = File('${thumbsDir.path}/${entity.id}.jpg');
      await out.writeAsBytes(bytes, flush: true);
      resolved = out;
    } on PlatformException catch (e, s) {
      _logger.severe(
        'Could not get thumbnail for ${file.displayName} due to PlatformException',
        e,
        s,
      );
      throw ThumbnailRetrievalException(e.toString(), s);
    }
  } else {
    try {
      resolved = Platform.isIOS ? await entity.originFile : await entity.file;
      resolved ??= await entity.file;
      if (resolved != null) {
        final size = await resolved.length();
        if (size > maxFileDownloadSize) {
          throw Exception('FileSizeTooLargeForMobileIndexing: size is $size');
        }
      }
    } catch (e, s) {
      _logger.severe('Could not get file for ${file.displayName}', e, s);
    }
  }

  stopwatch.stop();
  _logger.info(
    'Getting file data for fileID ${file.fileID} took ${stopwatch.elapsedMilliseconds} ms',
  );

  final path = resolved?.path;
  if (path == null) {
    _logger.severe(
      'Failed to get any data for fileID ${file.fileID} (isVideo: ${file.isVideo})',
    );
    throw CouldNotRetrieveAnyFileData();
  }

  return path;
}

bool _shouldRunIndexing(
  int fileID,
  Map<int, int> indexedFileIds,
  int newestVersion,
) {
  return !indexedFileIds.containsKey(fileID) ||
      indexedFileIds[fileID]! < newestVersion;
}

void normalizeEmbedding(List<double> embedding) {
  double normalization = 0;
  for (int i = 0; i < embedding.length; i++) {
    normalization += embedding[i] * embedding[i];
  }
  final double sqrtNormalization = math.sqrt(normalization);
  for (int i = 0; i < embedding.length; i++) {
    embedding[i] = embedding[i] / sqrtNormalization;
  }
}

Future<MLResult> analyzeImageStatic(Map args) async {
  try {
    final int fileID = args['enteFileID'] as int;
    final String imagePath = args['filePath'] as String;
    final bool runFaces = args['runFaces'] as bool;
    final bool runClip = args['runClip'] as bool;
    final int faceDetectionAddress = args['faceDetectionAddress'] as int;
    final int faceEmbeddingAddress = args['faceEmbeddingAddress'] as int;
    final int clipImageAddress = args['clipImageAddress'] as int;

    _logger.info(
      'Start analyzeImageStatic for fileID $fileID (runFaces: $runFaces, runClip: $runClip)',
    );
    final startTime = DateTime.now();

    final decodedImage = await decodeImageFromPath(
      imagePath,
      includeRgbaBytes: true,
      includeDartUiImage: false,
    );
    final rawRgbaBytes = decodedImage.rawRgbaBytes!;
    final imageDimensions = decodedImage.dimensions;
    final result = MLResult.fromEnteFileID(fileID);
    result.decodedImageSize = imageDimensions;
    final decodeTime = DateTime.now();
    final decodeMs = decodeTime.difference(startTime).inMilliseconds;

    String faceMsString = '', clipMsString = '';
    final pipelines = await Future.wait([
      runFaces
          ? FaceRecognitionService.runFacesPipeline(
              fileID,
              imageDimensions,
              rawRgbaBytes,
              faceDetectionAddress,
              faceEmbeddingAddress,
            ).then((result) {
              faceMsString =
                  ', faces: ${DateTime.now().difference(decodeTime).inMilliseconds} ms';
              return result;
            })
          : Future.value(null),
      runClip
          ? SemanticSearchService.runClipImage(
              fileID,
              imageDimensions,
              rawRgbaBytes,
              clipImageAddress,
            ).then((result) {
              clipMsString =
                  ', clip: ${DateTime.now().difference(decodeTime).inMilliseconds} ms';
              return result;
            })
          : Future.value(null),
    ]);

    if (pipelines[0] != null) result.faces = pipelines[0] as List<FaceResult>;
    if (pipelines[1] != null) result.clip = pipelines[1] as ClipResult;

    final totalMs = DateTime.now().difference(startTime).inMilliseconds;

    _logger.info(
      'Finished analyzeImageStatic for fileID $fileID, in $totalMs ms (decode: $decodeMs ms$faceMsString$clipMsString)',
    );

    return result;
  } catch (e, s) {
    _logger.severe('Could not analyze image', e, s);
    rethrow;
  }
}

Future<void> storeEmptyMlResults({
  required MlFile file,
  required bool error,
}) async {
  final mlDataDB = MLDataDB.instance;
  await mlDataDB.bulkInsertFaces([Face.empty(file.fileID, error: error)]);
  await mlDataDB.putClip([ClipEmbedding.empty(file.fileID)]);
}
