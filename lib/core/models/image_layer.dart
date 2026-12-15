import 'dart:convert';

enum ImageLayerKind {
  background('background', '背景层'),
  raster('raster', '栅格层'),
  svg('svg', '矢量层'),
  composite('composite', '合图预览');

  const ImageLayerKind(this.storageValue, this.label);
  final String storageValue;
  final String label;

  static ImageLayerKind fromStorageValue(Object? value) =>
      values.firstWhere((v) => v.storageValue == value, orElse: () => raster);
}

class ImageLayer {
  const ImageLayer({
    required this.id,
    required this.name,
    required this.kind,
    required this.order,
    required this.filePath,
    required this.mimeType,
    this.width,
    this.height,
    this.visible = true,
    this.opacity = 1.0,
  });

  final String id;
  final String name;
  final ImageLayerKind kind;
  final int order;
  final String filePath;
  final String mimeType;
  final int? width;
  final int? height;
  final bool visible;
  final double opacity;

  ImageLayer copyWith({
    String? id,
    String? name,
    ImageLayerKind? kind,
    int? order,
    String? filePath,
    String? mimeType,
    int? width,
    int? height,
    bool? visible,
    double? opacity,
  }) => ImageLayer(
    id: id ?? this.id,
    name: name ?? this.name,
    kind: kind ?? this.kind,
    order: order ?? this.order,
    filePath: filePath ?? this.filePath,
    mimeType: mimeType ?? this.mimeType,
    width: width ?? this.width,
    height: height ?? this.height,
    visible: visible ?? this.visible,
    opacity: (opacity ?? this.opacity).clamp(0.0, 1.0),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.storageValue,
    'order': order,
    'filePath': filePath,
    'mimeType': mimeType,
    'width': width,
    'height': height,
    'visible': visible,
    'opacity': opacity,
  };

  factory ImageLayer.fromJson(Map<String, dynamic> json) => ImageLayer(
    id: json['id'] as String,
    name: json['name'] as String,
    kind: ImageLayerKind.fromStorageValue(json['kind']),
    order: json['order'] as int,
    filePath: json['filePath'] as String,
    mimeType: json['mimeType'] as String,
    width: json['width'] as int?,
    height: json['height'] as int?,
    visible: json['visible'] != false,
    opacity: (json['opacity'] as num? ?? 1).toDouble().clamp(0.0, 1.0),
  );
}

String encodeImageLayers(List<ImageLayer> layers) => jsonEncode(layers);

List<ImageLayer> decodeImageLayers(Object? value) {
  if (value is String) {
    try {
      value = jsonDecode(value);
    } on FormatException {
      return const [];
    }
  }
  if (value is! List) return const [];
  final layers = <ImageLayer>[];
  for (final item in value.whereType<Map<String, dynamic>>()) {
    try {
      layers.add(ImageLayer.fromJson(item));
    } on TypeError {
      // A malformed entry should not make the whole history unreadable.
      continue;
    }
  }
  return layers;
}

/// Backups must retain the exact layer-to-file association. Unlike SQLite
/// recovery, rejecting a corrupt entry here is safer than dropping a layer.
List<ImageLayer> decodeImageLayersStrict(Object? value) {
  if (value is! List) throw const FormatException('图层列表无效。');
  final ids = <String>{};
  final orders = <int>{};
  return value.map((item) {
    if (item is! Map<String, dynamic> ||
        ['id', 'name', 'filePath', 'mimeType'].any(
          (key) => item[key] is! String || (item[key] as String).trim().isEmpty,
        ) ||
        !ImageLayerKind.values.any(
          (kind) => kind.storageValue == item['kind'],
        ) ||
        item['order'] is! int ||
        item['order'] < 0 ||
        !orders.add(item['order']) ||
        !ids.add(item['id']) ||
        [
          'width',
          'height',
        ].any((k) => item[k] != null && (item[k] is! int || item[k] <= 0)) ||
        item['visible'] is! bool ||
        item['opacity'] is! num ||
        !(item['opacity'] >= 0 && item['opacity'] <= 1)) {
      throw const FormatException('图层元数据无效或重复。');
    }
    return ImageLayer.fromJson(item);
  }).toList();
}
