import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mint_image/cli/cli_image_writer.dart';
import 'package:mint_image/cli/cli_options.dart';
import 'package:mint_image/cli/cli_runner.dart';
import 'package:mint_image/core/models/settings_model.dart';
import 'package:path/path.dart' as p;

import '../fixtures/generated_images.dart';

const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aN1cAAAAASUVORK5CYII=';
const _key = 'fixture-secret-key';

void main() {
  late Directory directory;
  late HttpServer server;
  late Future<void> Function(HttpRequest) respond;
  late List<String> paths;
  late List<String?> authorization;
  late Map<String, String> environment;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mint-cli-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    paths = [];
    authorization = [];
    respond = (request) async => _json(request, {
      'data': [
        {'b64_json': _pngBase64},
      ],
    });
    server.listen((request) async {
      paths.add(request.uri.path);
      authorization.add(request.headers.value(HttpHeaders.authorizationHeader));
      try {
        await respond(request);
      } on SocketException {
        // A timeout test deliberately closes the client's socket.
      } on HttpException {
        // A timeout test deliberately closes the client's socket.
      }
    });
    environment = {
      'MINT_IMAGE_API_KEY': _key,
      'MINT_IMAGE_BASE_URL': 'http://${server.address.host}:${server.port}',
    };
  });

  tearDown(() async {
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  Future<_Result> run(
    List<String> arguments, {
    Map<String, String>? env,
    String? input,
  }) => _run(
    [
      ...arguments,
      if (arguments.firstOrNull != 'profiles' &&
          !arguments.contains('--output') &&
          !arguments.contains('--output-dir')) ...[
        '--output-dir',
        directory.path,
      ],
    ],
    env ?? environment,
    input: input,
  );

  for (final format in ['gif', 'svg']) {
    test(
      'CLI generates and saves $format without streaming or transcoding',
      () async {
        final bytes = format == 'gif'
            ? base64Decode(animatedGifBase64)
            : utf8.encode(generatedSvg);
        respond = (request) async {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, dynamic>;
          expect(body['output_format'], format);
          expect(body, isNot(contains('stream')));
          expect(body['complexity'], 'low');
          await _json(request, {
            'data': [
              {'b64_json': base64Encode(bytes)},
            ],
          });
        };
        final output = p.join(directory.path, 'animation.$format');
        final result = await run([
          'generate',
          '--no-app-config',
          '--prompt',
          'looping logo',
          '--model',
          'gpt-image-2.6-sunburst',
          '--format',
          format,
          '--stream',
          '--complexity',
          'low',
          '--output',
          output,
          if (format == 'gif') ...[
            '--frame-count',
            '12',
            '--frame-duration-ms',
            '150',
          ],
        ]);
        expect(result.code, 0, reason: result.output);
        expect(await File(output).readAsBytes(), bytes);
      },
    );
    test('CLI rejects $format with Responses API before submitting', () async {
      final result = await run([
        'generate',
        '--no-app-config',
        '--prompt',
        'logo',
        '--format',
        format,
        '--api-mode',
        'responses',
      ]);
      expect(result.code, 2);
      expect(paths, isEmpty);
    });
  }

  test(
    'CLI validates animation ranges and rejects GIF options for PNG',
    () async {
      for (final options in [
        ['--format', 'gif', '--frame-count', '65'],
        ['--format', 'gif', '--frame-duration-ms', '19'],
        ['--format', 'png', '--frame-count', '9'],
      ]) {
        final result = await run([
          'generate',
          '--no-app-config',
          '--prompt',
          'loop',
          ...options,
        ]);
        expect(result.code, 2);
      }
      expect(paths, isEmpty);
    },
  );

  Map<String, Object?> savedProfile(
    String id,
    String name, {
    String key = 'saved-profile-secret',
    String model = 'saved-image-model',
    String apiMode = 'images',
    bool stream = false,
  }) => {
    'id': id,
    'name': name,
    'apiKey': key,
    'baseUrl': environment['MINT_IMAGE_BASE_URL'],
    'model': model,
    'apiMode': apiMode,
    'useStreaming': stream,
  };

  Future<File> writeSettings(
    List<Map<String, Object?>> profiles, {
    String? activeId,
    int timeout = 600,
    String? path,
  }) async {
    final file = File(path ?? p.join(directory.path, 'preferences.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'flutter.${SettingsModel.storageKey}': jsonEncode({
          'profiles': profiles,
          'activeProfileId': activeId ?? profiles.firstOrNull?['id'],
          'requestTimeoutSeconds': timeout,
          'promptOptimizationProfiles': [
            {'apiKey': 'optimizer-secret-not-for-cli'},
          ],
          'webDavBackupConfig': {'password': 'webdav-secret-not-for-cli'},
        }),
      }),
    );
    return file;
  }

  const gemini = ['--api-mode', 'gemini'];
  final png = img.encodePng(
    img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 240, 0, 0, 255),
  );
  final pngPart = {
    'inlineData': {'mimeType': 'image/png', 'data': base64Encode(png)},
  };
  List<Map<String, dynamic>> mockGemini(List<Object> parts) {
    final bodies = <Map<String, dynamic>>[];
    respond = (request) async {
      bodies.add(
        jsonDecode(await utf8.decoder.bind(request).join())
            as Map<String, dynamic>,
      );
      await _json(request, {
        'candidates': [
          {
            'content': {'parts': parts},
          },
        ],
      });
    };
    return bodies;
  }

  test('Gemini uses its own host and defaults without a saved profile', () async {
    final options = await CliOptions.fromArguments(
      createCliParser().parse([...gemini, '-p', 'mint']),
      {'MINT_IMAGE_API_KEY': _key},
      const Stream.empty(),
    );
    expect(
      options.profile.generationEndpoint,
      'https://generativelanguage.googleapis.com/v1beta/models/gemini-nano-banana-3:generateContent',
    );
  });

  test(
    'Gemini relay preserves version and single-image JSON, maps overrides',
    () async {
      final bodies = mockGemini([pngPart]);
      final handler = respond;
      final headers = <String?>[];
      respond = (request) {
        headers.add(request.headers.value('x-goog-api-key'));
        return handler(request);
      };
      for (final version in ['v1beta', 'v1']) {
        final result = await run([
          ...gemini,
          '-p',
          'mint',
          '--base-url',
          "${environment['MINT_IMAGE_BASE_URL']}/relay/$version/",
          '--model',
          'models/gemini-3.1-flash-image',
          '--aspect-ratio',
          '16:9',
          '--image-size',
          '2K',
          '--thinking-level',
          'high',
          '--background',
          'transparent',
        ]);
        expect(result.code, 0, reason: result.error);
        expect(
          paths.last,
          '/relay/$version/models/gemini-3.1-flash-image:generateContent',
        );
        final task = result.json['results'].single as Map;
        expect(
          task.keys,
          unorderedEquals(['index', 'ok', 'files', 'elapsed_ms']),
        );
        expect(await File(task['files'].single as String).readAsBytes(), png);
        expect(bodies.last['generationConfig'], {
          'responseModalities': ['TEXT', 'IMAGE'],
          'thinkingConfig': {'thinkingLevel': 'HIGH'},
          'imageConfig': {
            'aspectRatio': '16:9',
            'imageSize': '2K',
            'background': 'TRANSPARENT',
          },
        });
      }
      expect(authorization, [null, null]);
      expect(headers, [_key, _key]);
    },
  );

  test(
    'Gemini profiles expose and inherit thinking level with per-run override',
    () async {
      final settings = await writeSettings([
        {
          ...savedProfile(
            'banana',
            '香蕉',
            apiMode: 'gemini',
            model: 'gemini-nano-banana-3',
          ),
          'geminiThinkingLevel': 'high',
        },
        savedProfile('openai', '普通'),
      ]);
      final env = {'MINT_IMAGE_SETTINGS_FILE': settings.path};
      final listed = await run(['profiles'], env: env);
      expect(listed.json['profiles'][0]['gemini_thinking_level'], 'high');
      expect(
        listed.json['profiles'][1],
        isNot(contains('gemini_thinking_level')),
      );
      expect(listed.output, isNot(contains('saved-profile-secret')));
      final bodies = mockGemini([pngPart]);
      for (final override in [null, 'default', 'minimal']) {
        final result = await run([
          '-p',
          '海报',
          if (override != null) '--thinking-level=$override',
        ], env: env);
        expect(result.code, 0, reason: result.error);
      }
      expect(paths.toSet(), {
        '/v1beta/models/gemini-nano-banana-3:generateContent',
      });
      expect(bodies.map((body) => body['generationConfig']['thinkingConfig']), [
        {'thinkingLevel': 'HIGH'},
        null,
        {'thinkingLevel': 'MINIMAL'},
      ]);
    },
  );

  test(
    'transparent Images requests and prompt-free cutout use appropriate endpoints',
    () async {
      final image = await File(
        p.join(directory.path, 'product.png'),
      ).writeAsBytes(png);
      final bodies = <String>[];
      final handler = respond;
      respond = (request) async {
        bodies.add(await latin1.decoder.bind(request).join());
        await handler(request);
      };
      final single = await run(['-p', 'mint', '--background', 'transparent']);
      expect(single.code, 0, reason: single.error);
      expect(jsonDecode(bodies.single)['background'], 'transparent');
      final cutout = await run(['--cutout', '--image', image.path]);
      expect(cutout.code, 0, reason: cutout.error);
      expect(paths, ['/v1/images/generations', '/v1/images/edits']);
      expect(bodies.last, contains('name="background"\r\n\r\ntransparent'));
      expect(bodies.last, contains('name="output_format"\r\n\r\npng'));
      expect(bodies.last, contains('true RGBA'));
      expect(bodies.last, isNot(contains('name="size"')));
    },
  );

  test(
    'Gemini cutout passes original and markup guide with target prompt',
    () async {
      final source = await File(
        p.join(directory.path, 'source.png'),
      ).writeAsBytes(png);
      final overlay = await File(p.join(directory.path, 'guide.png'))
          .writeAsBytes(
            img.encodePng(
              img.Image(width: 2, height: 1, numChannels: 4)
                ..setPixelRgba(1, 0, 0, 255, 0, 255),
            ),
          );
      final bodies = mockGemini([pngPart]);
      final result = await run([
        ...gemini,
        '--cutout',
        '--image',
        source.path,
        '--markup',
        overlay.path,
        '--prompt',
        '只保留叶子',
        '--size',
        '1311x901',
      ]);
      expect(result.code, 0, reason: result.error);
      final parts = bodies.single['contents'][0]['parts'] as List;
      expect(parts, hasLength(3));
      expect(parts[0]['inlineData']['data'], base64Encode(png));
      final guide = img.decodePng(
        base64Decode(parts[1]['inlineData']['data'] as String),
      )!;
      expect(guide.getPixel(0, 0).r, 240);
      expect(guide.getPixel(1, 0).g, 255);
      expect(parts.last['text'], contains('只保留叶子'));
      expect(parts.last['text'], contains('marked region'));
      expect(bodies.single['generationConfig']['imageConfig'], {
        'background': 'TRANSPARENT',
        'imageSize': '1311x901',
      });
    },
  );

  test('cutout accepts WebP and an optional prompt from stdin', () async {
    final source = await File(
      p.join(directory.path, 'source.png'),
    ).writeAsBytes(png);
    final options = await CliOptions.fromArguments(
      createCliParser().parse([
        '--cutout',
        '--format',
        'webp',
        '--image',
        source.path,
        '--prompt-file',
        '-',
      ]),
      environment,
      Stream.value(utf8.encode('\uFEFF叶子')),
    );
    expect(options.request.prompt, startsWith('叶子\n'));
    expect(options.request.outputFormat.apiValue, 'webp');
    expect(options.request.background.apiValue, 'transparent');
    expect(options.request.isAutoSize, isTrue);
  });

  test(
    'raster layers preserve order, composite pixels and export a layered PSD',
    () async {
      final foreground = img.encodePng(
        img.Image(width: 2, height: 1, numChannels: 4)
          ..setPixelRgba(0, 0, 0, 0, 200, 128),
      );
      const labels = ['底图', '商品', '字样', '光效'];
      final bodies = mockGemini([
        {'thought': true, ...pngPart},
        for (var i = 0; i < labels.length; i++) ...[
          {'text': labels[i]},
          if (i == 3)
            {
              'inlineData': {
                'mimeType': 'image/png',
                'data': base64Encode(foreground),
              },
            }
          else
            pngPart,
        ],
      ]);
      final result = await run([
        ...gemini,
        '-p',
        '商品海报',
        '--layer-mode',
        'raster',
        '--layer-count',
        '4',
        '--size',
        'auto',
        '--export-psd',
      ]);
      expect(result.code, 0, reason: result.error);
      expect(bodies.single['generationConfig'], isNot(contains('imageConfig')));
      expect(
        bodies.single['contents'][0]['parts'].last['text'],
        contains('Return 4 separate'),
      );
      final task = result.json['results'].single;
      final files = (task['files'] as List).cast<String>();
      expect(files, hasLength(4));
      expect(task['layers'], hasLength(4));
      for (var i = 0; i < files.length; i++) {
        expect(files[i], endsWith('-1-${i + 1}.png'));
        expect(await File(files[i]).readAsBytes(), i == 3 ? foreground : png);
        expect(task['layers'][i], {
          'index': i + 1,
          'name': labels[i],
          'kind': i == 0 ? 'background' : 'raster',
          'mime_type': 'image/png',
          'path': files[i],
        });
      }
      expect(task['composite_file'], endsWith('-1-composite.png'));
      final composite = img.decodePng(
        await File(task['composite_file'] as String).readAsBytes(),
      )!;
      expect(composite.getPixel(0, 0).r, closeTo(120, 1));
      expect(composite.getPixel(0, 0).b, 100);
      expect(task['psd_file'], endsWith('-1.psd'));
      final psd = await File(task['psd_file'] as String).readAsBytes();
      expect(ascii.decode(psd.take(4).toList()), '8BPS');
      expect(psd.buffer.asByteData().getInt16(42), -4);
    },
  );

  test(
    'layered batches give each task a unique PNG composite even for one layer',
    () async {
      final bodies = mockGemini([
        {
          'inlineData': {
            'mimeType': 'image/jpeg',
            'data': base64Encode(img.encodeJpg(img.decodePng(png)!)),
          },
        },
      ]);
      final result = await run([
        ...gemini,
        '-p',
        '图层',
        '--layer-mode',
        'raster',
        '--background',
        'opaque',
        '--count',
        '2',
        '--parallel',
        '2',
      ]);
      expect(result.code, 0, reason: result.error);
      expect(
        bodies.first['generationConfig']['imageConfig'],
        isNot(contains('background')),
      );
      final tasks = result.json['results'] as List;
      expect(tasks.map((task) => task['composite_file']).toSet(), hasLength(2));
      for (final task in tasks) {
        expect(task['layers'][0]['mime_type'], 'image/png');
        expect(
          img.decodePng(await File(task['files'][0] as String).readAsBytes()),
          isNotNull,
        );
        expect(File(task['composite_file'] as String).existsSync(), isTrue);
        expect(task, isNot(contains('psd_file')));
      }
    },
  );

  test(
    'SVG layering exports preview and original document as well as PSD',
    () async {
      final bodies = mockGemini([
        pngPart,
        {
          'inlineData': {
            'mimeType': 'image/svg+xml',
            'data': base64Encode(utf8.encode(generatedSvg)),
          },
        },
      ]);
      final result = await run([
        ...gemini,
        '-p',
        'vector',
        '--layer-mode',
        'svg',
        '--stream',
        '--export-psd',
      ]);
      expect(result.code, 0, reason: result.error);
      expect(paths.single, endsWith(':generateContent'));
      expect(
        bodies.single['generationConfig']['imageConfig']['task'],
        'SVG_LAYERING',
      );
      final task = result.json['results'].single;
      expect(task['files'], hasLength(2));
      expect(task['layers'][0]['kind'], 'composite');
      expect(task['layers'][1]['kind'], 'svg');
      expect(task['layers'][1]['mime_type'], 'image/svg+xml');
      expect(task['composite_file'], task['files'][0]);
      expect(task['files'][0], endsWith('.png'));
      expect(task['files'][1], endsWith('.svg'));
      expect(await File(task['files'][0] as String).readAsBytes(), png);
      expect(
        await File(task['files'][1] as String).readAsString(),
        generatedSvg,
      );
      final psd = await File(task['psd_file'] as String).readAsBytes();
      expect(ascii.decode(psd.take(4).toList()), '8BPS');
    },
  );

  test(
    'vector-only text SVG is preserved if there is no bitmap for PSD',
    () async {
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg"><text>叶子</text></svg>';
      mockGemini([
        {'text': '```svg\n$svg\n```'},
      ]);
      for (final export in [false, true]) {
        final result = await run([
          ...gemini,
          '-p',
          'vector',
          '--layer-mode',
          'svg',
          if (export) '--export-psd',
        ]);
        expect(result.code, export ? 1 : 0, reason: result.error);
        final task = result.json['results'].single;
        expect(await File(task['files'].single as String).readAsString(), svg);
        expect(task, isNot(contains('composite_file')));
        expect(task, isNot(contains('psd_file')));
        if (export) {
          expect(task['error']['type'], 'invalid_response');
          expect(task['error']['message'], contains('位图'));
        }
      }
    },
  );

  test('Gemini refuses incompatible named outputs before HTTP', () async {
    for (final ext in ['webp', 'jpg', 'jpeg', 'JPG']) {
      final result = await run([
        ...gemini,
        '-p',
        'leaf',
        '--format',
        ext == 'webp' ? 'webp' : 'jpeg',
        '--output',
        p.join(directory.path, 'out.$ext'),
      ]);
      expect(result.code, 2);
      expect(result.json['error']['message'], contains('.png 或 --output-dir'));
    }
    expect(paths, isEmpty);
  });

  test(
    'known Gemini limits and invalid relay addresses fail locally, custom aliases pass',
    () async {
      for (final args in [
        ['--model', 'gemini-3-pro-image', '--layer-mode', 'raster'],
        ['--model', 'gemini-3.1-flash-image', '--thinking-level', 'medium'],
        [
          '--model',
          'models/gemini-2.5-flash-image-preview',
          '--image-size',
          '2K',
        ],
        ['--model', 'gemini-3-pro-image', '--size', '1311x901'],
        for (final suffix in ['?key=x', '#frag'])
          ['--base-url', "${environment['MINT_IMAGE_BASE_URL']}$suffix"],
      ]) {
        final result = await run([...gemini, '-p', 'leaf', ...args]);
        expect(
          result.json['error']['type'],
          'invalid_arguments',
          reason: args.toString(),
        );
      }
      expect(paths, isEmpty);
      mockGemini([pngPart]);
      final runRelay = await run([
        ...gemini,
        '-p',
        'leaf',
        '--model',
        'custom-relay',
        '--image-size',
        '8K',
      ]);
      expect(runRelay.code, 0, reason: runRelay.error);
      expect(paths, hasLength(1));
    },
  );

  test('invalid cutout, layer and Gemini settings fail locally', () async {
    final source = await File(
      p.join(directory.path, 'source.png'),
    ).writeAsBytes(png);
    final cutout = ['--cutout', '--image', source.path];
    const raster = [...gemini, '-p', 'art', '--layer-mode', 'raster'];
    const svg = [...gemini, '-p', 'art', '--layer-mode', 'svg'];
    for (final args in [
      ['--cutout'],
      [...cutout, '--background', 'opaque'],
      [...cutout, '--format', 'jpeg'],
      [...cutout, '--prompt', 'cat', '--prompt-file', '-'],
      [...cutout, ...raster],
      ['-p', 'art', '--layer-mode', 'raster'],
      ['-p', 'art', '--background', 'transparent', '--format', 'jpeg'],
      ['-p', 'art', '--export-psd'],
      ['-p', 'art', '--layer-count', '3'],
      ['-p', 'art', '--thinking-level', 'high'],
      ['-p', 'art', '--aspect-ratio', '3:2'],
      ['-p', 'art', '--image-size', '1K'],
      [...raster, '--layer-count', '2'],
      [...raster, '--layer-count', '7'],
      [...raster, '--layer-count', '3.5'],
      [...raster, '--output', p.join(directory.path, 'single.png')],
      [...raster, '--format', 'webp'],
      [...svg, '--output', p.join(directory.path, 'single.svg')],
      [...svg, '--format', 'png'],
      [...svg, '--layer-count', '4'],
      [...gemini, '-p', 'art', '--size', '1024x1024', '--aspect-ratio', '1:1'],
      [...gemini, '-p', 'art', '--size', '850x850', '--image-size', '2K'],
      [...gemini, '-p', 'art', '--format', 'svg'],
      [...gemini, '-p', 'art', '--complexity', 'low'],
    ]) {
      final failed = await run(args);
      expect(failed.code, 2, reason: args.toString());
      expect(
        failed.json['error']['type'],
        'invalid_arguments',
        reason: args.toString(),
      );
    }
    final noDirectory = await _run([...raster, '--export-psd'], environment);
    expect(noDirectory.json['error']['type'], 'invalid_arguments');
    expect(paths, isEmpty);
  });

  test(
    'SVG layers can export embedded bitmaps without a separate preview',
    () async {
      final svg =
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<image href="data:image/png;base64,${base64Encode(png)}"/></svg>';
      mockGemini([
        {'text': svg},
      ]);
      final result = await run([
        ...gemini,
        '-p',
        'vector',
        '--layer-mode',
        'svg',
        '--export-psd',
      ]);
      expect(result.code, 0, reason: result.error);
      final task = result.json['results'].single;
      expect(task['files'], hasLength(1));
      expect(task, isNot(contains('composite_file')));
      final psd = await File(task['psd_file'] as String).readAsBytes();
      expect(psd.buffer.asByteData().getInt16(42), -1);
    },
  );

  test('a preview alone cannot satisfy an SVG layering request', () async {
    mockGemini([pngPart]);
    final result = await run([
      ...gemini,
      '-p',
      'vector',
      '--layer-mode',
      'svg',
    ]);
    expect(result.code, 1);
    final task = result.json['results'].single;
    expect(task['error']['type'], 'invalid_response');
    expect(await File(task['files'].single as String).readAsBytes(), png);
  });

  test(
    'writing the same auxiliary name twice preserves the first file',
    () async {
      final options = await CliOptions.fromArguments(
        createCliParser().parse(['-p', 'mint', '--output-dir', directory.path]),
        environment,
        const Stream.empty(),
      );
      final writer = CliImageWriter(options);
      addTearDown(writer.close);
      const suffix = '1-composite.png';
      final path = await writer.writeAuxiliaryBytes(png, suffix: suffix);
      await expectLater(
        writer.writeAuxiliaryBytes(base64Decode(_pngBase64), suffix: suffix),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File(path).readAsBytes(), png);
    },
  );

  test('help exits successfully without configuration or a request', () async {
    final result = await _run(['--help'], {});
    expect(result.code, 0);
    expect(result.output, contains('--parallel'));
    expect(result.error, isEmpty);
    expect(paths, isEmpty);
  });

  test(
    'profiles lists public fields and active state without any secrets',
    () async {
      final settings = await writeSettings([
        savedProfile('first', '默认配置', key: 'first-saved-secret'),
        savedProfile(
          'second',
          '备用配置',
          key: 'second-saved-secret',
          model: 'model-b',
        ),
        savedProfile('empty', '尚未配置密钥', key: ''),
      ], activeId: 'second');
      final result = await run(
        ['profiles'],
        env: {'MINT_IMAGE_SETTINGS_FILE': settings.path},
      );
      expect(result.code, 0);
      expect(result.error, isEmpty);
      expect(result.json['active_profile_id'], 'second');
      final profiles = result.json['profiles'] as List;
      expect(profiles.length, 3);
      expect(profiles[0]['name'], '默认配置');
      expect(profiles[1]['base_url'], environment['MINT_IMAGE_BASE_URL']);
      expect(profiles[1]['model'], 'model-b');
      expect(profiles[1]['api_mode'], 'images');
      expect(profiles[1]['is_active'], isTrue);
      expect(profiles[2]['has_api_key'], isFalse);
      for (final secret in [
        'first-saved-secret',
        'second-saved-secret',
        'optimizer-secret-not-for-cli',
        'webdav-secret-not-for-cli',
      ]) {
        expect(result.output, isNot(contains(secret)));
      }
      expect(
        profiles.every(
          (item) => !item.containsKey('apiKey') && !item.containsKey('api_key'),
        ),
        isTrue,
      );
      expect(paths, isEmpty);
    },
  );

  test('profiles without saved settings returns an empty list', () async {
    final result = await run(['profiles'], env: {});
    expect(result.code, 0);
    expect(result.json['profiles'], isEmpty);
    expect(result.json['active_profile_id'], isNull);
    expect(paths, isEmpty);
  });

  test('profiles help succeeds without opening a settings file', () async {
    final result = await _run(
      ['profiles', '--help'],
      {'MINT_IMAGE_SETTINGS_FILE': p.join(directory.path, 'missing.json')},
    );
    expect(result.code, 0);
    expect(result.output, contains('mint-image profiles'));
    expect(result.error, isEmpty);
    expect(paths, isEmpty);
  });

  test(
    'an explicitly missing settings file is an actionable config error',
    () async {
      final result = await run([
        'profiles',
        '--settings-file',
        p.join(directory.path, 'missing.json'),
      ], env: {});
      expect(result.code, 2);
      expect(result.json['error']['type'], 'config_error');
      expect(result.error, contains('missing.json'));
      expect(paths, isEmpty);
    },
  );

  test('command settings-file overrides its environment variable', () async {
    final settings = await writeSettings([savedProfile('saved', '指定文件')]);
    final result = await run(
      ['profiles', '--settings-file', settings.path],
      env: {'MINT_IMAGE_SETTINGS_FILE': p.join(directory.path, 'missing.json')},
    );
    expect(result.code, 0);
    expect(result.json['profiles'][0]['name'], '指定文件');
    expect(paths, isEmpty);
  });

  test(
    'profiles add keeps other settings and can be used by generate',
    () async {
      final settings = await writeSettings([savedProfile('first', '默认配置')]);
      final before = jsonDecode(await settings.readAsString()) as Map;
      final env = {'MINT_IMAGE_SETTINGS_FILE': settings.path};
      final added = await run(
        [
          'profiles',
          'add',
          '--name',
          ' 中转 ',
          '--base-url',
          environment['MINT_IMAGE_BASE_URL']!,
          '--model',
          'relay-model',
          '--api-key-stdin',
        ],
        env: env,
        input: '\uFEFFadded-secret\r\n',
      );
      expect(added.code, 0, reason: added.output);
      expect(added.error, isEmpty);
      expect(added.output, isNot(contains('added-secret')));
      expect(added.json['active_profile_id'], 'first');
      expect(added.json['profile'], {
        'id': isNotEmpty,
        'name': '中转',
        'base_url': environment['MINT_IMAGE_BASE_URL'],
        'model': 'relay-model',
        'api_mode': 'images',
        'stream': false,
        'is_active': false,
        'has_api_key': true,
      });
      expect(paths, isEmpty);

      const key = 'flutter.${SettingsModel.storageKey}';
      final after = jsonDecode(await settings.readAsString()) as Map;
      final oldModel = jsonDecode(before[key] as String) as Map;
      final newModel = jsonDecode(after[key] as String) as Map;
      expect((newModel['profiles'] as List).first, oldModel['profiles'][0]);
      expect(newModel..remove('profiles'), oldModel..remove('profiles'));

      final generated = await run([
        'generate',
        '--profile',
        '中转',
        '--prompt',
        'cat',
      ], env: env);
      expect(generated.code, 0, reason: generated.output);
      expect(authorization, ['Bearer added-secret']);
    },
  );

  test('profiles add saves protocol options and can activate', () async {
    final settings = await writeSettings([savedProfile('first', '默认配置')]);
    final env = {
      'MINT_IMAGE_SETTINGS_FILE': settings.path,
      'MINT_IMAGE_API_KEY': 'environment-secret',
    };
    final gemini = await run([
      ...['profiles', 'add', '-n', 'Banana', '--api-mode', 'gemini'],
      ...['--thinking-level', 'high', '--stream', '--activate'],
    ], env: env);
    expect(gemini.code, 0, reason: gemini.output);
    final profile = gemini.json['profile'] as Map;
    expect(gemini.json['active_profile_id'], profile['id']);
    expect(profile['is_active'], isTrue);
    expect(profile['stream'], isTrue);
    expect(profile['model'], 'gemini-nano-banana-3');
    expect(profile['base_url'], 'https://generativelanguage.googleapis.com');
    expect(profile['gemini_thinking_level'], 'high');

    final responses = await run([
      ...['profiles', 'add', '-n', 'Responses', '--api-mode', 'responses'],
      ...['--reasoning-effort', 'low', '--size-in-prompt'],
      ...['--safety-identifier', 'anonymous'],
    ], env: env);
    expect(responses.code, 0, reason: responses.output);
    final preferences = jsonDecode(await settings.readAsString()) as Map;
    final model =
        jsonDecode(preferences['flutter.${SettingsModel.storageKey}'] as String)
            as Map;
    final saved = ApiProfile.fromJson(
      Map<String, dynamic>.from((model['profiles'] as List).last as Map),
    );
    expect(saved.apiKey, 'environment-secret');
    expect(saved.reasoningEffort, ResponsesReasoningEffort.low);
    expect(saved.includeSizeInPrompt, isTrue);
    expect(saved.safetyIdentifier, 'anonymous');
    expect(paths, isEmpty);
  });

  test(
    'concurrent profiles add calls do not lose updates',
    () async {
      final settings = await writeSettings([savedProfile('first', '默认配置')]);
      final env = {
        'MINT_IMAGE_SETTINGS_FILE': settings.path,
        'MINT_IMAGE_API_KEY': 'environment-secret',
      };
      final results = await Future.wait([
        for (var i = 0; i < 6; i++)
          run(['profiles', 'add', '-n', '$i'], env: env),
      ]);
      expect(results.map((result) => result.code), everyElement(0));
      final listed = await run(['profiles'], env: env);
      expect(listed.json['profiles'], hasLength(7));
    },
    skip:
        !Platform.isWindows &&
            Platform.environment['MINT_IMAGE_CLI_BINARY'] == null
        ? 'POSIX file locks only apply between processes.'
        : false,
  );

  test('invalid profiles add calls leave the settings untouched', () async {
    final settings = await writeSettings([savedProfile('first', '默认配置')]);
    final before = await settings.readAsString();
    const key = ['--api-key', 'argument-secret'];
    for (final args in [
      [...key],
      ['--name', ' ', ...key],
      ['--name', '默认配置', ...key],
      ['--name', 'new'],
      ['--name', 'new', '--api-key-stdin'],
      ['--name', 'new', '--api-key-stdin', ...key],
      ['--name', 'new', '--base-url', 'ftp://example.com', ...key],
      ['--name', 'new', '--model', '', ...key],
      ['--name', 'new', '--api-mode', 'unknown', ...key],
      ['--name', 'new', '--thinking-level', 'high', ...key],
      ['--name', 'new', '--reasoning-effort', 'low', ...key],
      ['--name', 'new', '--api-mode', 'images_async', '--stream', ...key],
      ['--name', 'new', 'extra', ...key],
    ]) {
      final result = await run(
        ['profiles', 'add', ...args],
        env: {'MINT_IMAGE_SETTINGS_FILE': settings.path},
      );
      expect(result.code, 2, reason: '$args ${result.output}');
      expect(result.output + result.error, isNot(contains('argument-secret')));
      expect(await settings.readAsString(), before);
    }
    final help = await run(['profiles', 'add', '--help'], env: {});
    expect(help.code, 0);
    expect(help.output, contains('--api-key-stdin'));
    expect(paths, isEmpty);
  });

  test('profiles add updates native macOS preferences', () async {
    final home = p.join(directory.path, 'home');
    final settings = await writeSettings(
      [savedProfile('native', '桌面配置')],
      path: p.join(home, 'Library', 'Preferences', 'com.aiqin.mintImage.plist'),
    );
    final converted = await Process.run('/usr/bin/plutil', [
      '-convert',
      'binary1',
      '--',
      settings.path,
    ]);
    expect(converted.exitCode, 0);
    final env = {'HOME': home, 'MINT_IMAGE_API_KEY': 'environment-secret'};
    final added = await run(['profiles', 'add', '-n', 'A & <B>'], env: env);
    expect(added.code, 0, reason: added.output);
    final listed = await run(['profiles'], env: env);
    expect((listed.json['profiles'] as List).map((item) => item['name']), [
      '桌面配置',
      'A & <B>',
    ]);
  }, skip: !Platform.isMacOS);

  test(
    'generation uses the current saved profile without connection flags',
    () async {
      final settings = await writeSettings([
        savedProfile(
          'first',
          '默认配置',
          key: 'first-saved-secret',
          model: 'model-a',
        ),
        savedProfile(
          'second',
          '当前配置',
          key: 'second-saved-secret',
          model: 'model-b',
        ),
      ], activeId: 'second');
      respond = (request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        expect(body['model'], 'model-b');
        await _json(request, {
          'data': [
            {'b64_json': _pngBase64},
          ],
        });
      };
      final result = await run(
        ['generate', '--prompt', 'cat'],
        env: {'MINT_IMAGE_SETTINGS_FILE': settings.path},
      );
      expect(result.code, 0);
      expect(authorization, ['Bearer second-saved-secret']);
      expect(paths, ['/v1/images/generations']);
    },
  );

  for (final flag in ['--model', '-m']) {
    test(
      '$flag overrides only the model for this call and keeps saved settings',
      () async {
        final settings = await writeSettings([
          savedProfile('saved', '已保存', key: 'saved-only-secret'),
        ]);
        final before = await settings.readAsString();
        final models = <Object?>[];
        respond = (request) async {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          models.add(body['model']);
          await _json(request, {
            'data': [
              {'b64_json': _pngBase64},
            ],
          });
        };
        final env = {'MINT_IMAGE_SETTINGS_FILE': settings.path};
        final overridden = await run([
          '--profile',
          '已保存',
          '--prompt',
          'cat',
          flag,
          'one-off-model',
        ], env: env);
        expect(overridden.code, 0);
        final inherited = await run(['--prompt', 'cat'], env: env);
        expect(inherited.code, 0);
        expect(models, ['one-off-model', 'saved-image-model']);
        // The saved profile's base URL (the fixture server) and key are reused.
        expect(authorization, [
          'Bearer saved-only-secret',
          'Bearer saved-only-secret',
        ]);
        expect(await settings.readAsString(), before);
      },
    );
  }

  test(
    'discovers the desktop native preference file automatically',
    () async {
      final home = p.join(directory.path, 'home');
      final appData = p.join(directory.path, 'roaming');
      final path = Platform.isWindows
          ? p.join(appData, 'com.aiqin', 'MintImage', 'shared_preferences.json')
          : p.join(
              home,
              'Library',
              'Containers',
              'com.aiqin.mintImage',
              'Data',
              'Library',
              'Preferences',
              'com.aiqin.mintImage.plist',
            );
      final settings = await writeSettings([
        savedProfile('native', '桌面配置'),
      ], path: path);
      if (Platform.isMacOS) {
        final converted = await Process.run('/usr/bin/plutil', [
          '-convert',
          'binary1',
          '--',
          settings.path,
        ]);
        expect(converted.exitCode, 0);
      }
      final before = await settings.readAsBytes();
      final env = {'APPDATA': appData, 'HOME': home};
      final listing = await run(['profiles'], env: env);
      final results = await Future.wait([
        run(['--prompt', 'cat'], env: env),
        run(['--prompt', 'dog'], env: env),
      ]);
      expect(listing.code, 0);
      expect(listing.json['profiles'][0]['name'], '桌面配置');
      expect(results.map((result) => result.code), [0, 0]);
      expect(authorization, [
        'Bearer saved-profile-secret',
        'Bearer saved-profile-secret',
      ]);
      expect(await settings.readAsBytes(), before);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );

  for (final selector in ['备用 配置', 'second']) {
    test('selects a saved profile by name or ID: $selector', () async {
      final settings = await writeSettings([
        savedProfile('first', '当前配置', key: 'current-secret'),
        savedProfile('second', '备用 配置', key: 'selected-secret'),
      ]);
      final result = await run([
        '--prompt',
        'cat',
        '--profile',
        selector,
        '--settings-file',
        settings.path,
      ], env: {});
      expect(result.code, 0);
      expect(authorization, ['Bearer selected-secret']);
    });
  }

  test(
    'explicit connection options override environment and saved profile',
    () async {
      final settings = await writeSettings([savedProfile('saved', '已保存')]);
      respond = (request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        expect(body['model'], 'command-model');
        await _json(request, {
          'data': [
            {'b64_json': _pngBase64},
          ],
        });
      };
      final result = await run(
        [
          '--prompt',
          'cat',
          '--api-key',
          'command-secret',
          '--model',
          'command-model',
          '--base-url',
          environment['MINT_IMAGE_BASE_URL']!,
        ],
        env: {
          'MINT_IMAGE_SETTINGS_FILE': settings.path,
          'MINT_IMAGE_API_KEY': 'environment-secret',
          'MINT_IMAGE_BASE_URL': 'http://127.0.0.1:1',
          'MINT_IMAGE_MODEL': 'environment-model',
        },
      );
      expect(result.code, 0);
      expect(authorization, ['Bearer command-secret']);
    },
  );

  test('environment connection options override the saved profile', () async {
    final settings = await writeSettings([savedProfile('saved', '已保存')]);
    respond = (request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      expect(body['model'], 'environment-model');
      await _json(request, {
        'data': [
          {'b64_json': _pngBase64},
        ],
      });
    };
    final result = await run(
      ['--prompt', 'cat'],
      env: {
        ...environment,
        'MINT_IMAGE_SETTINGS_FILE': settings.path,
        'MINT_IMAGE_MODEL': 'environment-model',
      },
    );
    expect(result.code, 0);
    expect(authorization, ['Bearer $_key']);
  });

  test('inherits saved Responses protocol and stream setting', () async {
    final settings = await writeSettings([
      {
        ...savedProfile(
          'saved',
          'Responses 配置',
          apiMode: 'responses',
          stream: true,
        ),
        'reasoningEffort': 'low',
        'includeSizeInPrompt': true,
      },
    ]);
    respond = (request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      expect(body['stream'], isTrue);
      expect(body['model'], 'saved-image-model');
      expect(body['reasoning'], {'effort': 'low'});
      final prompt = body['input'][0]['content'][0]['text'] as String;
      if (body['tools'][0].containsKey('size')) {
        expect(prompt, startsWith('cat\n\n'));
        expect(prompt, contains('1536 pixels wide by 1024 pixels high'));
        expect(prompt, contains('3:2'));
      } else {
        expect(prompt, 'cat');
      }
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
      );
      request.response.write(
        'data: ${jsonEncode({
          'type': 'response.completed',
          'response': {
            'output': [
              {'type': 'image_generation_call', 'result': _pngBase64},
            ],
          },
        })}\n\n',
      );
      await request.response.close();
    };
    for (final size in ['1536x1024', 'auto']) {
      final result = await run(
        ['--prompt', 'cat', '--size', size],
        env: {'MINT_IMAGE_SETTINGS_FILE': settings.path},
      );
      expect(result.code, 0);
    }
    expect(paths, ['/v1/responses', '/v1/responses']);
  });

  for (final inheritProtocol in [false, true]) {
    test('runs async Images tasks (saved=$inheritProtocol)', () async {
      final settings = inheritProtocol
          ? await writeSettings([
              savedProfile(
                'saved',
                '异步图片',
                apiMode: 'images_async',
                stream: true,
              ),
            ])
          : null;
      respond = (request) async {
        if (request.method == 'POST') {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          expect(body['async'], isTrue);
          expect(body.containsKey('stream'), isFalse);
          await _json(request, {'task_id': 'task_cli', 'status': 'processing'});
        } else {
          expect(request.uri.path, '/v1/tasks/task_cli');
          await _json(request, {
            'data': [
              {'b64_json': _pngBase64},
            ],
          });
        }
      };

      final result = await run(
        [
          '--prompt',
          'cat',
          if (!inheritProtocol) ...['--api-mode', 'images_async', '--stream'],
        ],
        env: settings == null
            ? environment
            : {'MINT_IMAGE_SETTINGS_FILE': settings.path},
      );
      expect(result.code, 0);
      expect(paths, ['/v1/images/generations', '/v1/tasks/task_cli']);
      expect(result.error, isEmpty);
    });
  }

  test('explicit mode and --no-stream override the saved options', () async {
    final settings = await writeSettings([
      savedProfile('saved', 'Responses 配置', apiMode: 'responses', stream: true),
    ]);
    respond = (request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      expect(body.containsKey('stream'), isFalse);
      await _json(request, {
        'data': [
          {'b64_json': _pngBase64},
        ],
      });
    };
    final result = await run(
      ['--prompt', 'cat', '--api-mode', 'images', '--no-stream'],
      env: {'MINT_IMAGE_SETTINGS_FILE': settings.path},
    );
    expect(result.code, 0);
    expect(paths, ['/v1/images/generations']);
  });

  test('inherits the saved global timeout', () async {
    final settings = await writeSettings([
      savedProfile('saved', '短超时'),
    ], timeout: 1);
    respond = (request) async {
      await request.drain<void>();
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      await _json(request, {
        'data': [
          {'b64_json': _pngBase64},
        ],
      });
    };
    final result = await run(
      ['--prompt', 'cat'],
      env: {'MINT_IMAGE_SETTINGS_FILE': settings.path},
    );
    expect(result.code, 1);
    expect(result.error, contains('超时'));
  });

  test(
    'unknown or ambiguous profiles fail before submitting a request',
    () async {
      final settings = await writeSettings([
        savedProfile('first', '同名配置'),
        savedProfile('second', '同名配置'),
      ]);
      for (final selector in ['missing', '同名配置']) {
        final result = await run([
          '--prompt',
          'cat',
          '--profile',
          selector,
          '--settings-file',
          settings.path,
        ], env: {});
        expect(result.code, 2);
        expect(result.json['error']['type'], 'config_error');
        expect(result.error, contains('mint-image profiles'));
        expect(paths, isEmpty);
      }
    },
  );

  test(
    'a requested profile cannot silently fall back when no store exists',
    () async {
      final result = await run([
        '--prompt',
        'cat',
        '--profile',
        'missing',
      ], env: {});
      expect(result.code, 2);
      expect(result.json['error']['type'], 'config_error');
      expect(paths, isEmpty);
    },
  );

  test(
    'corrupt settings report the file without exposing its contents',
    () async {
      final file = File(p.join(directory.path, 'broken.json'));
      await file.writeAsString('{"apiKey":"corrupt-secret" broken');
      final result = await run([
        'profiles',
        '--settings-file',
        file.path,
      ], env: {});
      expect(result.code, 2);
      expect(result.error, contains('broken.json'));
      expect(result.output, isNot(contains('corrupt-secret')));
      expect(result.error, isNot(contains('corrupt-secret')));
      expect(paths, isEmpty);
    },
  );

  test(
    '--no-app-config skips stored settings and preserves independent use',
    () async {
      final result = await run(
        ['--prompt', 'cat', '--no-app-config'],
        env: {
          ...environment,
          'MINT_IMAGE_SETTINGS_FILE': p.join(directory.path, 'missing.json'),
        },
      );
      expect(result.code, 0);
      expect(authorization, ['Bearer $_key']);
    },
  );

  test('provider errors redact saved profile keys', () async {
    final settings = await writeSettings([savedProfile('saved', '已保存')]);
    respond = (request) async => _json(request, {
      'error': 'Invalid key saved-profile-secret',
    }, status: 401);
    final result = await run(
      ['--prompt', 'cat'],
      env: {'MINT_IMAGE_SETTINGS_FILE': settings.path},
    );
    expect(result.code, 1);
    expect(result.output, isNot(contains('saved-profile-secret')));
    expect(result.error, contains('[REDACTED]'));
  });

  for (final conflicting in [
    ['--profile', 'some-name'],
    ['--settings-file', 'settings.json'],
  ]) {
    test(
      'disabled app configuration rejects conflicting selectors: $conflicting',
      () async {
        final result = await run([
          '--prompt',
          'cat',
          '--no-app-config',
          ...conflicting,
        ]);
        expect(result.code, 2);
        expect(result.json['error']['type'], 'invalid_arguments');
        expect(paths, isEmpty);
      },
    );
  }

  test('generates from text/plain JSON with normalized /v1 URL', () async {
    Map<String, dynamic>? body;
    respond = (request) async {
      body = jsonDecode(await utf8.decoder.bind(request).join());
      request.response.headers.contentType = ContentType.text;
      request.response.write(
        jsonEncode({
          'data': [
            {'b64_json': _pngBase64},
          ],
        }),
      );
      await request.response.close();
    };
    final result = await run([
      'generate',
      '--prompt',
      '中文提示词：薄荷色的猫',
      '--base-url',
      '${environment['MINT_IMAGE_BASE_URL']}/v1/',
      '--size',
      '1536x1024',
    ]);
    expect(result.code, 0);
    expect(result.error, isEmpty);
    expect(paths, ['/v1/images/generations']);
    expect(authorization, ['Bearer $_key']);
    expect(body!['model'], 'gpt-image-2');
    expect(body!['size'], '1536x1024');
    expect(body!['prompt'], '中文提示词：薄荷色的猫');
    expect(body!.containsKey('stream'), isFalse);
    final file = File(result.json['results'][0]['files'][0] as String);
    expect(p.isAbsolute(file.path), isTrue);
    expect(await file.readAsBytes(), base64Decode(_pngBase64));
  });

  test('bounded workers overlap and finish all tasks', () async {
    var active = 0;
    var maximumActive = 0;
    respond = (request) async {
      await request.drain<void>();
      active++;
      if (active > maximumActive) maximumActive = active;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      active--;
      await _json(request, {
        'data': [
          {'b64_json': _pngBase64},
        ],
      });
    };
    final result = await run([
      '--prompt',
      'cat',
      '--count',
      '5',
      '--parallel',
      '2',
    ]);
    expect(result.code, 0);
    expect(maximumActive, 2);
    expect(paths.length, 5);
    expect(result.json['succeeded'], 5);
    final results = result.json['results'] as List;
    expect(results.map((item) => item['index']), [1, 2, 3, 4, 5]);
    expect(results.expand((item) => item['files']).toSet().length, 5);
  });

  test('independent invocations safely share an output directory', () async {
    final results = await Future.wait([
      run(['--prompt', 'cat']),
      run(['--prompt', 'dog']),
    ]);
    expect(results.map((result) => result.code), [0, 0]);
    final paths = results
        .map((result) => result.json['results'][0]['files'][0] as String)
        .toSet();
    expect(paths.length, 2);
    for (final path in paths) {
      expect(await File(path).readAsBytes(), base64Decode(_pngBase64));
    }
  });

  test('multipart editing uploads every reference image', () async {
    final image = File(p.join(directory.path, '参考图, one.png'));
    await image.writeAsBytes(base64Decode(_pngBase64));
    String? body;
    respond = (request) async {
      expect(request.headers.contentType!.mimeType, 'multipart/form-data');
      body = latin1.decode(
        await request.fold<List<int>>([], (a, b) => a..addAll(b)),
      );
      await _json(request, {
        'data': [
          {'b64_json': _pngBase64},
        ],
      });
    };
    final result = await run([
      '--prompt',
      'make it green',
      '--image',
      image.path,
      '--image',
      image.path,
    ]);
    expect(result.code, 0);
    expect(paths, ['/v1/images/edits']);
    expect('name="image[]"'.allMatches(body!).length, 2);
    expect(body, contains('make it green'));
  });

  test('Responses API uses the shared image tool protocol', () async {
    respond = (request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      expect(body['model'], 'fixture-responses-model');
      expect(body['reasoning'], {'effort': 'high'});
      expect(body['tools'][0]['type'], 'image_generation');
      expect(body['tools'][0].containsKey('size'), isFalse);
      await _json(request, {
        'output': [
          {'type': 'image_generation_call', 'result': _pngBase64},
        ],
      });
    };
    final result = await run([
      '--prompt',
      'cat',
      '--api-mode',
      'responses',
      '--model',
      'fixture-responses-model',
      '--reasoning-effort',
      'high',
      '--size',
      'auto',
    ]);
    expect(result.code, 0);
    expect(paths, ['/v1/responses']);
  });

  test(
    'downloads a returned URL without leaking the API authorization',
    () async {
      respond = (request) async {
        if (request.uri.path == '/image.png') {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(base64Decode(_pngBase64));
          await request.response.close();
        } else {
          await _json(request, {
            'data': [
              {'url': '${environment['MINT_IMAGE_BASE_URL']}/image.png'},
            ],
          });
        }
      };
      final result = await run(['--prompt', 'cat']);
      expect(result.code, 0);
      expect(paths, ['/v1/images/generations', '/image.png']);
      expect(authorization, ['Bearer $_key', null]);
    },
  );

  test('HTTP failure keeps status and reason and redacts the key', () async {
    respond = (request) async => _json(request, {
      'error': {'message': 'Invalid API key: $_key'},
    }, status: 401);
    final result = await run(['--prompt', 'cat']);
    expect(result.code, 1);
    expect(result.output, isNot(contains(_key)));
    expect(result.error, isNot(contains(_key)));
    final error = result.json['results'][0]['error'] as Map;
    expect(error['http_status'], 401);
    expect(error['message'], contains('Invalid API key: [REDACTED]'));
    expect(jsonDecode(result.error)['index'], 1);
  });

  test('HTTP 200 error payload preserves the provider failure', () async {
    respond = (request) async => _json(request, {
      'error': {'message': 'Model permission denied'},
    });
    final result = await run(['--prompt', 'cat']);
    expect(result.code, 1);
    expect(result.error, contains('Model permission denied'));
  });

  test('streaming HTTP failures preserve status and provider reason', () async {
    respond = (request) async => _json(request, {
      'error': {'message': 'Streaming permission denied'},
    }, status: 403);
    final result = await run(['--prompt', 'cat', '--stream']);
    expect(result.code, 1);
    expect(result.error, contains('Streaming permission denied'));
    expect(result.json['results'][0]['error']['http_status'], 403);
  });

  for (final mode in ['images', 'responses']) {
    test('streaming $mode error events preserve the cause', () async {
      respond = (request) async {
        await request.drain<void>();
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        request.response.write(
          'event: error\ndata: ${jsonEncode({
            'error': {'message': 'Upstream rendering failed'},
          })}\n\n',
        );
        await request.response.close();
      };
      final result = await run([
        '--prompt',
        'cat',
        '--stream',
        '--api-mode',
        mode,
      ]);
      expect(result.code, 1);
      expect(result.error, contains('Upstream rendering failed'));
    });
  }

  test('streaming completion saves the final image', () async {
    respond = (request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      expect(body['stream'], isTrue);
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      request.response.write(
        'event: image_generation.completed\ndata: ${jsonEncode({'b64_json': _pngBase64})}\n\n',
      );
      await request.response.close();
    };
    final result = await run(['--prompt', 'cat', '--stream']);
    expect(result.code, 0);
    expect(result.error, isEmpty);
  });

  test('a Responses failure event keeps the nested upstream cause', () async {
    respond = (request) async {
      await request.drain<void>();
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
      );
      request.response.write(
        'data: ${jsonEncode({
          'type': 'response.failed',
          'response': {
            'error': {'message': 'Rendering capacity exhausted'},
          },
        })}\n\n',
      );
      await request.response.close();
    };
    final result = await run([
      '--prompt',
      'cat',
      '--stream',
      '--api-mode',
      'responses',
    ]);
    expect(result.code, 1);
    expect(result.error, contains('Rendering capacity exhausted'));
  });

  test('batch partial failure keeps successes and returns failure', () async {
    var received = 0;
    respond = (request) async {
      received++;
      if (received == 2) {
        await _json(request, {'error': 'Quota exhausted'}, status: 429);
      } else {
        await _json(request, {
          'data': [
            {'b64_json': _pngBase64},
          ],
        });
      }
    };
    final result = await run([
      '--prompt',
      'cat',
      '--count',
      '3',
      '--parallel',
      '2',
    ]);
    expect(result.code, 1);
    expect(result.json['succeeded'], 2);
    expect(result.json['failed'], 1);
    expect(result.error, contains('Quota exhausted'));
    expect(const LineSplitter().convert(result.error).length, 1);
  });

  for (final payload in [
    {'data': []},
    {
      'data': [{}],
    },
    {
      'data': [
        {'b64_json': 'invalid base64!'},
      ],
    },
    {
      'data': [
        {'b64_json': base64Encode(utf8.encode('<html>error</html>'))},
      ],
    },
  ]) {
    test('rejects missing or invalid image content: $payload', () async {
      respond = (request) async => _json(request, payload);
      final result = await run(['--prompt', 'cat']);
      expect(result.code, 1);
      expect(result.json['results'][0]['error']['type'], 'invalid_response');
      expect(await directory.list().toList(), isEmpty);
    });
  }

  test(
    'download HTTP failure reports download status and provider reason',
    () async {
      respond = (request) async {
        if (request.uri.path == '/image.png') {
          await _json(request, {'error': 'Image expired'}, status: 403);
        } else {
          await _json(request, {
            'data': [
              {'url': '${environment['MINT_IMAGE_BASE_URL']}/image.png'},
            ],
          });
        }
      };
      final result = await run(['--prompt', 'cat']);
      expect(result.code, 1);
      expect(result.json['results'][0]['error']['http_status'], 403);
      expect(result.error, contains('Image expired'));
    },
  );

  test('timeout cancels the request and exits within the limit', () async {
    respond = (request) async {
      await request.drain<void>();
      await Future<void>.delayed(const Duration(milliseconds: 1600));
      await _json(request, {
        'data': [
          {'b64_json': _pngBase64},
        ],
      });
    };
    final stopwatch = Stopwatch()..start();
    final result = await run(['--prompt', 'cat', '--timeout', '1']);
    expect(result.code, 1);
    expect(result.error, contains('超时'));
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('the same task deadline includes image downloads', () async {
    respond = (request) async {
      await request.drain<void>();
      if (request.uri.path == '/slow.png') {
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        request.response.add(base64Decode(_pngBase64));
        await request.response.close();
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await _json(request, {
          'data': [
            {'url': '${environment['MINT_IMAGE_BASE_URL']}/slow.png'},
          ],
        });
      }
    };
    final result = await run(['--prompt', 'cat', '--timeout', '1']);
    expect(result.code, 1);
    expect(result.error, contains('超时'));
    expect(await directory.list().toList(), isEmpty);
  });

  test('connection failures preserve the system socket error', () async {
    final unused = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = unused.port;
    await unused.close(force: true);
    final result = await run([
      '--prompt',
      'cat',
      '--base-url',
      'http://127.0.0.1:$port',
      '--timeout',
      '5',
    ]);
    expect(result.code, 1);
    expect(result.error, contains('SocketException'));
    expect(result.error, contains('127.0.0.1'));
  });

  test('prompt can be read as UTF-8 from stdin or a file', () async {
    final prompts = <String>[];
    respond = (request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      prompts.add(body['prompt'] as String);
      await _json(request, {
        'data': [
          {'b64_json': _pngBase64},
        ],
      });
    };
    final prompt = File(p.join(directory.path, 'prompt.txt'));
    await prompt.writeAsString('\uFEFF第一行\n第二行');
    final fileResult = await run(['--prompt-file', prompt.path]);
    final stdinResult = await run(['--prompt-file', '-'], input: '另一只猫\n绿色背景');
    expect([fileResult.code, stdinResult.code], [0, 0]);
    expect(prompts, ['第一行\n第二行', '另一只猫\n绿色背景']);
  });

  test('explicit output path is exclusive and never overwrites', () async {
    final target = File(p.join(directory.path, 'output.png'));
    final first = await run(['--prompt', 'cat', '--output', target.path]);
    final second = await run(['--prompt', 'dog', '--output', target.path]);
    expect(first.code, 0);
    expect(second.code, 2);
    expect(second.error, contains('已存在'));
    expect(await target.readAsBytes(), base64Decode(_pngBase64));
    expect(paths.length, 1);
  });

  test(
    'concurrent writers cannot overwrite the same explicit output',
    () async {
      final target = File(p.join(directory.path, 'shared.png'));
      respond = (request) async {
        await request.drain<void>();
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await _json(request, {
          'data': [
            {'b64_json': _pngBase64},
          ],
        });
      };
      final results = await Future.wait([
        run(['--prompt', 'cat', '--output', target.path]),
        run(['--prompt', 'dog', '--output', target.path]),
      ]);
      expect(results.where((result) => result.code == 0).length, 1);
      expect(results.where((result) => result.code != 0).length, 1);
      expect(await target.readAsBytes(), base64Decode(_pngBase64));
    },
  );

  test('output directory failure occurs before a paid request', () async {
    final file = File(p.join(directory.path, 'file'));
    await file.writeAsString('do not overwrite');
    final result = await run(['--prompt', 'cat', '--output-dir', file.path]);
    expect(result.code, 1);
    expect(result.json['error']['type'], 'io_error');
    expect(paths, isEmpty);
    expect(await file.readAsString(), 'do not overwrite');
  });

  for (final args in [
    ['--prompt', 'cat', '--count', '0'],
    ['--prompt', 'cat', '--parallel', '-1'],
    ['--prompt', 'cat', '--timeout', 'none'],
    ['--prompt', 'cat', '--size', '0x1024'],
    ['--prompt', 'cat', '--quality', 'unknown'],
    ['--prompt', 'cat', '--unknown'],
    ['--prompt', 'cat', '--api-mode', 'unknown'],
    ['--prompt', 'cat', '--base-url', 'ftp://localhost'],
    ['--prompt', 'cat', '--base-url', 'https://user:password@example.com'],
    ['--prompt', 'cat', '--prompt-file', '-'],
    ['--prompt', ''],
  ]) {
    test('invalid arguments fail before contacting the API: $args', () async {
      final result = await run(args);
      expect(result.code, 2);
      expect(result.json['ok'], isFalse);
      expect(result.error, isNotEmpty);
      expect(paths, isEmpty);
    });
  }

  test('missing API key gives a clear input error', () async {
    final result = await run(['--prompt', 'cat'], env: {});
    expect(result.code, 2);
    expect(result.error, contains('MINT_IMAGE_API_KEY'));
    expect(paths, isEmpty);
  });

  test(
    'missing reference and prompt files give concrete input errors',
    () async {
      final missing = p.join(directory.path, 'missing.png');
      for (final args in [
        ['--prompt', 'cat', '--image', missing],
        ['--prompt-file', missing],
      ]) {
        final result = await run(args);
        expect(result.code, 2);
        expect(result.error, contains('missing.png'));
        expect(paths, isEmpty);
      }
    },
  );
}

Future<void> _json(HttpRequest request, Object body, {int status = 200}) async {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(body));
  await request.response.close();
}

