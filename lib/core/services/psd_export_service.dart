import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/image_record.dart';
import 'layer_compositor_service.dart';
import 'svg_layer_service.dart';

class PsdLayerInput extends LayerCompositeInput {
  const PsdLayerInput({
    required this.name,
    required super.bytes,
    super.visible,
    super.opacity,
  });
  final String name;
}

class PsdExportService {
  const PsdExportService();

  Future<Uint8List> encodePsdFromRasterLayers(List<PsdLayerInput> layers) =>
      Isolate.run(() => _encode(layers));

  Future<Uint8List> encodePsdFromSvgRecord(
    ImageRecord record, {
    Uint8List? renderedPreview,
  }) => Isolate.run(() {
    final svg = File(record.resultImagePath!).readAsStringSync();
    final images = const SvgLayerService().extractEmbeddedSvgImages(svg);
    final previewPath = record.previewImagePath;
    final preview =
        renderedPreview ??
        (previewPath == null ? null : File(previewPath).readAsBytesSync());
    // Embedded resources may be transformed in SVG. Keep them independently
    // accessible without obscuring the model's rendered reference.
    return _encode([
      if (preview != null) PsdLayerInput(name: '合图预览', bytes: preview),
      for (final image in images)
        if (img.findDecoderForData(image.bytes) != null)
          PsdLayerInput(
            name: image.name,
            bytes: image.bytes,
            visible: preview == null,
          ),
    ]);
  });
}

class _Writer {
  final _bytes = BytesBuilder(copy: false);
  int get length => _bytes.length;
  void bytes(List<int> data) => _bytes.add(data);
  void ascii(String text) => bytes(text.codeUnits);
  void byte(int value) => _bytes.addByte(value);
  void u16(int value) =>
      bytes((ByteData(2)..setUint16(0, value)).buffer.asUint8List());
  void u32(int value) =>
      bytes((ByteData(4)..setUint32(0, value)).buffer.asUint8List());
  void align(int multiple) {
    while (length % multiple != 0) {
      byte(0);
    }
  }

  Uint8List take() => _bytes.takeBytes();
}

Uint8List _encode(List<PsdLayerInput> layers) {
  if (layers.isEmpty || layers.length > 32767) {
    throw const FormatException('没有可导出的位图图层或预览图，或图层数超出 PSD 限制。');
  }
  final decoded = LayerCompositorService.decodeLayers(layers);
  final width = decoded.width, height = decoded.height;
  if (width > 30000 || height > 30000) {
    throw const FormatException('PSD v1 宽高不能超过 30000 像素。');
  }
  final canvas = img.Image(width: width, height: height, numChannels: 4);
  final records = _Writer()..u16(-layers.length);
  final channels = <Uint8List>[];
  var pixelLength = 0;
  for (final (i, layer) in layers.indexed) {
    final image = decoded.images[i];
    if (layer.visible) {
      LayerCompositorService.blendRgba(canvas, image, layer.opacity);
    }
    records
      ..u32(0)
      ..u32(0)
      ..u32(height)
      ..u32(width)
      ..u16(4);
    for (final id in const [-1, 0, 1, 2]) {
      final channel = _channelData(image, width, height, [id < 0 ? 3 : id]);
      records
        ..u16(id)
        ..u32(channel.length);
      channels.add(channel);
      pixelLength += channel.length;
    }
    final extra = _layerExtra(layer.name);
    records
      ..ascii('8BIMnorm')
      ..byte((layer.opacity.clamp(0, 1) * 255).round())
      ..byte(0)
      ..byte(layer.visible ? 0 : 2)
      ..byte(0)
      ..u32(extra.length)
      ..bytes(extra);
  }
  final layerLength = records.length + pixelLength;
  final padded = layerLength + (layerLength & 1);
  if (padded + 8 > 0xffffffff) throw const FormatException('PSD 图层数据超出文件格式限制。');
  final output = _Writer()
    ..ascii('8BPS')
    ..u16(1)
    ..bytes(Uint8List(6))
    ..u16(4)
    ..u32(height)
    ..u32(width)
    ..u16(8)
    ..u16(3)
    ..u32(0)
    ..u32(0)
    ..u32(padded + 8)
    ..u32(padded)
    ..bytes(records.take());
  for (final channel in channels) {
    output.bytes(channel);
  }
  output
    ..align(2)
    ..u32(0)
    ..bytes(
      _channelData(_matteOnWhite(canvas), width, height, const [0, 1, 2, 3]),
    );
  return output.take();
}

