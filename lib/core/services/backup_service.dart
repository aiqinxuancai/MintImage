import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';
import '../database/favorite_folder_dao.dart';
import '../database/image_record_dao.dart';
import '../models/favorite_folder.dart';
import '../models/generation_request.dart';
import '../models/image_layer.dart';
import '../models/image_record.dart';
import '../models/settings_model.dart';
import '../version/app_version.dart';
import 'request_log_service.dart';

const _backupFormat = 'mint_image_backup';
const _backupFormatVersion = 1;
const _manifestPath = 'manifest.json';
const _settingsPath = 'settings.json';
const _imageRecordsPath = 'database/image_records.json';
const _favoriteFoldersPath = 'database/favorite_folders.json';
const _favoriteFolderItemsPath = 'database/favorite_folder_items.json';
const _requestLogsPath = 'request_logs.jsonl';

class BackupArchiveResult {
  const BackupArchiveResult({
    required this.file,
    required this.fileName,
    required this.warnings,
  });

  final File file;
  final String fileName;
  final List<String> warnings;
}

class BackupRestoreResult {
  const BackupRestoreResult({
    required this.settings,
    required this.safetyBackup,
    required this.warnings,
  });

  final SettingsModel settings;
  final File safetyBackup;
  final List<String> warnings;
}

class BackupException implements Exception {
  const BackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

class BackupService {
  const BackupService({
    required AppDatabase database,
    required ImageRecordDao imageRecordDao,
    required FavoriteFolderDao favoriteFolderDao,
    required RequestLogService requestLogService,
  }) : _database = database,
       _imageRecordDao = imageRecordDao,
       _favoriteFolderDao = favoriteFolderDao,
       _requestLogService = requestLogService;

  final AppDatabase _database;
  final ImageRecordDao _imageRecordDao;
  final FavoriteFolderDao _favoriteFolderDao;
  final RequestLogService _requestLogService;

