import 'package:ml_linalg/linalg.dart';

import '../../models/ml/vector.dart';
import '../../services/face_clustering/face_clustering_service.dart';
import '../../services/ml_constants.dart';
import '../../services/ml_model.dart';
import '../../services/semantic_search/clip/clip_text_encoder.dart';
import '../../services/semantic_search/clip/clip_text_tokenizer.dart';
import '../../services/semantic_search/query_result.dart';
import '../ml_util.dart';

final Map<String, dynamic> _isolateCache = {};

enum IsolateOperation {
  /// [MLIndexingIsolate]
  analyzeImage,

  /// [MLIndexingIsolate]
  loadIndexingModels,

  /// [MLIndexingIsolate]
  releaseIndexingModels,

  /// [MLComputer]
  loadModel,

  /// [MLComputer]
  initializeClipTokenizer,

  /// [MLComputer]
  runClipText,

  /// [MLComputer]
  computeBulkSimilarities,

  /// [FaceClusteringService]
  linearIncrementalClustering,

  /// Cache operations
  setIsolateCache,
  clearIsolateCache,
  clearAllIsolateCache,
}

Future<dynamic> isolateFunction(
  IsolateOperation function,
  Map<String, dynamic> args,
) async {
  switch (function) {
    case IsolateOperation.analyzeImage:
      final result = await analyzeImageStatic(args);
      return result.toJsonString();

    case IsolateOperation.loadIndexingModels:
      final modelNames = args['modelNames'] as List<String>;
      final modelPaths = args['modelPaths'] as List<String>;
      final addresses = <int>[];
      for (int i = 0; i < modelNames.length; i++) {
        final address = await MlModel.loadModel(modelNames[i], modelPaths[i]);
        addresses.add(address);
      }
      return List<int>.from(addresses, growable: false);

    case IsolateOperation.releaseIndexingModels:
      final modelNames = args['modelNames'] as List<String>;
      final modelAddresses = args['modelAddresses'] as List<int>;
      for (int i = 0; i < modelNames.length; i++) {
        await MlModel.releaseModel(modelNames[i], modelAddresses[i]);
      }
      return true;

    case IsolateOperation.loadModel:
      final modelName = args['modelName'] as String;
      final modelPath = args['modelPath'] as String;
      final address = await MlModel.loadModel(modelName, modelPath);
      return address;

    case IsolateOperation.initializeClipTokenizer:
      final vocabPath = args['vocabPath'] as String;
      await ClipTextTokenizer.instance.init(vocabPath);
      return true;

    case IsolateOperation.runClipText:
      final textEmbedding = await ClipTextEncoder.predict(args);
      return List<double>.from(textEmbedding, growable: false);

    case IsolateOperation.computeBulkSimilarities:
      final imageEmbeddings =
          _isolateCache[imageEmbeddingsKey] as List<EmbeddingVector>;
      final textEmbedding =
          args['textQueryToEmbeddingMap'] as Map<String, List<double>>;
      final minimumSimilarityMap =
          args['minimumSimilarityMap'] as Map<String, double>;
      final result = <String, List<QueryResult>>{};
      for (final MapEntry<String, List<double>> entry
          in textEmbedding.entries) {
        final query = entry.key;
        final textVector = Vector.fromList(entry.value);
        final minimumSimilarity = minimumSimilarityMap[query]!;
        final queryResults = <QueryResult>[];
        for (final imageEmbedding in imageEmbeddings) {
          final similarity = imageEmbedding.vector.dot(textVector);
          if (similarity >= minimumSimilarity) {
            queryResults.add(QueryResult(imageEmbedding.fileID, similarity));
          }
        }
        queryResults.sort(
          (first, second) => second.score.compareTo(first.score),
        );
        result[query] = queryResults;
      }
      return result;

    case IsolateOperation.linearIncrementalClustering:
      final result = runLinearClustering(args);
      return result;

    case IsolateOperation.setIsolateCache:
      final key = args['key'] as String;
      final value = args['value'];
      _isolateCache[key] = value;
      return true;

    case IsolateOperation.clearIsolateCache:
      final key = args['key'] as String;
      _isolateCache.remove(key);
      return true;

    case IsolateOperation.clearAllIsolateCache:
      _isolateCache.clear();
      return true;
  }
}
