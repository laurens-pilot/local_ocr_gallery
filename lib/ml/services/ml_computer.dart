import 'package:logging/logging.dart';
import 'package:synchronized/synchronized.dart';

import '../models/ml/vector.dart';
import 'ml_constants.dart';
import 'remote_assets_service.dart';
import 'semantic_search/clip/clip_text_encoder.dart';
import 'semantic_search/query_result.dart';
import '../utils/isolate/isolate_operations.dart';
import '../utils/isolate/super_isolate.dart';

@pragma('vm:entry-point')
class MLComputer extends SuperIsolate {
  @override
  Logger get logger => _logger;
  final _logger = Logger('MLComputer');

  final _initModelLock = Lock();

  @override
  bool get isDartUiIsolate => false;

  @override
  String get isolateName => 'MLComputerIsolate';

  @override
  bool get shouldAutomaticDispose => false;

  MLComputer._privateConstructor();
  static final MLComputer instance = MLComputer._privateConstructor();
  factory MLComputer() => instance;

  Future<List<double>> runClipText(String query) async {
    await _ensureLoadedClipTextModel();
    final int clipAddress = ClipTextEncoder.instance.sessionAddress;
    final textEmbedding =
        await runInIsolate(IsolateOperation.runClipText, {
              'text': query,
              'address': clipAddress,
            })
            as List<double>;
    return textEmbedding;
  }

  Future<void> _ensureLoadedClipTextModel() async {
    return _initModelLock.synchronized(() async {
      if (ClipTextEncoder.instance.isInitialized) return;

      final String tokenizerRemotePath =
          ClipTextEncoder.instance.vocabRemotePath;
      final String tokenizerVocabPath = await RemoteAssetsService.instance
          .getAssetPath(tokenizerRemotePath);
      await runInIsolate(IsolateOperation.initializeClipTokenizer, {
        'vocabPath': tokenizerVocabPath,
      });

      final String modelName = ClipTextEncoder.instance.modelName;
      final String? modelPath = await ClipTextEncoder.instance
          .downloadModelSafe();
      if (modelPath == null) {
        throw Exception('Could not download clip text model');
      }
      final address =
          await runInIsolate(IsolateOperation.loadModel, {
                'modelName': modelName,
                'modelPath': modelPath,
              })
              as int;
      ClipTextEncoder.instance.storeSessionAddress(address);
    });
  }

  Future<Map<String, List<QueryResult>>> computeBulkSimilarities(
    Map<String, List<double>> textQueryToEmbeddingMap,
    Map<String, double> minimumSimilarityMap,
  ) async {
    final queryToResults =
        await runInIsolate(IsolateOperation.computeBulkSimilarities, {
              'textQueryToEmbeddingMap': textQueryToEmbeddingMap,
              'minimumSimilarityMap': minimumSimilarityMap,
            })
            as Map<String, List<QueryResult>>;
    return queryToResults;
  }

  Future<void> cacheImageEmbeddings(List<EmbeddingVector> embeddings) async {
    await runInIsolate(IsolateOperation.setIsolateCache, {
      'key': imageEmbeddingsKey,
      'value': embeddings,
    });
  }

  Future<void> clearImageEmbeddingsCache() async {
    await runInIsolate(IsolateOperation.clearIsolateCache, {
      'key': imageEmbeddingsKey,
    });
  }
}
