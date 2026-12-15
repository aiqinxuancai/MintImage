import 'settings_model.dart' show ImageGenerationApiMode;

enum ImageBackground {
  auto('auto', '自动'),
  opaque('opaque', '不透明'),
  transparent('transparent', '透明背景');

  const ImageBackground(this.apiValue, this.label);
  final String apiValue;
  final String label;
  static ImageBackground fromApiValue(Object? value) =>
      values.firstWhere((v) => v.apiValue == value, orElse: () => auto);
}

enum ImageLayerMode {
  none('none', '单图'),
  raster('raster', '栅格分层'),
  svg('svg', '矢量分层 SVG');

  const ImageLayerMode(this.storageValue, this.label);
  final String storageValue;
  final String label;
  static ImageLayerMode fromStorageValue(Object? value) =>
      values.firstWhere((v) => v.storageValue == value, orElse: () => none);
}

String buildCutoutPrompt({String userPrompt = '', bool hasMarkup = false}) => [
  if (userPrompt.trim().isNotEmpty) userPrompt.trim(),
  hasMarkup
      ? 'Isolate only the subject indicated by the marked region of the guide.'
      : 'Isolate the target subject from the reference image.',
  'Remove all background pixels. Preserve clean fine edges, hair, translucent glass and natural soft shadows where appropriate.',
  'Return a true RGBA PNG with a transparent alpha channel. Never simulate transparency with a checkerboard, grid or solid fill. Remove all markup strokes.',
].join('\n');

String buildRasterLayeringPrompt({
  required String userPrompt,
  required bool hasAttachments,
  int? layerCount,
}) => [
  if (userPrompt.trim().isNotEmpty) userPrompt.trim(),
  hasAttachments
      ? 'Decompose the reference artwork without changing its composition.'
      : 'Create the requested scene as separate layers.',
  'Return ${layerCount ?? "3 to 6"} separate full-canvas PNG layers, bottom to top. Keep identical pixel dimensions, scale and exact coordinates. No crops or contact sheets.',
  'Layer 1 must be a clean opaque background plate. Remove all foreground elements and inpaint the missing areas.',
  'Each subsequent layer must isolate one foreground subject, object or text element on a true transparent RGBA background. No checkerboard. Precede each PNG with a short layer name.',
].join('\n');

enum SizePreset {
  auto('auto', '自动', 0, 0),
  square1k('square-1k', '方形成图 1K', 1024, 1024),
  posterPortrait('poster-portrait', '竖版海报', 1024, 1536),
  posterLandscape('poster-landscape', '横版海报', 1536, 1024),
  story916('story-9-16', '竖屏故事 9:16', 1088, 1920),
  video169('video-16-9', '视频封面 16:9', 1920, 1088),
  wide2k('wide-2k', '宽屏展示 2K', 2560, 1440),
  portrait2k('portrait-2k', '高清竖图 2K', 1440, 2560),
  square2k('square-2k', '高清方图 2K', 2048, 2048),
  portrait4k('portrait-4k', '高清竖图 4K', 2160, 3840),
  wide4k('wide-4k', '宽屏展示 4K', 3840, 2160),
  custom('custom', '自定义', 1024, 1024);

  const SizePreset(this.storageKey, this.label, this.width, this.height);

  final String storageKey;
  final String label;
  final int width;
  final int height;

  static SizePreset matchingDimensions(int width, int height) {
    if (width == 0 || height == 0) return auto;
    return values.firstWhere(
      (preset) =>
          preset != custom && preset.width == width && preset.height == height,
      orElse: () => custom,
    );
  }

  static SizePreset fromStorageKey(String key) {
    return SizePreset.values.firstWhere(
      (preset) => preset.storageKey == key,
      orElse: () => SizePreset.square1k,
    );
  }
}

enum ImageQuality {
  auto('auto', '自动'),
  low('low', '低'),
  medium('medium', '中'),
  high('high', '高'),
  xhigh('xhigh', '超高'),
  max('max', '最高');

