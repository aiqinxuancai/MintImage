import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mint_image/core/api/api_request_logger.dart';
import 'package:mint_image/core/api/gemini_image_api.dart';
import 'package:mint_image/core/api/image_edit_api.dart';
import 'package:mint_image/core/api/image_generation_api.dart';
import 'package:mint_image/core/api/openai_client.dart';
import 'package:mint_image/core/models/generation_request.dart';
import 'package:mint_image/core/models/gemini_banana_models.dart';
import 'package:mint_image/core/models/image_layer.dart';
import 'package:mint_image/core/models/settings_model.dart';

Map<String, dynamic> _chunk(List<Map<String, dynamic>> parts) => {
  'candidates': [
    {
      'content': {'parts': parts},
    },
  ],
};

Map<String, dynamic> _image(String data) => {
  'inlineData': {'mimeType': 'image/png', 'data': data},
};

class _Logger implements ApiRequestLogger {
  final entries = <String>[];
  @override
  Future<void> logRequest(String title, String details) async =>
      entries.add(details);
  @override
  Future<void> logResponse(String title, String details) async =>
      entries.add(details);
  @override
  Future<void> logError(String title, String details) async =>
      entries.add(details);
}

void main() {
  final profile = ApiProfile.fromJson({
    'apiMode': 'gemini',
    'id': 'g',
    'apiKey': ' fixture ',
  });
  final request = GenerationRequest.fromJson({
    'prompt': 'poster',
    'sizePreset': 'auto',
  });

  test(
    'configuration omits sampling, MIME, default thinking and auto dimensions',
    () async {
      final body = await buildGeminiImageBody(
        request: request,
        profile: profile,
      );
      expect(body['generationConfig'], {
        'responseModalities': ['TEXT', 'IMAGE'],
      });
      final thinking = profile.copyWith(
        geminiThinkingLevel: GeminiThinkingLevel.high,
      );
      Future<Map> config(String model, int width, int height) async =>
          (await buildGeminiImageBody(
            request: request.copyWith(
              sizePreset: SizePreset.custom,
              customWidth: width,
              customHeight: height,
            ),
            profile: (isLegacyNanoBanana1Model(model) ? profile : thinking)
                .copyWith(model: model),
          ))['generationConfig'];
      final legacy = await config('models/gemini-2.5-flash-image', 3840, 2160);
      expect(legacy, {
        'responseModalities': ['TEXT', 'IMAGE'],
        'imageConfig': {'aspectRatio': '16:9'},
      });
      final flash = await config('gemini-3.1-flash-image', 512, 512);
      expect(flash['imageConfig'], {'aspectRatio': '1:1', 'imageSize': '512'});
      expect(flash['thinkingConfig'], {'thinkingLevel': 'HIGH'});
      await expectLater(
        config('gemini-3-pro-image', 512, 512),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        config('gemini-nano-banana-2.1', 8192, 8192),
        throwsA(isA<ApiException>()),
      );
      expect((await config(profile.model, 7680, 4320))['imageConfig'], {
        'aspectRatio': '16:9',
        'imageSize': '8K',
      });
      expect((await config(profile.model, 1234, 567))['imageConfig'], {
        'imageSize': '1234x567',
      });
      final explicit = await buildGeminiImageBody(
        request: request.copyWith(
          aspectRatio: '1:1',
          imageSize: '123x456',
          background: ImageBackground.opaque,
        ),
        profile: profile,
      );
      expect(explicit['generationConfig']['imageConfig'], {
        'imageSize': '123x456',
        'background': 'OPAQUE',
      });
    },
  );

  test(
    'parses non-thought SVG across text fragments and inline SVG with preview',
    () {
      const svg = '<svg><text>中文</text></svg>';
      for (final parts in [
        [
          {'text': '```xml\n<svg><text>'},
          {'text': '中文</text></svg>\n```'},
        ],
        [
          {
            'inlineData': {
              'data': base64Encode(utf8.encode(svg)),
              'mimeType': 'image/svg+xml',
            },
          },
        ],
      ]) {
        final output = parseGeminiImageResults(
          _chunk([
            {'thought': true, 'text': '<svg/>'},
            ...parts,
            _image('preview'),
          ]),
          layerMode: ImageLayerMode.svg,
        );
        expect(output, hasLength(2));
        expect(output.first.mimeType, 'image/svg+xml');
        expect(utf8.decode(base64Decode(output.first.b64Json!)), svg);
        expect(output.last.layerKind, ImageLayerKind.composite);
      }
    },
  );

  test('blocked and missing image responses carry the reason', () {
    for (final code in [
      'SAFETY',
      'IMAGE_SAFETY',
      'NO_IMAGE',
      'RECITATION',
      'PROHIBITED_CONTENT',
    ]) {
      for (final payload in [
        {
          'promptFeedback': {'blockReason': code},
        },
        {
          'candidates': [
            {'finishReason': code},
          ],
        },
      ]) {
        expect(
          () => parseGeminiImageResults(payload),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'message',
              contains(code),
            ),
          ),
        );
      }
    }
    expect(
      () => parseGeminiImageResults(
        _chunk([
          {'thought': true, ..._image('draft')},
        ]),
      ),
      throwsA(isA<MissingImageDataException>()),
    );
  });

  test(
    'known model families validate capabilities before requests, including previews',
    () async {
      for (final preset in geminiNanoBananaPresets) {
        final family = preset.model;
        final banana = family == 'gemini-nano-banana-3';
        final flash = family == 'gemini-3.1-flash-image';
        final legacy = family == 'gemini-2.5-flash-image';
        for (final model in [
          family,
          'models/$family-preview',
          '$family-preview-06-01',
        ]) {
          void check(
            GenerationRequest input,
            bool valid, [
            GeminiThinkingLevel level = GeminiThinkingLevel.defaultValue,
          ]) {
            expect(
              validateGeminiModelCapabilities(
                request: input,
                model: model,
                thinkingLevel: level,
              ),
              valid ? isNull : isNotNull,
              reason: '$model ${input.toJson()} $level',
            );
          }

          for (final mode in [ImageLayerMode.raster, ImageLayerMode.svg]) {
            check(request.copyWith(layerMode: mode), banana);
          }
          for (final size in ['8K', '1371x901']) {
            check(request.copyWith(imageSize: size), banana);
          }
          check(
            request.copyWith(
              sizePreset: SizePreset.custom,
              customWidth: 1311,
              customHeight: 901,
            ),
            banana,
          );
          check(request.copyWith(imageSize: '512'), flash);
          check(request.copyWith(imageSize: '1K'), true);
          check(
            request.copyWith(imageSize: '2K'),
            !legacy && !family.contains('lite'),
          );
          for (final ratio in ['1:4', '4:1', '1:8', '8:1']) {
            check(
              request.copyWith(aspectRatio: ratio),
              flash || banana || family.endsWith('2.1'),
            );
          }
          for (final level in GeminiThinkingLevel.values) {
            check(
              request,
              level == GeminiThinkingLevel.defaultValue ||
                  (!legacy && !(flash && level == GeminiThinkingLevel.medium)),
              level,
            );
          }
        }
      }
      final layered = request.copyWith(
        layerMode: ImageLayerMode.raster,
        imageSize: '8K',
      );
      await expectLater(
        buildGeminiImageBody(
          request: layered,
          profile: profile.copyWith(model: 'gemini-3-pro-image'),
        ),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('gemini-nano-banana-3'),
          ),
        ),
      );
      final relay = await buildGeminiImageBody(
        request: layered,
        profile: profile.copyWith(
          model: 'gemini-2.5-flash-image-relay',
          geminiThinkingLevel: GeminiThinkingLevel.high,
        ),
      );
      expect(relay['generationConfig']['imageConfig'], {'imageSize': '8K'});
      expect(relay['generationConfig']['thinkingConfig'], {
        'thinkingLevel': 'HIGH',
      });
    },
  );

  test(
    'extensionless inputs without magic bytes use a nonempty PNG MIME',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final file = await File('${dir.path}/input').writeAsBytes([1, 2, 3]);
      final body = await buildGeminiImageBody(
        request: request.copyWith(imagePaths: [file.path]),
        profile: profile,
      );
      expect(
        body['contents'][0]['parts'][0]['inlineData']['mimeType'],
        'image/png',
      );
    },
  );

  test(
    'only SVG mode extracts distinct valid namespace-aware XML documents from text',
    () {
      final ordinary = _chunk([
        {'text': 'Syntax includes <svg/>.'},
        _image('png'),
      ]);
      expect(parseGeminiImageResults(ordinary).single.b64Json, 'png');
      const first =
          '<svg:svg xmlns:svg="http://www.w3.org/2000/svg"><svg:g/></svg:svg>';
      const second = '<svg><rect/></svg>';
      final results = parseGeminiImageResults(
        _chunk([
          {'text': '<svg><g></svg> $first $second'},
        ]),
        layerMode: ImageLayerMode.svg,
      );
      expect(results.map((r) => utf8.decode(base64Decode(r.b64Json!))), [
        first,
        second,
      ]);
    },
  );

  test(
    'JSON terminal errors supersede earlier images even without a message',
    () {
      for (final detail in [
        'boom',
        {'code': 500},
        {'status': 'UNAVAILABLE'},
        {'message': 'failed'},
      ]) {
        expect(
          () => parseGeminiImageResults([
            _chunk([_image('partial')]),
            {'error': detail},
          ]),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'detail',
              contains(
                detail is Map
                    ? detail.values.first.toString()
                    : detail.toString(),
              ),
            ),
          ),
        );
      }
    },
  );

  group('native HTTP', () {
    late HttpServer server;
    late ApiProfile relay;
    late Map body;
    late HttpRequest received;
    late String response;
    late int status;
    setUp(() async {
      status = 200;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      relay = profile.copyWith(
        baseUrl: 'http://127.0.0.1:${server.port}/relay/v1beta/',
        useStreaming: true,
      );
      server.listen((req) async {
        received = req;
        body = jsonDecode(await utf8.decoder.bind(req).join());
        req.response.statusCode = status;
        req.response.headers.contentType = ContentType.json;
        final bytes = utf8.encode(response);
        req.response.add(bytes.sublist(0, 9));
        await req.response.flush();
        req.response.add(bytes.sublist(9));
        await req.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
    });

    test(
      'SSE error events and trailing JSON abort previously received results',
      () async {
        final image = jsonEncode(_chunk([_image('partial')]));
        for (final (tail, detail) in [
          ('event: error\ndata: {"message":"terminal"}\n\n', 'terminal'),
          ('event: error\ndata: plain error', 'plain error'),
          ('data: {"error":"boom"}\n\n', 'boom'),
          ('{"error":{"code":500}}', '500'),
          ('{"candidates":[{"finishReason":"SAFETY"}]}', 'SAFETY'),
        ]) {
          response = 'data: $image\n\n$tail';
          await expectLater(
            const GeminiImageApi().generate(request, relay, timeoutSeconds: 10),
            throwsA(
              isA<ApiException>().having(
                (e) => e.message,
                'detail',
                contains(detail),
              ),
            ),
          );
        }
        response = 'data: $image\n\n$image';
        expect(
          await const GeminiImageApi().generate(
            request,
            relay,
            timeoutSeconds: 10,
          ),
          hasLength(2),
        );
      },
    );

    test(
      'streams every layer, filters thoughts and sends only native authentication',
      () async {
        final logger = _Logger();
        final large = 'a' * 50000;
        final events = [
          _chunk([
            {'text': '**背景**'},
            {'thought': true, ..._image('draft')},
          ]),
          _chunk([
            _image(large),
            {'text': '图层 2：主体'},
          ]),
          _chunk([
            {
              'inline_data': {'mime_type': 'image/png', 'data': 'second'},
            },
            _image('third'),
          ]),
        ].map((c) => 'data: ${jsonEncode(c)}\r\n\r\n').join();
        response = '${events}data: [DONE]\n\n';
        final outputs = await ImageGenerationApi(requestLogService: logger)
            .generate(
              request.copyWith(layerMode: ImageLayerMode.raster, layerCount: 3),
              relay,
              timeoutSeconds: 10,
            );
        expect(
          received.uri.toString(),
          '/relay/v1beta/models/gemini-nano-banana-3:streamGenerateContent?alt=sse',
        );
        expect(received.headers.value('x-goog-api-key'), 'fixture');
        expect(received.headers.value('accept'), 'application/json');
        expect(received.headers.value('authorization'), isNull);
        expect(body['generationConfig'], isNot(contains('imageConfig')));
        expect(
          body['contents'][0]['parts'].last['text'],
          contains('3 separate full-canvas'),
        );
        expect(outputs.map((o) => o.b64Json), [large, 'second', 'third']);
        expect(outputs.map((o) => o.label), ['背景', '图层 2：主体', null]);
        expect(logger.entries, hasLength(2));
        expect(logger.entries.join().length, lessThan(1000));
      },
    );

    test(
      'edit sends clean image, composited guide, other sources and instructions',
      () async {
        final directory = await Directory.systemTemp.createTemp();
        addTearDown(() => directory.delete(recursive: true));
        final clean = img.Image(width: 3, height: 2, numChannels: 3);
        clean.setPixelRgb(0, 0, 0, 40, 0);
        final mark = img.Image(width: 3, height: 2, numChannels: 4)
          ..setPixelRgba(0, 0, 200, 0, 0, 128);
        final original = await File(
          '${directory.path}/ref.png',
        ).writeAsBytes(img.encodePng(clean));
        final overlay = await File(
          '${directory.path}/mark.png',
        ).writeAsBytes(img.encodePng(mark));
        response = jsonEncode(
          _chunk([
            _image('flat'),
            {'text': '<svg></svg>'},
          ]),
        );
        final results = await const ImageEditApi().edit(
          request.copyWith(
            imagePaths: [original.path, original.path],
            markupPath: overlay.path,
            layerMode: ImageLayerMode.svg,
            outputFormat: ImageOutputFormat.svg,
          ),
          relay,
          timeoutSeconds: 10,
        );
        expect(results, hasLength(2));
        expect(received.uri.toString(), endsWith(':generateContent'));
        expect(body['generationConfig']['imageConfig'], {
          'task': 'SVG_LAYERING',
        });
        final parts = body['contents'][0]['parts'] as List;
        expect(parts, hasLength(4));
        expect(parts[0], parts[2]);
        expect(
          parts[0]['inlineData']['data'],
          base64Encode(await original.readAsBytes()),
        );
        final guide = img.decodePng(
          base64Decode(parts[1]['inlineData']['data']),
        )!;
        expect(guide.getPixel(0, 0).toList(), [100, 20, 0, 255]);
        expect(parts.last['text'], contains('Do not reproduce'));
      },
    );

    test(
      'accepts plain JSON on the streaming URL and exposes HTTP errors',
      () async {
        response = const JsonEncoder.withIndent(
          '  ',
        ).convert(_chunk([_image('final')]));
        final output = await const GeminiImageApi().generate(
          request,
          relay,
          timeoutSeconds: 10,
        );
        expect(output.single.b64Json, 'final');
        status = 400;
        response = jsonEncode({
          'error': {'message': 'INVALID_ARGUMENT ${"b" * 4000}'},
        });
        final logger = _Logger();
        await expectLater(
          GeminiImageApi(
            requestLogService: logger,
          ).generate(request, relay, timeoutSeconds: 10),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'status', 400)
                .having(
                  (e) => e.message,
                  'message',
                  contains('INVALID_ARGUMENT'),
                ),
          ),
        );
        expect(logger.entries.last.length, lessThan(100));
      },
    );
  });
}
