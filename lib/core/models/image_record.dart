import 'generation_request.dart';
import 'image_layer.dart';

enum ImageRecordStatus {
  pending('pending', '排队中'),
  loading('loading', '生成中'),
  done('done', '已完成'),
  error('error', '失败'),
  cancelled('cancelled', '已取消');

  const ImageRecordStatus(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static ImageRecordStatus fromStorageValue(String value) {
    return ImageRecordStatus.values.firstWhere(
      (status) => status.storageValue == value,
      orElse: () => ImageRecordStatus.pending,
    );
  }
}

class ImageRecord {
  const ImageRecord({
    required this.id,
    required this.prompt,
    required this.apiProfileId,
    required this.sourceImagePath,
    required this.sourceImagePaths,
    required this.resultImagePath,
    required this.resultImageUrl,
    required this.resultB64,
    required this.width,
    required this.height,
    required this.quality,
    required this.outputFormat,
    this.background = 'auto',
    this.layerMode = 'none',
    this.layerCount,
    this.layers = const <ImageLayer>[],
    this.previewImagePath,
    this.frameCount = 9,
    this.frameDurationMs = 200,
    this.complexity,
    this.svgOptions,
    this.markupPath,
    required this.model,
    required this.status,
    required this.errorMessage,
    required this.rawApiResponseValue,
    required this.createdAt,
    required this.durationMs,
    required this.usedSingleImageFallback,
    required this.isFavorite,
  });

  factory ImageRecord.pending({
    required String id,
    required GenerationRequest request,
    required String model,
    required DateTime createdAt,
    bool isFavorite = false,
  }) {
    return ImageRecord(
      id: id,
      prompt: request.prompt,
      apiProfileId: request.apiProfileId,
      sourceImagePath: request.imagePaths.isEmpty
          ? null
          : request.imagePaths[0],
      sourceImagePaths: request.imagePaths,
      resultImagePath: null,
      resultImageUrl: null,
      resultB64: null,
      width: request.resolvedWidth,
      height: request.resolvedHeight,
      quality: request.quality.apiValue,
      outputFormat: request.outputFormat.apiValue,
      background: request.background.apiValue,
      layerMode: request.layerMode.storageValue,
      layerCount: request.layerCount,
      frameCount: request.frameCount,
      frameDurationMs: request.frameDurationMs,
      complexity: request.complexity?.apiValue,
      svgOptions: request.svgOptions,
      markupPath: request.markupPath,
      model: model,
      status: ImageRecordStatus.pending,
      errorMessage: null,
      rawApiResponseValue: null,
      createdAt: createdAt,
      durationMs: null,
      usedSingleImageFallback: false,
      isFavorite: isFavorite,
    );
  }

  final String id;
  final String prompt;
  final String apiProfileId;
  final String? sourceImagePath;
  final List<String> sourceImagePaths;
  final String? resultImagePath;
  final String? resultImageUrl;
  final String? resultB64;
  final int width;
  final int height;
  final String quality;
  final String outputFormat;
  final String background;
  final String layerMode;
  final int? layerCount;
  final List<ImageLayer> layers;
  final String? previewImagePath;
  final int frameCount;
  final int frameDurationMs;
  final String? complexity;
  final SvgOptions? svgOptions;
  final String? markupPath;
  final String model;
  final ImageRecordStatus status;
  final String? errorMessage;
  final String? rawApiResponseValue;
  final DateTime createdAt;
  final int? durationMs;
  final bool usedSingleImageFallback;
  final bool isFavorite;

  bool get hasLayers => layers.isNotEmpty;
  bool get isRasterLayered => layerMode == 'raster';
  bool get isSvgLayered => layerMode == 'svg';
  bool get isTransparentBackground => background == 'transparent';
  String? get displayThumbnailPath =>
      previewImagePath?.isNotEmpty == true ? previewImagePath : resultImagePath;

  bool get isInProgress =>
      status == ImageRecordStatus.pending ||
      status == ImageRecordStatus.loading;

  String get sizeLabel => width == 0 || height == 0 ? '自动' : '$width×$height';

  String get qualityLabel => ImageQuality.fromApiValue(quality).label;

  String get outputFormatLabel =>
      ImageOutputFormat.fromApiValue(outputFormat).label;