class _Result {
  const _Result(this.code, this.output, this.error);
  final int code;
  final String output;
  final String error;
  Map<String, dynamic> get json => jsonDecode(output) as Map<String, dynamic>;
}

Future<_Result> _run(
  List<String> arguments,
  Map<String, String> environment, {
  String? input,
}) async {
  // The same fixture suite validates the core and the actual packaged process.
  final binary = Platform.environment['MINT_IMAGE_CLI_BINARY'];
  if (binary == null || binary.isEmpty) {
    final output = StringBuffer();
    final error = StringBuffer();
    final code = await runMintImageCli(
      arguments,
      environment: environment,
      input: Stream.value(utf8.encode(input ?? '')),
      output: output,
      errorOutput: error,
    );
    return _Result(code, output.toString(), error.toString());
  }
  final childEnvironment = {...Platform.environment}
    ..removeWhere(
      (key, _) =>
          key.startsWith('MINT_IMAGE_') ||
          const ['APPDATA', 'USERPROFILE', 'HOME'].contains(key.toUpperCase()),
    )
    ..addAll(environment);
  final process = await Process.start(
    p.absolute(binary),
    arguments,
    workingDirectory: File(binary).absolute.parent.path,
    environment: childEnvironment,
    includeParentEnvironment: false,
  );
  final output = utf8.decoder.bind(process.stdout).join();
  final error = utf8.decoder.bind(process.stderr).join();
  if (input != null) process.stdin.add(utf8.encode(input));
  await process.stdin.close();
  final code = await process.exitCode.timeout(
    const Duration(seconds: 10),
    onTimeout: () {
      process.kill();
      throw TimeoutException('CLI did not exit within 10 seconds');
    },
  );
  return _Result(code, await output, await error);
}
