import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../models/encoded_image_format.dart';
import '../models/gemini_banana_models.dart';
import '../models/generation_request.dart';
import '../models/generation_result.dart';
import '../models/image_layer.dart';
import '../models/settings_model.dart';
import '../services/layer_compositor_service.dart';
import '../services/markup_validation.dart';
import 'api_request_logger.dart';
import 'openai_client.dart';

String buildGeminiGenerateContentUrl(
  ApiProfile profile, {
  required bool streaming,
}) => profile.geminiEndpoint(streaming: streaming);

Future<Map<String, dynamic>> buildGeminiImageBody({
  required GenerationRequest request,
  required ApiProfile profile,
}) async {
  final validation =
      request.validate(apiMode: ImageGenerationApiMode.gemini) ??
      validateGeminiModelCapabilities(
        request: request,
        model: profile.model,
        thinkingLevel: profile.geminiThinkingLevel,
      );
  if (validation != null) throw ApiException(validation);
  final parts = <Map<String, dynamic>>[];
  void addImage(Uint8List bytes, String mimeType) {
    parts.add({
      'inlineData': {'mimeType': mimeType, 'data': base64Encode(bytes)},
    });
  }

  for (final (index, path) in request.imagePaths.indexed) {
    final bytes = await File(path).readAsBytes();
    final ext =
        encodedImageExtension(bytes) ??
        p.extension(path).toLowerCase().replaceFirst('.', '');
    if (ext == 'svg') throw const ApiException('SVG 不支持作为参考图，请先导出为 PNG。');
    addImage(
      bytes,
      'image/${ext.isEmpty
          ? 'png'
          : ext == 'jpg'
          ? 'jpeg'
          : ext}',
    );
    if (index == 0 && request.markupPath != null) {
      final error = await validateMarkupAttachment(path, request.markupPath!);
      if (error != null) throw ApiException(error);
      final guide = await const LayerCompositorService().compositeMarkupGuide(
        path,
        request.markupPath!,
      );
      addImage(guide, 'image/png');
    }
  }
  final raster = request.layerMode == ImageLayerMode.raster;
  final prompt = [
    if (request.markupPath != null)
      'The first image is the clean original. The second is an annotated visual guide. Its strokes indicate target regions only. Do not reproduce any guide or markup strokes in the output.',
    raster
        ? buildRasterLayeringPrompt(
            userPrompt: request.prompt,
            hasAttachments: request.hasAttachments,
            layerCount: request.layerCount,
          )
        : request.prompt,
  ].join('\n');
  parts.add({'text': prompt});
  final imageConfig = {
    ...geminiImageDimensions(request, profile.model),
    if (request.background != ImageBackground.auto)
      'background': request.background.apiValue.toUpperCase(),
    if (request.layerMode == ImageLayerMode.svg) 'task': 'SVG_LAYERING',
  };
  final thinking = profile.geminiThinkingLevel.apiValue;
  return {
    'contents': [
      {'role': 'user', 'parts': parts},
    ],
    'generationConfig': {
      'responseModalities': ['TEXT', 'IMAGE'],
      if (thinking != null && supportsGeminiThinkingLevel(profile.model))
        'thinkingConfig': {'thinkingLevel': thinking},
      if (imageConfig.isNotEmpty) 'imageConfig': imageConfig,
    },
  };
}

class GeminiImageApi {
  const GeminiImageApi({this.requestLogService});
  final ApiRequestLogger? requestLogService;