  bool get isSvg =>
      outputFormat == 'svg' ||
      [resultImagePath, resultImageUrl].any(
        (value) =>
            value != null &&
            (Uri.tryParse(value)?.path ?? value).toLowerCase().endsWith('.svg'),
      );

  List<String> get sourceAttachmentPaths {
    if (sourceImagePaths.isNotEmpty) {
      return sourceImagePaths;
    }

    final path = sourceImagePath;
    return path == null || path.isEmpty ? const [] : [path];
  }

  ImageRecord markCancelled() {
    return copyWith(
      status: ImageRecordStatus.cancelled,
      clearErrorMessage: true,
      clearResultImagePath: true,
      clearPreviewImagePath: true,
      layers: const [],
      clearResultImageUrl: true,
      clearResultB64: true,
      clearRawApiResponseValue: true,
      usedSingleImageFallback: false,
    );
  }

  ImageRecord recoverInterruptedGeneration() {
    if (!isInProgress) {
      return this;
    }

    return markCancelled();
  }

  ImageRecord copyWith({
    String? id,
    String? prompt,
    String? apiProfileId,
    String? sourceImagePath,
    List<String>? sourceImagePaths,
    String? resultImagePath,
    String? resultImageUrl,
    String? resultB64,
    int? width,
    int? height,
    String? quality,
    String? outputFormat,
    String? background,
    String? layerMode,
    int? layerCount,
    bool clearLayerCount = false,
    List<ImageLayer>? layers,
    String? previewImagePath,
    bool clearPreviewImagePath = false,
    int? frameCount,
    int? frameDurationMs,
    String? complexity,
    SvgOptions? svgOptions,
    bool clearSvgOptions = false,
    String? markupPath,
    bool clearMarkupPath = false,
    String? model,
    ImageRecordStatus? status,
    String? errorMessage,
    String? rawApiResponseValue,
    DateTime? createdAt,
    int? durationMs,
    bool clearErrorMessage = false,
    bool clearSourceImagePath = false,
    bool clearResultImagePath = false,
    bool clearResultImageUrl = false,
    bool clearResultB64 = false,
    bool clearRawApiResponseValue = false,
    bool? usedSingleImageFallback,
    bool? isFavorite,
  }) {
    return ImageRecord(
      id: id ?? this.id,
      prompt: prompt ?? this.prompt,
      apiProfileId: apiProfileId ?? this.apiProfileId,
      sourceImagePath: clearSourceImagePath
          ? null
          : sourceImagePath ?? this.sourceImagePath,
      sourceImagePaths: sourceImagePaths ?? this.sourceImagePaths,
      resultImagePath: clearResultImagePath
          ? null
          : resultImagePath ?? this.resultImagePath,
      resultImageUrl: clearResultImageUrl
          ? null
          : resultImageUrl ?? this.resultImageUrl,
      resultB64: clearResultB64 ? null : resultB64 ?? this.resultB64,
      width: width ?? this.width,
      height: height ?? this.height,
      quality: quality ?? this.quality,
      outputFormat: outputFormat ?? this.outputFormat,
      background: background ?? this.background,
      layerMode: layerMode ?? this.layerMode,
      layerCount: clearLayerCount ? null : layerCount ?? this.layerCount,
      layers: layers ?? this.layers,
      previewImagePath: clearPreviewImagePath
          ? null
          : previewImagePath ?? this.previewImagePath,
      frameCount: frameCount ?? this.frameCount,
      frameDurationMs: frameDurationMs ?? this.frameDurationMs,
      complexity: complexity ?? this.complexity,
      svgOptions: clearSvgOptions ? null : svgOptions ?? this.svgOptions,
      markupPath: clearMarkupPath ? null : markupPath ?? this.markupPath,
      model: model ?? this.model,
      status: status ?? this.status,
      errorMessage: clearErrorMessage
          ? null
          : errorMessage ?? this.errorMessage,
      rawApiResponseValue: clearRawApiResponseValue
          ? null
          : rawApiResponseValue ?? this.rawApiResponseValue,
      createdAt: createdAt ?? this.createdAt,
      durationMs: durationMs ?? this.durationMs,
      usedSingleImageFallback:
          usedSingleImageFallback ?? this.usedSingleImageFallback,
      isFavorite: isFavorite ?? this.isFavorite,
    );
  }
}
