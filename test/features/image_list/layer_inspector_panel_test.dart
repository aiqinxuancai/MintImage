import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mint_image/core/database/image_record_dao.dart';
import 'package:mint_image/core/models/generation_request.dart';
import 'package:mint_image/core/models/image_layer.dart';
import 'package:mint_image/core/models/image_record.dart';
import 'package:mint_image/core/providers/app_providers.dart';
import 'package:mint_image/core/providers/image_list_provider.dart';
import 'package:mint_image/core/services/image_save_service.dart';
import 'package:mint_image/core/services/layer_export_service.dart';
import 'package:mint_image/features/image_list/image_preview_page.dart';
import 'package:mint_image/features/image_list/layer_inspector_panel.dart';
import 'package:mint_image/shared/widgets/checkerboard_background.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.dir);
  final Directory dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir.path;
}

class _RecordDao implements ImageRecordDao {
  bool fail = false;
  final writes = <ImageRecord>[];
  @override
  Future<void> upsert(ImageRecord record) async {
    if (fail) throw StateError('injected write failure');
    writes.add(record);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Saver extends ImageSaveService {
  final files = <String, Uint8List>{};
  @override
  Future<String?> saveBytes({
    required Uint8List bytes,
    required String suggestedFileName,
    String? mimeType,
  }) async {
    files[suggestedFileName] = bytes;
    return 'saved/$suggestedFileName';
  }
}

class _Exporter extends LayerExportService {
  List<ImageLayer>? psdLayers;
  String? zipSvg;

  @override
  Future<Uint8List> exportPsdBytes(
    ImageRecord record, {
    List<ImageLayer>? layerOverrides,
  }) async {
    psdLayers = layerOverrides;
    return Uint8List.fromList([1]);
  }

  @override
  Future<Uint8List> exportLayersZipBytes(
    ImageRecord record, {
    List<ImageLayer>? layerOverrides,
    String? editedSvgSource,
  }) async {
    zipSvg = editedSvgSource;
    return Uint8List.fromList([2]);
  }
}

void main() {
  late Directory dir;
  late ImageRecord raster;
  late ImageRecord vector;
  late _RecordDao dao;
  late _Saver saver;
  late _Exporter exporter;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mint-layers-');
    final platform = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir);
    addTearDown(() => PathProviderPlatform.instance = platform);
    dao = _RecordDao();
    saver = _Saver();
    exporter = _Exporter();
    final layers = [
      for (final (i, name) in ['背景', '树', '前景'].indexed)
        ImageLayer(
          id: 'layer$i',
          name: name,
          kind: i == 0 ? ImageLayerKind.background : ImageLayerKind.raster,
          order: i,
          filePath: '${dir.path}/$i.png',
          mimeType: 'image/png',
          width: i == 1 ? 60 : 120,
          height: 80,
        ),
    ];
    for (final layer in layers) {
      File(layer.filePath).writeAsBytesSync(
        img.encodePng(
          img.Image(width: layer.width!, height: layer.height!, numChannels: 4),
        ),
      );
    }
    raster =
        ImageRecord.pending(
          id: 'demo',
          model: 'gemini-nano-banana-3',
          createdAt: DateTime(2026),
          request: const GenerationRequest(
            prompt: 'tree',
            imagePaths: [],
            sizePreset: SizePreset.auto,
            customWidth: 0,
            customHeight: 0,
            quality: ImageQuality.auto,
            count: 1,
            apiProfileId: 'test',
            layerMode: ImageLayerMode.raster,
            background: ImageBackground.transparent,
          ),
        ).copyWith(
          layers: layers,
          resultImagePath: layers.first.filePath,
          status: ImageRecordStatus.done,
        );
    final svg = File('${dir.path}/vector.svg')
      ..writeAsStringSync(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80">'
        '<g id="art"><rect width="120" height="80" fill="green"/></g>'
        '<text id="caption" x="20" y="30">Mint</text></svg>',
      );
    vector = raster.copyWith(
      id: 'vector',
      outputFormat: 'svg',
      layerMode: 'svg',
      resultImagePath: svg.path,
      previewImagePath: layers.first.filePath,
      layers: [
        ImageLayer(
          id: 'svg',
          name: 'SVG',
          kind: ImageLayerKind.svg,
          order: 0,
          filePath: svg.path,
          mimeType: 'image/svg+xml',
        ),
      ],
    );
  });

  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await dir.delete(recursive: true);
  });

  Future<void> flushFileReads(WidgetTester tester) async {
    // Each asynchronous file operation needs a real I/O turn and a pump in
    // the test zone before the engine can close its file handles on Windows.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> waitForEdit(WidgetTester tester, int count) async {
    // The isolate and file reads advance independently of the widget test clock.
    for (var i = 0; i < 300; i++) {
      if (dao.writes.length >= count ||
          find.textContaining('injected write failure').evaluate().isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await flushFileReads(tester);
  }

  Future<void> open(
    WidgetTester tester,
    ImageRecord record, {
    bool narrow = false,
    ValueNotifier<List<ImageRecord>>? replacement,
    List<ImageRecord> records = const [],
    ValueChanged<ImageRecord>? onCutoutRecord,
    ValueChanged<String>? edit,
    ValueChanged<String>? cutout,
  }) async {
    tester.view.physicalSize = narrow
        ? const Size(360, 720)
        : const Size(1100, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          initialImageRecordsProvider.overrideWithValue([record]),
          imageRecordDaoProvider.overrideWithValue(dao),
          imageSaveServiceProvider.overrideWithValue(saver),
          layerExportServiceProvider.overrideWithValue(exporter),
        ],
        child: MaterialApp(
          home: replacement != null
              ? ValueListenableBuilder<List<ImageRecord>>(
                  valueListenable: replacement,
                  builder: (_, list, _) =>
                      ImagePreviewPage(record: list.first, records: list),
                )
              : ImagePreviewPage(
                  record: record,
                  records: records,
                  onCutoutRecord: onCutoutRecord,
                  onEditLayerPath: edit,
                  onCutoutLayerPath: cutout,
                ),
        ),
      ),
    );
    await flushFileReads(tester);
    await tester.tap(find.byTooltip('图层'));
    await tester.pump();
    await flushFileReads(tester);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'cutout follows the current gallery page and each backdrop is independent',
    (tester) async {
      final other = raster.copyWith(
        id: 'other',
        layers: const [],
        layerMode: 'none',
        background: 'opaque',
        resultImagePath: raster.layers.last.filePath,
      );
      ImageRecord? cutout;
      await open(
        tester,
        raster,
        records: [raster, other],
        onCutoutRecord: (r) => cutout = r,
      );
      final gallery = tester.widget<PhotoViewGallery>(
        find.byType(PhotoViewGallery),
      );
      gallery.pageController!.jumpToPage(1);
      await tester.pump();
      await flushFileReads(tester);
      await tester.pumpAndSettle();
      expect(find.byType(LayerInspectorPanel), findsNothing);
      expect(find.byType(CheckerboardBackground), findsNothing);
      expect(find.byTooltip('保存到本地'), findsOneWidget);
      await tester.tap(find.byTooltip('一键抠图'));
      await tester.pumpAndSettle();
      expect(cutout!.id, other.id);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('save and cutout use the selected source layer', (tester) async {
    String? path;
    await open(tester, raster, cutout: (value) => path = value);
    await tester.tap(find.text('前景'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存此层'));
    await flushFileReads(tester);
    await tester.pumpAndSettle();
    final file = File(raster.layers.last.filePath);
    expect(saver.files.values.single, file.readAsBytesSync());
    await tester.tap(find.text('以此抠图'));
    await tester.pumpAndSettle();
    expect(path, file.path);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'desktop layer edits persist in imageList while solo stays local',
    (tester) async {
      await open(tester, raster);
      final inspector = find.byType(LayerInspectorPanel);
      expect(inspector, findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('栅格分层 · 3 层'), findsOneWidget);
      expect(find.text('透明背景'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('前景')).dy,
        lessThan(tester.getTopLeft(find.text('背景')).dy),
      );
      expect(find.text('60×80'), findsOneWidget);
      final gallery = tester.widget<PhotoViewGallery>(
        find.byType(PhotoViewGallery),
      );
      expect(
        gallery
            .builder!(tester.element(find.byType(PhotoViewGallery)), 0)
            .childSize,
        const Size(120, 80),
      );
      expect(
        tester
            .widget<Positioned>(find.byKey(const Key('preview-layer-layer1')))
            .width,
        60,
      );
      await tester.tap(find.byKey(const Key('solo-layer1')));
      await tester.pump();
      expect(find.byKey(const Key('preview-layer-layer2')), findsNothing);
      expect(find.byKey(const Key('preview-layer-layer1')), findsOneWidget);
      expect(dao.writes, isEmpty);
      await tester.tap(find.byKey(const Key('solo-layer1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('visibility-layer0')));
      await tester.pump();
      expect(find.byKey(const Key('preview-layer-layer0')), findsNothing);
      await waitForEdit(tester, 1);
      expect(dao.writes.last.layers.first.visible, isFalse);
      await tester.tap(find.byKey(const Key('up-layer1')));
      await tester.pump();
      expect(
        tester.getTopLeft(find.text('树')).dy,
        lessThan(tester.getTopLeft(find.text('前景')).dy),
      );
      await waitForEdit(tester, 2);
      expect(dao.writes.last.layers[1].order, 2);
      await tester.tap(find.text('树'));
      await tester.pumpAndSettle();
      expect(find.text('保存此层'), findsOneWidget);
      await tester.tap(find.byType(Slider));
      await tester.pumpAndSettle();
      await waitForEdit(tester, 3);
      final container = ProviderScope.containerOf(tester.element(inspector));
      expect(
        container.read(imageListProvider).single.layers[1].opacity,
        closeTo(.5, .03),
      );
      await tester.tap(find.text('导出 PSD'));
      await tester.pumpAndSettle();
      expect(exporter.psdLayers!.last.name, '树');
      expect(exporter.psdLayers!.first.visible, isFalse);
      expect(saver.files.keys.single, 'mint-image-demo.psd');
      expect(find.textContaining('saved/mint-image-demo.psd'), findsOneWidget);
      await tester.tap(find.text('重置'));
      await tester.pumpAndSettle();
      await waitForEdit(tester, 4);
      expect(dao.writes.last.layers.map((l) => l.order), [0, 1, 2]);
      expect(
        dao.writes.last.layers.every((l) => l.visible && l.opacity == 1),
        isTrue,
      );
      await flushFileReads(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('mobile sheet survives a replacement list with the same record', (
    tester,
  ) async {
    final replacement = ValueNotifier([raster]);
    addTearDown(replacement.dispose);
    await open(tester, raster, narrow: true, replacement: replacement);
    replacement.value = [raster.copyWith(isFavorite: true)];
    await tester.pump();
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(find.byKey(const Key('visibility-layer2')));
    await waitForEdit(tester, 1);
    expect(dao.writes.single.layers.last.visible, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('disposed inspector ignores delayed edits and commits', () {
    final controller = LayerInspectorController(
      record: raster,
      onLayersChanged: (_) => fail('late commit'),
    );
    final layer = raster.layers.first;
    controller.dispose();
    controller.select(layer);
    controller.setOpacity(layer, .1);
    controller.toggleLayer(layer);
    controller.move(layer, 1);
    controller.solo(layer);
    controller.reset();
    controller.commit();
    expect(controller.orderedLayers.first, layer);
    expect(controller.selectedId, isNull);
    expect(controller.soloId, isNull);
  });

  testWidgets(
    'failed DAO write reverts preview, file and image list together',
    (tester) async {
      dao.fail = true;
      ImageRecord? cutout;
      await open(tester, raster, onCutoutRecord: (r) => cutout = r);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LayerInspectorPanel)),
      );
      await tester.tap(find.byKey(const Key('visibility-layer0')));
      await waitForEdit(tester, 1);
      expect(find.textContaining('injected write failure'), findsOneWidget);
      expect(container.read(imageListProvider).single, same(raster));
      expect(find.byKey(const Key('preview-layer-layer0')), findsOneWidget);
      expect(
        dir
            .listSync(recursive: true)
            .where((f) => f.path.contains('_composite_')),
        isEmpty,
      );
      await tester.tap(find.byTooltip('一键抠图'));
      await tester.pumpAndSettle();
      expect(cutout, same(raster));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'narrow preview uses a sheet and forwards the selected layer path',
    (tester) async {
      String? edited;
      await open(tester, raster, narrow: true, edit: (path) => edited = path);
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.tap(find.text('前景'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('以此改图'));
      await tester.pumpAndSettle();
      expect(edited, raster.layers.last.filePath);
      expect(find.byType(BottomSheet), findsNothing);
      final backdrop = find.byKey(const Key('preview-backdrop-button'));
      expect(
        tester
            .widget<CheckerboardBackground>(find.byType(CheckerboardBackground))
            .style,
        CheckerboardStyle.dark,
      );
      await tester.tap(backdrop);
      await tester.pumpAndSettle();
      expect(find.byType(CheckerboardBackground), findsNothing);
      expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
      await tester.tap(find.byTooltip('导出图层'));
      await tester.pumpAndSettle();
      expect(find.text('保存合图 PNG'), findsOneWidget);
      expect(find.text('导出全部图层 ZIP'), findsOneWidget);
      await flushFileReads(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'SVG nodes change the live vector and saved SVG and ZIP without modifying the original',
    (tester) async {
      await open(tester, vector);
      expect(find.text('caption'), findsOneWidget);
      expect(find.text('矢量图 (SVG)'), findsOneWidget);
      await tester.tap(find.text('扁平预览 (PNG)'));
      await tester.pumpAndSettle();
      expect(find.byType(SvgPicture), findsNothing);
      await tester.tap(find.byKey(const Key('svg-visibility-art')));
      await tester.pumpAndSettle();
      expect(find.byType(SvgPicture), findsOneWidget);
      await tester.tap(find.byTooltip('编辑文字'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Mint & Lime');
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      final loader =
          tester.widget<SvgPicture>(find.byType(SvgPicture)).bytesLoader
              as SvgStringLoader;
      final xml = loader.provideSvg(null);
      expect(xml, contains('Mint &amp; Lime'));
      expect(xml, contains('display="none"'));
      await tester.tap(find.text('保存 SVG'));
      await tester.pumpAndSettle();
      expect(utf8.decode(saver.files['mint-image-vector.svg']!), xml);
      await tester.tap(find.text('导出 ZIP'));
      await tester.pumpAndSettle();
      expect(exporter.zipSvg, xml);
      expect(
        File(vector.resultImagePath!).readAsStringSync(),
        isNot(contains('Lime')),
      );
      await tester.tap(find.text('重置修改'));
      await tester.pumpAndSettle();
      expect(find.text('重置修改'), findsNothing);
      expect(find.text('Mint'), findsOneWidget);
      await flushFileReads(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
