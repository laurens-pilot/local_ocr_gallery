import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path/path.dart' show join;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite_async/sqlite_async.dart';

import '../models/ml/clip.dart';
import '../models/ml/face/face.dart';
import '../models/ml/ml_versions.dart';
import '../models/ml/vector.dart';
import '../services/face_clustering/face_db_info_for_clustering.dart';
import '../services/face_ml/face_filtering/face_filtering_constants.dart';
import 'db_model_mappers.dart';
import 'schema.dart';
import 'sql_db_base.dart';

class MLDataDB with SqlDbBase {
  static final Logger _logger = Logger('MLDataDB');

  static const _databaseName = 'local_gallery.ml.db';

  MLDataDB._privateConstructor();

  static final MLDataDB instance = MLDataDB._privateConstructor();

  static final _migrationScripts = [
    createAssetsTable,
    createFacesTable,
    createFaceClustersTable,
    createClusterSummaryTable,
    fcClusterIDIndex,
    createClipEmbeddingsTable,
  ];

  static Future<SqliteDatabase>? _sqliteAsyncDBFuture;

  Future<SqliteDatabase> get asyncDB async {
    _sqliteAsyncDBFuture ??= _initSqliteAsyncDatabase();
    return _sqliteAsyncDBFuture!;
  }

