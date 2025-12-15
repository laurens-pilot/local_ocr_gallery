import 'dart:typed_data' show Float32List, Uint8List;

import 'package:logging/logging.dart';

import '../../models/ml/face/dimension.dart';
import '../ml_exceptions.dart';
import '../ml_result.dart';
import '../../utils/image_ml_util.dart';
import 'face_detection/detection.dart';
import 'face_detection/face_detection_service.dart';
import 'face_embedding/face_embedding_service.dart';

class FaceRecognitionService {
  static final _logger = Logger('FaceRecognitionService');

  static Future<List<FaceResult>> runFacesPipeline(
    int fileID,
    Dimensions dim,
    Uint8List rawRgbaBytes,
    int faceDetectionAddress,
    int faceEmbeddingAddress,
  ) async {
    final faceResults = <FaceResult>[];
    final startTime = DateTime.now();

    final List<FaceDetectionRelative> faceDetectionResult =
        await _detectFacesSync(
          fileID,
          dim,
          rawRgbaBytes,
          faceDetectionAddress,
          faceResults,
        );
    final detectFacesTime = DateTime.now();
    final detectFacesMs = detectFacesTime.difference(startTime).inMilliseconds;

    if (faceDetectionResult.isEmpty) {
      _logger.info(
        'Finished runFacesPipeline with fileID $fileID in $detectFacesMs ms '
        '(${faceDetectionResult.length} faces, detectFaces: $detectFacesMs ms)',
      );
      return [];
    }

    final Float32List faceAlignmentResult = await _alignFacesSync(
      dim,
      rawRgbaBytes,
      faceDetectionResult,
      faceResults,
    );
    final alignFacesTime = DateTime.now();
    final alignFacesMs = alignFacesTime
        .difference(detectFacesTime)
        .inMilliseconds;

    await _embedFacesSync(
      faceAlignmentResult,
      faceEmbeddingAddress,
      faceResults,
    );
    final embedFacesTime = DateTime.now();
    final embedFacesMs = embedFacesTime
        .difference(alignFacesTime)
        .inMilliseconds;
    final totalMs = DateTime.now().difference(startTime).inMilliseconds;

    _logger.info(
      'Finished runFacesPipeline with fileID $fileID in $totalMs ms '
      '(${faceDetectionResult.length} faces, detectFaces: $detectFacesMs ms, '
      'alignFaces: $alignFacesMs ms, embedFaces: $embedFacesMs ms)',
    );

    return faceResults;
  }

  static Future<List<FaceDetectionRelative>> _detectFacesSync(
    int fileID,
    Dimensions dimensions,
    Uint8List rawRgbaBytes,
    int interpreterAddress,
    List<FaceResult> faceResults,
  ) async {
    try {
      final List<FaceDetectionRelative> faces =
          await FaceDetectionService.predict(
            dimensions,
            rawRgbaBytes,
            interpreterAddress,
          );

      for (var i = 0; i < faces.length; i++) {
        faceResults.add(FaceResult.fromFaceDetection(faces[i], fileID));
      }

      return faces;
    } on YOLOFaceInterpreterRunException {
      throw CouldNotRunFaceDetector();
    } catch (e, s) {
      _logger.severe('Face detection failed', e, s);
      throw GeneralFaceMlException('Face detection failed: $e');
    }
  }

  static Future<Float32List> _alignFacesSync(
    Dimensions dim,
    Uint8List rawRgbaBytes,
    List<FaceDetectionRelative> faces,
    List<FaceResult> faceResults,
  ) async {
    try {
      final (alignedFaces, alignmentResults, _, blurValues, _) =
          await preprocessToMobileFaceNetFloat32List(dim, rawRgbaBytes, faces);

      if (alignmentResults.length != faces.length) {
        _logger.severe(
          'Alignment results (${alignmentResults.length}) does not match faces (${faces.length})',
        );
        throw Exception(
          'Alignment results (${alignmentResults.length}) does not match faces (${faces.length})',
        );
      }
      for (var i = 0; i < alignmentResults.length; i++) {
        faceResults[i].alignment = alignmentResults[i];
        faceResults[i].blurValue = blurValues[i];
      }

      return alignedFaces;
    } catch (e, s) {
      _logger.severe('Face alignment failed: $e $s');
      throw CouldNotWarpAffine();
    }
  }

  static Future<List<List<double>>> _embedFacesSync(
    Float32List facesList,
    int interpreterAddress,
    List<FaceResult> faceResults,
  ) async {
    try {
      final List<List<double>> embeddings = await FaceEmbeddingService.predict(
        facesList,
        interpreterAddress,
      );

      if (embeddings.length != faceResults.length) {
        _logger.severe(
          'Embeddings (${embeddings.length}) does not match faces (${faceResults.length})',
        );
        throw Exception(
          'Embeddings (${embeddings.length}) does not match faces (${faceResults.length})',
        );
      }
      for (var faceIndex = 0; faceIndex < faceResults.length; faceIndex++) {
        faceResults[faceIndex].embedding = embeddings[faceIndex];
      }

      return embeddings;
    } on MobileFaceNetInterpreterRunException {
      throw CouldNotRunFaceEmbeddor();
    } catch (e, s) {
      _logger.severe('Face embedding (batch) failed', e, s);
      throw GeneralFaceMlException('Face embedding (batch) failed: $e');
    }
  }
}
