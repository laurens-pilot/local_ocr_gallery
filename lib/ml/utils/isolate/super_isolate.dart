import 'dart:async';
import 'dart:isolate';

import 'package:dart_ui_isolate/dart_ui_isolate.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:synchronized/synchronized.dart';

import '../../models/base/id.dart';
import 'isolate_operations.dart';

@pragma('vm:entry-point')
abstract class SuperIsolate {
  Logger get logger;

  Timer? _inactivityTimer;
  final Duration _inactivityDuration = const Duration(seconds: 60);
  int _activeTasks = 0;

  final _initIsolateLock = Lock();
  final _functionLock = Lock();

  bool get isDartUiIsolate;
  bool get shouldAutomaticDispose;
  String get isolateName;

  late dynamic _isolate;
  late ReceivePort _receivePort;
  late SendPort _mainSendPort;

  bool get isIsolateSpawned => _isIsolateSpawned;
  bool _isIsolateSpawned = false;

  Future<void> _initIsolate() async {
    return _initIsolateLock.synchronized(() async {
      if (_isIsolateSpawned) return;

      _receivePort = ReceivePort();

      final rootToken = RootIsolateToken.instance;
      if (rootToken == null && !isDartUiIsolate) {
        logger.severe('Failed to get RootIsolateToken');
        return;
      }

      try {
        _isolate = isDartUiIsolate
            ? await DartUiIsolate.spawn(_isolateMain, [
                _receivePort.sendPort,
                null,
              ])
            : await Isolate.spawn(_isolateMain, [
                _receivePort.sendPort,
                rootToken,
              ], debugName: isolateName);
        _mainSendPort = await _receivePort.first as SendPort;

        if (shouldAutomaticDispose) _resetInactivityTimer();
        logger.info('initIsolate done');
        _isIsolateSpawned = true;
      } catch (e, s) {
        logger.severe('Could not spawn isolate', e, s);
        _isIsolateSpawned = false;
      }
    });
  }

  @pragma('vm:entry-point')
  static void _isolateMain(List<dynamic> args) async {
    final SendPort mainSendPort = args[0] as SendPort;
    final RootIsolateToken? rootToken = args[1] as RootIsolateToken?;

    Logger.root.level = kDebugMode ? Level.ALL : Level.INFO;
    final receivePort = ReceivePort();
    mainSendPort.send(receivePort.sendPort);
    if (rootToken != null) {
      BackgroundIsolateBinaryMessenger.ensureInitialized(rootToken);
    }
    final logger = Logger('SuperIsolate');
    logger.info('IsolateMain started');

    receivePort.listen((message) async {
      final taskID = message[0] as String;
      final functionIndex = message[1] as int;
      final function = IsolateOperation.values[functionIndex];
      final args = message[2] as Map<String, dynamic>;
      final sendPort = message[3] as SendPort;

      late final Object data;
      try {
        data = await isolateFunction(function, args);
      } catch (e, stackTrace) {
        data = {'error': e.toString(), 'stackTrace': stackTrace.toString()};
      }
      sendPort.send({'taskID': taskID, 'data': data});
    });
  }

  Future<dynamic> runInIsolate(
    IsolateOperation operation,
    Map<String, dynamic> args,
  ) async {
    await _initIsolate();
    return _functionLock.synchronized(() async {
      if (shouldAutomaticDispose) _resetInactivityTimer();

      if (postFunctionlockStop(operation)) {
        return null;
      }

      final completer = Completer<dynamic>();
      final answerPort = ReceivePort();

      _activeTasks++;
      final taskID = newIsolateTaskID(operation.name);
      _mainSendPort.send([taskID, operation.index, args, answerPort.sendPort]);

      answerPort.listen((receivedMessage) {
        if (receivedMessage['taskID'] != taskID) {
          logger.severe('Received isolate message with wrong taskID');
          return;
        }
        final data = receivedMessage['data'];
        if (data is Map && data.containsKey('error')) {
          final errorMessage = data['error'];
          final errorStackTrace = data['stackTrace'];
          final exception = Exception(errorMessage);
          final stackTrace = StackTrace.fromString(errorStackTrace);
          completer.completeError(exception, stackTrace);
        } else {
          completer.complete(data);
        }
      });
      _activeTasks--;

      return completer.future;
    });
  }

  bool postFunctionlockStop(IsolateOperation operation) => false;

  Future<void> onDispose() async {}

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(_inactivityDuration, () {
      if (_activeTasks > 0) {
        logger.info('Tasks are still running. Delaying isolate disposal.');
        _resetInactivityTimer();
      } else {
        logger.info(
          'Isolate has been inactive for ${_inactivityDuration.inSeconds} seconds. Killing isolate.',
        );
        _disposeIsolate();
      }
    });
  }

  void _disposeIsolate() async {
    if (!_isIsolateSpawned) return;
    logger.info('Disposing isolate');
    await onDispose();
    _isIsolateSpawned = false;
    _isolate.kill();
    _receivePort.close();
    _inactivityTimer?.cancel();
  }
}
