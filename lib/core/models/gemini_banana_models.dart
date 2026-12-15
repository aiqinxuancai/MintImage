import 'dart:math' as math;

import 'generation_request.dart';
import 'settings_model.dart';

const geminiNanoBananaPresets = [
  (
    model: 'gemini-nano-banana-3',
    label: 'Nano Banana 3',
    description: '8K、自定义尺寸、透明抠图与双模式分层',
  ),
  (
    model: 'gemini-nano-banana-2.1',
    label: 'Nano Banana 2.1',
    description: '均衡生图与编辑，最高 4K',
  ),
  (
    model: 'gemini-3.1-flash-image',
    label: 'Nano Banana 2',
    description: '高速多比例，0.5K–4K',
  ),
  (
    model: 'gemini-3.1-flash-lite-image',
    label: 'Nano Banana 2 Lite',
    description: '轻量生图，1K',
  ),
  (
    model: 'gemini-3-pro-image',
    label: 'Nano Banana Pro',
    description: '复杂图文推理，1K–4K',
  ),
  (
    model: 'gemini-2.5-flash-image',
    label: 'Nano Banana 1',
    description: '基础原生生图，1K',
  ),
];

String _geminiFamily(String model) => model
    .trim()
    .toLowerCase()
    .replaceFirst(RegExp(r'^models/'), '')
    .replaceFirst(RegExp(r'-preview(?:-\d[\d-]*)?$'), '');

String? validateGeminiModelCapabilities({
  required GenerationRequest request,
  required String model,
  GeminiThinkingLevel thinkingLevel = GeminiThinkingLevel.defaultValue,
}) {
  final family = _geminiFamily(model);
  if (!geminiNanoBananaPresets.any((item) => item.model == family)) return null;
  final banana3 = family == 'gemini-nano-banana-3';
  final flash = family == 'gemini-3.1-flash-image';
  final legacy = family == 'gemini-2.5-flash-image';
  var size = request.imageSize?.trim();
  var ratio = request.aspectRatio;
  if (size == null &&
      ratio == null &&
      request.sizePreset == SizePreset.custom) {
    final w = request.resolvedWidth, h = request.resolvedHeight;
    // Identify explicit pixel tiers before a less capable model rounds them down.
    final dimensions = geminiImageDimensions(request, 'gemini-nano-banana-3');
    ratio = dimensions['aspectRatio'];
    final tier = dimensions['imageSize'];
    if (w == 512 && h == 512) {
      size = '512';
    } else if (tier == '8K' ||
        SizePreset.matchingDimensions(w, h) == SizePreset.custom) {
      size = tier;
    }
  }
  if (!banana3 && request.layerMode != ImageLayerMode.none) {
    return '分层输出需要 gemini-nano-banana-3，请切换模型。';
  }
  if (!banana3 &&
      (size == '8K' || RegExp(r'^\d+\s*[xX]\s*\d+$').hasMatch(size ?? ''))) {
    return '8K 和自定义像素尺寸需要 gemini-nano-banana-3。';
  }
  if (size == '512' && !flash) return '512 档位仅支持 gemini-3.1-flash-image。';
  if ((legacy || family == 'gemini-3.1-flash-lite-image') &&
      size != null &&
      size != '1K') {
    return '$model 仅支持 1K 尺寸。';
  }
  if (!banana3 &&
      !flash &&
      family != 'gemini-nano-banana-2.1' &&
      const {'1:4', '4:1', '1:8', '8:1'}.contains(ratio)) {
    return '$model 不支持 $ratio 宽高比，请选择常规比例。';
  }
  if (legacy && thinkingLevel != GeminiThinkingLevel.defaultValue) {
    return '$model 不支持设置思考等级，请选择模型默认。';
  }
  if (flash && thinkingLevel == GeminiThinkingLevel.medium) {
    return '$model 的思考等级仅支持 minimal、high 或模型默认。';
  }
  return null;
}

bool isNanoBanana3Model(String model) =>
    model.toLowerCase().contains('nano-banana-3');
bool isLegacyNanoBanana1Model(String model) =>
    _geminiFamily(model) == 'gemini-2.5-flash-image';
bool supportsGeminiThinkingLevel(String model) =>
    !isLegacyNanoBanana1Model(model);
bool supportsGemini512Size(String model) =>
    model.toLowerCase().contains('3.1-flash-image');
bool supportsGemini8kSize(String model) => isNanoBanana3Model(model);

enum GeminiAspectRatio {
  square(1, 1),
  portrait(2, 3),
  landscape(3, 2),
  vertical(3, 4),
  horizontal(4, 3),
  verticalPhoto(4, 5),
  horizontalPhoto(5, 4),
  story(9, 16),
  video(16, 9),
  cinema(21, 9),
  tall(1, 4),
  wide(4, 1),
  panoramaVertical(1, 8),
  panoramaHorizontal(8, 1);

  const GeminiAspectRatio(this.width, this.height);
  final int width;
  final int height;
  String get apiValue => '$width:$height';

  static GeminiAspectRatio nearest(int w, int h, String model) {
    final extended =
        isNanoBanana3Model(model) ||
        supportsGemini512Size(model) ||
        model.toLowerCase().contains('nano-banana-2');
    double distance(GeminiAspectRatio r) =>
        math.log(w * r.height / (h * r.width)).abs();
    return values
        .where((r) => extended || r.index < tall.index)
        .reduce((a, b) => distance(a) <= distance(b) ? a : b);
  }
}

enum GeminiImageSizeTier {
  half('512', 512),
  one('1K', 1024),
  two('2K', 2048),
  four('4K', 4096),
  eight('8K', 8192);

  const GeminiImageSizeTier(this.apiValue, this.pixels);
  final String apiValue;
  final int pixels;

  static GeminiImageSizeTier nearest(int longest, String model) {
    if (model.toLowerCase().contains('3.1-flash-lite-image')) return one;
    return values
        .where(
          (v) =>
              (v != half || supportsGemini512Size(model)) &&
              (v != eight || supportsGemini8kSize(model)),
        )
        .reduce(
          (a, b) =>
              (a.pixels - longest).abs() <= (b.pixels - longest).abs() ? a : b,
        );
  }
}

Map<String, String> geminiImageDimensions(
  GenerationRequest request,
  String model,
) {
  final explicitSize = request.imageSize;
  if (explicitSize != null || request.aspectRatio != null) {
    final custom = RegExp(
      r'^\d+\s*[xX]\s*\d+$',
    ).hasMatch(explicitSize?.trim() ?? '');
    return {
      if (!custom) 'aspectRatio': ?request.aspectRatio,
      'imageSize': ?explicitSize,
    };
  }
  if (request.isAutoSize) return {};
  final w = request.resolvedWidth, h = request.resolvedHeight;
  final ratio = GeminiAspectRatio.nearest(w, h, model);
  if (isLegacyNanoBanana1Model(model)) return {'aspectRatio': ratio.apiValue};
  final longest = math.max(w, h);
  final tier = GeminiImageSizeTier.nearest(longest, model);
  // Include common video and QHD dimensions alongside power-of-two tiers.
  final standard =
      w * ratio.height == h * ratio.width &&
      (longest == tier.pixels ||
          const [1920, 2560, 3840, 7680].contains(longest) ||
          (longest == 6400 && math.min(w, h) == 4800));
  if (isNanoBanana3Model(model) &&
      request.sizePreset == SizePreset.custom &&
      !standard) {
    return {'imageSize': '${w}x$h'};
  }
  return {'aspectRatio': ratio.apiValue, 'imageSize': tier.apiValue};
}
