import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mint_image/core/api/openai_client.dart';
import 'package:mint_image/core/services/layer_compositor_service.dart';
import 'package:mint_image/core/api/image_edit_api.dart';
import 'package:mint_image/core/api/image_generation_api.dart';
import 'package:mint_image/core/database/app_database.dart';
import 'package:mint_image/core/models/encoded_image_format.dart';
import 'package:mint_image/core/models/generation_request.dart';
import 'package:mint_image/core/models/generation_result.dart';
import 'package:mint_image/core/models/image_layer.dart';
import 'package:mint_image/core/models/image_record.dart';
import 'package:mint_image/core/models/settings_model.dart';
import 'package:mint_image/core/providers/app_providers.dart';
import 'package:mint_image/core/providers/generation_provider.dart';
import 'package:mint_image/core/providers/image_list_provider.dart';
import 'package:mint_image/core/services/image_storage_service.dart';
import 'package:mint_image/core/services/layer_export_service.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fixtures/generated_images.dart';

void main() {
  late Directory directory;
  late PathProviderPlatform previous;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mint-formats-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await directory.delete(recursive: true);
  });

  const storage = ImageStorageService();
  const exporter = LayerExportService();
  final bytes = img.encodePng(
    img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 2, 3, 4, 255),
  );
  final png = GenerationResult(b64Json: base64Encode(bytes), label: '图/层');
  ImageRecord recordFor(StoredImageResult result) =>
      ImageRecord.pending(
        id: 'test',
        request: GenerationRequest.fromJson({}),
        model: 'g',
        createdAt: DateTime(2026),
      ).copyWith(
        layerMode: result.layerMode.storageValue,
        layers: result.layers,
        resultImagePath: result.localPath,
        previewImagePath: result.previewImagePath,
      );

  test('raster storage preserves all layers and ZIP overrides', () async {
    final result = await storage.storeLayeredResults('raster', [
      png,
      png,
      png,
    ], layerMode: ImageLayerMode.raster);
    expect(result.layerMode, ImageLayerMode.raster);
    expect(result.layers, hasLength(3));
    expect(result.layers.first.kind, ImageLayerKind.background);
    expect(result.layers.last.filePath, endsWith('layer_02.png'));
    expect(result.layers.last.width, 2);
    expect(await File(result.layers.last.filePath).readAsBytes(), bytes);
    expect(
      img
          .decodePng(await File(result.localPath!).readAsBytes())!
          .getPixel(0, 0)
          .toList(),
      [2, 3, 4, 255],
    );
    final hidden = result.layers
        .map((l) => l.copyWith(visible: false))
        .toList();
    final archive = ZipDecoder().decodeBytes(
      await exporter.exportLayersZipBytes(
        recordFor(result),
        layerOverrides: hidden,
      ),
    );
    expect(archive.findFile('layers/01_图_层.png')!.readBytes(), bytes);
    expect(
      img
          .decodePng(archive.findFile('composite.png')!.readBytes()!)!
          .getPixel(0, 0)
          .a,
      0,
    );
    final manifest = jsonDecode(
      utf8.decode(archive.findFile('manifest.json')!.readBytes()!),
    );
    expect(manifest['layers'][0]['visible'], isFalse);
    expect(manifest['layers'][0]['filePath'], 'layers/01_图_层.png');
    expect(
      (await exporter.exportPsdBytes(recordFor(result))).take(4),
      ascii.encode('8BPS'),
    );
  });

  test(
    'SVG requests reject a bitmap-only preview before writing any layers',
    () async {
      await expectLater(
        storage.storeLayeredResults('missing', [
          png,
        ], layerMode: ImageLayerMode.svg),
        throwsA(
          isA<MissingImageDataException>().having(
            (e) => e.message,
            'message',
            contains('可编辑的 SVG'),
          ),
        ),
      );
      expect(directory.listSync(), isEmpty);
    },
  );

  test(
    'SVG and optional preview survive storage and ZIP accepts edited source',
    () async {
      final source =
          '<svg><image href="data:image/png;base64,${base64Encode(bytes)}"/><text>abc</text></svg>';
      final svg = GenerationResult(
        mimeType: 'image/svg+xml',
        b64Json: base64Encode(utf8.encode(source)),
      );
      for (final preview in [true, false]) {
        final stored = await storage.storeLayeredResults('doc-$preview', [
          if (preview) png,
          svg,
        ], layerMode: ImageLayerMode.svg);
        expect(await File(stored.localPath!).readAsString(), source);
        expect(stored.layers.last.kind, ImageLayerKind.svg);
        expect(stored.previewImagePath != null, preview);
        if (preview) {
          expect(await File(stored.previewImagePath!).readAsBytes(), bytes);
        }
        final edited = source.replaceFirst('abc', 'xyz');
        final record = recordFor(stored);
        final archive = ZipDecoder().decodeBytes(
          await exporter.exportLayersZipBytes(record, editedSvgSource: edited),
        );
        expect(
          utf8.decode(archive.findFile('layered.svg')!.readBytes()!),
          edited,
        );
        expect(archive.findFile('composite.png') != null, preview);
        expect(
          archive.files.any((f) => f.name.startsWith('layers/01_')),
          isTrue,
        );
        expect(
          (await exporter.exportPsdBytes(record)).take(4),
          ascii.encode('8BPS'),
        );
      }
    },
  );

  Future<ProviderContainer> controllerFixture({
    required ApiProfile profile,
    ImageEditApi? editApi,
    LayerCompositorService? compositor,
    List<ImageRecord> initial = const [],
  }) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        appDatabaseProvider.overrideWithValue(db),
        initialSettingsModelProvider.overrideWithValue(
          SettingsModel(profiles: [profile], activeProfileId: profile.id),
        ),
        initialImageRecordsProvider.overrideWithValue(initial),
        imageGenerationApiProvider.overrideWithValue(
          const ImageGenerationApi(),
        ),
        imageEditApiProvider.overrideWithValue(editApi ?? const ImageEditApi()),
        if (compositor != null)
          layerCompositorServiceProvider.overrideWithValue(compositor),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<ImageRecord> complete(
    ProviderContainer container,
    Future<void> Function() submit,
  ) async {
    final done = Completer<void>();
    final subscription = container.listen(generationProvider, (old, next) {
      if (old?.isGenerating == true && !next.isGenerating) done.complete();
    });
    try {
      await submit();
      await done.future.timeout(const Duration(seconds: 10));
      await container.read(imageListProvider.notifier).reload();
      return container.read(imageListProvider).first;
    } finally {
      subscription.close();
    }
  }

  final baseRequest = GenerationRequest.fromJson({
    'apiProfileId': 'g',
    'prompt': 'poster',
    'sizePreset': 'auto',
  });

  test('incompatible Gemini submission creates no pending record', () async {
    final container = await controllerFixture(
      profile: ApiProfile.fromJson({
        'id': 'g',
        'apiMode': 'gemini',
        'model': 'gemini-3-pro-image',
        'apiKey': 'k',
      }),
    );
    await expectLater(
      container
          .read(generationProvider.notifier)
          .submit(baseRequest.copyWith(layerMode: ImageLayerMode.raster)),
      throwsA(
        isA<ApiException>().having(
          (e) => e.message,
          'message',
          contains('gemini-nano-banana-3'),
        ),
      ),
    );
    expect(container.read(imageListProvider), isEmpty);
    expect(await container.read(imageRecordDaoProvider).loadAll(), isEmpty);
  });

  for (final message in ['local preflight failed', 'receive timeout']) {
    test('no HTTP status never triggers a second edit for $message', () async {
      final api = _RejectedEdit(message);
      final container = await controllerFixture(
        profile: ApiProfile.fromJson({'id': 'g', 'apiKey': 'key'}),
        editApi: api,
      );
      final record = await complete(
        container,
        () => container
            .read(generationProvider.notifier)
            .submit(baseRequest.copyWith(imagePaths: ['a.png', 'b.png'])),
      );
      expect(record.errorMessage, message);
      expect(api.calls, 1);
    });
  }

  for (final (mode, status, retries) in [
    ('gemini', 400, false),
    ('gemini', 500, false),
    ('images', 500, false),
    ('images', 408, false),
    ('images', 400, true),
    ('images', 422, true),
  ]) {
    test(
      'multi-image $mode HTTP $status retries with one reference only on input rejection',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var calls = 0;
        server.listen((http) async {
          calls++;
          await http.drain<void>();
          http.response.headers.contentType = ContentType.json;
          if (calls == 1) {
            http.response.statusCode = status;
            http.response.write(
              jsonEncode({
                'error': {'message': 'multiple images rejected'},
              }),
            );
          } else {
            http.response.write(
              jsonEncode({
                'data': [
                  {'b64_json': png.b64Json},
                ],
              }),
            );
          }
          await http.response.close();
        });
        final container = await controllerFixture(
          profile: ApiProfile.fromJson({
            'id': 'g',
            'apiMode': mode,
            'apiKey': 'k',
            'baseUrl': 'http://127.0.0.1:${server.port}',
          }),
        );
        final source = await File(
          '${directory.path}/input.png',
        ).writeAsBytes(bytes);
        final record = await complete(
          container,
          () => container
              .read(generationProvider.notifier)
              .submit(
                baseRequest.copyWith(imagePaths: [source.path, source.path]),
              ),
        );
        expect(calls, retries ? 2 : 1, reason: record.errorMessage);
        expect(
          record.status,
          retries ? ImageRecordStatus.done : ImageRecordStatus.error,
        );
        expect(record.usedSingleImageFallback, retries);
      },
    );
  }

  for (final svg in [false, true]) {
    test(
      svg
          ? 'preview-only Gemini result retains SVG retry mode'
          : 'two Responses results save the first as an ordinary image',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((http) async {
          await http.drain<void>();
          http.response.headers.contentType = ContentType.json;
          http.response.write(
            jsonEncode(
              svg
                  ? {
                      'candidates': [
                        {
                          'content': {
                            'parts': [
                              {
                                'inlineData': {
                                  'data': png.b64Json,
                                  'mimeType': 'image/png',
                                },
                              },
                            ],
                          },
                        },
                      ],
                    }
                  : {
                      'output': [
                        for (final data in [png.b64Json, animatedGifBase64])
                          {'type': 'image_generation_call', 'result': data},
                      ],
                    },
            ),
          );
          await http.response.close();
        });
        final container = await controllerFixture(
          profile: ApiProfile.fromJson({
            'id': 'g',
            'apiMode': svg ? 'gemini' : 'responses',
            'apiKey': 'k',
            'baseUrl': 'http://127.0.0.1:${server.port}',
          }),
        );
        final request = svg
            ? baseRequest.copyWith(
                layerMode: ImageLayerMode.svg,
                outputFormat: ImageOutputFormat.svg,
              )
            : baseRequest;
        final record = await complete(
          container,
          () => container.read(generationProvider.notifier).submit(request),
        );
        expect(record.layers, isEmpty);
        if (svg) {
          expect(record.status, ImageRecordStatus.error);
          expect(record.errorMessage, contains('可编辑的 SVG'));
          expect(record.layerMode, 'svg');
          expect(record.resultImagePath, isNull);
        } else {
          expect(
            record.status,
            ImageRecordStatus.done,
            reason: record.errorMessage,
          );
          expect(record.layerMode, 'none');
          expect(await File(record.resultImagePath!).readAsBytes(), bytes);
          expect(record.resultB64, png.b64Json);
        }
      },
    );
  }

  test(
    'late raster composite cannot overwrite a newer edit or strand an old PNG',
    () async {
      final red = GenerationResult(
        b64Json: base64Encode(
          img.encodePng(
            img.Image(width: 2, height: 1, numChannels: 4)
              ..setPixelRgba(0, 0, 200, 0, 0, 255),
          ),
        ),
      );
      final stored = await storage.storeLayeredResults('test', [
        png,
        red,
      ], layerMode: ImageLayerMode.raster);
      final original = recordFor(
        stored,
      ).copyWith(status: ImageRecordStatus.done);
      final delayed = _DelayedCompositor();
      final container = await controllerFixture(
        profile: ApiProfile.fromJson({'id': 'g'}),
        compositor: delayed,
        initial: [original],
      );
      final dao = container.read(imageRecordDaoProvider);
      await dao.upsert(original);
      final controller = container.read(generationProvider.notifier);
      final older = controller.updateRecordLayers(original.id, [
        original.layers.first,
        original.layers.last.copyWith(opacity: .5),
      ]);
      await delayed.started.future.timeout(const Duration(seconds: 5));
      final newest = [
        original.layers.first,
        original.layers.last.copyWith(visible: false),
      ];
      await controller.updateRecordLayers(original.id, newest);
      delayed.release.complete();
      await older;
      final saved = (await dao.loadAll()).single;
      expect(saved.resultImagePath, isNot(original.resultImagePath));
      expect(
        saved.resultImagePath,
        container.read(imageListProvider).single.resultImagePath,
      );
      expect(saved.layers.last.visible, isFalse);
      expect(
        img
            .decodePng(await File(saved.resultImagePath!).readAsBytes())!
            .getPixel(0, 0)
            .toList(),
        [2, 3, 4, 255],
      );
      expect(File(original.resultImagePath!).existsSync(), isFalse);
      expect(
        File(
          saved.resultImagePath!,
        ).parent.listSync().whereType<File>().map((f) => f.path),
        [saved.resultImagePath],
      );
      for (final layer in original.layers) {
        expect(File(layer.filePath).existsSync(), isTrue);
      }
    },
  );

  test(
    'controller persists all results and edits, restores retry options and never retries markup with one image',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <Map>[];
      server.listen((http) async {
        requests.add(jsonDecode(await utf8.decoder.bind(http).join()) as Map);
        if (requests.length > 2) {
          http.response.statusCode = 400;
          http.response.write('invalid request');
        } else {
          http.response.write(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      for (var i = 0; i < 3; i++)
                        {
                          'inlineData': {
                            'mimeType': 'image/png',
                            'data': png.b64Json,
                          },
                        },
                    ],
                  },
                },
              ],
            }),
          );
        }
        await http.response.close();
      });
      final profile = ApiProfile.fromJson({
        'id': 'g',
        'apiMode': 'gemini',
        'apiKey': 'key',
        'baseUrl': 'http://127.0.0.1:${server.port}',
      });
      final container = await controllerFixture(profile: profile);
      final controller = container.read(generationProvider.notifier);
      final request = GenerationRequest.fromJson({
        'apiProfileId': 'g',
        'prompt': 'portrait',
        'layerMode': 'raster',
        'layerCount': 3,
      });
      final record = await complete(
        container,
        () => controller.submit(request),
      );
      expect(
        record.status,
        ImageRecordStatus.done,
        reason: record.errorMessage,
      );
      expect(record.layers, hasLength(3));
      expect(record.resultB64, isNull);
      await controller.updateRecordLayers(record.id, [
        record.layers.first.copyWith(visible: false),
        ...record.layers.skip(1),
      ]);
      expect(
        (await container.read(imageRecordDaoProvider).loadAll())
            .single
            .layers
            .first
            .visible,
        isFalse,
      );
      await complete(container, () => controller.regenerateRecord(record));
      expect(requests.last, requests.first);
      final reference = record.layers.first.filePath;
      await complete(
        container,
        () => controller.submit(
          request.copyWith(
            imagePaths: [reference, reference],
            markupPath: reference,
          ),
        ),
      );
      expect(requests, hasLength(3));
      expect(
        container
            .read(imageListProvider)
            .where((r) => r.status == ImageRecordStatus.error),
        hasLength(1),
      );
    },
  );

  test(
    'app export renders a composite for SVG-only responses and applies text or color edits',
    () async {
      final stored = await storage.storeLayeredResults('vector', [
        GenerationResult(
          b64Json: base64Encode(utf8.encode(generatedSvg)),
          mimeType: 'image/svg+xml',
        ),
      ], layerMode: ImageLayerMode.svg);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final service = container.read(layerExportServiceProvider);
      final record = recordFor(stored);
      expect(
        img
            .decodePng(await service.exportCompositePngBytes(stored.layers))!
            .width,
        240,
      );
      final archive = ZipDecoder().decodeBytes(
        await service.exportLayersZipBytes(
          record,
          editedSvgSource: generatedSvg.replaceFirst('#00a080', '#ff0000'),
        ),
      );
      final composite = img.decodePng(
        archive.findFile('composite.png')!.readBytes()!,
      )!;
      expect((composite.width, composite.height), (240, 120));
      expect(composite.getPixel(0, 0).toList(), [255, 0, 0, 255]);
      expect(
        (await service.exportPsdBytes(record)).take(4),
        ascii.encode('8BPS'),
      );
    },
  );

  for (final format in ['gif', 'svg']) {
    final bytes = format == 'gif'
        ? base64Decode(animatedGifBase64)
        : utf8.encode(generatedSvg);
    test(
      'preserves $format bytes and detects format in Base64 and data URLs',
      () async {
        for (final dataUrl in [false, true]) {
          final stored = await const ImageStorageService().storeResult(
            'test-$dataUrl',
            GenerationResult(
              b64Json:
                  '${dataUrl ? 'data:image/$format;base64,' : ''}${base64Encode(bytes)}',
            ),
          );
          expect(stored.localPath, endsWith('.$format'));
          expect(stored.outputFormat, format);
          expect(await File(stored.localPath!).readAsBytes(), bytes);
        }
      },
    );
    test(
      'detects $format from extensionless URL with generic content type',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          request.response.headers.contentType = ContentType.binary;
          request.response.add(bytes);
          await request.response.close();
        });
        final stored = await const ImageStorageService().storeResult(
          'download',
          GenerationResult(
            imageUrl:
                'http://${server.address.host}:${server.port}/download?file=.png',
          ),
        );
        expect(stored.localPath, endsWith('.$format'));
        expect(await File(stored.localPath!).readAsBytes(), bytes);
      },
    );
  }

  test(
    'SVG detection rejects HTML errors, comments containing svg and invalid XML',
    () {
      for (final source in [
        '',
        '<html><svg/></html>',
        '<!-- <svg/> --><error/>',
        '<svg><broken></svg>',
      ]) {
        expect(encodedImageExtension(utf8.encode(source)), isNull);
      }
      expect(encodedImageExtension(utf8.encode(generatedSvg)), 'svg');
    },
  );
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root.path;
}

class _DelayedCompositor extends LayerCompositorService {
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<CompositePng> compositeRasterLayers(
    List<LayerCompositeInput> layers,
  ) async {
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    return super.compositeRasterLayers(layers);
  }
}

class _RejectedEdit extends ImageEditApi {
  _RejectedEdit(this.message);
  final String message;
  int calls = 0;
  @override
  Future<List<GenerationResult>> edit(
    GenerationRequest request,
    ApiProfile profile, {
    String? responseFormat,
    required int timeoutSeconds,
    CancelToken? cancelToken,
  }) async {
    calls++;
    throw ApiException(message);
  }
}