  Future<BackupArchiveResult> createBackupArchive({
    required SettingsModel settings,
  }) async {
    final records = await _imageRecordDao.loadAll();
    final favorites = await _favoriteFolderDao.loadSnapshot();
    final archive = Archive();
    final warnings = <String>[];
    final recordFiles = <String, Map<String, dynamic>>{};

    void addString(String name, String content) {
      archive.addFile(ArchiveFile.string(name, content));
    }

    Future<String?> addFileIfExists({
      required File source,
      required String archivePath,
      required String warningLabel,
    }) async {
      if (!await source.exists()) {
        warnings.add('$warningLabel 文件不存在：${source.path}');
        return null;
      }

      final bytes = await source.readAsBytes();
      archive.addFile(ArchiveFile.bytes(archivePath, bytes));
      return archivePath;
    }

    for (final record in records) {
      final fileRef = <String, dynamic>{};
      if (record.markupPath != null) {
        final added = await addFileIfExists(
          source: File(record.markupPath!),
          archivePath:
              'files/source_attachments/${_safeFileStem(record.id)}/markup.png',
          warningLabel: '标注图 ${record.id}',
        );
        if (added != null) fileRef['markup'] = added;
      }
      final resultPath = record.resultImagePath;
      if (resultPath != null && resultPath.isNotEmpty) {
        final source = File(resultPath);
        final archivePath =
            'files/generated_images/'
            '${_safeFileStem(record.id)}${_extensionOrDefault(resultPath)}';
        final added = await addFileIfExists(
          source: source,
          archivePath: archivePath,
          warningLabel: '生成结果 ${record.id}',
        );
        if (added != null) {
          fileRef['resultImage'] = added;
        }
      }

      final safeId = _safeFileStem(record.id);
      final preview = record.previewImagePath;
      if (preview != null && preview.isNotEmpty) {
        fileRef['previewImage'] = await addFileIfExists(
          source: File(preview),
          archivePath: 'files/generated_images/${safeId}_preview.png',
          warningLabel: '预览图 ${record.id}',
        );
      }
      if (record.layers.isNotEmpty) {
        final refs = <String?>[];
        for (final (index, layer) in record.layers.indexed) {
          // Document and preview layers alias files already in the archive.
          refs.add(
            layer.filePath == resultPath
                ? fileRef['resultImage']
                : layer.filePath == preview
                ? fileRef['previewImage']
                : await addFileIfExists(
                    source: File(layer.filePath),
                    archivePath:
                        'files/generated_images/${safeId}_layers/layer_$index${_extensionOrDefault(layer.filePath)}',
                    warningLabel: '图层 ${record.id} #${index + 1}',
                  ),
          );
        }
        fileRef['layers'] = refs;
        fileRef['layerFiles'] = {
          for (final (index, layer) in record.layers.indexed)
            layer.id: refs[index],
        };
      }

      final sourceArchivePaths = <String>[];
      final attachmentPaths = record.sourceAttachmentPaths;
      for (var index = 0; index < attachmentPaths.length; index++) {
        final sourcePath = attachmentPaths[index];
        if (sourcePath.isEmpty) {
          continue;
        }
        final source = File(sourcePath);
        final archivePath =
            'files/source_attachments/${_safeFileStem(record.id)}/'
            '$index${_extensionOrDefault(sourcePath)}';
        final added = await addFileIfExists(
          source: source,
          archivePath: archivePath,
          warningLabel: '源附件 ${record.id} #${index + 1}',
        );
        if (added != null) {
          sourceArchivePaths.add(added);
        }
      }
      if (sourceArchivePaths.isNotEmpty) {
        fileRef['sourceImages'] = sourceArchivePaths;
      }
      if (fileRef.isNotEmpty) {
        recordFiles[record.id] = fileRef;
      }
    }

    final manifest = {
      'format': _backupFormat,
      'formatVersion': _backupFormatVersion,
      'appVersion': AppVersion.current,
      'createdAt': DateTime.now().toIso8601String(),
      'databaseSchemaVersion': _database.schemaVersion,
      'recordCount': records.length,
      'favoriteFolderCount': favorites.folders.length,
      'favoriteMembershipCount': favorites.memberships.length,
      'recordFiles': recordFiles,
      'warnings': warnings,
    };

    addString(_manifestPath, _prettyJson(manifest));
    addString(_settingsPath, _prettyJson(settings.toJson()));
    addString(
      _imageRecordsPath,
      _prettyJson(records.map(_imageRecordToJson).toList()),
    );
    addString(
      _favoriteFoldersPath,
      _prettyJson(favorites.folders.map(_favoriteFolderToJson).toList()),
    );
    addString(
      _favoriteFolderItemsPath,
      _prettyJson(
        favorites.memberships.map(_favoriteFolderMembershipToJson).toList(),
      ),
    );

    final requestLogFile = File(_requestLogService.filePath);
    if (await requestLogFile.exists()) {
      archive.addFile(
        ArchiveFile.bytes(_requestLogsPath, await requestLogFile.readAsBytes()),
      );
    }

    final bytes = ZipEncoder().encode(archive);

    final tempDirectory = await getTemporaryDirectory();
    final backupDirectory = Directory(
      p.join(tempDirectory.path, 'mint_image_backups'),
    );
    await backupDirectory.create(recursive: true);
    final fileName =
        'mint_image_backup_${_timestampForFileName(DateTime.now())}'
        '_${DateTime.now().microsecondsSinceEpoch}.mintbackup';
    final file = File(p.join(backupDirectory.path, fileName));
    await file.writeAsBytes(bytes, flush: true);

    return BackupArchiveResult(
      file: file,
      fileName: fileName,
      warnings: List.unmodifiable(warnings),
    );
  }

  Future<BackupRestoreResult> restoreFromArchive(
    File archiveFile, {
    required SettingsModel currentSettings,
  }) async {
    if (!await archiveFile.exists()) {
      throw const BackupException('备份文件不存在。');
    }

    try {
      return await _restore(archiveFile, currentSettings);
    } on BackupException {
      rethrow;
    } catch (error) {
      if (error is TypeError ||
          error is FormatException ||
          error is StateError) {
        throw const BackupException('备份数据缺失或格式无效。');
      }
      throw BackupException('备份恢复失败，$error');
    }
  }

  Future<BackupRestoreResult> _restore(
    File file,
    SettingsModel currentSettings,
  ) async {
    final archive = ZipDecoder().decodeBytes(
      await file.readAsBytes(),
      verify: true,
    );
    T readJson<T>(String path) {
      final bytes = archive.findFile(path)?.readBytes();
      if (bytes == null) throw BackupException('备份缺少 $path。');
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! T) throw BackupException('$path 格式无效。');
      return decoded;
    }

