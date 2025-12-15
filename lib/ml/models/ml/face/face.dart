import 'box.dart';
import 'detection.dart';
import 'dimension.dart';
import 'landmark.dart';
import '../../../services/face_ml/face_filtering/face_filtering_constants.dart';
import '../../../services/ml_result.dart';
import '../../../utils/standalone/parse.dart';

class FileInfo {
  int? imageWidth;
  int? imageHeight;
  FileInfo({this.imageWidth, this.imageHeight});
}

class Face {
  final String faceID;
  final List<double> embedding;
  Detection detection;
  final double score;
  final double blur;

  FileInfo? fileInfo;
  final int fileID;

  bool get isBlurry => blur < kLaplacianHardThreshold;

  bool get hasHighScore => score > kMinimumQualityFaceScore;

  bool get isHighQuality => (!isBlurry) && hasHighScore;

  Face(
    this.faceID,
    this.fileID,
    this.embedding,
    this.score,
    this.detection,
    this.blur, {
    this.fileInfo,
  });

  factory Face.fromFaceResult(
    FaceResult faceResult,
    int fileID,
    Dimensions decodedDimensions,
  ) {
    final detection = Detection(
      box: FaceBox(
        x: faceResult.detection.xMinBox,
        y: faceResult.detection.yMinBox,
        width: faceResult.detection.width,
        height: faceResult.detection.height,
      ),
      landmarks: faceResult.detection.allKeypoints
          .map((keypoint) => Landmark(x: keypoint[0], y: keypoint[1]))
          .toList(),
    );
    return Face(
      faceResult.faceId,
      fileID,
      faceResult.embedding,
      faceResult.detection.score,
      detection,
      faceResult.blurValue,
      fileInfo: FileInfo(
        imageHeight: decodedDimensions.height,
        imageWidth: decodedDimensions.width,
      ),
    );
  }

  factory Face.empty(int fileID, {bool error = false}) {
    return Face(
      '${fileID}_0_0_0_0',
      fileID,
      <double>[],
      error ? -1.0 : 0.0,
      Detection.empty(),
      0.0,
    );
  }

  factory Face.fromJson(Map<String, dynamic> json) {
    final String faceID = json['faceID'] as String;
    final int fileID = getFileIdFromFaceId<int>(faceID);
    return Face(
      faceID,
      fileID,
      parseAsDoubleList(json['embedding'] as List),
      parseIntOrDoubleAsDouble(json['score'])!,
      Detection.fromJson(json['detection'] as Map<String, dynamic>),
      parseIntOrDoubleAsDouble(json['blur']) ?? kLapacianDefault,
    );
  }

  Map<String, dynamic> toJson() => {
    'faceID': faceID,
    'embedding': embedding,
    'detection': detection.toJson(),
    'score': score,
    'blur': blur,
  };
}
