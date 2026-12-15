import 'package:flutter_test/flutter_test.dart';
import 'package:mint_image/core/models/generation_request.dart';
import 'package:mint_image/core/models/settings_model.dart';

void main() {
  test(
    'Gemini validates layered requests without changing old API callers',
    () {
      const gemini = ImageGenerationApiMode.gemini;
      final base = GenerationRequest.fromJson({
        'imagePaths': ['source.png'],
        'markupPath': 'mark.png',
      });
      final svg = base.copyWith(
        outputFormat: ImageOutputFormat.svg,
        layerMode: ImageLayerMode.svg,
      );
      expect(svg.validate(usesResponsesApi: true, apiMode: gemini), isNull);
      expect(
        svg
            .copyWith(imagePaths: [], clearMarkupPath: true)
            .validate(apiMode: gemini),
        isNull,
      );
      expect(svg.validate(), contains('Gemini'));
      expect(
        svg.copyWith(imagePaths: ['ref.SVG']).validate(apiMode: gemini),
        contains('参考图'),
      );
      for (final invalid in [
        base.copyWith(outputFormat: ImageOutputFormat.gif),
        base.copyWith(outputFormat: ImageOutputFormat.svg),
        base.copyWith(complexity: ImageComplexity.low),
        svg.copyWith(svgOptions: const SvgOptions(model: 'author')),
        svg.copyWith(layerCount: 3),
        base.copyWith(layerMode: ImageLayerMode.raster, layerCount: 7),
        base.copyWith(layerMode: ImageLayerMode.raster, layerCount: 2),
      ]) {
        expect(invalid.validate(apiMode: gemini), isNotNull);
      }
      final raster = base.copyWith(
        background: ImageBackground.transparent,
        layerMode: ImageLayerMode.raster,
        layerCount: 3,
        aspectRatio: '2:3',
        imageSize: '4K',
      );
      expect(raster.validate(apiMode: gemini), isNull);
      final restored = GenerationRequest.fromJson(raster.toJson());
      expect(restored.toJson(), raster.toJson());
      final cleared = restored.copyWith(
        clearLayerCount: true,
        clearAspectRatio: true,
        clearImageSize: true,
      );
      expect([
        cleared.layerCount,
        cleared.aspectRatio,
        cleared.imageSize,
      ], everyElement(isNull));
    },
  );

  test(
    'cutout and layering prompts require actual alpha and precise alignment',
    () {
      final prompt = buildCutoutPrompt(userPrompt: 'bottle', hasMarkup: true);
      for (final word in [
        'bottle',
        'marked',
        'RGBA',
        'checkerboard',
        'markup',
      ]) {
        expect(prompt, contains(word));
      }
      final layers = buildRasterLayeringPrompt(
        userPrompt: 'city',
        hasAttachments: false,
      );
      for (final word in [
        'city',
        '3 to 6',
        'Layer 1',
        'inpaint',
        'coordinates',
      ]) {
        expect(layers, contains(word));
      }
    },
  );

  group('GenerationRequest', () {
    for (final format in [ImageOutputFormat.gif, ImageOutputFormat.svg]) {
      test(
        'preserves ${format.label} and animation options in serialized requests',
        () {
          final request = GenerationRequest.fromJson({
            'outputFormat': format.apiValue,
            'frameCount': 24,
            'frameDurationMs': 80,
            'complexity': 'low',
          });
          final restored = GenerationRequest.fromJson(request.toJson());
          expect(restored.outputFormat, format);
          expect(restored.frameCount, 24);
          expect(restored.frameDurationMs, 80);
          expect(restored.complexity, ImageComplexity.low);
          expect(restored.copyWith(prompt: 'new').frameCount, 24);
        },
      );
    }
    test('serializes and deserializes correctly', () {
      const request = GenerationRequest(
        prompt: 'a futuristic skyline at sunrise',
        imagePaths: ['C:/tmp/source.png'],
        sizePreset: SizePreset.custom,
        customWidth: 2048,
        customHeight: 1152,
        quality: ImageQuality.high,
        outputFormat: ImageOutputFormat.webp,
        count: 3,
        apiProfileId: 'profile-1',
      );

      final restored = GenerationRequest.fromJson(request.toJson());

      expect(restored.prompt, request.prompt);
      expect(restored.imagePaths, request.imagePaths);
      expect(restored.sizePreset, SizePreset.custom);
      expect(restored.customWidth, 2048);
      expect(restored.customHeight, 1152);
      expect(restored.quality, ImageQuality.high);
      expect(restored.outputFormat, ImageOutputFormat.webp);
      expect(restored.count, 3);
      expect(restored.apiProfileId, 'profile-1');
      expect(restored.apiSize, '2048x1152');
    });

    test('maps presets to OpenAI-compatible size strings', () {
      const square = GenerationRequest(
        prompt: 'test',
        imagePaths: [],
        sizePreset: SizePreset.square1k,
        customWidth: 1024,
        customHeight: 1024,
        quality: ImageQuality.auto,
        count: 1,
        apiProfileId: 'default',
      );

      const wide4k = GenerationRequest(
        prompt: 'test',
        imagePaths: [],
        sizePreset: SizePreset.wide4k,
        customWidth: 1024,
        customHeight: 1024,
        quality: ImageQuality.auto,
        count: 1,
        apiProfileId: 'default',
      );

      expect(square.apiSize, '1024x1024');
      expect(wide4k.apiSize, '3840x2160');
    });

    test('falls back to auto quality for unknown or missing values', () {
      final unknownQuality = GenerationRequest.fromJson({
        'prompt': 'test',
        'imagePaths': const <String>[],
        'sizePreset': SizePreset.square1k.storageKey,
        'customWidth': 1024,
        'customHeight': 1024,
        'quality': 'unexpected',
        'count': 1,
        'apiProfileId': 'default',
      });
      final missingQuality = GenerationRequest.fromJson({
        'prompt': 'test',
        'imagePaths': const <String>[],
        'sizePreset': SizePreset.square1k.storageKey,
        'customWidth': 1024,
        'customHeight': 1024,
        'count': 1,
        'apiProfileId': 'default',
      });

      expect(unknownQuality.quality, ImageQuality.auto);
      expect(missingQuality.quality, ImageQuality.auto);
    });

    test('falls back to png output format for unknown or missing values', () {
      final unknownFormat = GenerationRequest.fromJson({
        'prompt': 'test',
        'imagePaths': const <String>[],
        'sizePreset': SizePreset.square1k.storageKey,
        'customWidth': 1024,
        'customHeight': 1024,
        'quality': ImageQuality.auto.apiValue,
        'outputFormat': 'unsupported',
        'count': 1,
        'apiProfileId': 'default',
      });
      final missingFormat = GenerationRequest.fromJson({
        'prompt': 'test',
        'imagePaths': const <String>[],
        'sizePreset': SizePreset.square1k.storageKey,
        'customWidth': 1024,
        'customHeight': 1024,
        'quality': ImageQuality.auto.apiValue,
        'count': 1,
        'apiProfileId': 'default',
      });

      expect(unknownFormat.outputFormat, ImageOutputFormat.png);
      expect(missingFormat.outputFormat, ImageOutputFormat.png);
    });
  });
}
