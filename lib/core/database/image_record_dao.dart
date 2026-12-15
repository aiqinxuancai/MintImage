import 'dart:convert';

import 'package:drift/drift.dart';

import '../models/generation_request.dart';
import '../models/image_layer.dart';
import '../models/image_record.dart';
import 'app_database.dart';

class ImageRecordDao {
  const ImageRecordDao(this.database);

  final AppDatabase database;

  Future<List<ImageRecord>> loadAll() async {
    final query = database.select(database.imageRecordsTable)
      ..orderBy([(table) => OrderingTerm.desc(table.createdAt)]);

    final rows = await query.get();
    return rows.map(_toModel).toList();
  }

  Future<void> upsert(ImageRecord record) async {
    await database
        .into(database.imageRecordsTable)
        .insertOnConflictUpdate(_toCompanion(record));
  }

  Future<void> upsertAll(List<ImageRecord> records) async {
    if (records.isEmpty) {
      return;
    }

    await database.batch((batch) {
      batch.insertAllOnConflictUpdate(
        database.imageRecordsTable,
        records.map(_toCompanion).toList(),
      );
    });
  }

  Future<void> deleteById(String id) async {
    await (database.delete(
      database.imageRecordsTable,
    )..where((table) => table.id.equals(id))).go();
  }

  Future<void> clearAll() async {
    await database.delete(database.imageRecordsTable).go();
  }

  Future<void> replaceAll(List<ImageRecord> records) async {
    await database.delete(database.imageRecordsTable).go();
    if (records.isEmpty) {
      return;
    }

    await database.batch((batch) {
      batch.insertAll(
        database.imageRecordsTable,
        records.map(_toCompanion).toList(),
      );
    });
  }

  ImageRecord _toModel(ImageRecordsTableData row) {
    return ImageRecord(
      id: row.id,
      prompt: row.prompt,
      apiProfileId: row.apiProfileId,
      sourceImagePath: row.sourceImagePath,
      sourceImagePaths: _decodeSourceImagePaths(row.sourceImagePaths),
      resultImagePath: row.resultImagePath,
      resultImageUrl: row.resultImageUrl,
      resultB64: row.resultB64,
      width: row.width,
      height: row.height,
      quality: row.quality,
      outputFormat: row.outputFormat,
      frameCount: row.frameCount,
      frameDurationMs: row.frameDurationMs,
      complexity: row.complexity,
      svgOptions: SvgOptions.fromJson(
        row.svgOptions == null ? null : jsonDecode(row.svgOptions!),
      ),
      markupPath: row.markupPath,
      background: row.background ?? 'auto',
      layerMode: row.layerMode ?? 'none',
      layerCount: row.layerCount,
      layers: decodeImageLayers(row.layersJson),
      previewImagePath: row.previewImagePath,
      model: row.model,
      status: ImageRecordStatus.fromStorageValue(row.status),
      errorMessage: row.errorMessage,
      rawApiResponseValue: row.rawApiResponseValue,
      createdAt: row.createdAt,
      durationMs: row.durationMs,
      usedSingleImageFallback: row.usedSingleImageFallback,
      isFavorite: row.isFavorite,
    );
  }

  ImageRecordsTableCompanion _toCompanion(ImageRecord record) {
    return ImageRecordsTableCompanion(
      id: Value(record.id),
      prompt: Value(record.prompt),
      apiProfileId: Value(record.apiProfileId),
      sourceImagePath: Value(record.sourceImagePath),
      sourceImagePaths: Value(_encodeSourceImagePaths(record.sourceImagePaths)),
      resultImagePath: Value(record.resultImagePath),
      resultImageUrl: Value(record.resultImageUrl),
      resultB64: Value(record.resultB64),
      width: Value(record.width),
      height: Value(record.height),
      quality: Value(record.quality),
      outputFormat: Value(record.outputFormat),
      frameCount: Value(record.frameCount),
      frameDurationMs: Value(record.frameDurationMs),
      complexity: Value(record.complexity),
      svgOptions: Value(
        record.svgOptions == null
            ? null
            : jsonEncode(record.svgOptions!.toJson()),
      ),
      markupPath: Value(record.markupPath),
      background: Value(record.background),
      layerMode: Value(record.layerMode),
      layerCount: Value(record.layerCount),
      layersJson: Value(
        record.layers.isEmpty ? null : encodeImageLayers(record.layers),
      ),
      previewImagePath: Value(record.previewImagePath),
      model: Value(record.model),
      status: Value(record.status.storageValue),
      errorMessage: Value(record.errorMessage),
      rawApiResponseValue: Value(record.rawApiResponseValue),
      createdAt: Value(record.createdAt),
      durationMs: Value(record.durationMs),
      usedSingleImageFallback: Value(record.usedSingleImageFallback),
      isFavorite: Value(record.isFavorite),
    );
  }

  List<String> _decodeSourceImagePaths(String? value) {
    if (value == null || value.isEmpty) {
      return const [];
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(value);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) {
      return const [];
    }

    return decoded.whereType<String>().toList(growable: false);
  }

  String? _encodeSourceImagePaths(List<String> paths) {
    if (paths.isEmpty) {
      return null;
    }

    return jsonEncode(paths);
  }
}