  const ImageQuality(this.apiValue, this.label);

  final String apiValue;
  final String label;

  static ImageQuality fromApiValue(String value) {
    return ImageQuality.values.firstWhere(
      (quality) => quality.apiValue == value,
      orElse: () => ImageQuality.auto,
    );
  }
}

enum ImageOutputFormat {
  png('png', 'PNG'),
  jpeg('jpeg', 'JPEG'),
  webp('webp', 'WEBP'),
  gif('gif', 'GIF'),
  svg('svg', 'SVG');

  const ImageOutputFormat(this.apiValue, this.label);

  final String apiValue;
  final String label;

  String get fileExtension => apiValue;

  bool get requiresImagesGeneration =>
      this == ImageOutputFormat.gif || this == ImageOutputFormat.svg;

  static ImageOutputFormat fromApiValue(String value) {
    return ImageOutputFormat.values.firstWhere(
      (format) => format.apiValue == value,
      orElse: () => ImageOutputFormat.png,
    );
  }
}

enum ImageComplexity {
  low('low', '低'),
  medium('medium', '中'),
  high('high', '高');

  const ImageComplexity(this.apiValue, this.label);

  final String apiValue;
  final String label;

  static ImageComplexity? fromApiValue(String? value) {
    for (final complexity in values) {
      if (complexity.apiValue == value) return complexity;
    }
    return null;
  }
}

enum SvgReasoningEffort {
  none,
  minimal,
  low,
  medium,
  high,
  xhigh,
  max;

  static SvgReasoningEffort? fromApiValue(String? value) {
    for (final effort in values) {
      if (effort.name == value) return effort;
    }
    return null;
  }
}

/// Omit this object entirely to use the provider's default SVG author.
class SvgOptions {
  const SvgOptions({required this.model, this.reasoningEffort});

  final String model;
  final SvgReasoningEffort? reasoningEffort;

  Map<String, dynamic> toJson() => {
    'model': model.trim(),
    if (reasoningEffort != null) 'reasoning': {'effort': reasoningEffort!.name},
  };

  static SvgOptions? fromJson(Object? value) {
    if (value is! Map) return null;
    final reasoning = value['reasoning'];
    return SvgOptions(
      model: value['model'] as String? ?? '',
      reasoningEffort: SvgReasoningEffort.fromApiValue(
        reasoning is Map ? reasoning['effort'] as String? : null,
      ),
    );
  }
}

class GenerationRequest {
  const GenerationRequest({
    required this.prompt,
    required this.imagePaths,
    required this.sizePreset,
    required this.customWidth,
    required this.customHeight,
    required this.quality,
    this.outputFormat = ImageOutputFormat.png,
    this.background = ImageBackground.auto,
    this.layerMode = ImageLayerMode.none,
    this.layerCount,
    this.aspectRatio,
    this.imageSize,
    this.frameCount = 9,
    this.frameDurationMs = 200,
    this.complexity,
    this.svgOptions,
    this.markupPath,
    required this.count,
    required this.apiProfileId,
  });

  final String prompt;
  final List<String> imagePaths;
  final SizePreset sizePreset;
  final int customWidth;
  final int customHeight;
  final ImageQuality quality;
  final ImageOutputFormat outputFormat;
  final ImageBackground background;
  final ImageLayerMode layerMode;
  final int? layerCount;
  final String? aspectRatio;
  final String? imageSize;
  final int frameCount;
  final int frameDurationMs;
  final ImageComplexity? complexity;
  final SvgOptions? svgOptions;
  final String? markupPath;
  final int count;
  final String apiProfileId;

  bool get hasAttachments => imagePaths.isNotEmpty;

  bool get isAutoSize => sizePreset == SizePreset.auto;

  int get resolvedWidth =>
      sizePreset == SizePreset.custom ? customWidth : sizePreset.width;

  int get resolvedHeight =>
      sizePreset == SizePreset.custom ? customHeight : sizePreset.height;

  String? get apiSize => isAutoSize ? null : '${resolvedWidth}x$resolvedHeight';

