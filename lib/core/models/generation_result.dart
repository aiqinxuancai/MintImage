import 'image_layer.dart';

class GenerationResult {
  const GenerationResult({
    this.mimeType,
    this.label,
    this.layerKind,
    this.textContent,
    this.b64Json,
    this.imageUrl,
    this.rawResponseValue,
    this.retriedWithSingleImage = false,
  });

  final String? mimeType;
  final String? label;
  final ImageLayerKind? layerKind;
  final String? textContent;
  final String? b64Json;
  final String? imageUrl;
  final String? rawResponseValue;
  final bool retriedWithSingleImage;

  bool get hasImageData =>
      (b64Json != null && b64Json!.isNotEmpty) ||
      (imageUrl != null && imageUrl!.isNotEmpty);

  GenerationResult copyWith({
    String? mimeType,
    String? label,
    ImageLayerKind? layerKind,
    String? textContent,
    String? b64Json,
    String? imageUrl,
    String? rawResponseValue,
    bool? retriedWithSingleImage,
  }) {
    return GenerationResult(
      mimeType: mimeType ?? this.mimeType,
      label: label ?? this.label,
      layerKind: layerKind ?? this.layerKind,
      textContent: textContent ?? this.textContent,
      b64Json: b64Json ?? this.b64Json,
      imageUrl: imageUrl ?? this.imageUrl,
      rawResponseValue: rawResponseValue ?? this.rawResponseValue,
      retriedWithSingleImage:
          retriedWithSingleImage ?? this.retriedWithSingleImage,
    );
  }
}