    final manifest = readJson<_Json>(_manifestPath);
    if (manifest['format'] != _backupFormat ||
        manifest['formatVersion'] != _backupFormatVersion) {
      throw const BackupException('备份类型或版本不支持。');
    }
    final warnings = List<String>.from(manifest['warnings'] as List);
    final settings = _restoreSettings(readJson<_Json>(_settingsPath));
    final refs = Map<String, _Json>.from(manifest['recordFiles'] as Map);
    final records = readJson<List>(
      _imageRecordsPath,
    ).cast<_Json>().map(_imageRecordFromJson).toList();
    final folders = readJson<List>(
      _favoriteFoldersPath,
    ).cast<_Json>().map(_favoriteFolderFromJson).toList();
    final memberships = readJson<List>(
      _favoriteFolderItemsPath,
    ).cast<_Json>().map(_favoriteFolderMembershipFromJson).toList();
    final ids = records.map((r) => r.id).toSet();
    final folderIds = folders.map((f) => f.id).toSet();
    if ([
          'recordCount',
          'favoriteFolderCount',
          'favoriteMembershipCount',
        ].any((k) => manifest[k] is! int) ||
        manifest['recordCount'] != records.length ||
        manifest['favoriteFolderCount'] != folders.length ||
        manifest['favoriteMembershipCount'] != memberships.length ||
        ids.length != records.length ||
        folderIds.length != folders.length ||
        !ids.containsAll(refs.keys) ||
        memberships.any(
          (m) => !ids.contains(m.recordId) || !folderIds.contains(m.folderId),
        ) ||
        memberships.map((m) => (m.folderId, m.recordId)).toSet().length !=
            memberships.length) {
      throw const BackupException('备份记录数量、标识或收藏关联无效。');
    }
    final docs = await getApplicationDocumentsDirectory();
    final generated = _RestoreTarget.directory(
      p.join(docs.path, 'generated_images'),
    );
    final sources = _RestoreTarget.directory(
      p.join(docs.path, 'restored_source_attachments'),
    );
    final logs = _RestoreTarget.file(_requestLogService.filePath);
    final targets = [generated, sources, logs];
    final plan = _RestorePlan(archive, generated, sources);
    final restored = [
      for (final record in records)
        plan.resolve(record, refs[record.id] ?? const {}),
    ];
    final logBytes =
        archive.findFile(_requestLogsPath)?.readBytes() ?? Uint8List(0);
    utf8.decode(logBytes);

    final safety = await createBackupArchive(settings: currentSettings);
    try {
      for (final target in targets) {
        await target.prepare();
      }
      await plan.extract();
      await File(logs.stage.path).writeAsBytes(logBytes, flush: true);
      for (final target in targets) {
        await target.install();
      }
      await _database.transaction(() async {
        await _favoriteFolderDao.replaceSnapshot(
          const FavoriteFolderSnapshot(folders: [], memberships: []),
        );
        await _imageRecordDao.replaceAll(restored);
        await _favoriteFolderDao.replaceSnapshot(
          FavoriteFolderSnapshot(folders: folders, memberships: memberships),
        );
      });
    } catch (error) {
      final failures = <String>[];
      for (final target in targets.reversed) {
        try {
          await target.rollback();
        } on FileSystemException catch (e) {
          failures.add(e.toString());
        }
      }
      if (failures.isNotEmpty) {
        throw BackupException(
          '恢复失败，请保留 .restore_prev 和安全备份 ${safety.file.path}。$failures',
        );
      }
      rethrow;
    }
    // Once the transaction commits the new files belong to the new records.
    for (final target in targets) {
      try {
        if (target.moved) await target.previous.delete(recursive: true);
      } on FileSystemException catch (error) {
        warnings.add('无法清理旧文件，$error');
      }
    }
    try {
      await _requestLogService.reload();
    } catch (error) {
      warnings.add('无法刷新请求日志，$error');
    }
    return BackupRestoreResult(
      settings: settings,
      safetyBackup: safety.file,
      warnings: List.unmodifiable(warnings),
    );
  }
}

typedef _Json = Map<String, dynamic>;

class _RestoreTarget {
  _RestoreTarget.directory(String path)
    : live = Directory(path),
      stage = Directory('$path.restore_staging'),
      previous = Directory('$path.restore_prev');
  _RestoreTarget.file(String path)
    : live = File(path),
      stage = File('$path.restore_staging'),
      previous = File('$path.restore_prev');

  final FileSystemEntity live, stage, previous;
  bool prepared = false, moved = false, installed = false;