  /// Validate before submitting a paid request, including from the CLI.
  String? validate({
    bool usesResponsesApi = false,
    ImageGenerationApiMode? apiMode,
  }) {
    final mode =
        apiMode ??
        (usesResponsesApi
            ? ImageGenerationApiMode.responses
            : ImageGenerationApiMode.images);
    final responses = mode == ImageGenerationApiMode.responses;
    final gemini = mode == ImageGenerationApiMode.gemini;
    if (background == ImageBackground.transparent &&
        (outputFormat == ImageOutputFormat.jpeg ||
            outputFormat == ImageOutputFormat.gif)) {
      return '透明背景不支持 JPEG 或 GIF，请选择 PNG 或 WEBP。';
    }
    if (layerMode != ImageLayerMode.none && !gemini) {
      return '分层输出需要使用 Gemini API。';
    }
    if (layerCount != null &&
        (layerMode != ImageLayerMode.raster ||
            layerCount! < 3 ||
            layerCount! > 6)) {
      return '仅栅格分层可指定图层数，范围为 3–6 层。';
    }
    if (gemini) {
      if (outputFormat == ImageOutputFormat.gif) return 'Gemini API 不支持 GIF。';
      if (outputFormat == ImageOutputFormat.svg &&
          layerMode != ImageLayerMode.svg) {
        return '请启用 Banana 3 矢量分层 SVG。';
      }
      if (svgOptions != null) return 'Gemini API 不支持 OpenAI 自定义 SVG 绘制模型。';
      if (complexity != null) return 'Gemini API 不支持 OpenAI 规划复杂度。';
    }
    if (markupPath != null) {
      if (!hasAttachments) return '标注引导需要先添加参考图。';
      if (responses) return '标注引导需要使用 Images API。';
      if (!markupPath!.toLowerCase().endsWith('.png')) {
        return '标注图必须是带透明区域的 PNG 文件。';
      }
    }
    if (outputFormat == ImageOutputFormat.svg &&
        svgOptions != null &&
        svgOptions!.model.trim().isEmpty) {
      return '请填写 SVG 绘制模型，或关闭自定义模型以使用服务端默认值。';
    }
    if (responses && complexity != null) {
      return '规划复杂度需要使用 Images API，请切换 API 协议。';
    }
    if (imagePaths.any((path) => path.toLowerCase().endsWith('.svg'))) {
      return 'SVG 不支持作为图生图参考图，请先导出为 PNG。';
    }
    if (gemini || !outputFormat.requiresImagesGeneration) return null;
    if (hasAttachments) {
      return '${outputFormat.label} 仅支持文生图，请移除参考图或选择 PNG/JPEG/WEBP。';
    }
    if (responses) {
      return '${outputFormat.label} 需要使用 Images API，请切换 API 协议。';
    }
    if (outputFormat == ImageOutputFormat.gif) {
      if (frameCount < 2 || frameCount > 64) {
        return 'GIF 帧数必须在 2–64 之间。';
      }
      if (frameDurationMs < 20 || frameDurationMs > 2000) {
        return 'GIF 每帧时长必须在 20–2000 毫秒之间。';
      }
      if (!isAutoSize &&
          (resolvedWidth <= 0 ||
              resolvedHeight <= 0 ||
              resolvedWidth % 16 != 0 ||
              resolvedHeight % 16 != 0)) {
        return 'GIF 每帧宽高必须为 16 的正整数倍，或选择自动尺寸。';
      }
    }
    return null;
  }

