import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../api/openai_client.dart';
import '../models/encoded_image_format.dart';
import '../models/generation_request.dart';
import '../models/generation_result.dart';
import '../models/image_layer.dart';

import 'layer_compositor_service.dart';

class StoredImageResult {
  const StoredImageResult({
    required this.localPath,
    required this.imageUrl,
    this.outputFormat,
    this.layers = const [],
    this.layerMode = ImageLayerMode.none,
    this.previewImagePath,
  });

  final String? localPath;
  final String? imageUrl;
  final String? outputFormat;
  final List<ImageLayer> layers;
  final ImageLayerMode layerMode;
  final String? previewImagePath;
}

class ImageStorageService {
  const ImageStorageService({this.compositor = const LayerCompositorService()});
  final LayerCompositorService compositor;

  Future<File> writeRasterComposite(
    String recordId,
    int revision,
    List<ImageLayer> layers,
  ) async {
    final ordered = [...layers]..sort((a, b) => a.order.compareTo(b.order));
    final result = await compositor.compositeRasterLayers([
      for (final layer in ordered)
        LayerCompositeInput(
          bytes: await File(layer.filePath).readAsBytes(),
          opacity: layer.opacity,
          visible: layer.visible,
        ),
    ]);
    final root = await _ensureOutputDirectory();
    final safeId = recordId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = File(
      p.join(
        root.path,
        '${safeId}_composite_${revision}_${const Uuid().v4()}.png',
      ),
    );
    await file.create(exclusive: true);
    try {
      return await file.writeAsBytes(result.pngBytes, flush: true);
    } catch (_) {
      await file.delete();
      rethrow;
    }
  }

  Future<StoredImageResult> storeLayeredResults(
    String recordId,
    List<GenerationResult> results, {
    required ImageLayerMode layerMode,
  }) async {
    if (results.isEmpty) throw const FormatException('没有可存储的图层。');
    final inputs = <({GenerationResult result, Uint8List bytes, bool svg})>[];
    for (final result in results) {
      final raw = result.b64Json?.trim();
      final url = result.imageUrl;
      final downloaded = (raw == null || raw.isEmpty) && url != null
          ? await _download(url)
          : null;
      final bytes =
          downloaded?.bytes ??
          (raw == null || raw.isEmpty ? null : _decodeInline(raw));
      if (bytes == null) throw const FormatException('无法下载图层。');
      final format = encodedImageExtension(bytes);
      if (format == null) throw const FormatException('返回的图层不是有效的图像。');
      final pngOrSvg = format == 'svg' || format == 'png'
          ? bytes
          : await Isolate.run(
              () => img.encodePng(LayerCompositorService.decodeRgba(bytes)),
            );
      inputs.add((result: result, bytes: pngOrSvg, svg: format == 'svg'));
    }
    final hasSvg = inputs.any((entry) => entry.svg);
    if (layerMode == ImageLayerMode.svg && !hasSvg) {
      throw const MissingImageDataException(
        '接口没有返回可编辑的 SVG 分层文档，仅返回了位图内容，请检查模型是否为 gemini-nano-banana-3。',
      );
    }
    final root = await _ensureOutputDirectory();
    final folder = await Directory(
      p.join(root.path, '${recordId}_layers'),
    ).create(recursive: true);
    final layers = <ImageLayer>[];
    final raster = <LayerCompositeInput>[];
    String? preview, document;
    for (final (index, entry) in inputs.indexed) {
      final key = index.toString().padLeft(2, '0');
      final kind = entry.svg
          ? ImageLayerKind.svg
          : hasSvg && preview == null
          ? ImageLayerKind.composite
          : !hasSvg && index == 0 && inputs.length > 1
          ? ImageLayerKind.background
          : ImageLayerKind.raster;
      final bytes = entry.bytes;
      final size = entry.svg ? null : compositor.readImageSizeFromBytes(bytes);
      final path = entry.svg && document == null
          ? p.join(root.path, '$recordId.svg')
          : p.join(
              folder.path,
              kind == ImageLayerKind.composite
                  ? 'preview.png'
                  : 'layer_$key.${entry.svg ? "svg" : "png"}',
            );
      await File(path).writeAsBytes(bytes, flush: true);
      if (entry.svg) document ??= path;
      if (kind == ImageLayerKind.composite) preview = path;
      if (!hasSvg) raster.add(LayerCompositeInput(bytes: bytes));
      layers.add(
        ImageLayer(
          id: '${recordId}_$key',
          name:
              entry.result.label ??
              (kind == ImageLayerKind.raster ? '图层 ${index + 1}' : kind.label),
          kind: kind,
          order: index,
          filePath: path,
          mimeType: entry.svg ? 'image/svg+xml' : 'image/png',
          width: size?.$1,
          height: size?.$2,
        ),
      );
    }
    if (document != null) {
      return StoredImageResult(
        localPath: document,
        imageUrl: null,
        outputFormat: 'svg',
        layers: layers,
        layerMode: ImageLayerMode.svg,
        previewImagePath: preview,
      );
    }
    final composite = await compositor.compositeRasterLayers(raster);
    final output = await File(
      p.join(root.path, '$recordId.png'),
    ).writeAsBytes(composite.pngBytes, flush: true);
    return StoredImageResult(
      localPath: output.path,
      imageUrl: null,
      outputFormat: 'png',
      layers: layers,
      layerMode: ImageLayerMode.raster,
    );
  }

