import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image/image.dart' as image;

import 'package:mint_image/core/api/openai_client.dart';
import 'package:mint_image/core/api/prompt_optimization_api.dart';
import 'package:mint_image/core/models/generation_request.dart';
import 'package:mint_image/core/models/image_record.dart';
import 'package:mint_image/core/models/settings_model.dart';
import 'package:mint_image/core/providers/app_providers.dart';
import 'package:mint_image/core/providers/settings_provider.dart';
import 'package:mint_image/core/services/attachment_picker_service.dart';
import 'package:mint_image/features/input/attachment_preview_strip.dart';
import 'package:mint_image/features/input/bottom_input_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final gemini = _apiProfile.copyWith(
    apiMode: ImageGenerationApiMode.gemini,
    model: 'gemini-nano-banana-3',
  );
  final geminiSettings = _settings.copyWith(
    profiles: [gemini],
    lastComplexity: ImageComplexity.high,
    lastSvgOptions: const SvgOptions(model: 'author'),
    lastBackground: ImageBackground.transparent,
    lastLayerMode: ImageLayerMode.raster,
    lastLayerCount: 4,
  );

  for (final dimension in [512, 1311, 8192]) {
    testWidgets(
      'switching from Gemini ${dimension}px to Images resets size to auto',
      (tester) async {
        GenerationRequest? result;
        await _pumpInputBar(
          tester,
          settings: geminiSettings.copyWith(
            profiles: [gemini, _apiProfile2],
            lastSizePreset: SizePreset.custom,
            lastCustomWidth: dimension,
            lastCustomHeight: dimension,
          ),
          onSubmit: (request) async => result = request,
        );
        final container = ProviderScope.containerOf(
          tester.element(find.byType(BottomInputBar)),
        );
        await container
            .read(settingsProvider.notifier)
            .setActiveProfile(_apiProfile2.id);
        await tester.pump();
        await tester.enterText(find.byKey(const Key('prompt-input')), 'a leaf');
        await tester.tap(find.byKey(const Key('submit-generation-button')));
        await tester.pump();
        expect(result!.apiProfileId, _apiProfile2.id);
        expect(result!.sizePreset, SizePreset.auto);
      },
    );
  }

  testWidgets('layering on a known older Gemini model fails before submit', (
    tester,
  ) async {
    var calls = 0;
    await _pumpInputBar(
      tester,
      settings: geminiSettings.copyWith(
        profiles: [gemini.copyWith(model: 'gemini-3-pro-image')],
      ),
      onSubmit: (request) async {
        calls++;
      },
    );
    await tester.enterText(find.byKey(const Key('prompt-input')), 'a leaf');
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();
    expect(calls, 0);
    expect(find.textContaining('gemini-nano-banana-3'), findsOneWidget);
  });

  testWidgets('delayed failure after unmount does not use a disposed context', (
    tester,
  ) async {
    final pending = Completer<void>();
    var submitting = false;
    await _pumpInputBar(
      tester,
      onSubmit: (request) {
        submitting = true;
        return pending.future;
      },
    );
    await tester.enterText(find.byKey(const Key('prompt-input')), 'mint');
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();
    expect(submitting, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.completeError(const ApiException('delayed failure'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('history prefill preserves the video preset on submission', (
    tester,
  ) async {
    final key = GlobalKey<BottomInputBarState>();
    GenerationRequest? result;
    await _pumpInputBar(
      tester,
      inputBarKey: key,
      onSubmit: (request) async => result = request,
    );
    await key.currentState!.prefillFromRecord(
      _webpRecord.copyWith(width: 1920, height: 1088),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();
    expect(result!.sizePreset, SizePreset.video169);
  });

  testWidgets(
    'input reflects restored layering preferences without remounting',
    (tester) async {
      await _pumpInputBar(tester, settings: geminiSettings);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(BottomInputBar)),
      );
      await container
          .read(settingsProvider.notifier)
          .updateLastGenerationOptions(
            sizePreset: SizePreset.auto,
            customWidth: 0,
            customHeight: 0,
            quality: ImageQuality.auto,
            outputFormat: ImageOutputFormat.svg,
            layerMode: ImageLayerMode.svg,
          );
      await tester.pump();
      expect(find.text('SVG 分层'), findsOneWidget);
    },
  );

  testWidgets(
    'Gemini quick actions carry the guide, clear successful drafts and retain the layer count',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('mint-quick-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final bytes = image.encodePng(
        image.Image(width: 12, height: 12, numChannels: 4),
      );
      String png(String name) =>
          (File('${directory.path}/$name.png')..writeAsBytesSync(bytes)).path;
      final paths = [png('first'), png('second')];
      final markup = png('guide');
      final key = GlobalKey<BottomInputBarState>();
      final requests = <GenerationRequest>[];
      await _pumpInputBar(
        tester,
        settings: geminiSettings,
        inputBarKey: key,
        onSubmit: (r) async => requests.add(r),
      );
      expect(find.text('栅格 4层'), findsOneWidget);
      final record = _webpRecord.copyWith(
        sourceImagePaths: paths,
        markupPath: markup,
        background: 'transparent',
        layerMode: 'raster',
        layerCount: 5,
        outputFormat: 'png',
      );
      for (final action in ['cutout', 'decompose']) {
        await tester.runAsync(
          () => key.currentState!.prefillFromRecord(record),
        );
        await tester.pumpAndSettle();
        expect(find.text('栅格 5层'), findsOneWidget);
        expect(find.byKey(const Key('markup-editor-button')), findsOneWidget);
        if (action == 'decompose') {
          await tester.enterText(find.byKey(const Key('prompt-input')), '');
        }
        await tester.tap(find.byKey(Key('quick-$action-button')));
        await tester.pumpAndSettle();
        expect(find.byType(AttachmentPreviewStrip), findsNothing);
        final request = requests.last;
        expect(request.imagePaths, paths);
        expect(request.markupPath, markup);
        expect(request.quality, ImageQuality.medium);
        expect(request.outputFormat, ImageOutputFormat.png);
        expect(
          request.background,
          action == 'cutout'
              ? ImageBackground.transparent
              : ImageBackground.auto,
        );
        expect(request.sizePreset, SizePreset.auto);
        expect(request.apiProfileId, gemini.id);
        expect(request.complexity, isNull);
      }
      expect(
        requests.first.prompt,
        buildCutoutPrompt(userPrompt: record.prompt, hasMarkup: true),
      );
      expect(requests.first.layerMode, ImageLayerMode.none);
      expect(requests.first.layerCount, isNull);
      expect(requests.last.layerMode, ImageLayerMode.raster);
      expect(requests.last.layerCount, 5);
      expect(requests.last.prompt, '将画面拆分为独立透明图层');
      await tester.runAsync(
        () => key.currentState!.prefillForLayerEdit(paths.last, prompt: '换成红色'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pumpAndSettle();
      expect(requests.last.imagePaths, [paths.last]);
      expect(requests.last.outputFormat, ImageOutputFormat.png);
      expect(requests.last.layerMode, ImageLayerMode.none);
      expect(requests.last.markupPath, isNull);
      expect(requests.last.prompt, '换成红色');
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
  );

  testWidgets(
    'Gemini submits SVG references without OpenAI controls or parameters',
    (tester) async {
      final key = GlobalKey<BottomInputBarState>();
      GenerationRequest? request;
      await _pumpInputBar(
        tester,
        settings: geminiSettings,
        inputBarKey: key,
        onSubmit: (r) async => request = r,
      );
      await tester.tap(find.byKey(const Key('quality-settings-button')));
      await tester.pumpAndSettle();
      expect(find.text('规划复杂度'), findsNothing);
      await tester.tap(find.byKey(const Key('quality-settings-close')));
      await tester.pumpAndSettle();
      final path = File('test/fixtures/animation.gif').absolute.path;
      await tester.runAsync(
        () => key.currentState!.prefillFromRecord(
          _webpRecord.copyWith(
            sourceImagePaths: [path],
            outputFormat: 'svg',
            layerMode: 'svg',
            svgOptions: const SvgOptions(model: 'openai'),
            complexity: 'high',
          ),
        ),
      );
      await tester.pump();
      expect(find.text('SVG 分层'), findsOneWidget);
      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pump();
      expect(request!.outputFormat, ImageOutputFormat.svg);
      expect(request!.layerMode, ImageLayerMode.svg);
      expect(request!.complexity, isNull);
      expect(request!.svgOptions, isNull);
      expect(request!.imagePaths, [path]);
    },
  );

  testWidgets(
    'an Images profile ignores stale Gemini layering and can still cut out',
    (tester) async {
      final key = GlobalKey<BottomInputBarState>();
      GenerationRequest? request;
      await _pumpInputBar(
        tester,
        settings: geminiSettings.copyWith(profiles: [_apiProfile]),
        inputBarKey: key,
        onSubmit: (r) async => request = r,
      );
      await tester.enterText(find.byKey(const Key('prompt-input')), 'a leaf');
      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pump();
      expect(request!.layerMode, ImageLayerMode.none);
      expect(request!.layerCount, isNull);
      expect(request!.background, ImageBackground.transparent);
      final path = File('test/fixtures/animation.gif').absolute.path;
      await tester.runAsync(() => key.currentState!.prefillForLayerEdit(path));
      await tester.pump();
      expect(find.byKey(const Key('quick-decompose-button')), findsNothing);
      await tester.tap(find.byKey(const Key('quick-cutout-button')));
      await tester.pump();
      expect(request!.prompt, buildCutoutPrompt());
      expect(request!.background, ImageBackground.transparent);
    },
  );

  testWidgets(
    'history markup is submitted and cleared when the first reference changes',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('markup-draft-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final bytes = image.encodePng(
        image.Image(width: 32, height: 24, numChannels: 4),
      );
      final first = File('${directory.path}/first.png')
        ..writeAsBytesSync(bytes);
      final second = File('${directory.path}/second.png')
        ..writeAsBytesSync(bytes);
      final markup = File('${directory.path}/markup.png')
        ..writeAsBytesSync(bytes);
      final record = _webpRecord.copyWith(
        sourceImagePath: first.path,
        sourceImagePaths: [first.path, second.path],
        markupPath: markup.path,
      );
      final key = GlobalKey<BottomInputBarState>();
      GenerationRequest? submitted;
      await _pumpInputBar(
        tester,
        inputBarKey: key,
        onSubmit: (value) async => submitted = value,
      );
      await tester.runAsync(() => key.currentState!.prefillFromRecord(record));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('markup-remove-button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pumpAndSettle();
      expect(submitted!.markupPath, markup.path);
      expect(submitted!.imagePaths, [first.path, second.path]);
      await tester.runAsync(() => key.currentState!.prefillFromRecord(record));
      await tester.pumpAndSettle();
      tester
          .widget<AttachmentPreviewStrip>(find.byType(AttachmentPreviewStrip))
          .onRemove(0);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('markup-remove-button')), findsNothing);
      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pumpAndSettle();
      expect(submitted!.markupPath, isNull);
      expect(submitted!.imagePaths, [second.path]);
      await tester.runAsync(() => key.currentState!.prefillFromRecord(record));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => key.currentState!.prefillFromRecord(
          record.copyWith(clearMarkupPath: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('markup-remove-button')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
  );

  testWidgets('keeps prompt input and submit button at 40px', (tester) async {
    await _pumpInputBar(tester);

    final inputFinder = find.byKey(const Key('prompt-input'));
    final submitFinder = find.byKey(const Key('submit-generation-button'));
    final optimizeFinder = find.byKey(const Key('prompt-optimize-button'));

    expect(tester.getSize(inputFinder).height, moreOrLessEquals(40));
    expect(tester.getSize(submitFinder), const Size(40, 40));
    expect(
      tester.getRect(optimizeFinder).center.dy,
      moreOrLessEquals(tester.getRect(inputFinder).center.dy),
    );
  });

  testWidgets(
    'dragging the handle resizes and collapses without losing the draft',
    (tester) async {
      await _pumpInputBar(tester);
      final input = find.byKey(const Key('prompt-input'));
      final handle = find.byKey(const Key('prompt-resize-handle'));
      await tester.enterText(input, '第一行\n第二行');
      await tester.pump();
      final originalHeight = tester.getSize(input).height;
      await tester.drag(handle, const Offset(0, -180));
      await tester.pump();
      expect(tester.getSize(input).height, greaterThan(originalHeight + 100));
      expect(tester.widget<TextField>(input).controller!.text, '第一行\n第二行');

      await tester.tap(find.byTooltip('收起输入框'));
      await tester.pumpAndSettle();
      expect(tester.getSize(input).height, moreOrLessEquals(originalHeight));
      expect(tester.widget<TextField>(input).controller!.text, '第一行\n第二行');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'resizing stays inside the available body when the keyboard appears',
    (tester) async {
      tester.view.physicalSize = const Size(390, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpInputBar(tester);
      await tester.drag(
        find.byKey(const Key('prompt-resize-handle')),
        const Offset(0, -900),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester
            .getRect(find.byKey(const Key('submit-generation-button')))
            .bottom,
        lessThan(380),
      );
      expect(
        tester.getRect(find.byKey(const Key('prompt-input'))).top,
        greaterThanOrEqualTo(0),
      );
    },
  );

  testWidgets(
    'fullscreen edits and cursor position survive Done and system Back',
    (tester) async {
      GenerationRequest? submittedRequest;
      await _pumpInputBar(
        tester,
        onSubmit: (request) async => submittedRequest = request,
      );
      final input = find.byKey(const Key('prompt-input'));
      await tester.enterText(input, '长提示词的初稿');
      final controller = tester.widget<TextField>(input).controller!;
      controller.selection = const TextSelection.collapsed(offset: 2);

      await tester.tap(find.byTooltip('全屏编辑提示词'));
      await tester.pumpAndSettle();
      final fullscreenInput = find.byKey(const Key('fullscreen-prompt-input'));
      expect(tester.getSize(fullscreenInput).height, greaterThan(400));
      expect(
        tester
            .widget<TextField>(fullscreenInput)
            .controller!
            .selection
            .baseOffset,
        2,
      );
      await tester.enterText(fullscreenInput, '第一段\n第二段\n第三段');
      controller.selection = const TextSelection.collapsed(offset: 4);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(controller.text, '第一段\n第二段\n第三段');
      expect(controller.selection.baseOffset, 4);

      await tester.tap(find.byTooltip('全屏编辑提示词'));
      await tester.pumpAndSettle();
      await tester.enterText(fullscreenInput, '返回也保留的修改');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(controller.text, '返回也保留的修改');
      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pump();
      expect(submittedRequest!.prompt, '返回也保留的修改');
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'fullscreen editor keeps mobile keyboard space and Escape preserves edits',
    (tester) async {
      tester.view.physicalSize = const Size(390, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpInputBar(tester);
      await tester.tap(find.byTooltip('全屏编辑提示词'));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('fullscreen-prompt-input'));
      expect(tester.getRect(input).bottom, lessThanOrEqualTo(380));
      await tester.enterText(input, '保留退出前的文本');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fullscreen-prompt-input')), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('prompt-input')))
            .controller!
            .text,
        '保留退出前的文本',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('selected attachments above 25 MB are retained and submitted', (
    tester,
  ) async {
    GenerationRequest? submittedRequest;
    final picker = _AttachmentPicker([
      const PickedAttachment(
        path: 'large-test.png',
        name: 'large-test.png',
        sizeBytes: 26 * 1024 * 1024,
      ),
      const PickedAttachment(
        path: 'small-test.png',
        name: 'small-test.png',
        sizeBytes: 1024,
      ),
    ]);
    final key = GlobalKey<BottomInputBarState>();
    await _pumpInputBar(
      tester,
      inputBarKey: key,
      attachmentPicker: picker,
      onSubmit: (request) async => submittedRequest = request,
    );
    await tester.tap(find.byIcon(Icons.attach_file_rounded));
    await tester.pumpAndSettle();
    expect(key.currentState!.attachmentCount, 2);
    await tester.enterText(find.byKey(const Key('prompt-input')), '编辑大图');
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();
    expect(submittedRequest!.imagePaths, ['large-test.png', 'small-test.png']);
  });

  testWidgets(
    'clipboard attachments above 25 MB are retained',
    (tester) async {
      const channel = MethodChannel('mint_image/image_clipboard');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => {'path': 'large-clipboard.png'},
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await IOOverrides.runZoned(() async {
        final key = GlobalKey<BottomInputBarState>();
        await _pumpInputBar(tester, inputBarKey: key);
        await tester.enterText(find.byKey(const Key('prompt-input')), '剪贴板参考图');
        final modifier = Platform.isMacOS
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
        expect(key.currentState!.attachmentCount, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      }, createFile: (path) => _LargeClipboardFile(path));
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );

  testWidgets('shows clickable stop loading state while optimizing', (
    tester,
  ) async {
    final api = _BlockingPromptOptimizationApi();
    await _pumpInputBar(tester, promptOptimizationApi: api);

    await tester.enterText(find.byKey(const Key('prompt-input')), '一只白猫');
    await tester.tap(find.byKey(const Key('prompt-optimize-button')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('强化'));
    for (var i = 0; i < 20 && !api.started.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(api.started.isCompleted, isTrue);
    await tester.pump();

    expect(
      find.byKey(const Key('prompt-optimization-spinner')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('prompt-optimization-stop-square')),
      findsOneWidget,
    );
    expect(find.byTooltip('停止优化'), findsOneWidget);

    await tester.tap(find.byKey(const Key('prompt-optimize-button')));
    await api.cancelled.future;
    await tester.pump();

    expect(api.cancelled.isCompleted, isTrue);
    expect(find.byKey(const Key('prompt-optimization-spinner')), findsNothing);
    expect(find.byTooltip('优化提示词'), findsOneWidget);
  });

  testWidgets('quality modal applies and persists quality with complexity', (
    tester,
  ) async {
    GenerationRequest? submitted;
    await _pumpInputBar(
      tester,
      onSubmit: (request) async => submitted = request,
    );
    expect(find.byKey(const Key('generation-options-button')), findsNothing);
    await tester.tap(find.byKey(const Key('quality-settings-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quality-option-high')));
    await tester.tap(find.byKey(const ValueKey('complexity-option-medium')));
    await tester.tap(find.byKey(const Key('quality-settings-apply')));
    await tester.pumpAndSettle();
    final settings = ProviderScope.containerOf(
      tester.element(find.byType(BottomInputBar)),
    ).read(settingsProvider);
    expect(settings.lastQuality, ImageQuality.high);
    expect(settings.lastComplexity, ImageComplexity.medium);
    await tester.enterText(find.byKey(const Key('prompt-input')), '湖边木屋');
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();
    expect(submitted!.quality, ImageQuality.high);
    expect(submitted!.complexity, ImageComplexity.medium);
  });

  testWidgets('edits GIF frame options and submits them', (tester) async {
    GenerationRequest? submitted;
    await _pumpInputBar(
      tester,
      settings: _settings.copyWith(
        lastOutputFormat: ImageOutputFormat.png,
        lastSizePreset: SizePreset.auto,
      ),
      onSubmit: (request) async => submitted = request,
    );
    await tester.tap(find.byKey(const Key('format-settings-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('format-option-gif')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('gif-frame-duration')));
    await tester.enterText(find.byKey(const Key('gif-frame-count')), '12');
    await tester.enterText(find.byKey(const Key('gif-frame-duration')), '150');
    await tester.tap(find.byKey(const Key('format-settings-apply')));
    await tester.pumpAndSettle();
    final settings = ProviderScope.containerOf(
      tester.element(find.byType(BottomInputBar)),
    ).read(settingsProvider);
    expect(settings.lastOutputFormat, ImageOutputFormat.gif);
    expect(settings.lastFrameCount, 12);
    expect(settings.lastFrameDurationMs, 150);
    await tester.tap(find.byKey(const Key('quality-settings-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('gif-frame-count')), findsNothing);
    expect(find.text('规划复杂度'), findsOneWidget);
    await tester.tap(find.byKey(const Key('quality-settings-close')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('prompt-input')),
      '一只招手的小猫，无缝循环',
    );
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();
    expect(submitted!.outputFormat, ImageOutputFormat.gif);
    expect(submitted!.frameCount, 12);
    expect(submitted!.frameDurationMs, 150);
  });

  testWidgets(
    'rejects SVG output with attachments without clearing the draft',
    (tester) async {
      var submitted = false;
      final key = GlobalKey<BottomInputBarState>();
      await _pumpInputBar(
        tester,
        inputBarKey: key,
        onSubmit: (_) async => submitted = true,
      );
      await tester.runAsync(
        () => key.currentState!.prefillFromRecord(
          _webpRecord.copyWith(
            outputFormat: 'svg',
            sourceImagePaths: [
              File('test/fixtures/animation.gif').absolute.path,
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pump();
      expect(submitted, isFalse);
      expect(find.text('SVG 仅支持文生图，请移除参考图或选择 PNG/JPEG/WEBP。'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('prompt-input')))
            .controller!
            .text,
        '湖边木屋',
      );
    },
  );

  testWidgets('uses last selected generation options from settings', (
    tester,
  ) async {
    GenerationRequest? submittedRequest;
    await _pumpInputBar(
      tester,
      settings: _settings.copyWith(
        lastSizePreset: SizePreset.posterLandscape,
        lastCustomWidth: 1536,
        lastCustomHeight: 1024,
        lastQuality: ImageQuality.high,
        lastOutputFormat: ImageOutputFormat.webp,
      ),
      onSubmit: (request) async {
        submittedRequest = request;
      },
    );

    expect(find.text('1536×1024'), findsOneWidget);
    expect(find.text('高'), findsOneWidget);
    expect(find.text('WEBP'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('prompt-input')), '山谷日出');
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();

    expect(submittedRequest, isNotNull);
    expect(submittedRequest!.sizePreset, SizePreset.posterLandscape);
    expect(submittedRequest!.customWidth, 1536);
    expect(submittedRequest!.customHeight, 1024);
    expect(submittedRequest!.quality, ImageQuality.high);
    expect(submittedRequest!.outputFormat, ImageOutputFormat.webp);
  });

  testWidgets('shift enter inserts newline without submitting', (tester) async {
    GenerationRequest? submittedRequest;
    await _pumpInputBar(
      tester,
      onSubmit: (request) async {
        submittedRequest = request;
      },
    );

    final inputFinder = find.byKey(const Key('prompt-input'));
    await tester.tap(inputFinder);
    await tester.enterText(inputFinder, '第一行');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    final input = tester.widget<TextField>(inputFinder);
    expect(input.controller!.text, '第一行\n');
    expect(submittedRequest, isNull);
  });

  testWidgets('prefill from record reuses size quality and format', (
    tester,
  ) async {
    final inputBarKey = GlobalKey<BottomInputBarState>();
    GenerationRequest? submittedRequest;
    await _pumpInputBar(
      tester,
      inputBarKey: inputBarKey,
      onSubmit: (request) async {
        submittedRequest = request;
      },
    );

    await inputBarKey.currentState!.prefillFromRecord(_webpRecord);
    await tester.pump();
    await tester.tap(find.byKey(const Key('submit-generation-button')));
    await tester.pump();

    expect(submittedRequest, isNotNull);
    expect(submittedRequest!.prompt, '湖边木屋');
    expect(submittedRequest!.sizePreset, SizePreset.wide2k);
    expect(submittedRequest!.customWidth, 2560);
    expect(submittedRequest!.customHeight, 1440);
    expect(submittedRequest!.quality, ImageQuality.medium);
    expect(submittedRequest!.outputFormat, ImageOutputFormat.webp);
  });

  for (final imageSize in [
    const Size(640, 160),
    const Size(160, 640),
    const Size(320, 320),
  ]) {
    testWidgets('edit attachments keep enough decoded pixels for $imageSize', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      final file = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'edit-preview-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawRect(Offset.zero & imageSize, Paint()..color = Colors.green);
        final picture = recorder.endRecording();
        final image = await picture.toImage(
          imageSize.width.toInt(),
          imageSize.height.toInt(),
        );
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        return File(
          '${directory.path}/original.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      }))!;
      final inputBarKey = GlobalKey<BottomInputBarState>();
      GenerationRequest? submittedRequest;

      for (final pixelRatio in [1.25, 3.0]) {
        tester.view
          ..physicalSize = Size(800 * pixelRatio, 600 * pixelRatio)
          ..devicePixelRatio = pixelRatio;
        if (inputBarKey.currentState == null) {
          await _pumpInputBar(
            tester,
            inputBarKey: inputBarKey,
            onSubmit: (request) async => submittedRequest = request,
          );
          await tester.runAsync(
            () => inputBarKey.currentState!.prefillForEdit(
              _webpRecord.copyWith(resultImagePath: file.path),
            ),
          );
        }
        await tester.pump();

        final preview = find.descendant(
          of: find.byType(AttachmentPreviewStrip),
          matching: find.byType(Image),
        );
        final rawImage = find.descendant(
          of: preview,
          matching: find.byType(RawImage),
        );
        for (
          var attempt = 0;
          attempt < 100 && tester.widget<RawImage>(rawImage).image == null;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        final decoded = tester.widget<RawImage>(rawImage).image!;

        expect(decoded.width, greaterThanOrEqualTo((44 * pixelRatio).ceil()));
        expect(decoded.height, greaterThanOrEqualTo((44 * pixelRatio).ceil()));
        expect(
          decoded.width / decoded.height,
          moreOrLessEquals(imageSize.aspectRatio, epsilon: 0.02),
        );
        expect(decoded.width, lessThan(imageSize.width));
        expect(decoded.height, lessThan(imageSize.height));
      }

      await tester.tap(find.byKey(const Key('submit-generation-button')));
      await tester.pump();
      expect(submittedRequest!.imagePaths, [file.path]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('shows inline api source switcher and can change profile', (
    tester,
  ) async {
    await _pumpInputBar(tester, settings: _settingsWithTwoProfiles);

    expect(find.byTooltip('切换生图 API'), findsOneWidget);
    expect(find.text('API'), findsOneWidget);

    await tester.tap(find.byTooltip('切换生图 API'));
    await tester.pumpAndSettle();

    expect(find.text('备用'), findsOneWidget);

    await tester.tap(find.text('备用'));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(BottomInputBar)),
    );
    expect(container.read(settingsProvider).activeProfileId, 'api-2');
  });

  testWidgets('long pressing send switches api profile and submits', (
    tester,
  ) async {
    GenerationRequest? submittedRequest;
    await _pumpInputBar(
      tester,
      settings: _settingsWithThreeProfiles,
      onSubmit: (request) async {
        submittedRequest = request;
      },
    );

    await tester.enterText(find.byKey(const Key('prompt-input')), '山谷日出');
    await tester.longPress(find.byKey(const Key('submit-generation-button')));
    await tester.pumpAndSettle();

    expect(find.text('切换到API配置并发送'), findsOneWidget);
    expect(find.text('备用'), findsOneWidget);
    expect(find.text('第三'), findsOneWidget);

    await tester.tap(find.text('备用'));
    await tester.pumpAndSettle();

    expect(submittedRequest, isNotNull);
    expect(submittedRequest!.apiProfileId, 'api-2');

    final container = ProviderScope.containerOf(
      tester.element(find.byType(BottomInputBar)),
    );
    expect(container.read(settingsProvider).activeProfileId, 'api-2');
  });
}

Future<void> _pumpInputBar(
  WidgetTester tester, {
  PromptOptimizationApi? promptOptimizationApi,
  SettingsModel settings = _settings,
  GlobalKey<BottomInputBarState>? inputBarKey,
  AttachmentPickerService? attachmentPicker,
  ValueChanged<int>? onAttachmentCountChanged,
  Future<void> Function(GenerationRequest request)? onSubmit,
}) async {
  SharedPreferences.setMockInitialValues(const {});
  final preferences = await SharedPreferences.getInstance();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        initialSettingsModelProvider.overrideWithValue(settings),
        promptOptimizationApiProvider.overrideWithValue(
          promptOptimizationApi ?? const PromptOptimizationApi(),
        ),
        if (attachmentPicker != null)
          attachmentPickerServiceProvider.overrideWithValue(attachmentPicker),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: LayoutBuilder(
            builder: (context, constraints) => Column(
              children: [
                const Spacer(),
                Center(
                  child: SizedBox(
                    width: 420,
                    child: BottomInputBar(
                      key: inputBarKey,
                      maxHeight: constraints.maxHeight,
                      onSubmit: onSubmit ?? (request) async {},
                      onAttachmentCountChanged: onAttachmentCountChanged,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

class _AttachmentPicker extends AttachmentPickerService {
  _AttachmentPicker(this.attachments);
  final List<PickedAttachment> attachments;

  @override
  Future<List<PickedAttachment>> pickImages() async => attachments;
}

class _LargeClipboardFile implements File {
  _LargeClipboardFile(this.path);

  @override
  final String path;

  @override
  Future<bool> exists() async => true;

  @override
  Future<int> length() async => 26 * 1024 * 1024;

  @override
  Future<Uint8List> readAsBytes() async => Uint8List(0);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _apiProfile = ApiProfile(
  id: 'api',
  name: 'API',
  baseUrl: 'https://api.openai.com',
  apiKey: 'test-key',
  model: 'gpt-image-2',
);

const _promptOptimizationProfile = PromptOptimizationProfile(
  id: 'optimizer',
  name: 'Optimizer',
  baseUrl: 'https://api.openai.com',
  apiKey: 'test-key',
  model: 'gpt-5.5',
  protocol: PromptOptimizationProtocol.openAiResponses,
);

const _settings = SettingsModel(
  profiles: [_apiProfile],
  activeProfileId: 'api',
  promptOptimizationProfiles: [_promptOptimizationProfile],
  activePromptOptimizationProfileId: 'optimizer',
);

const _settingsWithTwoProfiles = SettingsModel(
  profiles: [_apiProfile, _apiProfile2],
  activeProfileId: 'api',
  promptOptimizationProfiles: [_promptOptimizationProfile],
  activePromptOptimizationProfileId: 'optimizer',
);

const _settingsWithThreeProfiles = SettingsModel(
  profiles: [_apiProfile, _apiProfile2, _apiProfile3],
  activeProfileId: 'api',
  promptOptimizationProfiles: [_promptOptimizationProfile],
  activePromptOptimizationProfileId: 'optimizer',
);

const _apiProfile2 = ApiProfile(
  id: 'api-2',
  name: '备用',
  baseUrl: 'https://api.openai.com',
  apiKey: 'test-key-2',
  model: 'gpt-image-2',
);

const _apiProfile3 = ApiProfile(
  id: 'api-3',
  name: '第三',
  baseUrl: 'https://api.openai.com',
  apiKey: 'test-key-3',
  model: 'gpt-image-2',
);

final _webpRecord = ImageRecord(
  id: 'record-webp',
  prompt: '湖边木屋',
  apiProfileId: 'api',
  sourceImagePath: null,
  sourceImagePaths: const [],
  resultImagePath: null,
  resultImageUrl: null,
  resultB64: null,
  width: 2560,
  height: 1440,
  quality: 'medium',
  outputFormat: 'webp',
  model: 'gpt-image-2',
  status: ImageRecordStatus.done,
  errorMessage: null,
  rawApiResponseValue: null,
  createdAt: DateTime(2026, 5, 30, 12),
  durationMs: 1200,
  usedSingleImageFallback: false,
  isFavorite: false,
);

class _BlockingPromptOptimizationApi extends PromptOptimizationApi {
  _BlockingPromptOptimizationApi();

  final Completer<void> started = Completer<void>();
  final Completer<void> cancelled = Completer<void>();
  final Completer<String> _response = Completer<String>();

  @override
  Future<String> optimize({
    required String prompt,
    required PromptOptimizationDirection direction,
    required PromptOptimizationProfile profile,
    required int timeoutSeconds,
    CancelToken? cancelToken,
  }) {
    if (!started.isCompleted) {
      started.complete();
    }

    cancelToken?.whenCancel.then((_) {
      if (!cancelled.isCompleted) {
        cancelled.complete();
      }
      if (!_response.isCompleted) {
        _response.completeError(const ApiException('请求已取消。'));
      }
    });

    return _response.future;
  }
}
