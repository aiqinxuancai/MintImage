import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:args/args.dart';
import 'package:dio/dio.dart';

import '../core/api/image_edit_api.dart';
import '../core/api/image_generation_api.dart';
import '../core/models/generation_request.dart';
import '../core/models/image_layer.dart';
import '../core/models/image_record.dart';
import '../core/services/layer_compositor_service.dart';
import '../core/services/psd_export_service.dart';
import 'cli_error.dart';
import 'cli_image_writer.dart';
import 'cli_options.dart';
import 'cli_profile_options.dart';
import 'cli_settings_store.dart';

/// Runs without Flutter initialization or modifying application history. Only
/// `profiles add` changes the saved settings.
Future<int> runMintImageCli(
  List<String> arguments, {
  Map<String, String>? environment,
  Stream<List<int>>? input,
  StringSink? output,
  StringSink? errorOutput,
}) async {
  final env = environment ?? Platform.environment;
  final out = output ?? stdout;
  final err = errorOutput ?? stderr;
  final secrets = <String>[
    if (env['MINT_IMAGE_API_KEY'] != null) env['MINT_IMAGE_API_KEY']!.trim(),
    for (var i = 0; i < arguments.length; i++)
      if (arguments[i] == '--api-key' && i + 1 < arguments.length)
        arguments[i + 1].trim()
      else if (arguments[i].startsWith('--api-key='))
        arguments[i].substring('--api-key='.length).trim(),
  ];
  CliImageWriter? writer;
  try {
    final command = arguments.firstOrNull;
    final addProfile =
        command == 'profiles' && arguments.elementAtOrNull(1) == 'add';
    final listProfiles = command == 'profiles' && !addProfile;
    final parser = addProfile
        ? createProfileAddParser()
        : listProfiles
        ? createProfileListParser()
        : createCliParser();
    final raw = addProfile
        ? arguments.sublist(2)
        : command == 'generate' || listProfiles
        ? arguments.sublist(1)
        : arguments;
    final ArgResults args;
    try {
      args = parser.parse(raw);
    } on FormatException catch (error) {
      throw CliException('invalid_arguments', error.message);
    }
    if (args.rest.isNotEmpty) {
      throw const CliException(
        'invalid_arguments',
        '不支持的命令或位置参数，请运行 mint-image --help。',
      );
    }
    if (arguments.isEmpty || args['help'] as bool) {
      out.write(
        addProfile
            ? cliProfileAddUsage(parser)
            : listProfiles
            ? cliProfilesUsage(parser)
            : cliUsage(parser),
      );
      return 0;
    }
    if (addProfile) {
      final profile = await profileFromArguments(args, env, input ?? stdin);
      secrets.add(profile.apiKey);
      final saved = await CliSettingsStore(environment: env).addProfile(
        profile,
        activate: args['activate'] as bool,
        settingsFile: args['settings-file'] as String?,
      );
      out.writeln(jsonEncode(saved.addedJson(profile.id)));
      return 0;
    }
    final useAppConfig = listProfiles || args['app-config'] as bool;
    if (!useAppConfig &&
        (args['profile'] != null || args['settings-file'] != null)) {
      throw const CliException(
        'invalid_arguments',
        '--no-app-config 不能与 --profile 或 --settings-file 同时使用。',
      );
    }
    final settings = useAppConfig
        ? await CliSettingsStore(
            environment: env,
          ).load(settingsFile: args['settings-file'] as String?)
        : null;
    if (settings != null) {
      secrets.addAll(settings.profiles.map((profile) => profile.apiKey.trim()));
    }
    if (listProfiles) {
      out.writeln(
        jsonEncode(
          settings?.publicJson() ??
              {
                'ok': true,
                'settings_file': null,
                'active_profile_id': null,
                'profiles': <Object>[],
                'message': '未找到已保存的 MintImage 生图配置。',
              },
        ),
      );
      return 0;
    }
    final selector = args['profile'] as String?;
    if (selector != null && settings == null) {
      throw const CliException(
        'config_error',
        '未找到 MintImage 配置，请先在桌面端保存生图配置或运行 mint-image profiles add，也可以使用 --settings-file 指定配置文件。',
      );
    }
    final savedProfile = settings?.selectProfile(selector);
    final options = await CliOptions.fromArguments(
      args,
      env,
      input ?? stdin,
      savedProfile: savedProfile,
      savedTimeoutSeconds: settings?.timeoutSeconds,
    );
    secrets.add(options.profile.apiKey);
    final imageWriter = CliImageWriter(options);
    writer = imageWriter;
    await imageWriter.prepare();
    final results = List<Map<String, Object?>?>.filled(options.count, null);
    var nextIndex = 0;
    Future<void> worker() async {
      while (nextIndex < options.count) {
        // No await between claiming an index and incrementing it.
        final index = nextIndex++;
        results[index] = await _runTask(
          options,
          imageWriter,
          index + 1,
          secrets,
        );
        final result = results[index]!;
        if (result['ok'] == false) {
          err.writeln(
            jsonEncode({'index': index + 1, 'error': result['error']}),
          );
        }
      }
    }

    await Future.wait(
      List.generate(math.min(options.parallel, options.count), (_) => worker()),
    );
    final succeeded = results.where((result) => result!['ok'] == true).length;
    out.writeln(
      jsonEncode({
        'ok': succeeded == options.count,
        'requested': options.count,
        'succeeded': succeeded,
        'failed': options.count - succeeded,
        'results': results,
      }),
    );
    return succeeded == options.count ? 0 : 1;
  } catch (error) {
    final failure = describeCliError(error);
    final result = {'ok': false, 'error': failure.toJson(secrets)};
    out.writeln(jsonEncode(result));
    err.writeln(jsonEncode(result));
    return const [
          'invalid_arguments',
          'invalid_input',
          'config_error',
        ].contains(failure.type)
        ? 2
        : 1;
  } finally {
    writer?.close();
  }
}

