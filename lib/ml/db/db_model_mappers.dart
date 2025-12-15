import 'dart:convert';

import '../generated/protos/ente/common/vector.pb.dart';
import '../models/ml/face/detection.dart';
import '../models/ml/face/face.dart';
import '../models/ml/face/face_with_embedding.dart';
import '../models/ml/ml_versions.dart';
import 'schema.dart';

Map<String, dynamic> mapRemoteToFaceDB(Face face) {
  return {
    faceIDColumn: face.faceID,
    fileIDColumn: face.fileID,
    faceDetectionColumn: json.encode(face.detection.toJson()),
    embeddingColumn: EVector(values: face.embedding).writeToBuffer(),
    faceScore: face.score,
    faceBlur: face.blur,
    isSideways: face.detection.faceIsSideways() ? 1 : 0,
    mlVersionColumn: faceMlVersion,
    imageWidth: face.fileInfo?.imageWidth ?? 0,
    imageHeight: face.fileInfo?.imageHeight ?? 0,
  };
}

Face mapRowToFace(Map<String, dynamic> row) {
  return Face(
    row[faceIDColumn] as String,
    row[fileIDColumn] as int,
    EVector.fromBuffer(row[embeddingColumn] as List<int>).values,
    row[faceScore] as double,
    Detection.fromJson(json.decode(row[faceDetectionColumn] as String)),
    row[faceBlur] as double,
    fileInfo: FileInfo(
      imageWidth: row[imageWidth] as int,
      imageHeight: row[imageHeight] as int,
    ),
  );
}

FaceWithoutEmbedding mapRowToFaceWithoutEmbedding(Map<String, dynamic> row) {
  return FaceWithoutEmbedding(
    row[faceIDColumn] as String,
    row[fileIDColumn] as int,
    row[faceScore] as double,
    Detection.fromJson(json.decode(row[faceDetectionColumn] as String)),
    row[faceBlur] as double,
  );
}