  Future<void> prepare() async {
    for (final path in [stage.path, previous.path]) {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw BackupException('发现未完成的恢复文件，请先检查 $path。');
      }
    }
    if (stage is Directory) {
      await Directory(stage.path).create(recursive: true);
    } else {
      await File(stage.path).create(exclusive: true);
    }
    prepared = true;
  }

  Future<void> install() async {
    if (await live.exists()) {
      await live.rename(previous.path);
      moved = true;
    }
    await stage.rename(live.path);
    installed = true;
  }

  Future<void> rollback() async {
    try {
      if (installed) await live.rename(stage.path);
      if (moved) await previous.rename(live.path);
    } finally {
      if (prepared && await stage.exists()) await stage.delete(recursive: true);
    }
  }
}

class _RestorePlan {
  _RestorePlan(this.archive, this.generated, this.sources);
  final Archive archive;
  final _RestoreTarget generated, sources;
  final _entries = <String, ArchiveFile>{};

  String _resolveFile(String ref, _RestoreTarget target, [String? folder]) {
    final entry = archive.findFile(ref);
    final name = p.posix.basename(ref);
    if (entry == null ||
        !entry.isFile ||
        entry.isSymbolicLink ||
        !RegExp(r'^[a-zA-Z0-9_-]+\.[a-zA-Z0-9]+$').hasMatch(name) ||
        !ref.startsWith(
          target == sources
              ? 'files/source_attachments/'
              : 'files/generated_images/',
        )) {
      throw BackupException('备份文件引用无效或缺失，$ref。');
    }
    final relative = folder == null ? name : p.join(folder, name);
    final staged = p.join(target.stage.path, relative);
    if (_entries.containsKey(staged)) throw BackupException('备份文件重名，$name。');
    _entries[staged] = entry;
    return p.join(target.live.path, relative);
  }

  ImageRecord resolve(ImageRecord record, _Json refs) {
    final id = _safeFileStem(record.id);
    String? resolveOptional(
      String key,
      String? original,
      _RestoreTarget target,
    ) {
      final ref = refs[key] as String?;
      if (ref == null && (original == null || original.isEmpty)) return null;
      if (ref == null || original == null || original.isEmpty) {
        throw BackupException('缺少或无效的文件引用 ${record.id} $key。');
      }
      return _resolveFile(ref, target, target == sources ? id : null);
    }

    final result = resolveOptional(
      'resultImage',
      record.resultImagePath,
      generated,
    );
    final preview = resolveOptional(
      'previewImage',
      record.previewImagePath,
      generated,
    );
    final markup = resolveOptional('markup', record.markupPath, sources);
    final sourceRefs = refs.containsKey('sourceImages')
        ? refs['sourceImages'] as List
        : const [];
    if (sourceRefs.length != record.sourceAttachmentPaths.length) {
      throw const BackupException('备份源附件数量不匹配。');
    }
    final paths = [
      for (final ref in sourceRefs) _resolveFile(ref as String, sources, id),
    ];
    final byId = refs.containsKey('layerFiles')
        ? refs['layerFiles'] as _Json
        : null;
    final legacy = refs.containsKey('layers')
        ? List<String>.from(refs['layers'] as List)
        : null;
    if ((byId?.length ?? legacy?.length ?? 0) != record.layers.length ||
        (byId != null &&
            legacy != null &&
            !legacy.toSet().containsAll(byId.values.cast<String>())) ||
        legacy != null && legacy.length != record.layers.length) {
      throw const BackupException('图层文件数量不匹配。');
    }
    final layers = <ImageLayer>[];
    for (final (index, layer) in record.layers.indexed) {
      final ref = byId == null ? legacy![index] : byId[layer.id] as String;
      final path = ref == refs['resultImage']
          ? result
          : ref == refs['previewImage']
          ? preview
          : _resolveFile(ref, generated, '${id}_layers');
      layers.add(layer.copyWith(filePath: path!));
    }
    return record.copyWith(
      layers: layers,
      resultImagePath: result,
      clearResultImagePath: result == null,
      previewImagePath: preview,
      clearPreviewImagePath: preview == null,
      markupPath: markup,
      clearMarkupPath: markup == null,
      sourceImagePaths: paths,
      sourceImagePath: paths.firstOrNull,
      clearSourceImagePath: paths.isEmpty,
    );
  }

