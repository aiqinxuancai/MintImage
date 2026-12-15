import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mcp_dart/mcp_dart.dart';
import 'package:mint_image/cli/cli_mcp_server.dart';
import 'package:path/path.dart' as p;

const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aN1cAAAAASUVORK5CYII=';

void main() {
  late Directory directory;
  late HttpServer apiServer;
  late McpServer server;
  late McpClient client;
  late StreamController<List<int>> serverToClient;
  late StreamController<List<int>> clientToServer;
  late List<Map<String, dynamic>> requests;
  var responseDelay = Duration.zero;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mint-mcp-');
    requests = [];
    responseDelay = Duration.zero;
    apiServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    apiServer.listen((request) async {
      requests.add(
        jsonDecode(await utf8.decoder.bind(request).join())
            as Map<String, dynamic>,
      );
      await Future<void>.delayed(responseDelay);
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path.endsWith(':generateContent')) {
        final png = img.encodePng(
          img.Image(width: 2, height: 1, numChannels: 4)
            ..setPixelRgba(0, 0, 15, 200, 160, 255),
        );
        final prompt =
            requests.last['contents'][0]['parts'].last['text'] as String;
        final count = prompt.contains('Return 3 separate') ? 3 : 1;
        request.response.write(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    for (var i = 0; i < count; i++)
                      {
                        'inlineData': {
                          'mimeType': 'image/png',
                          'data': base64Encode(png),
                        },
                      },
                  ],
                },
              },
            ],
          }),
        );
      } else {
        request.response.write(
          jsonEncode({
            'data': [
              {'b64_json': _pngBase64},
            ],
          }),
        );
      }
      await request.response.close();
    });

    final environment = {
      'MINT_IMAGE_API_KEY': 'mcp-test-key',
      'MINT_IMAGE_BASE_URL':
          'http://${apiServer.address.host}:${apiServer.port}',
      'MINT_IMAGE_OUTPUT_DIR': p.join(directory.path, 'default-output'),
    };
    server = createMintImageMcpServer(
      environment: environment,
      progressInterval: const Duration(milliseconds: 50),
    );
    client = McpClient(
      const Implementation(name: 'mint-image-test-client', version: '1.0.0'),
      options: const McpClientOptions(capabilities: ClientCapabilities()),
    );
    serverToClient = StreamController<List<int>>();
    clientToServer = StreamController<List<int>>();
    await server.connect(
      IOStreamTransport(
        stream: clientToServer.stream,
        sink: serverToClient.sink,
      ),
    );
    await client.connect(
      IOStreamTransport(
        stream: serverToClient.stream,
        sink: clientToServer.sink,
      ),
    );
  });

  tearDown(() async {
    await client.close();
    await server.close();
    await serverToClient.close();
    await clientToServer.close();
    await apiServer.close(force: true);
    await directory.delete(recursive: true);
  });

  test('advertises profile and image tools', () async {
    final tools = await client.listTools();
    expect(
      tools.tools.map((tool) => tool.name),
      containsAll(['list_profiles', 'generate_image', 'cutout_image']),
    );
    final schemas = {
      for (final tool in tools.tools) tool.name: tool.inputSchema.toJson(),
    };
    final generate = schemas['generate_image']!;
    expect(generate['required'] ?? [], isNot(contains('prompt')));
    final props = generate['properties'] as Map;
    expect(props['api_mode']['enum'], [
      'images',
      'images_async',
      'responses',
      'gemini',
    ]);
    expect(props['thinking_level']['enum'], [
      'default',
      'minimal',
      'medium',
      'high',
    ]);
    expect(props['background']['enum'], ['auto', 'opaque', 'transparent']);
    expect(props['cutout']['type'], 'boolean');
    expect(props['layer_mode']['enum'], ['none', 'raster', 'svg']);
    expect(props['layer_count']['minimum'], 3);
    expect(props['layer_count']['maximum'], 6);
    expect(props['aspect_ratio']['type'], 'string');
    expect(props['image_size']['enum'], ['512', '1K', '2K', '4K', '8K']);
    expect(props['export_psd']['type'], 'boolean');
    final cutout = schemas['cutout_image']!;
    expect(cutout['required'], ['image']);
    expect(
      (cutout['properties'] as Map).keys,
      unorderedEquals([
        'image',
        'prompt',
        'markup_image',
        'profile',
        'settings_file',
        'model',
        'api_mode',
        'thinking_level',
        'quality',
        'timeout_seconds',
        'output_path',
        'output_dir',
        'stream',
        'include_image',
      ]),
    );
  });

  test(
    'packaged CLI exposes tools over stdio',
    () async {
      final binary = Platform.environment['MINT_IMAGE_CLI_BINARY']!;
      final process = await Process.start(p.absolute(binary), [
        'mcp',
      ], workingDirectory: File(binary).absolute.parent.path);
      final lines = StreamIterator<String>(
        utf8.decoder.bind(process.stdout).transform(const LineSplitter()),
      );
      final stderr = utf8.decoder.bind(process.stderr).drain<void>();
      var exited = false;
      try {
        process.stdin.writeln(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': {
              'protocolVersion': '2025-11-25',
              'capabilities': <String, Object?>{},
              'clientInfo': {'name': 'mint-image-test', 'version': '1.0.0'},
            },
          }),
        );
        await process.stdin.flush();
        expect(
          await lines.moveNext().timeout(const Duration(seconds: 10)),
          isTrue,
        );
        final initialized = jsonDecode(lines.current) as Map<String, dynamic>;
        expect(initialized['id'], 1);
        expect(initialized['result']['serverInfo']['name'], 'mint-image');

        process.stdin.writeln(
          jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
        );
        process.stdin.writeln(
          jsonEncode({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'}),
        );
        await process.stdin.flush();
        expect(
          await lines.moveNext().timeout(const Duration(seconds: 10)),
          isTrue,
        );
        final listed = jsonDecode(lines.current) as Map<String, dynamic>;
        expect(listed['id'], 2);
        final tools = listed['result']['tools'] as List;
        expect(
          tools.map((tool) => (tool as Map)['name']),
          containsAll(['list_profiles', 'generate_image', 'cutout_image']),
        );

        await process.stdin.close();
        expect(await process.exitCode.timeout(const Duration(seconds: 10)), 0);
        exited = true;
        await stderr;
      } finally {
        if (!exited) {
          process.kill();
          await process.exitCode;
        }
        await lines.cancel();
      }
    },
    skip: Platform.environment['MINT_IMAGE_CLI_BINARY'] == null
        ? 'Requires the packaged CLI binary'
        : null,
  );

  test(
    'lists profiles and returns a generated image as MCP image content',
    () async {
      final profiles = await client.callTool(
        const CallToolRequest(name: 'list_profiles'),
      );
      expect(profiles.isError, isFalse);
      expect(profiles.structuredContent?['profiles'], isA<List>());
      expect(profiles.structuredContent?['profiles'], isEmpty);

      final generated = await client.callTool(
        CallToolRequest(
          name: 'generate_image',
          arguments: {
            'prompt': 'A mint leaf on a white background',
            'output_dir': directory.path,
          },
        ),
      );
      expect(generated.isError, isFalse);
      expect(generated.structuredContent?['ok'], isTrue);

      final result = generated.structuredContent!['results'] as List;
      final filePath =
          ((result.single as Map)['files'] as List).single as String;
      expect(File(filePath).existsSync(), isTrue);
      expect(p.isAbsolute(filePath), isTrue);

      final image = generated.content.whereType<ImageContent>().single;
      expect(image.mimeType, 'image/png');
      expect(base64Decode(image.data), base64Decode(_pngBase64));
    },
  );

  test(
    'passes option-like values verbatim and honors MINT_IMAGE_OUTPUT_DIR',
    () async {
      final generated = await client.callTool(
        const CallToolRequest(
          name: 'generate_image',
          arguments: {
            'prompt': '--no-text, mint leaf',
            'size': '1536x1024',
            'quality': 'high',
            'include_image': false,
          },
        ),
      );
      expect(generated.isError, isFalse);
      expect(requests.single['prompt'], '--no-text, mint leaf');
      expect(requests.single['size'], '1536x1024');
      expect(requests.single['quality'], 'high');
      expect(generated.content.whereType<ImageContent>(), isEmpty);

      final result = generated.structuredContent!['results'] as List;
      final filePath =
          ((result.single as Map)['files'] as List).single as String;
      expect(
        p.isWithin(p.join(directory.path, 'default-output'), filePath),
        isTrue,
      );
    },
  );

  test(
    'reports CLI validation errors as tool errors before any request',
    () async {
      final failed = await client.callTool(
        CallToolRequest(
          name: 'generate_image',
          arguments: {
            'prompt': 'A mint leaf',
            'output_path': p.join(directory.path, 'leaf.jpg'),
          },
        ),
      );
      expect(failed.isError, isTrue);
      expect(failed.structuredContent?['ok'], isFalse);
      expect(
        (failed.structuredContent?['error'] as Map)['type'],
        'invalid_arguments',
      );
      expect(requests, isEmpty);
    },
  );

  test('cutout_image runs without a prompt and reports progress', () async {
    responseDelay = const Duration(milliseconds: 250);
    final progress = <Progress>[];
    final source = await File(
      p.join(directory.path, '--leaf.png'),
    ).writeAsBytes(base64Decode(_pngBase64));
    final output = p.join(directory.path, 'cutout.png');
    final result = await client.callTool(
      CallToolRequest(
        name: 'cutout_image',
        arguments: {
          'image': source.path,
          'api_mode': 'gemini',
          'thinking_level': 'high',
          'output_path': output,
        },
      ),
      options: RequestOptions(onprogress: progress.add),
    );
    expect(
      result.isError,
      isFalse,
      reason: result.structuredContent.toString(),
    );
    expect(progress, isNotEmpty);
    final body = requests.single;
    final parts = body['contents'][0]['parts'] as List;
    expect(parts.first['inlineData']['data'], _pngBase64);
    expect(parts.last['text'], contains('true RGBA'));
    expect(body['generationConfig']['imageConfig'], {
      'background': 'TRANSPARENT',
    });
    expect(body['generationConfig']['thinkingConfig'], {
      'thinkingLevel': 'HIGH',
    });
    final task = result.structuredContent!['results'].single;
    expect(task['files'], [output]);
    expect(
      await File(output).readAsBytes(),
      base64Decode(result.content.whereType<ImageContent>().single.data),
    );
  });

  test('generate_image requires prompt unless cutout is requested', () async {
    final missing = await client.callTool(
      const CallToolRequest(name: 'generate_image'),
    );
    expect(missing.isError, isTrue);
    expect(missing.structuredContent!['error']['type'], 'invalid_arguments');
    expect(requests, isEmpty);
    final source = await File(
      p.join(directory.path, 'leaf.png'),
    ).writeAsBytes(base64Decode(_pngBase64));
    final result = await client.callTool(
      CallToolRequest(
        name: 'generate_image',
        arguments: {
          'api_mode': 'gemini',
          'cutout': true,
          'reference_images': [source.path],
          'include_image': false,
        },
      ),
    );
    expect(result.isError, isFalse);
    expect(
      requests.single['generationConfig']['imageConfig']['background'],
      'TRANSPARENT',
    );
    expect(result.content.whereType<ImageContent>(), isEmpty);
  });

  test(
    'generate_image returns Gemini layers, PSD path and inline composite',
    () async {
      for (final include in [true, false]) {
        final result = await client.callTool(
          CallToolRequest(
            name: 'generate_image',
            arguments: {
              'api_mode': 'gemini',
              'prompt': '分层海报',
              'layer_mode': 'raster',
              'layer_count': 3,
              'export_psd': true,
              'background': 'transparent',
              'aspect_ratio': '4:3',
              'image_size': '4K',
              if (!include) 'include_image': false,
            },
          ),
        );
        expect(
          result.isError,
          isFalse,
          reason: result.structuredContent.toString(),
        );
        expect(requests.last['generationConfig']['imageConfig'], {
          'aspectRatio': '4:3',
          'imageSize': '4K',
        });
        final task = result.structuredContent!['results'].single;
        expect(task['files'], hasLength(3));
        expect(task['layers'], hasLength(3));
        expect(task['layers'][0]['kind'], 'background');
        final psd = await File(task['psd_file'] as String).readAsBytes();
        expect(psd.take(4), ascii.encode('8BPS'));
        final images = result.content.whereType<ImageContent>();
        if (include) {
          expect(images.single.mimeType, 'image/png');
          expect(
            base64Decode(images.single.data),
            await File(task['composite_file'] as String).readAsBytes(),
          );
        } else {
          expect(images, isEmpty);
        }
      }
    },
  );

  test('sends progress heartbeats while a generation is running', () async {
    responseDelay = const Duration(milliseconds: 400);
    final progress = <Progress>[];
    final generated = await client.callTool(
      CallToolRequest(
        name: 'generate_image',
        arguments: {'prompt': 'A mint leaf', 'output_dir': directory.path},
      ),
      options: RequestOptions(onprogress: progress.add),
    );
    expect(generated.isError, isFalse);
    expect(progress, isNotEmpty);
    final values = progress.map((item) => item.progress).toList();
    expect(values, orderedEquals([...values]..sort()));
  });
}
