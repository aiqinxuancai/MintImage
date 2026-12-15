import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mint_image/core/services/psd_export_service.dart';

void main() {
  test(
    'merged PSD is white-matted while layer channels retain straight RGBA',
    () async {
      const pixels = [
        [33, 64, 99, 0],
        [255, 0, 255, 1],
        [200, 150, 130, 128],
        [32, 94, 201, 254],
        [200, 150, 130, 255],
      ];
      final image = img.Image(width: pixels.length, height: 1, numChannels: 4);
      for (final (x, p) in pixels.indexed) {
        image.setPixelRgba(x, 0, p[0], p[1], p[2], p[3]);
      }
      final bytes = await const PsdExportService().encodePsdFromRasterLayers([
        PsdLayerInput(name: 'alpha', bytes: img.encodePng(image)),
      ]);
      final decoder = img.PsdDecoder();
      final merged = decoder.decode(bytes)!;
      final psd = decoder.info!;
      final layer = psd.layers.single;
      for (final (x, pixel) in pixels.indexed) {
        final a = pixel[3];
        final expected = a == 0 ? [255, 255, 255, 0] : pixel;
        final actual = merged.getPixel(x, 0).toList();
        for (var c = 0; c < 4; c++) {
          expect(actual[c], closeTo(expected[c], c == 3 ? 0 : 1));
          expect(
            psd.mergeImageChannels[c].data![x],
            c == 3 ? a : (pixel[c] * a + 255 * (255 - a) + 127) ~/ 255,
          );
          expect(layer.channels[[1, 2, 3, 0][c]].data![x], pixel[c]);
        }
      }
    },
  );

  test(
    'PackBits handles runs, literal boundaries, no-op and malformed packets',
    () {
      expect(encodePackBits([7, 7, 7, 2, 1]), [254, 7, 1, 2, 1]);
      expect(decodePackBits([128, 255, 9]), [9, 9]);
      expect(() => decodePackBits([2, 1]), throwsFormatException);
      expect(() => decodePackBits([254]), throwsFormatException);
      final random = Random(4);
      for (final n in [0, 1, 2, 3, 127, 128, 129, 256, 8192]) {
        for (final row in [
          List.filled(n, 255),
          List.generate(n, (i) => i % 255),
          List.generate(n, (i) => random.nextInt(4)),
        ]) {
          expect(decodePackBits(encodePackBits(row)), row);
        }
      }
    },
  );

  test(
    'PSD v1 records, Unicode, RLE planes and merged pixels read back exactly',
    () async {
      final bottom = img.Image(width: 3, height: 2, numChannels: 4);
      final top = img.Image(width: 3, height: 2, numChannels: 4);
      for (var i = 0; i < 6; i++) {
        bottom.setPixelRgba(i % 3, i ~/ 3, 20, 40, 60, 255);
        top.setPixelRgba(i % 3, i ~/ 3, 220, 120, 60, 2 * i);
      }
      final layers = [
        PsdLayerInput(name: '背景', bytes: img.encodePng(bottom)),
        PsdLayerInput(name: '猫🐈', bytes: img.encodePng(top), opacity: 0.5),
        PsdLayerInput(
          name: 'Hidden',
          bytes: img.encodePng(bottom),
          visible: false,
        ),
      ];
      final bytes = await const PsdExportService().encodePsdFromRasterLayers(
        layers,
      );
      final reader = ByteData.sublistView(bytes);
      var pos = 0;
      Uint8List take(int count) {
        final start = pos;
        pos += count;
        return Uint8List.sublistView(bytes, start, pos);
      }

      int u16() {
        pos += 2;
        return reader.getUint16(pos - 2);
      }

      int i16() {
        pos += 2;
        return reader.getInt16(pos - 2);
      }

      int u32() {
        pos += 4;
        return reader.getUint32(pos - 4);
      }

      String text(int size) => ascii.decode(take(size));
      expect(text(4), '8BPS');
      expect(u16(), 1);
      expect(take(6), List.filled(6, 0));
      expect([u16(), u32(), u32(), u16(), u16()], [4, 2, 3, 8, 3]);
      expect([u32(), u32()], [0, 0]);
      final sectionEnd = u32() + pos;
      final layerEnd = u32() + pos;
      expect(layerEnd.isEven, isTrue);
      expect(i16(), -3);
      final lengths = <int>[];
      for (final layer in layers) {
        expect([u32(), u32(), u32(), u32(), u16()], [0, 0, 2, 3, 4]);
        for (final id in [-1, 0, 1, 2]) {
          expect(i16(), id);
          lengths.add(u32());
        }
        expect(text(8), '8BIMnorm');
        expect(take(4), [
          (layer.opacity * 255).round(),
          0,
          layer.visible ? 0 : 2,
          0,
        ]);
        final extraEnd = u32() + pos;
        expect([u32(), u32()], [0, 0]);
        final pascalStart = pos;
        final length = take(1).single;
        expect(text(length), isNotEmpty);
        while ((pos - pascalStart) % 4 != 0) {
          expect(take(1).single, 0);
        }
        expect(text(8), '8BIMluni');
        expect(u32() + pos, extraEnd);
        final count = u32();
        expect(
          String.fromCharCodes(List.generate(count, (_) => u16())),
          layer.name,
        );
        expect(take(extraEnd - pos), everyElement(0));
      }
      for (final (index, length) in lengths.indexed) {
        final end = pos + length;
        expect(u16(), 1);
        final counts = [u16(), u16()];
        final decoded = [for (final n in counts) ...decodePackBits(take(n))];
        final src = (index ~/ 4 == 1 ? top : bottom).toUint8List();
        final channel = [3, 0, 1, 2][index % 4];
        expect(decoded, List.generate(6, (i) => src[4 * i + channel]));
        expect(pos, end);
      }
      expect(layerEnd - pos, inInclusiveRange(0, 1));
      expect(take(layerEnd - pos), everyElement(0));
      expect(u32(), 0);
      expect(pos, sectionEnd);
      expect(u16(), 1);
      final counts = List.generate(8, (_) => u16());
      final merged = [for (final n in counts) ...decodePackBits(take(n))];
      expect(merged, [
        for (var i = 0; i < 6; i++) (20 + 200 * i / 255).round(),
        for (var i = 0; i < 6; i++) (40 + 80 * i / 255).round(),
        ...List.filled(6, 60),
        ...List.filled(6, 255),
      ]);
      expect(pos, bytes.length);
    },
  );
}
