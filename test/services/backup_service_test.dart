import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mint_image/core/database/app_database.dart';
import 'package:mint_image/core/database/favorite_folder_dao.dart';
import 'package:mint_image/core/database/image_record_dao.dart';
import 'package:mint_image/core/models/favorite_folder.dart';
import 'package:mint_image/core/models/generation_request.dart';
import 'package:mint_image/core/models/image_layer.dart';
import 'package:mint_image/core/models/image_record.dart';
import 'package:mint_image/core/models/settings_model.dart';
import 'package:mint_image/core/services/backup_service.dart';
import 'package:mint_image/core/services/request_log_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  late Directory root;
  late PathProviderPlatform previousPathProvider;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mint_image_backup_test_');
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(root);
  });

  tearDown(() async {
    PathProviderPlatform.instance = previousPathProvider;
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  group('restore integrity', () {
    late AppDatabase db;
    late ImageRecordDao dao;
    late BackupService service;
    late SettingsModel settings;
    late File backup, live, source;
    late Directory docs;
    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      dao = ImageRecordDao(db);
      settings = SettingsModel.initial();
      service = BackupService(
        database: db,
        imageRecordDao: dao,
        favoriteFolderDao: FavoriteFolderDao(db),
        requestLogService: await RequestLogService.load(reset: true),
      );
      docs = Directory(p.join(root.path, 'documents'));
      live = File(p.join(docs.path, 'generated_images', 'id.png'));
      source = File(
        p.join(docs.path, 'restored_source_attachments', 'photo.png'),
      );
      await live.parent.create(recursive: true);
      await source.parent.create(recursive: true);
      await live.writeAsBytes([1]);
      await source.writeAsBytes([2]);
      final layers = <ImageLayer>[];
      for (final i in [0, 1]) {
        final f = await File(
          p.join(live.parent.path, 'layer$i.png'),
        ).writeAsBytes([10 + i]);
        layers.add(
          ImageLayer(
            id: 'L$i',
            name: 'Layer $i',
            kind: ImageLayerKind.raster,
            order: i,
            filePath: f.path,
            mimeType: 'image/png',
          ),
        );
      }
      final record =
          ImageRecord.pending(
            id: 'id',
            request: GenerationRequest.fromJson({
              'prompt': 'archive',
              'imagePaths': [source.path],
              'layerMode': 'raster',
            }),
            model: 'g',
            createdAt: DateTime.now(),
          ).copyWith(
            layers: layers,
            resultImagePath: live.path,
            status: ImageRecordStatus.done,
          );
      await dao.upsert(record);
      backup = (await service.createBackupArchive(settings: settings)).file;
      await dao.upsert(record.copyWith(prompt: 'live'));
      await live.writeAsBytes([7]);
      await source.writeAsBytes([8]);
    });

    Future<File> mutate(String path, dynamic Function(dynamic) change) async {
      final archive = ZipDecoder().decodeBytes(await backup.readAsBytes());
      final value = change(
        jsonDecode(utf8.decode(archive.findFile(path)!.readBytes()!)),
      );
      archive.addFile(ArchiveFile.string(path, jsonEncode(value)));
      return File(
        p.join(root.path, 'changed.zip'),
      ).writeAsBytes(ZipEncoder().encode(archive));
    }

    Future<void> rejected(File file) async {
      await expectLater(
        service.restoreFromArchive(file, currentSettings: settings),
        throwsA(isA<BackupException>()),
      );
      final r = (await dao.loadAll()).single;
      expect(r.prompt, 'live');
      expect(await File(r.resultImagePath!).readAsBytes(), [7]);
      expect(await File(r.sourceAttachmentPaths.single).readAsBytes(), [8]);
      expect(await File(r.layers.first.filePath).readAsBytes(), [10]);
      expect(
        docs.listSync().where((f) => f.path.contains('.restore_')),
        isEmpty,
      );
    }

    const records = 'database/image_records.json';
    for (final field in ['previewImagePath', 'layers', 'id', 'status']) {
      test('rejects corrupt $field before changing live data', () async {
        await rejected(
          await mutate(records, (items) {
            if (field == 'layers') {
              items[0]['layers'][0]['opacity'] = 'invalid';
            } else if (field == 'id') {
              items[0].remove(field);
            } else {
              items[0][field] = 42;
            }
            return items;
          }),
        );
      });
    }
    for (final path in [
      'settings.json',
      'database/favorite_folders.json',
      'database/favorite_folder_items.json',
      'manifest.json',
    ]) {
      test('rejects malformed $path before swap', () async {
        await rejected(
          await mutate(path, (json) {
            if (path == 'manifest.json') {
              json['recordFiles']['id']['sourceImages'] = [false];
            } else if (path == 'settings.json') {
              json['profiles'] = [];
            } else {
              json.add(null);
            }
            return json;
          }),
        );
      });
    }
    for (final (key, value) in [
      ('apiMode', 'bogus'),
      ('geminiThinkingLevel', 'unsupported'),
      ('includeSizeInPrompt', 1),
    ]) {
      test('invalid profile $key fails before changing live data', () async {
        await rejected(
          await mutate('settings.json', (json) {
            json['profiles'][0][key] = value;
            return json;
          }),
        );
      });
    }
    test(
      'strict restore cannot compact invalid entries in a positional layer list',
      () async {
        final file = await mutate(records, (items) {
          items[0]['layers'].insert(0, null);
          return items;
        });
        final archive = ZipDecoder().decodeBytes(await file.readAsBytes());
        final manifest = jsonDecode(
          utf8.decode(archive.findFile('manifest.json')!.readBytes()!),
        );
        manifest['recordFiles']['id'].remove('layerFiles');
        archive.addFile(
          ArchiveFile.string('manifest.json', jsonEncode(manifest)),
        );
        await rejected(await file.writeAsBytes(ZipEncoder().encode(archive)));
      },
    );
    test('missing archive entry preserves both live directories', () async {
      await rejected(
        await mutate('manifest.json', (json) {
          json['recordFiles']['id']['layerFiles']['L1'] =
              'files/generated_images/missing.png';
          return json;
        }),
      );
    });
    test(
      'failed extraction after staging preserves original records and files',
      () async {
        final archive = ZipDecoder().decodeBytes(await backup.readAsBytes());
        archive.addFile(
          ArchiveFile.bytes('files/generated_images/id_layers/layer_1.png', []),
        );
        await rejected(
          await File(
            p.join(root.path, 'bad.zip'),
          ).writeAsBytes(ZipEncoder().encode(archive)),
        );
      },
    );
    test(
      'database failure after swap rolls back files and transaction',
      () async {
        await db.customStatement(
          "CREATE TRIGGER fail BEFORE INSERT ON image_records_table BEGIN SELECT RAISE(ABORT,'injected'); END",
        );
        await rejected(backup);
        await db.customStatement('DROP TRIGGER fail');
        await service.restoreFromArchive(backup, currentSettings: settings);
        expect((await dao.loadAll()).single.prompt, 'archive');
      },
    );
    for (final legacy in [false, true]) {
      test(
        'layer IDs and positional legacy references stay aligned (legacy=$legacy)',
        () async {
          final file = legacy
              ? await mutate('manifest.json', (json) {
                  json['recordFiles']['id'].remove('layerFiles');
                  return json;
                })
              : await mutate(records, (items) {
                  items[0]['layers'] = (items[0]['layers'] as List).reversed
                      .toList();
                  return items;
                });
          await service.restoreFromArchive(file, currentSettings: settings);
          for (final layer in (await dao.loadAll()).single.layers) {
            expect(await File(layer.filePath).readAsBytes(), [
              layer.id == 'L0' ? 10 : 11,
            ]);
          }
        },
      );
    }
  });

  test('creates and restores a full backup archive', () async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);

    final imageDao = ImageRecordDao(database);
    final favoriteDao = FavoriteFolderDao(database);
    final requestLogs = await RequestLogService.load(reset: true);
    final service = BackupService(
      database: database,
      imageRecordDao: imageDao,
      favoriteFolderDao: favoriteDao,
      requestLogService: requestLogs,
    );

    final docs = Directory(p.join(root.path, 'documents'));
    final resultImage = File(
      p.join(docs.path, 'generated_images', 'record-1.png'),
    );
    await resultImage.parent.create(recursive: true);
    await resultImage.writeAsBytes([1, 2, 3], flush: true);
    final sourceImage = File(p.join(root.path, 'source.png'));
    await sourceImage.writeAsBytes([4, 5, 6], flush: true);
    final markup = File(p.join(root.path, 'markup.png'));
    await markup.writeAsBytes([7, 8, 9]);

    final plate = await File(
      p.join(root.path, 'plate.png'),
    ).writeAsBytes([10, 11]);
    final preview = await File(
      p.join(root.path, 'preview.png'),
    ).writeAsBytes([12, 13]);
    final record = ImageRecord(
      layerMode: 'raster',
      background: 'transparent',
      layerCount: 3,
      previewImagePath: preview.path,
      layers: [
        ImageLayer(
          id: 'plate',
          name: '底图',
          kind: ImageLayerKind.background,
          order: 0,
          filePath: plate.path,
          mimeType: 'image/png',
          visible: false,
          opacity: 0.3,
        ),
        ImageLayer(
          id: 'alias',
          name: '预览',
          kind: ImageLayerKind.composite,
          order: 1,
          filePath: preview.path,
          mimeType: 'image/png',
        ),
      ],
      id: 'record-1',
      prompt: 'city',
      apiProfileId: 'profile-1',
      sourceImagePath: sourceImage.path,
      sourceImagePaths: [sourceImage.path],
      resultImagePath: resultImage.path,
      resultImageUrl: null,
      resultB64: null,
      width: 1024,
      height: 1024,
      quality: ImageQuality.high.apiValue,
      outputFormat: ImageOutputFormat.png.apiValue,
      frameCount: 24,
      frameDurationMs: 80,
      complexity: 'low',
      svgOptions: const SvgOptions(
        model: 'svg-author',
        reasoningEffort: SvgReasoningEffort.high,
      ),
      markupPath: markup.path,
      model: 'gpt-image-2',
      status: ImageRecordStatus.done,
      errorMessage: null,
      rawApiResponseValue: 'raw',
      createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      durationMs: 1200,
      usedSingleImageFallback: false,
      isFavorite: true,
    );
    await imageDao.upsert(record);
    await favoriteDao.replaceSnapshot(
      FavoriteFolderSnapshot(
        folders: [
          FavoriteFolder(
            id: defaultFavoriteFolderId,
            title: defaultFavoriteFolderTitle,
            isDefault: true,
            createdAt: DateTime.fromMillisecondsSinceEpoch(0),
          ),
          FavoriteFolder(
            id: 'folder-1',
            title: '灵感',
            isDefault: false,
            createdAt: DateTime.utc(2026, 1, 3),
          ),
        ],
        memberships: [
          FavoriteFolderMembership(
            folderId: 'folder-1',
            recordId: 'record-1',
            createdAt: DateTime.utc(2026, 1, 4),
          ),
        ],
      ),
    );
    await requestLogs.logInfo('hello', 'world');

    final settings = SettingsModel.initial().copyWith(
      profiles: [
        SettingsModel.initial().activeProfile.copyWith(
          id: 'profile-1',
          apiKey: 'secret',
        ),
      ],
      activeProfileId: 'profile-1',
      webDavBackupConfig: const WebDavBackupConfig(
        baseUrl: 'https://example.com/dav',
        username: 'user',
        password: 'pass',
        remoteDirectory: 'MintImage/backups',
      ),
    );

    final backup = await service.createBackupArchive(settings: settings);
    expect(await backup.file.exists(), isTrue);

    await imageDao.replaceAll(const []);
    await favoriteDao.replaceSnapshot(
      const FavoriteFolderSnapshot(folders: [], memberships: []),
    );
    await requestLogs.clear();

    final restored = await service.restoreFromArchive(
      backup.file,
      currentSettings: SettingsModel.initial(),
    );

    final records = await imageDao.loadAll();
    expect(records, hasLength(1));
    expect(records.single.id, 'record-1');
    expect(records.single.background, 'transparent');
    expect(records.single.layerMode, 'raster');
    expect(records.single.layerCount, 3);
    expect(records.single.layers.first.filePath, isNot(plate.path));
    expect(records.single.layers.first.filePath, contains('record-1_layers'));
    expect(records.single.layers.first.opacity, 0.3);
    expect(records.single.layers.first.visible, isFalse);
    expect(await File(records.single.layers.first.filePath).readAsBytes(), [
      10,
      11,
    ]);
    expect(records.single.previewImagePath, isNot(preview.path));
    expect(
      records.single.layers.last.filePath,
      records.single.previewImagePath,
    );
    expect(await File(records.single.previewImagePath!).readAsBytes(), [
      12,
      13,
    ]);
    expect(records.single.frameCount, 24);
    expect(records.single.frameDurationMs, 80);
    expect(records.single.complexity, 'low');
    expect(records.single.svgOptions!.model, 'svg-author');
    expect(records.single.svgOptions!.reasoningEffort, SvgReasoningEffort.high);
    expect(records.single.markupPath, isNot(markup.path));
    expect(await File(records.single.markupPath!).readAsBytes(), [7, 8, 9]);
    expect(await File(records.single.resultImagePath!).readAsBytes(), [
      1,
      2,
      3,
    ]);
    expect(records.single.sourceImagePaths.single, isNot(sourceImage.path));
    expect(await File(records.single.sourceImagePaths.single).readAsBytes(), [
      4,
      5,
      6,
    ]);

    final favorites = await favoriteDao.loadSnapshot();
    expect(favorites.folders.map((folder) => folder.id), contains('folder-1'));
    expect(favorites.memberships, hasLength(1));
    expect(favorites.memberships.single.recordId, 'record-1');
    expect(requestLogs.entries.single.title, 'hello');
    expect(restored.settings.webDavBackupConfig?.password, 'pass');
    expect(await restored.safetyBackup.exists(), isTrue);
  });
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final Directory root;

  @override
  Future<String?> getApplicationDocumentsPath() async {
    return p.join(root.path, 'documents');
  }

  @override
  Future<String?> getApplicationSupportPath() async {
    return p.join(root.path, 'support');
  }

  @override
  Future<String?> getTemporaryPath() async {
    return p.join(root.path, 'temp');
  }
}
