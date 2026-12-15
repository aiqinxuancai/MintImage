import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/api/openai_client.dart';
import '../core/models/encoded_image_format.dart';
import '../core/models/generation_request.dart';
import '../core/models/generation_result.dart';
import '../core/services/layer_compositor_service.dart';
import 'cli_error.dart';
import 'cli_options.dart';

class CliImageWriter {
  CliImageWriter(this.options)
    : _downloader = Dio(
        BaseOptions(
          connectTimeout: Duration(seconds: options.timeoutSeconds),
          receiveTimeout: Duration(seconds: options.timeoutSeconds),
        ),
      );

  final CliOptions options;
  // Never attach API authorization to a provider's image/CDN URL.
  final Dio _downloader;
  final String _runId = const Uuid().v4();

  Future<void> prepare() async {
    final directory = Directory(options.outputDirectory);
    await directory.create(recursive: true);
    // Fail before submitting a paid request if the destination is not writable.
    final probe = File(p.join(directory.path, '.mint-image-$_runId.tmp'));
    await probe.create(exclusive: true);
    try {
      await probe.writeAsBytes([0], flush: true);
    } finally {
      await probe.delete();
    }
  }

  Future<({String path, String extension, Uint8List bytes})> save(
    GenerationResult result, {
    required int taskIndex,
    required int imageIndex,
    required CancelToken cancelToken,
    required Duration remaining,
  }) async {
    Uint8List bytes;
    if (result.b64Json?.trim().isNotEmpty == true) {
      try {
        final raw = result.b64Json!.trim();
        bytes = switch (raw) {
          _ when raw.startsWith('data:') => UriData.parse(raw).contentAsBytes(),
          _ when raw.startsWith('<') => utf8.encode(raw),
          _ => base64Decode(raw),
        };
      } on FormatException {
        throw const CliException('invalid_response', '接口返回的图片 Base64 数据无效。');
      }
    } else if (result.imageUrl?.trim().isNotEmpty == true) {
      final uri = Uri.tryParse(result.imageUrl!.trim());
      if (uri == null ||
          !const ['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        throw const CliException('invalid_response', '接口返回的图片下载地址无效。');
      }
      if (remaining <= Duration.zero) {
        throw TimeoutException('任务超时，未能下载图片。');
      }
      final response = await _downloader
          .get<List<int>>(
            uri.toString(),
            options: Options(
              responseType: ResponseType.bytes,
              validateStatus: (_) => true,
            ),
            cancelToken: cancelToken,
          )
          .timeout(
            remaining,
            onTimeout: () {
              cancelToken.cancel('图片下载超时');
              throw TimeoutException('任务超时，图片下载未完成。');
            },
          );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        final errorResponse = Response<Object?>(
          requestOptions: response.requestOptions,
          statusCode: response.statusCode,
          data: utf8.decode(response.data ?? [], allowMalformed: true),
        );
        throw CliException(
          'download_error',
          '图片下载失败：${OpenAiClient.extractErrorMessage(DioException(requestOptions: response.requestOptions, response: errorResponse))}',
          httpStatus: response.statusCode,
        );
      }
      final data = response.data;
      bytes = data is Uint8List ? data : Uint8List.fromList(data ?? const []);
    } else {
      throw const CliException(
        'invalid_response',
        '接口返回成功，但没有图片 Base64 或 URL。',
      );
    }
    var extension = encodedImageExtension(bytes);
    if (extension == null) {
      throw const CliException(
        'invalid_response',
        '返回内容不是有效的 PNG/JPEG/WebP/GIF/SVG 图片（可能是空数据或错误页面）。',
      );
    }
    final mode = options.request.layerMode;
    if (mode == ImageLayerMode.raster && extension == 'svg') {
      throw const CliException('invalid_response', '栅格分层需要位图，接口返回了 SVG。');
    }
    // Gemini doesn't accept outputMimeType. Normalize raster artifacts only.
    if (mode != ImageLayerMode.none &&
        extension != 'svg' &&
        extension != 'png') {
      bytes = await _toPng(bytes);
      extension = 'png';
    }
    if (options.outputPath != null &&
        extension != options.request.outputFormat.fileExtension) {
      throw CliException(
        'invalid_response',
        '接口实际返回 $extension，与 --output 请求的 ${options.request.outputFormat.apiValue} 格式不一致。',
      );
    }
    if (cancelToken.isCancelled) throw cancelToken.cancelError!;
    final path =
        options.outputPath ??
        p.join(
          options.outputDirectory,
          'mint-$_runId-$taskIndex-$imageIndex.$extension',
        );
    return (
      path: await _writeExclusive(path, bytes),
      extension: extension,
      bytes: bytes,
    );
  }

  Future<String> writeAuxiliaryBytes(
    Uint8List bytes, {
    required String suffix,
  }) => _writeExclusive(
    p.join(options.outputDirectory, 'mint-$_runId-$suffix'),
    bytes,
  );

  static Future<Uint8List> _toPng(Uint8List bytes) => Isolate.run(
    () => img.encodePng(LayerCompositorService.decodeRgba(bytes)),
  );

  Future<String> _writeExclusive(String path, Uint8List bytes) async {
    final file = File(path);
    // Atomic exclusive creation also prevents concurrent processes overwriting.
    await file.create(exclusive: true);
    try {
      await file.writeAsBytes(bytes, flush: true);
    } catch (_) {
      await file.delete();
      rethrow;
    }
    return file.absolute.path;
  }

  void close() => _downloader.close(force: true);
}
