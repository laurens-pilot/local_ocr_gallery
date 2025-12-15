import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' show min;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:logging/logging.dart';

import 'db/ml_data_db.dart';
import 'models/ml/face/face.dart';
import 'models/ml/ml_versions.dart';
import 'services/face_clustering/face_clustering_service.dart';
import 'services/face_clustering/face_db_info_for_clustering.dart';
import 'services/ml_indexing_isolate.dart';
import 'services/ml_result.dart';
import 'services/semantic_search/semantic_search_service.dart';
import 'utils/ml_util.dart';

class MLService {
  final _logger = Logger('MLService');

  MLService._privateConstructor();
  static final instance = MLService._privateConstructor();
  factory MLService() => instance;

  bool _isInitialized = false;

  bool get showClusteringIsHappening => _clusteringIsHappening;

  bool debugIndexingDisabled = false;
  bool _clusteringIsHappening = false;
  bool _isIndexingOrClusteringRunning = false;
  bool _isRunningML = false;
  bool _shouldPauseIndexingAndClustering = false;

  bool get isRunningML => _isRunningML;

  static const _kForceClusteringFaceCount = 8000;
  late final mlDataDB = MLDataDB.instance;

  Future<void> init() async {
    if (_isInitialized) return;
    _logger.info('init called');
    _isInitialized = true;
    _logger.info('init done');
  }

  Future<void> runAllML({bool force = false}) async {
    try {
      if (!_canRunMLFunction(function: 'AllML') && !force) return;
      _isRunningML = true;

      final int unclusteredFacesCount = await mlDataDB
          .getUnclusteredFaceCount();
      if (unclusteredFacesCount > _kForceClusteringFaceCount) {
        _logger.info(
          'There are $unclusteredFacesCount unclustered faces, doing clustering first',
        );
        await clusterAllImages(force: force);
      }

      await fetchAndIndexAllImages();

      if ((await mlDataDB.getUnclusteredFaceCount()) > 0) {
        await clusterAllImages(force: force);
      }
    } catch (e, s) {
      _logger.severe('runAllML failed', e, s);
      rethrow;
    } finally {
      _logger.info('ML finished running');
      _isRunningML = false;
    }
  }

  void triggerML() {
    if (!_isIndexingOrClusteringRunning && !_isRunningML) {
      unawaited(runAllML());
    }
  }

  void pauseIndexingAndClustering() {
    if (_isIndexingOrClusteringRunning) {
      _shouldPauseIndexingAndClustering = true;
      MLIndexingIsolate.instance.shouldPauseIndexingAndClustering = true;
    }
  }

  void _cancelPauseIndexingAndClustering() {
    _shouldPauseIndexingAndClustering = false;
    MLIndexingIsolate.instance.shouldPauseIndexingAndClustering = false;
  }

  Future<void> fetchAndIndexAllImages() async {
    if (!_canRunMLFunction(function: 'Indexing')) return;

    try {
      _isIndexingOrClusteringRunning = true;
      _logger.info('starting image indexing');

      final Stream<List<FileMLInstruction>> instructionStream =
          buildIndexingInstructions(fileDownloadMlLimit);

      int fileAnalyzedCount = 0;
      final Stopwatch stopwatch = Stopwatch()..start();

      stream:
      await for (final chunk in instructionStream) {
        await MLIndexingIsolate.instance.ensureDownloadedModels();

        final futures = <Future<bool>>[];
        for (final instruction in chunk) {
          if (_shouldPauseIndexingAndClustering) {
            _logger.info('indexAllImages() was paused, stopping');
            break stream;
          }
          await MLIndexingIsolate.instance.ensureLoadedModels(instruction);
          futures.add(processImage(instruction));
        }
        final awaitedFutures = await Future.wait(futures);
        final sumFutures = awaitedFutures.fold<int>(
          0,
          (previousValue, element) => previousValue + (element ? 1 : 0),
        );
        fileAnalyzedCount += sumFutures;
      }

      _logger.info(
        '`indexAllImages()` finished. Analyzed $fileAnalyzedCount images, in ${stopwatch.elapsed.inSeconds} seconds',
      );
      _logStatus();
    } catch (e, s) {
      _logger.severe('indexAllImages failed', e, s);
    } finally {
      _isIndexingOrClusteringRunning = false;
      _cancelPauseIndexingAndClustering();
    }
  }