  Future<SqliteDatabase> _initSqliteAsyncDatabase() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final String databasePath = join(documentsDirectory.path, _databaseName);
    _logger.info('Opening sqlite_async DB at $databasePath');
    final asyncDBConnection = SqliteDatabase(path: databasePath, maxReaders: 2);
    final stopwatch = Stopwatch()..start();
    _logger.info('Starting migration');
    await migrate(asyncDBConnection, _migrationScripts);
    _logger.info('Migration took ${stopwatch.elapsedMilliseconds} ms');
    stopwatch.stop();
    return asyncDBConnection;
  }

  Future<int> upsertAsset({
    required String assetId,
    required int assetType,
    required int createdAtMs,
  }) async {
    final db = await asyncDB;
    await db.execute(
      'INSERT INTO $assetsTable ($assetIdColumn, $assetTypeColumn, $createdAtColumn) '
      'VALUES (?, ?, ?) '
      'ON CONFLICT($assetIdColumn) DO UPDATE SET '
      '$assetTypeColumn = excluded.$assetTypeColumn, '
      '$createdAtColumn = excluded.$createdAtColumn',
      [assetId, assetType, createdAtMs],
    );
    final rows = await db.getAll(
      'SELECT $fileIDColumn FROM $assetsTable WHERE $assetIdColumn = ?',
      [assetId],
    );
    return rows.first[fileIDColumn] as int;
  }

  Future<int?> getFileIdForAssetId(String assetId) async {
    final db = await asyncDB;
    final rows = await db.getAll(
      'SELECT $fileIDColumn FROM $assetsTable WHERE $assetIdColumn = ?',
      [assetId],
    );
    if (rows.isEmpty) return null;
    return rows.first[fileIDColumn] as int;
  }

  Future<String?> getAssetIdForFileId(int fileId) async {
    final db = await asyncDB;
    final rows = await db.getAll(
      'SELECT $assetIdColumn FROM $assetsTable WHERE $fileIDColumn = ?',
      [fileId],
    );
    if (rows.isEmpty) return null;
    return rows.first[assetIdColumn] as String;
  }

  Future<Map<int, String>> getAssetIdsForFileIds(Iterable<int> fileIds) async {
    final ids = fileIds.toList(growable: false);
    if (ids.isEmpty) return const {};
    final db = await asyncDB;
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await db.getAll(
      'SELECT $fileIDColumn, $assetIdColumn FROM $assetsTable WHERE $fileIDColumn IN ($placeholders)',
      ids,
    );
    final result = <int, String>{};
    for (final row in rows) {
      result[row[fileIDColumn] as int] = row[assetIdColumn] as String;
    }
    return result;
  }

  Future<Map<int, int>> getFileIDToCreationTime() async {
    final db = await asyncDB;
    final rows = await db.getAll(
      'SELECT $fileIDColumn, $createdAtColumn FROM $assetsTable',
    );
    final result = <int, int>{};
    for (final row in rows) {
      result[row[fileIDColumn] as int] = row[createdAtColumn] as int;
    }
    return result;
  }

  Future<void> bulkInsertFaces(List<Face> faces) async {
    if (faces.isEmpty) return;
    final db = await asyncDB;
    const batchSize = 500;
    final numBatches = (faces.length / batchSize).ceil();
    for (int i = 0; i < numBatches; i++) {
      final start = i * batchSize;
      final end = min((i + 1) * batchSize, faces.length);
      final batch = faces.sublist(start, end);

      const String sql =
          '''
        INSERT INTO $facesTable (
          $fileIDColumn, $faceIDColumn, $faceDetectionColumn, $embeddingColumn, $faceScore, $faceBlur, $isSideways, $imageHeight, $imageWidth, $mlVersionColumn
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT($fileIDColumn, $faceIDColumn) DO UPDATE SET $faceIDColumn = excluded.$faceIDColumn, $faceDetectionColumn = excluded.$faceDetectionColumn, $embeddingColumn = excluded.$embeddingColumn, $faceScore = excluded.$faceScore, $faceBlur = excluded.$faceBlur, $isSideways = excluded.$isSideways, $imageHeight = excluded.$imageHeight, $imageWidth = excluded.$imageWidth, $mlVersionColumn = excluded.$mlVersionColumn
      ''';
      final parameterSets = batch.map((face) {
        final map = mapRemoteToFaceDB(face);
        return [
          map[fileIDColumn],
          map[faceIDColumn],
          map[faceDetectionColumn],
          map[embeddingColumn],
          map[faceScore],
          map[faceBlur],
          map[isSideways],
          map[imageHeight],
          map[imageWidth],
          map[mlVersionColumn],
        ];
      }).toList();

      await db.executeBatch(sql, parameterSets);
    }
  }

  Future<void> updateFaceIdToClusterId(
    Map<String, String> faceIDToClusterID,
  ) async {
    if (faceIDToClusterID.isEmpty) return;
    final db = await asyncDB;
    const batchSize = 500;
    final numBatches = (faceIDToClusterID.length / batchSize).ceil();
    for (int i = 0; i < numBatches; i++) {
      final start = i * batchSize;
      final end = min((i + 1) * batchSize, faceIDToClusterID.length);
      final batch = faceIDToClusterID.entries.toList().sublist(start, end);

      const String sql =
          '''
        INSERT INTO $faceClustersTable ($faceIDColumn, $clusterIDColumn)
        VALUES (?, ?)
        ON CONFLICT($faceIDColumn) DO UPDATE SET $clusterIDColumn = excluded.$clusterIDColumn
      ''';
      final parameterSets = batch.map((e) => [e.key, e.value]).toList();

      await db.executeBatch(sql, parameterSets);
    }
  }

  Future<Map<int, int>> faceIndexedFileIds({
    int minimumMlVersion = faceMlVersion,
  }) async {
    final db = await asyncDB;
    final String query =
        '''
        SELECT $fileIDColumn, $mlVersionColumn
        FROM $facesTable
        WHERE $mlVersionColumn >= $minimumMlVersion
      ''';
    final List<Map<String, dynamic>> maps = await db.getAll(query);
    final Map<int, int> result = {};
    for (final map in maps) {
      result[map[fileIDColumn] as int] = map[mlVersionColumn] as int;
    }
    return result;
  }

  Future<Map<int, int>> clipIndexedFileWithVersion() async {
    final db = await asyncDB;
    final maps = await db.getAll(
      'SELECT $fileIDColumn , $mlVersionColumn FROM $clipTable',
    );
    final Map<int, int> result = {};
    for (final map in maps) {
      result[map[fileIDColumn] as int] = map[mlVersionColumn] as int;
    }
    return result;
  }

  Future<int> getUnclusteredFaceCount() async {
    final db = await asyncDB;
    const String query =
        '''
      SELECT f.$faceIDColumn
      FROM $facesTable f
      LEFT JOIN $faceClustersTable fc ON f.$faceIDColumn = fc.$faceIDColumn
      WHERE f.$faceScore > $kMinimumQualityFaceScore
      AND f.$faceBlur > $kLaplacianHardThreshold
      AND fc.$faceIDColumn IS NULL
    ''';
    final List<Map<String, dynamic>> maps = await db.getAll(query);
    return maps.length;
  }

  Future<int> getTotalFaceCount() async {
    final db = await asyncDB;
    final List<Map<String, dynamic>> maps = await db.getAll(
      'SELECT COUNT(*) as count FROM $facesTable WHERE $faceScore > $kMinimumQualityFaceScore AND $faceBlur > $kLaplacianHardThreshold',
    );
    return maps.first['count'] as int;
  }

  Future<Map<String, String?>> getFaceIdsToClusterIds(
    Iterable<String> faceIds,
  ) async {
    if (faceIds.isEmpty) return {};
    final db = await asyncDB;
    final List<Map<String, dynamic>> maps = await db.getAll(
      'SELECT $faceIDColumn, $clusterIDColumn FROM $faceClustersTable where $faceIDColumn IN (${faceIds.map((id) => "'$id'").join(",")})',
    );
    final Map<String, String?> result = {};
    for (final map in maps) {
      result[map[faceIDColumn] as String] = map[clusterIDColumn] as String?;
    }
    return result;
  }

  Future<List<FaceDbInfoForClustering>> getFaceInfoForClustering({
    int maxFaces = 20000,
    int offset = 0,
    int batchSize = 10000,
  }) async {
    final db = await asyncDB;
    final List<FaceDbInfoForClustering> result = <FaceDbInfoForClustering>[];
    while (true) {
      final List<Map<String, dynamic>> maps = await db.getAll(
        'SELECT $faceIDColumn, $embeddingColumn, $faceScore, $faceBlur, $isSideways FROM $facesTable'
        ' WHERE $faceScore > $kMinimumQualityFaceScore AND $faceBlur > $kLaplacianHardThreshold'
        ' ORDER BY $faceIDColumn'
        ' DESC LIMIT $batchSize OFFSET $offset',
      );
      if (maps.isEmpty) {
        break;
      }
      final List<String> faceIds = [];
      for (final map in maps) {
        faceIds.add(map[faceIDColumn] as String);
      }
      final faceIdToClusterId = await getFaceIdsToClusterIds(faceIds);
      for (final map in maps) {
        final faceID = map[faceIDColumn] as String;
        final faceInfo = FaceDbInfoForClustering(
          faceID: faceID,
          clusterId: faceIdToClusterId[faceID],
          embeddingBytes: map[embeddingColumn] as Uint8List,
          faceScore: map[faceScore] as double,
          blurValue: map[faceBlur] as double,
          isSideways: (map[isSideways] as int) == 1,
        );
        result.add(faceInfo);
      }
      if (result.length >= maxFaces) {
        break;
      }
      offset += batchSize;
    }
    return result;
  }

  Future<void> clusterSummaryUpdate(
    Map<String, (Uint8List, int)> summary,
  ) async {
    if (summary.isEmpty) return;
    final db = await asyncDB;

    const String sql =
        '''
      INSERT INTO $clusterSummaryTable ($clusterIDColumn, $avgColumn, $countColumn) VALUES (?, ?, ?) ON CONFLICT($clusterIDColumn) DO UPDATE SET $avgColumn = excluded.$avgColumn, $countColumn = excluded.$countColumn
    ''';
    final List<List<Object?>> parameterSets = [];
    int batchCounter = 0;
    for (final entry in summary.entries) {
      if (batchCounter == 400) {
        await db.executeBatch(sql, parameterSets);
        batchCounter = 0;
        parameterSets.clear();
      }
      final String clusterID = entry.key;
      final int count = entry.value.$2;
      final Uint8List avg = entry.value.$1;
      parameterSets.add([clusterID, avg, count]);
      batchCounter++;
    }
    await db.executeBatch(sql, parameterSets);
  }

  Future<Map<String, (Uint8List, int)>> getAllClusterSummary([
    int? minClusterSize,
  ]) async {
    final db = await asyncDB;
    final Map<String, (Uint8List, int)> result = {};
    final rows = await db.getAll(
      'SELECT * FROM $clusterSummaryTable${minClusterSize != null ? ' WHERE $countColumn >= $minClusterSize' : ''}',
    );
    for (final r in rows) {
      final id = r[clusterIDColumn] as String;
      final avg = r[avgColumn] as Uint8List;
      final count = r[countColumn] as int;
      result[id] = (avg, count);
    }
    return result;
  }

  Future<void> putClip(List<ClipEmbedding> embeddings) async {
    if (embeddings.isEmpty) return;
    final db = await asyncDB;
    if (embeddings.length == 1) {
      await db.execute(
        'INSERT OR REPLACE INTO $clipTable ($fileIDColumn, $embeddingColumn, $mlVersionColumn) VALUES (?, ?, ?)',
        _getRowFromEmbedding(embeddings.first),
      );
    } else {
      final inputs = embeddings.map((e) => _getRowFromEmbedding(e)).toList();
      await db.executeBatch(
        'INSERT OR REPLACE INTO $clipTable ($fileIDColumn, $embeddingColumn, $mlVersionColumn) values(?, ?, ?)',
        inputs,
      );
    }
  }

  List<Object?> _getRowFromEmbedding(ClipEmbedding embedding) {
    return [
      embedding.fileID,
      Float32List.fromList(embedding.embedding).buffer.asUint8List(),
      embedding.version,
    ];
  }

  Future<List<EmbeddingVector>> getAllClipVectors() async {
    final db = await asyncDB;
    final results = await db.getAll(
      'SELECT $fileIDColumn, $embeddingColumn FROM $clipTable',
    );

    final List<EmbeddingVector> embeddings = [];
    for (final result in results) {
      final embedding = EmbeddingVector(
        fileID: result[fileIDColumn],
        embedding: Float32List.view(
          (result[embeddingColumn] as Uint8List).buffer,
        ),
      );
      if (embedding.isEmpty) continue;
      embeddings.add(embedding);
    }
    return embeddings;
  }

  Future<void> deleteClipEmbeddings(List<int> fileIDs) async {
    if (fileIDs.isEmpty) return;
    final db = await asyncDB;
    await db.execute(
      'DELETE FROM $clipTable WHERE $fileIDColumn IN (${fileIDs.join(", ")})',
    );
  }

  Future<void> deleteClipIndexes() async {
    final db = await asyncDB;
    await db.execute('DELETE FROM $clipTable');
  }
}
