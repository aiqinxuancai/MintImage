import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
      request.response.write(
        jsonEncode({
          'data': [
            {'b64_json': _pngBase64},
          ],
        }),
      );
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
      containsAll(['list_profiles', 'generate_image']),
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
          containsAll(['list_profiles', 'generate_image']),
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
