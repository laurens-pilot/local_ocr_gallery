import 'dart:async';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:synchronized/synchronized.dart';

import '../../db/ml_data_db.dart';
import '../../models/ml/clip.dart';
import '../../models/ml/face/dimension.dart';
import '../../models/ml/ml_versions.dart';
import '../../utils/ml_util.dart';
import '../ml_computer.dart';
import '../ml_result.dart';
import 'clip/clip_image_encoder.dart';
import 'query_result.dart';

class SemanticSearchService {
  static final _logger = Logger('SemanticSearchService');

  SemanticSearchService._privateConstructor();

  static final SemanticSearchService instance =
      SemanticSearchService._privateConstructor();

  static const kMinimumSimilarityThreshold = 0.175;
  late final mlDataDB = MLDataDB.instance;

  final _cacheLock = Lock();
  bool _imageEmbeddingsAreCached = false;
  Timer? _embeddingsCacheTimer;
  final Duration _embeddingsCacheDuration = const Duration(seconds: 60);

  Future<void> storeClipImageResult(ClipResult clipResult) async {
    final embedding = ClipEmbedding(
      fileID: clipResult.fileID,
      embedding: clipResult.embedding,
      version: clipMlVersion,
    );
    await mlDataDB.putClip([embedding]);
  }

  Future<void> storeEmptyClipImageResult(MlFile file) async {
    final embedding = ClipEmbedding.empty(file.fileID);
    await mlDataDB.putClip([embedding]);
  }

  Future<List<QueryResult>> search(
    String query, {
    double similarityThreshold = kMinimumSimilarityThreshold,
  }) async {
    final textEmbedding = await MLComputer.instance.runClipText(query);
    await _cacheClipVectors();
    final results = await MLComputer.instance.computeBulkSimilarities(
      {query: textEmbedding},
      {query: similarityThreshold},
    );
    return results[query] ?? const [];
  }

  Future<void> _cacheClipVectors() async {
    return _cacheLock.synchronized(() async {
      _resetInactivityTimer();
      if (_imageEmbeddingsAreCached) return;
      final embeddings = await mlDataDB.getAllClipVectors();
      await MLComputer.instance.cacheImageEmbeddings(embeddings);
      _imageEmbeddingsAreCached = true;
    });
  }

  void _resetInactivityTimer() {
    _embeddingsCacheTimer?.cancel();
    _embeddingsCacheTimer = Timer(_embeddingsCacheDuration, () {
      _logger.info(
        'Embeddings cache is unused for ${_embeddingsCacheDuration.inSeconds} seconds. Removing cache.',
      );
      if (_imageEmbeddingsAreCached) {
        MLComputer.instance.clearImageEmbeddingsCache();
        _imageEmbeddingsAreCached = false;
      }
    });
  }

  static Future<ClipResult> runClipImage(
    int fileID,
    Dimensions dimensions,
    Uint8List rawRgbaBytes,
    int clipImageAddress,
  ) async {
    final embedding = await ClipImageEncoder.predict(
      dimensions,
      rawRgbaBytes,
      clipImageAddress,
      fileID,
    );

    final clipResult = ClipResult(fileID: fileID, embedding: embedding);

    return clipResult;
  }
}
