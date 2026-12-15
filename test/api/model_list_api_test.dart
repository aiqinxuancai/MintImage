import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mint_image/core/api/model_list_api.dart';
import 'package:mint_image/core/models/settings_model.dart';

void main() {
  group('ModelListApi', () {
    test(
      'native Gemini filters methods and prioritizes image models',
      () async {
        final server = await _startServer((request) async {
          expect(request.uri.path, '/relay/v1beta/models');
          expect(request.headers.value('x-goog-api-key'), 'k');
          expect(request.headers.value('authorization'), isNull);
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'models': [
                for (final name in ['a-text', 'z-image', 'banana'])
                  {
                    'name': 'models/$name',
                    'supportedGenerationMethods': ['generateContent'],
                  },
                {
                  'name': 'models/embedding',
                  'supportedGenerationMethods': ['embedContent'],
                },
              ],
            }),
          );
          await request.response.close();
        });
        addTearDown(server.close);
        final models = await const ModelListApi().fetchImageGenerationModels(
          profile: ApiProfile.fromJson({
            'apiMode': 'gemini',
            'id': 'a',
            'apiKey': ' k ',
            'baseUrl': 'http://127.0.0.1:${server.port}/relay/v1beta/',
          }),
          timeoutSeconds: 10,
        );
        expect(models, ['banana', 'z-image', 'a-text']);
      },
    );
    test(
      'Gemini follows opaque page tokens and deduplicates across pages',
      () async {
        const token = 'next/+?= &';
        final queries = <Map<String, String>>[];
        final server = await _startServer((request) async {
          queries.add(request.uri.queryParameters);
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'models': [
                for (final name
                    in queries.length == 1
                        ? ['a', 'z-image']
                        : ['z-image', 'banana'])
                  {
                    'name': 'models/$name',
                    'supportedGenerationMethods': ['generateContent'],
                  },
              ],
              if (queries.length == 1) 'nextPageToken': token,
            }),
          );
          await request.response.close();
        });
        addTearDown(server.close);
        final models = await const ModelListApi().fetchImageGenerationModels(
          profile: ApiProfile.fromJson({
            'id': 'g',
            'apiMode': 'gemini',
            'apiKey': 'key',
            'baseUrl': 'http://127.0.0.1:${server.port}',
          }),
          timeoutSeconds: 10,
        );
        expect(queries, [
          {'pageSize': '100'},
          {'pageSize': '100', 'pageToken': token},
        ]);
        expect(models, ['banana', 'z-image', 'a']);
      },
    );

    test('Gemini stops at 20 pages and honors prior cancellation', () async {
      var calls = 0;
      final server = await _startServer((request) async {
        calls++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'models': ['models/image-$calls'],
            'nextPageToken': '$calls',
          }),
        );
        await request.response.close();
      });
      addTearDown(server.close);
      final profile = ApiProfile.fromJson({
        'apiMode': 'gemini',
        'apiKey': 'key',
        'id': 'g',
        'baseUrl': 'http://127.0.0.1:${server.port}',
      });
      const api = ModelListApi();
      await expectLater(
        api.fetchImageGenerationModels(
          profile: profile,
          timeoutSeconds: 10,
          cancelToken: CancelToken()..cancel(),
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(calls, 0);
      final names = await api.fetchImageGenerationModels(
        profile: profile,
        timeoutSeconds: 10,
      );
      expect(calls, 20);
      expect(names, hasLength(20));
    });

    test('fetches OpenAI compatible model ids from /v1/models', () async {
      final server = await _startServer((request) async {
        expect(request.method, 'GET');
        expect(request.uri.path, '/v1/models');
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer test-key',
        );

        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'data': [
              {'id': 'gpt-image-2'},
              {'id': 'gpt-5.5'},
            ],
          }),
        );
        await request.response.close();
      });
      addTearDown(server.close);

      final models = await const ModelListApi().fetchImageGenerationModels(
        profile: ApiProfile(
          id: 'api',
          name: 'API',
          baseUrl: 'http://${server.address.host}:${server.port}',
          apiKey: 'test-key',
          model: 'gpt-image-2',
        ),
        timeoutSeconds: 30,
      );

      expect(models, ['gpt-5.5', 'gpt-image-2']);
    });

    test('fetches Gemini models and strips models prefix', () async {
      final server = await _startServer((request) async {
        expect(request.method, 'GET');
        expect(request.uri.path, '/v1beta/models');
        expect(request.headers.value('x-goog-api-key'), 'test-key');

        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'models': [
              {
                'name': 'models/gemini-2.5-flash',
                'supportedGenerationMethods': ['generateContent'],
              },
              {
                'name': 'models/text-embedding-004',
                'supportedGenerationMethods': ['embedContent'],
              },
            ],
          }),
        );
        await request.response.close();
      });
      addTearDown(server.close);

      final models = await const ModelListApi().fetchPromptOptimizationModels(
        profile: PromptOptimizationProfile(
          id: 'optimizer',
          name: 'Optimizer',
          baseUrl: 'http://${server.address.host}:${server.port}',
          apiKey: 'test-key',
          model: 'gemini-2.5-flash',
          protocol: PromptOptimizationProtocol.geminiGenerateContent,
        ),
        timeoutSeconds: 30,
      );

      expect(models, ['gemini-2.5-flash']);
    });
  });
}

Future<HttpServer> _startServer(
  Future<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  unawaited(
    server.forEach((request) async {
      await handler(request);
    }),
  );
  return server;
}