  Future<List<GenerationResult>> generate(
    GenerationRequest request,
    ApiProfile profile, {
    required int timeoutSeconds,
    CancelToken? cancelToken,
  }) async {
    if (profile.apiKey.trim().isEmpty) {
      throw const ApiException('请填写 Gemini API Key。');
    }
    final urlError = validateApiBaseUrl(profile.baseUrl);
    if (urlError != null) throw ApiException(urlError);
    final streaming =
        profile.useStreaming && request.layerMode != ImageLayerMode.svg;
    final url = buildGeminiGenerateContentUrl(profile, streaming: streaming);
    final title = 'POST $url';
    final timeout = Duration(seconds: timeoutSeconds);
    final client = Dio(
      BaseOptions(
        headers: {
          'x-goog-api-key': profile.apiKey.trim(),
          'Accept': 'application/json',
        },
        connectTimeout: timeout,
        sendTimeout: timeout,
        receiveTimeout: timeout,
        responseType: ResponseType.stream,
        validateStatus: (status) => status != null,
      ),
    );
    final watch = Stopwatch()..start();
    try {
      final body = await buildGeminiImageBody(
        request: request,
        profile: profile,
      );
      // Log configuration and counts only. Never serialize inline images for logs.
      unawaited(
        requestLogService?.logRequest(
          title,
          '参考图 ${request.imagePaths.length} 张，标注 ${request.markupPath != null}\n${jsonEncode(body['generationConfig'])}',
        ),
      );
      final response = await client.post<ResponseBody>(
        url,
        data: body,
        cancelToken: cancelToken,
      );
      final status = response.statusCode ?? 0;
      final stream = utf8.decoder.bind(response.data!.stream);
      if (status < 200 || status >= 300) {
        final raw = await stream.join();
        String message = raw;
        try {
          final json = jsonDecode(raw);
          if (json case {'error': {'message': String detail}}) message = detail;
        } on FormatException {
          // Some relays return a plain text error page.
        }
        throw ApiException(
          'Gemini HTTP $status：${_brief(message)}',
          statusCode: status,
        );
      }
      final chunks = await _readChunks(stream);
      final results = parseGeminiImageResults(
        chunks,
        layerMode: request.layerMode,
      );
      unawaited(
        requestLogService?.logResponse(
          title,
          'HTTP $status，${watch.elapsedMilliseconds} ms，${results.length} 张图像，${results.map((r) => r.mimeType).join(", ")}',
        ),
      );
      return results;
    } catch (error) {
      final message = error is DioException
          ? OpenAiClient.extractErrorMessage(error)
          : error.toString();
      unawaited(requestLogService?.logError(title, _brief(message)));
      if (error is DioException && CancelToken.isCancel(error)) rethrow;
      if (error is ApiException) rethrow;
      if (error is FormatException) {
        throw const MissingImageDataException(
          'Gemini 响应格式无效，请检查中转站返回的 JSON 或 SSE 数据。',
        );
      }
      throw ApiException(_brief(message));
    } finally {
      client.close(force: true);
    }
  }
}

String _brief(String message) {
  final short = message.length > 512
      ? '${message.substring(0, 512)}…'
      : message;
  return short.replaceAll(RegExp(r'[A-Za-z0-9+/=]{80,}'), '[已省略图片数据]');
}

// Detect SSE from the payload, since relays can ignore alt=sse or mislabel JSON.
Future<List<dynamic>> _readChunks(Stream<String> stream) async {
  final chunks = <dynamic>[];
  final plain = StringBuffer();
  final event = StringBuffer();
  var eventName = '';
  void flush({bool partial = false}) {
    final text = event.toString().trim();
    if (eventName == 'error') {
      if (partial) return;
      Object? detail = text;
      try {
        final data = jsonDecode(text);
        if (data is Map) detail = data['error'] ?? data;
      } on FormatException {
        // Error events can carry plain text.
      }
      throw _geminiError(text.isEmpty ? '收到 SSE error 事件。' : detail);
    }
    if (text.isNotEmpty && text != '[DONE]') {
      try {
        final data = jsonDecode(text);
        if (data is List) {
          chunks.addAll(data);
        } else {
          chunks.add(data);
        }
      } on FormatException {
        // One SSE event can have several data lines. Some relays instead
        // omit the blank separator between two complete JSON events.
        if (partial) return;
        rethrow;
      }
    }
    eventName = '';
    event.clear();
  }

  await for (final raw in const LineSplitter().bind(stream)) {
    final line = raw.trimLeft();
    if (line.startsWith('event:')) {
      flush();
      eventName = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      if (event.isNotEmpty) flush(partial: true);
      event.writeln(line.substring(5));
    } else if (line.isEmpty) {
      flush();
    } else if (!line.startsWith(':') &&
        !line.startsWith('id:') &&
        !line.startsWith('retry:')) {
      if (eventName == 'error') {
        event.writeln(raw);
      } else {
        plain.writeln(raw);
      }
    }
  }
  flush();
  if (plain.isNotEmpty) {
    final json = jsonDecode(plain.toString());
    if (json is List) {
      chunks.addAll(json);
    } else {
      chunks.add(json);
    }
  }
  return chunks;
}

ApiException _geminiError(Object? error) {
  final detail = error is Map ? error['message'] ?? jsonEncode(error) : error;
  return ApiException('Gemini 请求失败，${_brief(detail.toString())}');
}