  Future<void> clusterAllImages({
    bool clusterInBuckets = true,
    bool force = false,
  }) async {
    if (!_canRunMLFunction(function: 'Clustering') && !force) return;
    if (_clusteringIsHappening) {
      _logger.info('clusterAllImages() is already running, returning');
      return;
    }

    _logger.info('`clusterAllImages()` called');
    _isIndexingOrClusteringRunning = true;
    _clusteringIsHappening = true;
    final clusterAllImagesTime = DateTime.now();

    try {
      final int totalFaces = await mlDataDB.getTotalFaceCount();
      final fileIDToCreationTime = await mlDataDB.getFileIDToCreationTime();
      final startEmbeddingFetch = DateTime.now();
      final result = await mlDataDB.getFaceInfoForClustering(
        maxFaces: totalFaces,
      );
      final Set<int> missingFileIDs = {};
      final allFaceInfoForClustering = <FaceDbInfoForClustering>[];
      for (final faceInfo in result) {
        if (!fileIDToCreationTime.containsKey(faceInfo.fileID)) {
          missingFileIDs.add(faceInfo.fileID);
        } else {
          allFaceInfoForClustering.add(faceInfo);
        }
      }

      allFaceInfoForClustering.sort((b, a) {
        return fileIDToCreationTime[a.fileID]!.compareTo(
          fileIDToCreationTime[b.fileID]!,
        );
      });

      _logger.info(
        'Getting and sorting embeddings took ${DateTime.now().difference(startEmbeddingFetch).inMilliseconds} ms for ${allFaceInfoForClustering.length} embeddings '
        'and ${missingFileIDs.length} missing fileIDs',
      );

      final Map<String, (Uint8List, int)> oldClusterSummaries = await mlDataDB
          .getAllClusterSummary();

      if (clusterInBuckets) {
        const int bucketSize = 10000;
        const int offsetIncrement = 7500;
        int offset = 0;
        int bucket = 1;

        while (true) {
          if (_shouldPauseIndexingAndClustering) {
            _logger.info(
              'Indexing was paused, stopping before clustering bucket $bucket',
            );
            break;
          }
          if (offset > allFaceInfoForClustering.length - 1) {
            _logger.warning(
              'faceIdToEmbeddingBucket is empty; offset: $offset, totalFaces: $totalFaces',
            );
            break;
          }
          if (offset > totalFaces) {
            _logger.warning(
              'offset > totalFaces; offset: $offset, totalFaces: $totalFaces',
            );
            break;
          }

          final bucketStartTime = DateTime.now();
          final faceInfoForClustering = allFaceInfoForClustering.sublist(
            offset,
            min(offset + bucketSize, allFaceInfoForClustering.length),
          );

          if (faceInfoForClustering.every((face) => face.clusterId != null)) {
            _logger.info('Everything in bucket $bucket is already clustered');
            if (offset + bucketSize >= totalFaces) {
              _logger.info('All faces clustered');
              break;
            } else {
              _logger.info('Skipping to next bucket');
              offset += offsetIncrement;
              bucket++;
              continue;
            }
          }

          final clusteringResult = await FaceClusteringService.instance
              .predictLinearIsolate(
                faceInfoForClustering.toSet(),
                fileIDToCreationTime: fileIDToCreationTime,
                offset: offset,
                oldClusterSummaries: oldClusterSummaries,
              );
          if (clusteringResult == null) {
            _logger.warning('clusteringResult is null');
            return;
          }

          await mlDataDB.updateFaceIdToClusterId(
            clusteringResult.newFaceIdToCluster,
          );
          await mlDataDB.clusterSummaryUpdate(
            clusteringResult.newClusterSummaries,
          );

          for (final faceInfo in faceInfoForClustering) {
            faceInfo.clusterId ??=
                clusteringResult.newFaceIdToCluster[faceInfo.faceID];
          }
          for (final clusterUpdate
              in clusteringResult.newClusterSummaries.entries) {
            oldClusterSummaries[clusterUpdate.key] = clusterUpdate.value;
          }

          _logger.info(
            'Done with clustering ${offset + faceInfoForClustering.length} embeddings '
            '(${(100 * (offset + faceInfoForClustering.length) / totalFaces).toStringAsFixed(0)}%) '
            'in bucket $bucket, offset: $offset, in ${DateTime.now().difference(bucketStartTime).inSeconds} seconds',
          );

          if (offset + bucketSize >= totalFaces) {
            _logger.info('All faces clustered');
            break;
          }
          offset += offsetIncrement;
          bucket++;
        }
      } else {
        final clusterStartTime = DateTime.now();
        final clusteringResult = await FaceClusteringService.instance
            .predictLinearIsolate(
              allFaceInfoForClustering.toSet(),
              fileIDToCreationTime: fileIDToCreationTime,
              oldClusterSummaries: oldClusterSummaries,
            );
        if (clusteringResult == null) {
          _logger.warning('clusteringResult is null');
          return;
        }
        final clusterDoneTime = DateTime.now();
        _logger.info(
          'done with clustering ${allFaceInfoForClustering.length} in ${clusterDoneTime.difference(clusterStartTime).inSeconds} seconds',
        );

        _logger.info(
          'Updating ${clusteringResult.newFaceIdToCluster.length} FaceIDs with clusterIDs in the DB',
        );
        await mlDataDB.updateFaceIdToClusterId(
          clusteringResult.newFaceIdToCluster,
        );
        await mlDataDB.clusterSummaryUpdate(
          clusteringResult.newClusterSummaries,
        );
        _logger.info(
          'Done updating FaceIDs with clusterIDs in the DB, in '
          '${DateTime.now().difference(clusterDoneTime).inSeconds} seconds',
        );
      }

      _logger.info(
        'clusterAllImages() finished, in ${DateTime.now().difference(clusterAllImagesTime).inSeconds} seconds',
      );
    } catch (e, s) {
      _logger.severe('`clusterAllImages` failed', e, s);
    } finally {
      _clusteringIsHappening = false;
      _isIndexingOrClusteringRunning = false;
      _cancelPauseIndexingAndClustering();
    }
  }

