import 'dart:io' show File;

import 'package:logging/logging.dart';
import 'package:onnxruntime/onnxruntime.dart';
import 'package:synchronized/synchronized.dart';

import 'onnx_env.dart';
import 'remote_assets_service.dart';

abstract class MlModel {
  static final Logger isolateLogger = Logger('MlModel');
  Logger get logger;

  String get kModelBucketEndpoint => 'https://models.ente.io/';

  String get modelRemotePath;

  String get modelName;

  final _downloadModelLock = Lock();

  bool get isInitialized => _isInitialized;
  int get sessionAddress => _sessionAddress;

  bool _isInitialized = false;
  int _sessionAddress = -1;

  Future<(String, String)> getModelNameAndPath() async {
    return _downloadModelLock.synchronized(() async {
      final path = await RemoteAssetsService.instance.getAssetPath(
        modelRemotePath,
      );
      return (modelName, path);
    });
  }

  Future<String?> downloadModelSafe() async {
    try {
      if (await RemoteAssetsService.instance.hasAsset(modelRemotePath)) {
        return await RemoteAssetsService.instance.getAssetPath(modelRemotePath);
      }
      return await downloadModel();
    } catch (e, s) {
      logger.severe('Could not download model $modelName', e, s);
      return null;
    }
  }

  Future<String> downloadModel([bool forceRefresh = false]) async {
    return _downloadModelLock.synchronized(() async {
      return await RemoteAssetsService.instance.getAssetPath(
        modelRemotePath,
        refetch: forceRefresh,
      );
    });
  }

  void storeSessionAddress(int address) {
    _sessionAddress = address;
    _isInitialized = true;
  }

  void releaseSessionAddress() {
    _sessionAddress = -1;
    _isInitialized = false;
  }

  static Future<int> loadModel(String modelName, String modelPath) async {
    isolateLogger.info('Start loading $modelName');
    final time = DateTime.now();
    ONNXEnvFFI.instance.initONNX(modelName);
    try {
      final sessionOptions = OrtSessionOptions()
        ..setInterOpNumThreads(1)
        ..setIntraOpNumThreads(1)
        ..setSessionGraphOptimizationLevel(GraphOptimizationLevel.ortEnableAll);
      final session = OrtSession.fromFile(File(modelPath), sessionOptions);
      sessionOptions.release();
      final timeMs = DateTime.now().difference(time).inMilliseconds;
      isolateLogger.info('$modelName model loaded in $timeMs ms');
      return session.address;
    } catch (e, s) {
      isolateLogger.severe('Failed to load model $modelName', e, s);
      ONNXEnvFFI.instance.releaseONNX(modelName);
      rethrow;
    }
  }

  static Future<void> releaseModel(String modelName, int sessionAddress) async {
    if (sessionAddress == 0 || sessionAddress == -1) {
      return;
    }
    try {
      final session = OrtSession.fromAddress(sessionAddress);
      session.release();
    } finally {
      ONNXEnvFFI.instance.releaseONNX(modelName);
    }
  }
}