  Future<void> extract() async {
    for (final entry in _entries.entries) {
      final bytes = entry.value.readBytes();
      if (bytes == null || bytes.isEmpty || bytes.length != entry.value.size) {
        throw BackupException('无法提取 ${entry.value.name}。');
      }
      final file = File(entry.key);
      await file.parent.create(recursive: true);
      await file.create(exclusive: true);
      await file.writeAsBytes(bytes, flush: true);
    }
  }
}

String _id(Object? value) {
  if (value is! String || value.trim().isEmpty) {
    throw const BackupException('备份标识无效。');
  }
  return value;
}

void _validateSvgOptions(Object? value) {
  if (value == null) return;
  final options = value as _Json;
  _id(options['model']);
  if (options.containsKey('reasoning') &&
      SvgReasoningEffort.fromApiValue(
            (options['reasoning'] as _Json)['effort'] as String,
          ) ==
          null) {
    throw const BackupException('SVG 推理设置无效。');
  }
}

SettingsModel _restoreSettings(_Json json) {
  final enumValues = {
    'apiMode': ImageGenerationApiMode.values.map((v) => v.storageValue),
    'protocol': PromptOptimizationProtocol.values.map((v) => v.storageValue),
    'reasoningEffort': ResponsesReasoningEffort.values.map((v) => v.value),
    'geminiThinkingLevel': GeminiThinkingLevel.values.map((v) => v.value),
  };
  for (final key in ['profiles', 'promptOptimizationProfiles']) {
    if (key != 'profiles' && !json.containsKey(key)) continue;
    final ids = <String>{};
    for (final profile in (json[key] as List).cast<_Json>()) {
      if (!ids.add(_id(profile['id'])) ||
          [
            'name',
            'baseUrl',
            'apiKey',
            'model',
          ].any((k) => profile[k] is! String) ||
          [
            'useStreaming',
            'includeSizeInPrompt',
          ].any((k) => profile.containsKey(k) && profile[k] is! bool) ||
          enumValues.entries.any(
            (e) =>
                profile.containsKey(e.key) && !e.value.contains(profile[e.key]),
          )) {
        throw const BackupException('备份 API 配置无效。');
      }
    }
    final active =
        json[key == 'profiles'
            ? 'activeProfileId'
            : 'activePromptOptimizationProfileId'];
    if ((key == 'profiles' || active != null) && !ids.contains(active)) {
      throw const BackupException('备份当前配置无效。');
    }
  }
  _validateSvgOptions(json['lastSvgOptions']);
  final dav = json['webDavBackupConfig'];
  if (dav != null &&
      (dav is! _Json ||
          [
            'baseUrl',
            'username',
            'password',
            'remoteDirectory',
          ].any((k) => dav[k] is! String))) {
    throw const BackupException('WebDAV 设置无效。');
  }
  final settings = SettingsModel.fromJson(json);
  final normalized = settings.toJson();
  for (final key in normalized.keys) {
    if (json.containsKey(key) &&
        key != 'profiles' &&
        key != 'promptOptimizationProfiles' &&
        key != 'webDavBackupConfig' &&
        key != 'lastSvgOptions' &&
        json[key] != normalized[key]) {
      throw BackupException('备份设置无效，$key。');
    }
  }
  return settings;
}

Map<String, dynamic> _imageRecordToJson(ImageRecord record) {
  return {
    'id': record.id,
    'prompt': record.prompt,
    'apiProfileId': record.apiProfileId,
    'sourceImagePath': record.sourceImagePath,
    'sourceImagePaths': record.sourceImagePaths,
    'resultImagePath': record.resultImagePath,
    'resultImageUrl': record.resultImageUrl,
    'resultB64': record.resultB64,
    'width': record.width,
    'height': record.height,
    'quality': record.quality,
    'outputFormat': record.outputFormat,
    'frameCount': record.frameCount,
    'frameDurationMs': record.frameDurationMs,
    'complexity': record.complexity,
    'svgOptions': record.svgOptions?.toJson(),
    'markupPath': record.markupPath,
    'background': record.background,
    'layerMode': record.layerMode,
    'layerCount': record.layerCount,
    'layers': record.layers.map((layer) => layer.toJson()).toList(),
    'previewImagePath': record.previewImagePath,
    'model': record.model,
    'status': record.status.storageValue,
    'errorMessage': record.errorMessage,
    'rawApiResponseValue': record.rawApiResponseValue,
    'createdAt': record.createdAt.toIso8601String(),
    'durationMs': record.durationMs,
    'usedSingleImageFallback': record.usedSingleImageFallback,
    'isFavorite': record.isFavorite,
  };
}

