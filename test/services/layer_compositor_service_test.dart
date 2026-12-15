import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mint_image/core/services/layer_compositor_service.dart';
import 'package:mint_image/core/services/psd_export_service.dart';

void main() {
  const compositor = LayerCompositorService();
  final blue = img.encodePng(
    img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 0, 0, 255, 128),
  );
  final red = img.encodePng(
    img.Image(width: 1, height: 2, numChannels: 4)
      ..setPixelRgba(0, 0, 255, 0, 0, 255)
      ..setPixelRgba(0, 1, 255, 0, 0, 64),
  );
  test(
    'source over blends straight alpha, aligns origins and leaves gaps transparent',
    () async {
      final result = await compositor.compositeRasterLayers([
        LayerCompositeInput(bytes: blue),
        LayerCompositeInput(bytes: red, opacity: 0.5),
      ]);
      expect((result.width, result.height), (2, 2));
      final image = img.decodePng(result.pngBytes)!;
      expect(image.getPixel(0, 0).toList(), [170, 0, 85, 192]);
      expect(image.getPixel(0, 1).toList(), [255, 0, 0, 32]);
      expect(image.getPixel(1, 1).a, 0);
      expect(compositor.readImageSizeFromBytes(result.pngBytes), (2, 2));
      expect(compositor.readImageSizeFromBytes(Uint8List(16)), isNull);
    },
  );
  test(
    'hidden layers keep the PNG and PSD canvas stable even when all are hidden',
    () async {
      for (final visible in [true, false]) {
        final result = await compositor.compositeRasterLayers([
          LayerCompositeInput(bytes: blue, visible: visible),
          LayerCompositeInput(bytes: red, visible: false),
        ]);
        expect((result.width, result.height), (2, 2));
        final psd = await const PsdExportService().encodePsdFromRasterLayers([
          PsdLayerInput(name: 'blue', bytes: blue, visible: visible),
          PsdLayerInput(name: 'red', bytes: red, visible: false),
        ]);
        final decoded = img.PsdDecoder().decode(psd)!;
        expect((decoded.width, decoded.height), (result.width, result.height));
        expect(
          img.decodePng(result.pngBytes)!.getPixel(0, 0).a,
          visible ? 128 : 0,
        );
      }
    },
  );
  for (final orientation in [6, 8]) {
    test(
      'oriented WebP $orientation keeps the same dimensions and pixels in PNG and PSD',
      () async {
        final image = img.Image(width: 3, height: 2, numChannels: 4)
          ..setPixelRgba(0, 0, 255, 0, 0, 255);
        image.exif.imageIfd.orientation = orientation;
        final bytes = img.encodeWebP(image);
        expect(compositor.readImageSizeFromBytes(bytes), (2, 3));
        final layers = [PsdLayerInput(name: 'rotated', bytes: bytes)];
        final png = await compositor.compositeRasterLayers(layers);
        final psd = await const PsdExportService().encodePsdFromRasterLayers(
          layers,
        );
        for (final decoded in [
          img.decodePng(png.pngBytes)!,
          img.PsdDecoder().decode(psd)!,
        ]) {
          expect((decoded.width, decoded.height), (2, 3));
          expect(
            decoded
                .getPixel(orientation == 6 ? 1 : 0, orientation == 6 ? 0 : 2)
                .a,
            255,
          );
        }
      },
    );
  }
  test('invalid JPEG orientation does not swap dimensions', () {
    final image = img.Image(width: 5, height: 3);
    image.exif.imageIfd.orientation = 9;
    expect(compositor.readImageSizeFromBytes(img.encodeJpg(image)), (5, 3));
  });
  test('empty layer list fails clearly', () async {
    await expectLater(
      compositor.compositeRasterLayers([]),
      throwsFormatException,
    );
  });
}
