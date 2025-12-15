import 'dart:typed_data' show Float32List;

import 'package:logging/logging.dart';
import 'package:onnxruntime/onnxruntime.dart';

import '../../../utils/ml_util.dart';
import '../../ml_model.dart';

class MobileFaceNetInterpreterRunException implements Exception {}

/// This class is responsible for running the face embedding model (MobileFaceNet) on ONNX runtime, and can be accessed through the singleton instance [FaceEmbeddingService.instance].
class FaceEmbeddingService extends MlModel {
  static const kRemoteBucketModelPath = "mobilefacenet_opset15.onnx";
  static const String _modelName = "MobileFaceNet";

  @override
  String get modelRemotePath => kModelBucketEndpoint + kRemoteBucketModelPath;

  @override
  Logger get logger => _logger;
  static final _logger = Logger('FaceEmbeddingService');

  @override
  String get modelName => _modelName;

  static const int kInputSize = 112;
  static const int kEmbeddingSize = 192;
  static const int kNumChannels = 3;
  static const bool kPreWhiten = false;

  // Singleton pattern
  FaceEmbeddingService._privateConstructor();
  static final instance = FaceEmbeddingService._privateConstructor();
  factory FaceEmbeddingService() => instance;

  static Future<List<List<double>>> predict(
    Float32List input,
    int sessionAddress,
  ) async {
    assert(sessionAddress != 0 && sessionAddress != -1);
    try {
      return _runFFIBasedPredict(input, sessionAddress);
    } catch (e, s) {
      _logger.severe('Error while running inference', e, s);
      throw MobileFaceNetInterpreterRunException();
    }
  }

  static List<List<double>> _runFFIBasedPredict(
    Float32List input,
    int sessionAddress,
  ) {
    final runOptions = OrtRunOptions();
    final int numberOfFaces = input.length ~/ (kInputSize * kInputSize * 3);
    final inputOrt = OrtValueTensor.createTensorWithDataList(input, [
      numberOfFaces,
      kInputSize,
      kInputSize,
      kNumChannels,
    ]);
    final inputs = {'img_inputs': inputOrt};
    final session = OrtSession.fromAddress(sessionAddress);
    final List<OrtValue?> outputs = session.run(runOptions, inputs);
    final embeddings = outputs[0]?.value as List<List<double>>;

    for (final embedding in embeddings) {
      normalizeEmbedding(embedding);
    }
    inputOrt.release();
    runOptions.release();
    for (var element in outputs) {
      element?.release();
    }

    return embeddings;
  }

  // Platform-plugin path removed; FFI only.
}