ImageRecord _imageRecordFromJson(Map<String, dynamic> json) {
  final mode = json.containsKey('layerMode')
      ? json['layerMode'] as String
      : 'none';
  final background = json.containsKey('background')
      ? json['background'] as String
      : 'auto';
  final count = json['layerCount'] as int?;
  if (!ImageLayerMode.values.any((v) => v.storageValue == mode) ||
      !ImageBackground.values.any((v) => v.apiValue == background) ||
      !ImageRecordStatus.values.any((v) => v.storageValue == json['status']) ||
      !ImageQuality.values.any((v) => v.apiValue == json['quality']) ||
      !ImageOutputFormat.values.any(
        (v) => v.apiValue == json['outputFormat'],
      ) ||
      (json['complexity'] != null &&
          !ImageComplexity.values.any(
            (v) => v.apiValue == json['complexity'],
          )) ||
      (json['width'] as int) < 0 ||
      (json['height'] as int) < 0 ||
      (count != null && (mode != 'raster' || count < 3 || count > 6))) {
    throw const BackupException('图片状态或分层参数无效。');
  }
  _validateSvgOptions(json['svgOptions']);
  return ImageRecord(
    id: _id(json['id']),
    prompt: json['prompt'] as String,
    apiProfileId: json['apiProfileId'] as String,
    sourceImagePath: json['sourceImagePath'] as String?,
    sourceImagePaths: List<String>.from(json['sourceImagePaths'] as List),
    resultImagePath: json['resultImagePath'] as String?,
    resultImageUrl: json['resultImageUrl'] as String?,
    resultB64: json['resultB64'] as String?,
    width: json['width'] as int,
    height: json['height'] as int,
    quality: json['quality'] as String,
    outputFormat: json['outputFormat'] as String,
    frameCount: json['frameCount'] as int? ?? 9,
    frameDurationMs: json['frameDurationMs'] as int? ?? 200,
    complexity: json['complexity'] as String?,
    svgOptions: SvgOptions.fromJson(json['svgOptions']),
    markupPath: json['markupPath'] as String?,
    background: background,
    layerMode: mode,
    layerCount: count,
    layers: decodeImageLayersStrict(
      json.containsKey('layers') ? json['layers'] : const [],
    ),
    previewImagePath: json['previewImagePath'] as String?,
    model: json['model'] as String,
    status: ImageRecordStatus.fromStorageValue(json['status'] as String),
    errorMessage: json['errorMessage'] as String?,
    rawApiResponseValue: json['rawApiResponseValue'] as String?,
    createdAt: DateTime.parse(json['createdAt'] as String),
    durationMs: json['durationMs'] as int?,
    usedSingleImageFallback: json['usedSingleImageFallback'] as bool,
    isFavorite: json['isFavorite'] as bool,
  );
}

Map<String, dynamic> _favoriteFolderToJson(FavoriteFolder folder) {
  return {
    'id': folder.id,
    'title': folder.title,
    'isDefault': folder.isDefault,
    'createdAt': folder.createdAt.toIso8601String(),
  };
}

FavoriteFolder _favoriteFolderFromJson(Map<String, dynamic> json) {
  return FavoriteFolder(
    id: _id(json['id']),
    title: _id(json['title']),
    isDefault: json['isDefault'] as bool,
    createdAt: DateTime.parse(json['createdAt'] as String),
  );
}

Map<String, dynamic> _favoriteFolderMembershipToJson(
  FavoriteFolderMembership membership,
) {
  return {
    'folderId': membership.folderId,
    'recordId': membership.recordId,
    'createdAt': membership.createdAt.toIso8601String(),
  };
}

FavoriteFolderMembership _favoriteFolderMembershipFromJson(
  Map<String, dynamic> json,
) {
  return FavoriteFolderMembership(
    folderId: _id(json['folderId']),
    recordId: _id(json['recordId']),
    createdAt: DateTime.parse(json['createdAt'] as String),
  );
}

String _prettyJson(Object? value) {
  return const JsonEncoder.withIndent('  ').convert(value);
}

String _extensionOrDefault(String filePath) {
  final extension = p.extension(filePath);
  return extension.isEmpty ? '.png' : extension;
}

String _safeFileStem(String value) {
  return value.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
}

String _timestampForFileName(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}${two(value.month)}${two(value.day)}_'
      '${two(value.hour)}${two(value.minute)}${two(value.second)}';
}
