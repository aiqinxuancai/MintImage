import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mint_image/core/api/openai_client.dart';
import 'package:mint_image/core/database/image_record_dao.dart';
import 'package:mint_image/core/models/generation_request.dart';
import 'package:mint_image/core/providers/generation_provider.dart';
import 'package:mint_image/core/providers/settings_provider.dart';
import 'package:mint_image/core/providers/update_check_provider.dart';
import 'package:mint_image/core/services/update_check_service.dart';
import 'package:mint_image/features/home/home_page.dart';
import 'package:mint_image/core/models/image_layer.dart';
import 'package:mint_image/core/models/image_record.dart';
import 'package:mint_image/shared/widgets/checkerboard_background.dart';
import 'package:mint_image/core/models/settings_model.dart';
import 'package:mint_image/core/providers/app_providers.dart';
import 'package:mint_image/features/image_list/image_cell.dart';
import 'package:mint_image/features/image_list/image_preview_page.dart';
import 'package:mint_image/shared/widgets/record_svg_image.dart';
import 'package:photo_view/photo_view_gallery.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final retry in [true, false]) {
    testWidgets(
      'layered ${retry ? 'retry' : 'regeneration'} reports missing compatible profile',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final record = _record.copyWith(
          layerMode: 'raster',
          status: retry ? ImageRecordStatus.error : ImageRecordStatus.done,
        );
        final requests = <GenerationRequest>[];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(
                await SharedPreferences.getInstance(),
              ),
              initialSettingsModelProvider.overrideWithValue(_settings),
              initialImageRecordsProvider.overrideWithValue([record]),
              imageRecordDaoProvider.overrideWithValue(_Dao()),
              updateCheckServiceProvider.overrideWithValue(_NoUpdate()),
              generationProvider.overrideWith(
                (ref) => _CaptureGeneration(ref, requests),
              ),
            ],
            child: const MaterialApp(home: HomePage()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.longPress(find.byType(ImageCell));
        await tester.pumpAndSettle();
        await tester.tap(find.text(retry ? '重试本次请求' : '再生成一张'));
        await tester.pumpAndSettle();
        expect(requests, isEmpty);
        expect(find.textContaining('支持分层的 Gemini 配置'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  test(
    'retry prefers the original compatible profile, then a unique match, preserving video size',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final gemini = _apiProfile.copyWith(
        id: 'g',
        apiMode: ImageGenerationApiMode.gemini,
        model: 'gemini-nano-banana-3',
      );
      for (final count in [1, 2]) {
        final requests = <GenerationRequest>[];
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            initialSettingsModelProvider.overrideWithValue(
              _settings.copyWith(
                profiles: [
                  _apiProfile,
                  gemini,
                  gemini.copyWith(id: 'old', model: 'gemini-3-pro-image'),
                  gemini.copyWith(id: 'empty', apiKey: ' '),
                  if (count == 2) gemini.copyWith(id: 'second'),
                ],
              ),
            ),
            generationProvider.overrideWith(
              (ref) => _CaptureGeneration(ref, requests),
            ),
          ],
        );
        addTearDown(container.dispose);
        final controller = container.read(generationProvider.notifier);
        final record = _record.copyWith(
          apiProfileId: 'g',
          layerMode: 'raster',
          background: 'transparent',
          width: 1920,
          height: 1088,
        );
        await controller.retryRecord(record);
        expect(requests.single.apiProfileId, 'g');
        expect(requests.single.sizePreset, SizePreset.video169);
        expect(requests.single.background, ImageBackground.auto);
        final retry = controller.regenerateRecord(
          record.copyWith(apiProfileId: 'missing'),
        );
        if (count == 1) {
          await retry;
          expect(requests.last.apiProfileId, 'g');
        } else {
          await expectLater(retry, throwsA(isA<ApiException>()));
          expect(requests, hasLength(1));
        }
      }
    },
  );

  for (final count in [0, 1, 2]) {
    testWidgets(
      'history decomposition routes among $count configured Gemini profiles',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final profiles = [
          _apiProfile,
          _apiProfile.copyWith(
            id: 'empty',
            apiMode: ImageGenerationApiMode.gemini,
            apiKey: ' ',
          ),
          for (var i = 1; i <= count; i++)
            _apiProfile.copyWith(
              id: 'g$i',
              name: 'Gemini $i',
              apiMode: ImageGenerationApiMode.gemini,
              model: 'gemini-nano-banana-3',
            ),
        ];
        final record = _record.copyWith(
          status: ImageRecordStatus.done,
          resultImagePath: File('icon/icon.png').absolute.path,
        );
        final requests = <GenerationRequest>[];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              initialSettingsModelProvider.overrideWithValue(
                _settings.copyWith(profiles: profiles),
              ),
              initialImageRecordsProvider.overrideWithValue([record]),
              imageRecordDaoProvider.overrideWithValue(_Dao()),
              updateCheckServiceProvider.overrideWithValue(_NoUpdate()),
              generationProvider.overrideWith(
                (ref) => _CaptureGeneration(ref, requests),
              ),
            ],
            child: const MaterialApp(home: HomePage()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.longPress(find.byType(ImageCell));
        await tester.pumpAndSettle();
        await tester.tap(find.text('拆分为图层 (Banana 3)'));
        await tester.pumpAndSettle();
        if (count == 0) {
          expect(find.textContaining('拆分为图层需要 Gemini API 配置'), findsOneWidget);
          expect(requests, isEmpty);
        } else {
          if (count == 2) {
            expect(requests, isEmpty);
            await tester.tap(find.text('Gemini 2'));
            await tester.pumpAndSettle();
          }
          final request = requests.single;
          expect(request.apiProfileId, 'g$count');
          expect(request.layerMode, ImageLayerMode.raster);
          expect(request.imagePaths, [record.resultImagePath]);
          expect(request.background, ImageBackground.auto);
          expect(
            find.text('已使用「Gemini $count」提交 Banana 3 拆层任务。'),
            findsOneWidget,
          );
        }
        final container = ProviderScope.containerOf(
          tester.element(find.byType(HomePage)),
        );
        expect(
          container.read(settingsProvider).activeProfileId,
          _apiProfile.id,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'transparent raster histories show badges, checkerboard and quick actions',
    (tester) async {
      final path = File('icon/icon.png').absolute.path;
      final record = _record.copyWith(
        status: ImageRecordStatus.done,
        resultImagePath: path,
        background: 'transparent',
        layerMode: 'raster',
        layers: [
          ImageLayer(
            id: 'fg',
            name: '素材',
            kind: ImageLayerKind.raster,
            order: 0,
            filePath: path,
            mimeType: 'image/png',
          ),
        ],
      );
      var cutouts = 0, splits = 0;
      await _pumpImageCell(
        tester,
        record,
        onCutout: () => cutouts++,
        onDecomposeLayers: () => splits++,
      );
      expect(find.text('1 层'), findsOneWidget);
      expect(find.text('透明'), findsOneWidget);
      expect(
        tester
            .widget<CheckerboardBackground>(find.byType(CheckerboardBackground))
            .style,
        CheckerboardStyle.light,
      );
      for (final label in ['一键抠图', '拆分为图层 (Banana 3)']) {
        await tester.longPress(find.byType(ImageCell));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(cutouts, 1);
      expect(splits, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'layered SVG uses the supplied preview and falls back to the document',
    (tester) async {
      final preview = File('icon/icon.png').absolute.path;
      final record = _record.copyWith(
        status: ImageRecordStatus.done,
        layerMode: 'svg',
        outputFormat: 'svg',
        resultImagePath: File('test/fixtures/generated.svg').absolute.path,
        previewImagePath: preview,
      );
      await _pumpImageCell(tester, record);
      expect(find.text('SVG 分层'), findsOneWidget);
      expect(find.byType(RecordSvgImage), findsNothing);
      expect(
        (tester.widget<Image>(find.byType(Image)).image as FileImage).file.path,
        preview,
      );
      await _pumpImageCell(
        tester,
        record.copyWith(previewImagePath: 'missing.png'),
      );
      expect(find.byType(RecordSvgImage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('plays animated GIF in the list and full screen preview', (
    tester,
  ) async {
    final file = File('test/fixtures/animation.gif').absolute;
    final record = _record.copyWith(
      status: ImageRecordStatus.done,
      outputFormat: 'gif',
      resultImagePath: file.path,
    );
    await _pumpImageCell(tester, record);
    final imageFinder = find.descendant(
      of: find.byType(ImageCell),
      matching: find.byType(RawImage),
    );
    for (
      var attempt = 0;
      attempt < 100 && tester.widget<RawImage>(imageFinder).image == null;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    final first = await _pixel(
      tester.widget<RawImage>(imageFinder).image!,
      tester,
    );
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 220)),
    );
    await tester.pump(const Duration(milliseconds: 220));
    final second = await _pixel(
      tester.widget<RawImage>(imageFinder).image!,
      tester,
    );
    expect(second, isNot(first));

    await tester.tapAt(
      tester.getTopLeft(find.byType(ImageCell)) + const Offset(120, 90),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(ImagePreviewPage), findsOneWidget);
    final previewImage = find.descendant(
      of: find.byType(ImagePreviewPage),
      matching: find.byType(RawImage),
    );
    for (
      var attempt = 0;
      attempt < 100 &&
          (previewImage.evaluate().isEmpty ||
              tester.widget<RawImage>(previewImage).image == null);
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(previewImage, findsOneWidget);
    final previewFirst = await _pixel(
      tester.widget<RawImage>(previewImage).image!,
      tester,
    );
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 220)),
    );
    await tester.pump(const Duration(milliseconds: 220));
    final previewSecond = await _pixel(
      tester.widget<RawImage>(previewImage).image!,
      tester,
    );
    expect(previewSecond, isNot(previewFirst));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('renders SVG in the list and opens a vector zoom preview', (
    tester,
  ) async {
    final file = File('test/fixtures/generated.svg').absolute;
    final record = _record.copyWith(
      status: ImageRecordStatus.done,
      outputFormat: 'svg',
      resultImagePath: file.path,
    );
    await _pumpImageCell(tester, record);
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump();
    expect(find.byType(RecordSvgImage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tapAt(
      tester.getTopLeft(find.byType(ImageCell)) + const Offset(120, 90),
    );
    await tester.pump();
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 350));
    final gallery = tester.widget<PhotoViewGallery>(
      find.byType(PhotoViewGallery),
    );
    final options = gallery.builder!(
      tester.element(find.byType(PhotoViewGallery)),
      0,
    );
    expect(options.child, isA<RecordSvgImage>());
    expect(options.childSize, const Size(240, 120));
    expect(find.text('实际尺寸240x120'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shows error details when tapping failed status pill', (
    tester,
  ) async {
    await _pumpImageCell(
      tester,
      _record.copyWith(errorMessage: '接口返回 429：额度不足'),
    );

    await tester.tap(find.text('失败'));
    await tester.pumpAndSettle();

    expect(find.text('失败原因'), findsOneWidget);
    expect(find.text('接口返回 429：额度不足'), findsOneWidget);
  });

  testWidgets('long error responses can be read and the dialog closed', (
    tester,
  ) async {
    final message =
        'HTTP 429：请求失败。\n\n接口返回：\n'
        '${List.generate(200, (index) => '错误详情 $index').join('\n')}';
    await _pumpImageCell(tester, _record.copyWith(errorMessage: message));
    await tester.tap(find.text('失败'));
    await tester.pumpAndSettle();

    expect(find.text(message), findsOneWidget);
    final scrollView = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(SingleChildScrollView),
    );
    await tester.drag(scrollView, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('shows regenerate action for completed records', (tester) async {
    var regenerated = false;
    await _pumpImageCell(
      tester,
      _record.copyWith(
        status: ImageRecordStatus.done,
        errorMessage: null,
        clearErrorMessage: true,
      ),
      onRegenerate: () {
        regenerated = true;
      },
    );

    await tester.longPress(find.byType(ImageCell));
    await tester.pumpAndSettle();

    expect(find.text('再生成一张'), findsOneWidget);
    await tester.tap(find.text('再生成一张'));
    await tester.pumpAndSettle();

    expect(regenerated, isTrue);
  });

  testWidgets('right click opens actions without opening the image preview', (
    tester,
  ) async {
    var regenerated = false;
    await _pumpImageCell(
      tester,
      _record.copyWith(
        status: ImageRecordStatus.done,
        sourceImagePaths: const ['missing-preview-image.png'],
        clearErrorMessage: true,
      ),
      onRegenerate: () {
        regenerated = true;
      },
    );

    await tester.tapAt(
      tester.getTopLeft(find.byType(ImageCell)) + const Offset(120, 90),
      kind: ui.PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(ImagePreviewPage), findsNothing);
    expect(find.text('复用提示词'), findsOneWidget);
    expect(find.text('再生成一张'), findsOneWidget);
    expect(find.text('以此改图'), findsOneWidget);
    expect(find.text('收藏到...'), findsOneWidget);
    expect(find.text('删除这条记录'), findsOneWidget);

    await tester.tap(find.text('再生成一张'));
    await tester.pumpAndSettle();

    expect(regenerated, isTrue);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('shows append attachment action when record has a local image', (
    tester,
  ) async {
    var appended = false;
    await _pumpImageCell(
      tester,
      _record.copyWith(
        status: ImageRecordStatus.done,
        sourceImagePaths: [File('pubspec.yaml').absolute.path],
        errorMessage: null,
        clearErrorMessage: true,
      ),
      onAppendCurrentImageToAttachments: () {
        appended = true;
      },
    );

    await tester.longPress(find.byType(ImageCell));
    await tester.pumpAndSettle();

    expect(find.text('将此图添加到附件1'), findsOneWidget);
    await tester.tap(find.text('将此图添加到附件1'));
    await tester.pumpAndSettle();

    expect(appended, isTrue);
  });

  testWidgets('opens preview through preview navigation callback', (
    tester,
  ) async {
    var navigatedThroughCallback = false;
    await _pumpImageCell(
      tester,
      _record.copyWith(
        status: ImageRecordStatus.done,
        sourceImagePaths: const ['missing-preview-image.png'],
        errorMessage: null,
        clearErrorMessage: true,
      ),
      onPreviewNavigation: (navigate) async {
        navigatedThroughCallback = true;
        await navigate();
      },
    );

    final cellTopLeft = tester.getTopLeft(find.byType(ImageCell));
    await tester.tapAt(cellTopLeft + const Offset(120, 90));
    await tester.pumpAndSettle();

    expect(navigatedThroughCallback, isTrue);
    expect(find.byType(ImagePreviewPage), findsOneWidget);
  });
}

Future<List<int>> _pixel(ui.Image image, WidgetTester tester) async {
  final bytes = await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  return bytes!.buffer.asUint8List().take(4).toList();
}

Future<void> _pumpImageCell(
  WidgetTester tester,
  ImageRecord record, {
  VoidCallback? onRegenerate,
  VoidCallback? onCutout,
  VoidCallback? onDecomposeLayers,
  VoidCallback? onAppendCurrentImageToAttachments,
  Future<void> Function(Future<void> Function() navigate)? onPreviewNavigation,
}) async {
  SharedPreferences.setMockInitialValues(const {});
  final preferences = await SharedPreferences.getInstance();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        initialSettingsModelProvider.overrideWithValue(_settings),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              height: 300,
              child: ImageCell(
                record: record,
                imageHeight: 180,
                onReusePrompt: () {},
                onReuseEdit: () {},
                onCutout: onCutout,
                onDecomposeLayers: onDecomposeLayers,
                onRegenerate: onRegenerate ?? () {},
                onRetry: () {},
                onCancel: () {},
                onDelete: () {},
                onToggleFavorite: () {},
                onPreviewNavigation:
                    onPreviewNavigation ?? (navigate) => navigate(),
                selectionMode: false,
                selected: false,
                onSelectionToggle: () {},
                currentAttachmentCount: 0,
                onAppendCurrentImageToAttachments:
                    onAppendCurrentImageToAttachments ?? () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

const _settings = SettingsModel(
  profiles: [_apiProfile],
  activeProfileId: 'api',
);

const _apiProfile = ApiProfile(
  id: 'api',
  name: 'API',
  baseUrl: 'https://api.openai.com',
  apiKey: 'test-key',
  model: 'gpt-image-2',
);

final _record = ImageRecord(
  id: 'record-error',
  prompt: '一张城市夜景',
  apiProfileId: 'api',
  sourceImagePath: null,
  sourceImagePaths: const [],
  resultImagePath: null,
  resultImageUrl: null,
  resultB64: null,
  width: 1024,
  height: 1024,
  quality: 'medium',
  outputFormat: 'png',
  model: 'gpt-image-2',
  status: ImageRecordStatus.error,
  errorMessage: null,
  rawApiResponseValue: null,
  createdAt: DateTime(2026, 5, 30, 12),
  durationMs: 1200,
  usedSingleImageFallback: false,
  isFavorite: false,
);

class _CaptureGeneration extends GenerationController {
  _CaptureGeneration(super.ref, this.requests);
  final List<GenerationRequest> requests;

  @override
  Future<void> submit(
    GenerationRequest request, {
    String? favoriteFolderId,
  }) async {
    requests.add(request);
  }
}

class _NoUpdate implements UpdateCheckService {
  @override
  Future<UpdateInfo> checkLatestRelease() async => const UpdateInfo(
    currentVersion: '1',
    latestVersion: '1',
    releaseUrl: '',
    hasUpdate: false,
  );
}

class _Dao implements ImageRecordDao {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
