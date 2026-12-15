import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

class LayerCompositeInput {
  const LayerCompositeInput({
    required this.bytes,
    this.visible = true,
    this.opacity = 1,
  });
  final Uint8List bytes;
  final bool visible;
  final double opacity;
}

typedef CompositePng = ({Uint8List pngBytes, int width, int height});

class LayerCompositorService {
  const LayerCompositorService();

  Future<CompositePng> compositeRasterLayers(
    List<LayerCompositeInput> layers,
  ) => Isolate.run(() {
    if (layers.isEmpty) throw const FormatException('没有可合成的图层。');
    final decoded = decodeLayers(layers);
    final width = decoded.width, height = decoded.height;
    final canvas = img.Image(width: width, height: height, numChannels: 4);
    for (final (i, layer) in layers.indexed) {
      if (layer.visible) blendRgba(canvas, decoded.images[i], layer.opacity);
    }
    return (pngBytes: img.encodePng(canvas), width: width, height: height);
  });

  Future<Uint8List> compositeMarkupGuide(
    String referencePath,
    String markupPath,
  ) => Isolate.run(() {
    final canvas = decodeRgba(File(referencePath).readAsBytesSync());
    final guide = decodeRgba(File(markupPath).readAsBytesSync());
    if (canvas.width != guide.width || canvas.height != guide.height) {
      throw const FormatException('标注图尺寸需与第一张参考图一致。');
    }
    blendRgba(canvas, guide, 1);
    return img.encodePng(canvas);
  });

  (int, int)? readImageSizeFromBytes(Uint8List bytes) {
    final decoder = img.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) return null;
    if (decoder is img.JpegDecoder) {
      final orientation = img.decodeJpgExif(bytes)?.imageIfd.orientation ?? 1;
      if (orientation >= 5 && orientation <= 8) {
        return (info.height, info.width);
      }
    } else if (decoder is img.WebPDecoder) {
      final image = img.decodeWebP(bytes, frame: 0);
      if (image == null) return null;
      final orientation = image.exif.imageIfd.orientation ?? 1;
      if (orientation >= 5 && orientation <= 8) {
        return (image.height, image.width);
      }
      return (image.width, image.height);
    }
    return (info.width, info.height);
  }

  /// Keep the canvas stable across visibility edits and use oriented dimensions.
  static ({List<img.Image> images, int width, int height}) decodeLayers(
    List<LayerCompositeInput> layers,
  ) {
    final images = [for (final layer in layers) decodeRgba(layer.bytes)];
    return (
      images: images,
      width: images.map((image) => image.width).reduce(math.max),
      height: images.map((image) => image.height).reduce(math.max),
    );
  }

  /// Shared by the PNG and PSD workers. Inputs use straight, 8-bit RGBA.
  static img.Image decodeRgba(Uint8List bytes) {
    final decoded = img.decodeImage(bytes, frame: 0);
    if (decoded == null) throw const FormatException('图层图片解码失败。');
    final oriented = decoded.exif.imageIfd.hasOrientation
        ? img.bakeOrientation(decoded)
        : decoded;
    if (!oriented.hasPalette &&
        oriented.format == img.Format.uint8 &&
        oriented.numChannels == 4) {
      return oriented;
    }
    return oriented.convert(format: img.Format.uint8, numChannels: 4);
  }

  static void blendRgba(img.Image canvas, img.Image source, double opacity) {
    final weight = opacity.clamp(0.0, 1.0);
    if (weight == 0) return;
    final src = source.toUint8List(), dst = canvas.toUint8List();
    final width = math.min(source.width, canvas.width);
    final height = math.min(source.height, canvas.height);
    for (var y = 0; y < height; y++) {
      var s = y * source.width * 4, d = y * canvas.width * 4;
      for (var x = 0; x < width; x++, s += 4, d += 4) {
        final alpha = src[s + 3] * weight;
        if (alpha == 0) continue;
        final remaining = dst[d + 3] * (1 - alpha / 255);
        final out = alpha + remaining;
        for (var c = 0; c < 3; c++) {
          dst[d + c] = ((src[s + c] * alpha + dst[d + c] * remaining) / out)
              .round();
        }
        dst[d + 3] = out.round();
      }
    }
  }
}