  GenerationRequest copyWith({
    String? prompt,
    List<String>? imagePaths,
    SizePreset? sizePreset,
    int? customWidth,
    int? customHeight,
    ImageQuality? quality,
    ImageOutputFormat? outputFormat,
    ImageBackground? background,
    ImageLayerMode? layerMode,
    int? layerCount,
    bool clearLayerCount = false,
    String? aspectRatio,
    bool clearAspectRatio = false,
    String? imageSize,
    bool clearImageSize = false,
    int? frameCount,
    int? frameDurationMs,
    ImageComplexity? complexity,
    SvgOptions? svgOptions,
    bool clearSvgOptions = false,
    String? markupPath,
    bool clearMarkupPath = false,
    int? count,
    String? apiProfileId,
  }) {
    return GenerationRequest(
      prompt: prompt ?? this.prompt,
      imagePaths: imagePaths ?? this.imagePaths,
      sizePreset: sizePreset ?? this.sizePreset,
      customWidth: customWidth ?? this.customWidth,
      customHeight: customHeight ?? this.customHeight,
      quality: quality ?? this.quality,
      outputFormat: outputFormat ?? this.outputFormat,
      background: background ?? this.background,
      layerMode: layerMode ?? this.layerMode,
      layerCount: clearLayerCount ? null : layerCount ?? this.layerCount,
      aspectRatio: clearAspectRatio ? null : aspectRatio ?? this.aspectRatio,
      imageSize: clearImageSize ? null : imageSize ?? this.imageSize,
      frameCount: frameCount ?? this.frameCount,
      frameDurationMs: frameDurationMs ?? this.frameDurationMs,
      complexity: complexity ?? this.complexity,
      svgOptions: clearSvgOptions ? null : svgOptions ?? this.svgOptions,
      markupPath: clearMarkupPath ? null : markupPath ?? this.markupPath,
      count: count ?? this.count,
      apiProfileId: apiProfileId ?? this.apiProfileId,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'prompt': prompt,
      'imagePaths': imagePaths,
      'sizePreset': sizePreset.storageKey,
      'customWidth': customWidth,
      'customHeight': customHeight,
      'quality': quality.apiValue,
      'outputFormat': outputFormat.apiValue,
      'background': background.apiValue,
      'layerMode': layerMode.storageValue,
      if (layerCount != null) 'layerCount': layerCount,
      if (aspectRatio != null) 'aspectRatio': aspectRatio,
      if (imageSize != null) 'imageSize': imageSize,
      'frameCount': frameCount,
      'frameDurationMs': frameDurationMs,
      if (complexity != null) 'complexity': complexity!.apiValue,
      if (svgOptions != null) 'svgOptions': svgOptions!.toJson(),
      if (markupPath != null) 'markupPath': markupPath,
      'count': count,
      'apiProfileId': apiProfileId,
    };
  }

  factory GenerationRequest.fromJson(Map<String, dynamic> json) {
    return GenerationRequest(
      prompt: json['prompt'] as String? ?? '',
      imagePaths: (json['imagePaths'] as List<dynamic>? ?? <dynamic>[])
          .map((item) => item as String)
          .toList(),
      sizePreset: SizePreset.fromStorageKey(
        json['sizePreset'] as String? ?? SizePreset.square1k.storageKey,
      ),
      customWidth: json['customWidth'] as int? ?? 1024,
      customHeight: json['customHeight'] as int? ?? 1024,
      quality: ImageQuality.fromApiValue(
        json['quality'] as String? ?? ImageQuality.auto.apiValue,
      ),
      outputFormat: ImageOutputFormat.fromApiValue(
        json['outputFormat'] as String? ?? ImageOutputFormat.png.apiValue,
      ),
      background: ImageBackground.fromApiValue(json['background']),
      layerMode: ImageLayerMode.fromStorageValue(json['layerMode']),
      layerCount: json['layerCount'] as int?,
      aspectRatio: json['aspectRatio'] as String?,
      imageSize: json['imageSize'] as String?,
      frameCount: json['frameCount'] as int? ?? 9,
      frameDurationMs: json['frameDurationMs'] as int? ?? 200,
      complexity: ImageComplexity.fromApiValue(json['complexity'] as String?),
      svgOptions: SvgOptions.fromJson(json['svgOptions']),
      markupPath: json['markupPath'] as String?,
      count: json['count'] as int? ?? 1,
      apiProfileId: json['apiProfileId'] as String? ?? '',
    );
  }
}