// PSD's negative layer count signals a transparency channel. Only the
// merged RGB planes use a white matte. Layer channels remain unassociated.
img.Image _matteOnWhite(img.Image canvas) {
  final copy = img.Image.from(canvas);
  final bytes = copy.toUint8List();
  for (var i = 0; i < bytes.length; i += 4) {
    final alpha = bytes[i + 3];
    if (alpha == 255) continue;
    for (var c = i; c < i + 3; c++) {
      bytes[c] = (bytes[c] * alpha + 255 * (255 - alpha) + 127) ~/ 255;
    }
  }
  return copy;
}

Uint8List _layerExtra(String name) {
  final pascal = name.runes
      .take(255)
      .map((c) => c >= 32 && c <= 126 ? c : 63)
      .toList();
  final unicode = _Writer()..u32(name.length);
  for (final unit in name.codeUnits) {
    unicode.u16(unit);
  }
  unicode.align(4);
  return (_Writer()
        ..u32(0)
        ..u32(0)
        ..byte(pascal.length)
        ..bytes(pascal)
        ..align(4)
        ..ascii('8BIMluni')
        ..u32(unicode.length)
        ..bytes(unicode.take()))
      .take();
}

/// All scanline counts precede the planes, including for the merged image.
Uint8List _channelData(
  img.Image image,
  int width,
  int height,
  List<int> planes, {
  bool raw = false,
}) {
  final pixels = image.toUint8List();
  final row = Uint8List(width);
  final counts = ByteData(raw ? 0 : 2 * height * planes.length);
  final data = BytesBuilder(copy: false)
    ..add([0, raw ? 0 : 1])
    ..add(counts.buffer.asUint8List());
  var offset = 0;
  for (final plane in planes) {
    for (var y = 0; y < height; y++) {
      if (y < image.height) {
        var index = y * image.width * 4 + plane;
        for (var x = 0; x < image.width; x++, index += 4) {
          row[x] = pixels[index];
        }
      } else if (y == image.height) {
        row.fillRange(0, width, 0);
      }
      if (raw) {
        data.add(Uint8List.fromList(row));
      } else {
        final packed = encodePackBits(row);
        if (packed.length > 65535) {
          return _channelData(image, width, height, planes, raw: true);
        }
        counts.setUint16(offset, packed.length);
        offset += 2;
        data.add(packed);
      }
    }
  }
  return data.takeBytes();
}

Uint8List encodePackBits(List<int> row) {
  final output = BytesBuilder();
  var i = 0;
  while (i < row.length) {
    final start = i++;
    while (i < row.length && i - start < 128 && row[i] == row[start]) {
      i++;
    }
    if (i - start >= 3) {
      output
        ..addByte(257 - (i - start))
        ..addByte(row[start]);
      continue;
    }
    while (i < row.length && i - start < 128) {
      if (i + 2 < row.length && row[i] == row[i + 1] && row[i] == row[i + 2]) {
        break;
      }
      i++;
    }
    output
      ..addByte(i - start - 1)
      ..add(
        row is Uint8List
            ? Uint8List.sublistView(row, start, i)
            : row.sublist(start, i),
      );
  }
  return output.takeBytes();
}

Uint8List decodePackBits(List<int> data) {
  final output = BytesBuilder();
  var i = 0;
  while (i < data.length) {
    final header = data[i++];
    if (header == 128) continue;
    if (header < 128) {
      final end = i + header + 1;
      if (end > data.length) throw const FormatException('PackBits 字面量不完整。');
      output.add(data.sublist(i, end));
      i = end;
    } else {
      if (i == data.length) throw const FormatException('PackBits 重复值缺失。');
      output.add(List<int>.filled(257 - header, data[i++]));
    }
  }
  return output.takeBytes();
}
