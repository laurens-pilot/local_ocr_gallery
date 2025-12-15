import 'detection.dart';
import '../../../services/face_ml/face_filtering/face_filtering_constants.dart';
import '../../../services/ml_result.dart';
import '../../../utils/standalone/parse.dart';

class FaceWithoutEmbedding {
  final String faceID;
  final int fileID;
  Detection detection;
  final double score;
  final double blur;

  bool get isBlurry => blur < kLaplacianHardThreshold;

  bool get hasHighScore => score > kMinimumQualityFaceScore;

  bool get isHighQuality => (!isBlurry) && hasHighScore;

  FaceWithoutEmbedding(
    this.faceID,
    this.fileID,
    this.score,
    this.detection,
    this.blur,
  );

  factory FaceWithoutEmbedding.fromJson(Map<String, dynamic> json) {
    final String faceID = json['faceID'] as String;
    final int fileID = getFileIdFromFaceId<int>(faceID);
    return FaceWithoutEmbedding(
      faceID,
      fileID,
      parseIntOrDoubleAsDouble(json['score'])!,
      Detection.fromJson(json['detection'] as Map<String, dynamic>),
      parseIntOrDoubleAsDouble(json['blur']) ?? kLapacianDefault,
    );
  }

  Map<String, dynamic> toJson() => {
    'faceID': faceID,
    'detection': detection.toJson(),
    'score': score,
    'blur': blur,
  };
}