void _checkReason(Object? reason) {
  if (reason == null ||
      reason == '' ||
      reason == 'STOP' ||
      reason == 'FINISH_REASON_UNSPECIFIED' ||
      reason == 'BLOCK_REASON_UNSPECIFIED') {
    return;
  }
  final message = switch (reason) {
    'SAFETY' ||
    'IMAGE_SAFETY' ||
    'PROHIBITED_CONTENT' ||
    'IMAGE_PROHIBITED_CONTENT' ||
    'BLOCKLIST' ||
    'SPII' => '内容被安全策略拦截，请调整提示词或参考图。',
    'RECITATION' || 'IMAGE_RECITATION' => '生成内容与已有作品过于相似，请改用原创描述。',
    'NO_IMAGE' || 'IMAGE_OTHER' => '没有生成图片，请明确描述要生成的图像并检查模型。',
    'MAX_TOKENS' => '输出达到长度上限，请简化提示词或减少图层数。',
    _ => '生成已中止，请检查模型及输入内容。',
  };
  throw MissingImageDataException('Gemini ($reason) $message');
}

List<GenerationResult> parseGeminiImageResults(
  Object? response, {
  ImageLayerMode layerMode = ImageLayerMode.none,
}) {
  final results = <GenerationResult>[];
  final pending = StringBuffer();
  final svgPattern = RegExp(
    r'<((?:[\w.-]+:)?svg)(?=[\s/>])[^>]*?(?:/>|>[\s\S]*?</\1\s*>)',
  );
  void add(String data, String mime, String text) {
    final label = text
        .trim()
        .split('\n')
        .last
        .trim()
        .replaceAll(RegExp(r'^[#*\s]+|[*\s]+$'), '');
    results.add(
      GenerationResult(
        b64Json: data,
        mimeType: mime,
        textContent: text.isEmpty ? null : text,
        label: label.isEmpty || label.length > 80 ? null : label,
        layerKind: mime == 'image/svg+xml'
            ? ImageLayerKind.svg
            : layerMode == ImageLayerMode.svg
            ? ImageLayerKind.composite
            : layerMode == ImageLayerMode.raster && results.isEmpty
            ? ImageLayerKind.background
            : ImageLayerKind.raster,
      ),
    );
  }

  String consumeText() {
    final text = pending.toString().trim();
    pending.clear();
    if (layerMode != ImageLayerMode.svg) return text;
    var end = 0;
    for (final match in svgPattern.allMatches(text)) {
      final source = match.group(0)!;
      try {
        if (XmlDocument.parse(source).rootElement.name.local != 'svg') continue;
      } on XmlException {
        continue;
      }
      final before = text
          .substring(end, match.start)
          .replaceAll(RegExp(r'```(?:svg|xml)?\s*'), '')
          .trim();
      add(base64Encode(utf8.encode(source)), 'image/svg+xml', before);
      end = match.end;
    }
    if (end == 0) return text;
    return '';
  }

  for (final chunk in (response is List ? response : [response])) {
    if (chunk is! Map) continue;
    if (chunk['error'] != null) throw _geminiError(chunk['error']);
    final feedback = chunk['promptFeedback'];
    if (feedback is Map) _checkReason(feedback['blockReason']);
    final candidates = chunk['candidates'];
    if (candidates is! List || candidates.isEmpty || candidates.first is! Map) {
      continue;
    }
    final candidate = candidates.first as Map;
    _checkReason(candidate['finishReason']);
    final content = candidate['content'];
    final parts = content is Map ? content['parts'] : null;
    if (parts is! List) continue;
    for (final part in parts.whereType<Map>()) {
      if (part['thought'] == true) continue;
      if (part['text'] is String) pending.write(part['text']);
      final inline = part['inlineData'] ?? part['inline_data'];
      if (inline is! Map) continue;
      final mime = (inline['mimeType'] ?? inline['mime_type'] ?? 'image/png')
          .toString()
          .split(';')
          .first
          .toLowerCase();
      final data = inline['data'];
      if (data is! String ||
          data.trim().isEmpty ||
          !mime.startsWith('image/')) {
        continue;
      }
      add(data.trim(), mime, consumeText());
    }
  }
  final remaining = consumeText();
  if (results.isEmpty) {
    throw MissingImageDataException(
      'Gemini 没有返回图片，请检查生图模型和提示词。 ${_brief(remaining)}',
    );
  }
  return results;
}
