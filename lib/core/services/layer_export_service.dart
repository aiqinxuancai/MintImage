import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;

import '../models/image_layer.dart';
import '../models/image_record.dart';
import 'layer_compositor_service.dart';
import 'psd_export_service.dart';
import 'svg_layer_service.dart';

class LayerExportService {
  const LayerExportService({
    this.compositor = const LayerCompositorService(),
    this.psd = const PsdExportService(),
    this.svg = const SvgLayerService(),
    this.renderSvg,
  });

  final LayerCompositorService compositor;
  final PsdExportService psd;
  final SvgLayerService svg;
  final Future<Uint8List> Function(String source)? renderSvg;

  Future<Uint8List?> _preview(
    ImageRecord record,
    String source, {
    bool edited = false,
  }) async {
    final path = record.previewImagePath;
    final renderer = renderSvg;
    if (renderer != null && (edited || path == null)) {
      return renderer(source);
    }
    return path == null ? null : File(path).readAsBytes();
  }

  List<ImageLayer> _ordered(List<ImageLayer> layers) =>
      [...layers]..sort((a, b) => a.order.compareTo(b.order));

  Future<List<PsdLayerInput>> _read(List<ImageLayer> layers) async => [
    for (final layer in _ordered(layers))
      if (layer.kind != ImageLayerKind.svg)
        PsdLayerInput(
          name: layer.name,
          bytes: await File(layer.filePath).readAsBytes(),
          visible: layer.visible,
          opacity: layer.opacity,
        ),
  ];

  Future<Uint8List> exportCompositePngBytes(List<ImageLayer> layers) async {
    final document = layers
        .where((l) => l.kind == ImageLayerKind.svg)
        .firstOrNull;
    if (document != null) {
      final preview = layers
          .where((l) => l.kind == ImageLayerKind.composite)
          .firstOrNull;
      if (preview != null) return File(preview.filePath).readAsBytes();
      final render = renderSvg;
      if (render != null) {
        return render(await File(document.filePath).readAsString());
      }
    }
    return (await compositor.compositeRasterLayers(
      await _read(layers),
    )).pngBytes;
  }

  Future<Uint8List> exportPsdBytes(
    ImageRecord record, {
    List<ImageLayer>? layerOverrides,
  }) async {
    if (record.isSvgLayered) {
      final render = renderSvg;
      final preview = record.previewImagePath == null && render != null
          ? await render(await File(record.resultImagePath!).readAsString())
          : null;
      return psd.encodePsdFromSvgRecord(record, renderedPreview: preview);
    }
    return psd.encodePsdFromRasterLayers(
      await _read(layerOverrides ?? record.layers),
    );
  }

  Future<Uint8List> exportLayersZipBytes(
    ImageRecord record, {
    List<ImageLayer>? layerOverrides,
    String? editedSvgSource,
  }) async {
    final layers = _ordered(layerOverrides ?? record.layers);
    final raster = layers
        .where(
          (l) =>
              l.kind == ImageLayerKind.background ||
              l.kind == ImageLayerKind.raster,
        )
        .toList();
    final inputs = await _read(raster);
    final source = record.isSvgLayered
        ? editedSvgSource ?? await File(record.resultImagePath!).readAsString()
        : null;
    final composite = source == null
        ? (await compositor.compositeRasterLayers(inputs)).pngBytes
        : await _preview(record, source, edited: editedSvgSource != null);
    return Isolate.run(() {
      final archive = Archive();
      final manifest = <Map<String, dynamic>>[];
      if (composite != null) {
        archive.addFile(ArchiveFile.bytes('composite.png', composite));
      }
      void addPng(String name, Uint8List bytes, {ImageLayer? layer}) {
        final safe = String.fromCharCodes(
          name.runes.take(80),
        ).replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
        final path =
            'layers/${(manifest.length + 1).toString().padLeft(2, "0")}_$safe.png';
        archive.addFile(ArchiveFile.bytes(path, bytes));
        manifest.add({
          ...?layer?.toJson(),
          'name': name,
          'filePath': path,
          'mimeType': 'image/png',
        });
      }

      if (source != null) {
        archive.addFile(ArchiveFile.string('layered.svg', source));
        for (final embedded in svg.extractEmbeddedSvgImages(source)) {
          if (img.findDecoderForData(embedded.bytes) == null) continue;
          addPng(
            embedded.name,
            img.encodePng(LayerCompositorService.decodeRgba(embedded.bytes)),
          );
        }
      }
      for (final (index, layer) in raster.indexed) {
        addPng(layer.name, inputs[index].bytes, layer: layer);
      }
      archive.addFile(
        ArchiveFile.string(
          'manifest.json',
          jsonEncode({
            'recordId': record.id,
            'layerMode': record.layerMode,
            'background': record.background,
            if (source != null) 'svg': 'layered.svg',
            if (composite != null) 'composite': 'composite.png',
            'layers': manifest,
          }),
        ),
      );
      return ZipEncoder().encodeBytes(archive);
    });
  }
}