  Future<bool> processImage(FileMLInstruction instruction) async {
    bool actuallyRanML = false;

    try {
      final String filePath = await getImagePathForML(instruction.file);

      final MLResult? result = await MLIndexingIsolate.instance.analyzeImage(
        instruction,
        filePath,
      );

      if (result == null) {
        if (!_shouldPauseIndexingAndClustering) {
          _logger.severe(
            'Failed to analyze image with fileID: ${instruction.file.fileID}',
          );
        }
        return actuallyRanML;
      }

      actuallyRanML = result.ranML;
      if (!actuallyRanML) return actuallyRanML;

      final List<Face> faces = [];
      if (result.facesRan) {
        if (result.faces!.isEmpty) {
          faces.add(Face.empty(result.fileId));
        }
        if (result.faces!.isNotEmpty) {
          for (int i = 0; i < result.faces!.length; ++i) {
            faces.add(
              Face.fromFaceResult(
                result.faces![i],
                result.fileId,
                result.decodedImageSize,
              ),
            );
          }
        }
      }

      if (result.facesRan) await mlDataDB.bulkInsertFaces(faces);
      if (result.clipRan) {
        await SemanticSearchService.instance.storeClipImageResult(result.clip!);
      }
      _logger.info('ML result for fileID ${result.fileId} stored locally');
      return actuallyRanML;
    } catch (e, s) {
      final String errorString = e.toString();
      final bool acceptedIssue =
          errorString.contains('ThumbnailRetrievalException') ||
          errorString.contains('InvalidImageFormatException') ||
          errorString.contains('UnhandledExifOrientation') ||
          errorString.contains('FileSizeTooLargeForMobileIndexing') ||
          errorString.contains('CouldNotRetrieveAnyFileData');

      if (acceptedIssue) {
        _logger.severe(
          '$errorString for fileID ${instruction.file.fileID}, storing empty results so indexing does not get stuck',
          e,
          s,
        );
        await mlDataDB.bulkInsertFaces([
          Face.empty(instruction.file.fileID, error: true),
        ]);
        await SemanticSearchService.instance.storeEmptyClipImageResult(
          instruction.file,
        );
        return true;
      }

      _logger.severe(
        'Failed to index file for fileID ${instruction.file.fileID}. Not storing any results locally, which means it will be automatically retried later.',
        e,
        s,
      );
      return false;
    }
  }

  bool _canRunMLFunction({required String function}) {
    if (kDebugMode && Platform.isIOS && !_isIndexingOrClusteringRunning) {
      return true;
    }
    if (_isIndexingOrClusteringRunning) {
      _logger.info(
        'Cannot run $function because indexing or clustering is already running',
      );
      _logStatus();
      return false;
    }
    if (debugIndexingDisabled) {
      _logger.info(
        'Cannot run $function because debugIndexingDisabled is true',
      );
      _logStatus();
      return false;
    }
    if (_shouldPauseIndexingAndClustering) {
      _logger.warning(
        'Cannot run $function because indexing and clustering is being paused',
      );
      _logStatus();
      return false;
    }
    return true;
  }

  void _logStatus() {
    final String status =
        '''
    isIndexingOrClusteringRunning: $_isIndexingOrClusteringRunning
    shouldPauseIndexingAndClustering: $_shouldPauseIndexingAndClustering
    debugIndexingDisabled: $debugIndexingDisabled
    ''';
    _logger.info(status);
  }
}