  Future<StoredImageResult> storeResult(
    String recordId,
    GenerationResult result, {
    String fileExtension = 'png',
  }) async {
    final outputDirectory = await _ensureOutputDirectory();

    if (result.b64Json != null && result.b64Json!.isNotEmpty) {
      final raw = result.b64Json!.trim();
      final bytes = _decodeInline(raw);
      final extension = encodedImageExtension(bytes) ?? fileExtension;
      final file = File(p.join(outputDirectory.path, '$recordId.$extension'));
      await file.writeAsBytes(bytes, flush: true);

      return StoredImageResult(
        localPath: file.path,
        imageUrl: result.imageUrl,
        outputFormat: extension,
      );
    }

    if (result.imageUrl != null && result.imageUrl!.isNotEmpty) {
      final localPath = await _downloadFromUrl(
        outputDirectory: outputDirectory,
        recordId: recordId,
        imageUrl: result.imageUrl!,
        fileExtension: fileExtension,
      );

      return StoredImageResult(
        localPath: localPath,
        imageUrl: localPath == null ? result.imageUrl : null,
        outputFormat: localPath == null
            ? null
            : p.extension(localPath).substring(1),
      );
    }

    return StoredImageResult(localPath: null, imageUrl: result.imageUrl);
  }

  Future<Directory> _ensureOutputDirectory() async {
    final directory = await getApplicationDocumentsDirectory();
    final outputDirectory = Directory(
      p.join(directory.path, 'generated_images'),
    );
    await outputDirectory.create(recursive: true);
    return outputDirectory;
  }

  Uint8List _decodeInline(String raw) => raw.startsWith('data:')
      ? UriData.parse(raw).contentAsBytes()
      : base64Decode(raw);

  Future<({Uint8List bytes, ContentType? type})?> _download(
    String imageUrl,
  ) async {
    final client = HttpClient();
    try {
      final response = await (await client.getUrl(Uri.parse(imageUrl))).close();
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      return (
        bytes: await consolidateHttpClientResponseBytes(response),
        type: response.headers.contentType,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> _downloadFromUrl({
    required Directory outputDirectory,
    required String recordId,
    required String imageUrl,
    required String fileExtension,
  }) async {
    try {
      final download = await _download(imageUrl);
      if (download == null) return null;
      final bytes = download.bytes;
      final extension =
          encodedImageExtension(bytes) ??
          _resolveExtension(imageUrl, download.type, fileExtension);
      final file = File(p.join(outputDirectory.path, '$recordId.$extension'));
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  String _resolveExtension(
    String imageUrl,
    ContentType? contentType,
    String fallback,
  ) {
    final uri = Uri.tryParse(imageUrl);
    final path = uri?.path ?? imageUrl;
    final parsedExtension = p.extension(path).replaceFirst('.', '').trim();
    if (parsedExtension.isNotEmpty && parsedExtension.length <= 5) {
      return parsedExtension;
    }

    return switch (contentType?.mimeType.toLowerCase()) {
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      'image/webp' => 'webp',
      'image/gif' => 'gif',
      'image/svg+xml' => 'svg',
      _ => fallback,
    };
  }
}