Future<Map<String, Object?>> _runTask(
  CliOptions options,
  CliImageWriter writer,
  int index,
  List<String> secrets,
) async {
  final stopwatch = Stopwatch()..start();
  final cancelToken = CancelToken();
  final files = <String>[];
  final artifacts = <String, Object?>{};
  try {
    final results =
        await (options.request.hasAttachments
                ? const ImageEditApi().edit(
                    options.request,
                    options.profile,
                    timeoutSeconds: options.timeoutSeconds,
                    cancelToken: cancelToken,
                  )
                : const ImageGenerationApi().generate(
                    options.request,
                    options.profile,
                    timeoutSeconds: options.timeoutSeconds,
                    cancelToken: cancelToken,
                  ))
            .timeout(
              Duration(seconds: options.timeoutSeconds),
              onTimeout: () {
                cancelToken.cancel('任务超时');
                throw TimeoutException(
                  '任务超时（超过 ${options.timeoutSeconds} 秒），已取消请求。',
                );
              },
            );
    if (results.isEmpty || results.any((result) => !result.hasImageData)) {
      throw const CliException('invalid_response', '接口返回成功，但没有可保存的图片数据。');
    }
    if (options.outputPath != null && results.length != 1) {
      throw const CliException(
        'invalid_response',
        '接口返回多张图片，无法保存到单个 --output 文件，请使用 --output-dir。',
      );
    }
    final mode = options.request.layerMode;
    final layers = <Map<String, Object>>[];
    final rasterLayers = <PsdLayerInput>[];
    String? svgPath, previewPath;
    if (mode != ImageLayerMode.none) artifacts['layers'] = layers;
    for (var i = 0; i < results.length; i++) {
      final result = results[i];
      final saved = await writer.save(
        result,
        taskIndex: index,
        imageIndex: i + 1,
        cancelToken: cancelToken,
        remaining:
            Duration(seconds: options.timeoutSeconds) - stopwatch.elapsed,
      );
      files.add(saved.path);
      if (mode == ImageLayerMode.none) continue;

      final kind = switch (mode) {
        ImageLayerMode.svg =>
          saved.extension == 'svg'
              ? ImageLayerKind.svg
              : ImageLayerKind.composite,
        _ => i == 0 ? ImageLayerKind.background : ImageLayerKind.raster,
      };
      final name =
          result.label ??
          (kind == ImageLayerKind.raster ? '图层 ${i + 1}' : kind.label);
      layers.add({
        'index': i + 1,
        'name': name,
        'kind': kind.storageValue,
        'mime_type': kind == ImageLayerKind.svg ? 'image/svg+xml' : 'image/png',
        'path': saved.path,
      });
      if (kind == ImageLayerKind.svg) {
        svgPath ??= saved.path;
      } else if (kind == ImageLayerKind.composite) {
        previewPath ??= saved.path;
      } else {
        rasterLayers.add(PsdLayerInput(name: name, bytes: saved.bytes));
      }
    }

    const psd = PsdExportService();
    if (mode == ImageLayerMode.raster) {
      final composite = await const LayerCompositorService()
          .compositeRasterLayers(rasterLayers);
      artifacts['composite_file'] = await writer.writeAuxiliaryBytes(
        composite.pngBytes,
        suffix: '$index-composite.png',
      );
      if (options.exportPsd) {
        artifacts['psd_file'] = await writer.writeAuxiliaryBytes(
          await psd.encodePsdFromRasterLayers(rasterLayers),
          suffix: '$index.psd',
        );
      }
    } else if (mode == ImageLayerMode.svg) {
      if (svgPath == null) {
        throw const CliException('invalid_response', 'SVG 分层请求未返回 SVG 文档。');
      }
      if (previewPath != null) artifacts['composite_file'] = previewPath;
      if (options.exportPsd) {
        final record = ImageRecord.pending(
          id: 'cli-$index',
          request: options.request,
          model: options.profile.model,
          createdAt: DateTime.now(),
        ).copyWith(resultImagePath: svgPath, previewImagePath: previewPath);
        artifacts['psd_file'] = await writer.writeAuxiliaryBytes(
          await psd.encodePsdFromSvgRecord(record),
          suffix: '$index.psd',
        );
      }
    }
    return {
      'index': index,
      'ok': true,
      'files': files,
      ...artifacts,
      'elapsed_ms': stopwatch.elapsedMilliseconds,
    };
  } catch (error) {
    if (!cancelToken.isCancelled) cancelToken.cancel('任务失败');
    return {
      'index': index,
      'ok': false,
      'files': files,
      ...artifacts,
      'error': describeCliError(error).toJson(secrets),
      'elapsed_ms': stopwatch.elapsedMilliseconds,
    };
  }
}
