import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/image_layer.dart';
import '../../core/models/image_record.dart';
import '../../core/providers/app_providers.dart';
import '../../core/services/svg_layer_service.dart';
import '../../shared/widgets/checkerboard_background.dart';

enum LayerExportFormat {
  png('保存合图 PNG', '合图 PNG', Icons.image_outlined),
  svg('保存 SVG', '保存 SVG', Icons.polyline_rounded),
  psd('导出 PSD', '导出 PSD', Icons.layers_outlined),
  zip('导出全部图层 ZIP', '导出 ZIP', Icons.folder_zip_outlined);

  const LayerExportFormat(this.title, this.shortTitle, this.icon);
  final String title;
  final String shortTitle;
  final IconData icon;
}

/// A preview and its sheet share this state even when they are on different routes.
class LayerInspectorController extends ChangeNotifier {
  LayerInspectorController({
    required this.record,
    this.onLayersChanged,
    SvgLayerService svgService = const SvgLayerService(),
  }) : _svgService = svgService,
       _layers = record.layers {
    if (record.isSvgLayered) {
      final path = record.previewImagePath;
      hasPreview = path != null && File(path).existsSync();
      _loadSvg();
    }
  }

  final ImageRecord record;
  final ValueChanged<List<ImageLayer>>? onLayersChanged;
  final SvgLayerService _svgService;
  List<ImageLayer> _layers;
  String? selectedId;
  String? soloId;
  bool hasPreview = false;
  bool showPreview = false;
  bool exporting = false;
  bool _disposed = false;

  String? _originalSvg;
  String? editedSvg;
  String? loadError;
  List<SvgLayerNode> nodes = const [];
  final _visibility = <String, bool>{};
  final _text = <String, String>{};

  String? get svgSource => editedSvg ?? _originalSvg;
  List<ImageLayer> get orderedLayers =>
      [..._layers]..sort((a, b) => a.order.compareTo(b.order));

  bool isVisible(ImageLayer layer) =>
      soloId == null ? layer.visible : soloId == layer.id;
  bool nodeVisible(SvgLayerNode node) => _visibility[node.id] ?? node.visible;
  String? nodeText(SvgLayerNode node) => _text[node.id] ?? node.editableText;

  Size get canvasSize {
    var width = 0, height = 0;
    for (final layer in _layers) {
      width = math.max(width, layer.width ?? 0);
      height = math.max(height, layer.height ?? 0);
    }
    return Size(
      (width > 0
              ? width
              : record.width > 0
              ? record.width
              : 1024)
          .toDouble(),
      (height > 0
              ? height
              : record.height > 0
              ? record.height
              : 1024)
          .toDouble(),
    );
  }

  late final List<LayerExportFormat> formats = [
    if (record.isSvgLayered) LayerExportFormat.svg else LayerExportFormat.png,
    LayerExportFormat.psd,
    LayerExportFormat.zip,
  ];

  Iterable<LayerExportFormat> get menuFormats => [
    if (record.isSvgLayered) LayerExportFormat.png,
    ...formats,
  ];

  Future<void> _loadSvg() async {
    try {
      final path = record.resultImagePath;
      if (path == null) throw const FormatException('缺少本地 SVG 文件。');
      final source = await File(path).readAsString();
      if (_disposed) return;
      nodes = _svgService.parseSvgLayers(source);
      _originalSvg = source;
    } catch (error) {
      if (_disposed) return;
      loadError = '无法读取 SVG 图层：$error';
      showPreview = hasPreview;
    }
    if (!_disposed) notifyListeners();
  }

  void setPreview(bool value) {
    if (_disposed) return;
    showPreview = value && hasPreview;
    notifyListeners();
  }

  void toggleNode(SvgLayerNode node) {
    if (_disposed) return;
    if (_visibility.remove(node.id) == null) {
      _visibility[node.id] = !node.visible;
    }
    _refreshSvg();
  }

  void editText(SvgLayerNode node, String value) {
    if (_disposed) return;
    if (value == node.editableText) {
      _text.remove(node.id);
    } else {
      _text[node.id] = value;
    }
    _refreshSvg();
  }

  void _refreshSvg() {
    if (_disposed) return;
    editedSvg = _visibility.isEmpty && _text.isEmpty
        ? null
        : _svgService.applySvgLayerEdits(
            _originalSvg!,
            visibilityOverrides: _visibility,
            textOverrides: _text,
          );
    // The supplied PNG is a snapshot of the original SVG.
    setPreview(false);
  }

  void select(ImageLayer layer) {
    if (_disposed) return;
    selectedId = selectedId == layer.id ? null : layer.id;
    notifyListeners();
  }

  void solo(ImageLayer layer) {
    if (_disposed) return;
    soloId = soloId == layer.id ? null : layer.id;
    notifyListeners();
  }

  void toggleLayer(ImageLayer layer) {
    if (_disposed) return;
    soloId = null;
    _replace(layer.copyWith(visible: !layer.visible));
    commit();
  }

  void setOpacity(ImageLayer layer, double value) =>
      _replace(layer.copyWith(opacity: value));

  void _replace(ImageLayer updated) {
    if (_disposed) return;
    _layers = [
      for (final layer in _layers) layer.id == updated.id ? updated : layer,
    ];
    notifyListeners();
  }

  void restoreLayers(List<ImageLayer> layers) {
    if (_disposed) return;
    _layers = layers;
    notifyListeners();
  }

  void commit() {
    if (_disposed) return;
    onLayersChanged?.call(List.unmodifiable(_layers));
  }

  void move(ImageLayer layer, int delta) {
    if (_disposed) return;
    final sorted = orderedLayers;
    final from = sorted.indexWhere((l) => l.id == layer.id);
    final to = from + delta;
    if (from < 0 || to < 0 || to >= sorted.length) return;
    sorted.insert(to, sorted.removeAt(from));
    // Keep the original array positions for reset across sessions. The order
    // property alone defines the stack for both preview and file encoders.
    _layers = [
      for (final item in _layers) item.copyWith(order: sorted.indexOf(item)),
    ];
    notifyListeners();
    commit();
  }

  void reset() {
    if (_disposed) return;
    if (record.isSvgLayered) {
      _visibility.clear();
      _text.clear();
      _refreshSvg();
      return;
    }
    soloId = null;
    _layers = [
      for (final (index, layer) in _layers.indexed)
        layer.copyWith(order: index, visible: true, opacity: 1),
    ];
    notifyListeners();
    commit();
  }

  Future<void> save(
    BuildContext context,
    WidgetRef ref,
    LayerExportFormat format, {
    ImageLayer? single,
  }) async {
    if (_disposed || exporting) return;
    final saver = ref.read(imageSaveServiceProvider);
    final exporter = ref.read(layerExportServiceProvider);
    final edited = editedSvg;
    final layers = orderedLayers;
    final exportRecord = record.isSvgLayered && !hasPreview
        ? record.copyWith(clearPreviewImagePath: true)
        : record;
    final name = single == null
        ? 'mint-image-${record.id}'
        : 'mint-layer-${single.id}';
    exporting = true;
    notifyListeners();
    try {
      final bytes = switch (format) {
        LayerExportFormat.png when single != null => await File(
          single.filePath,
        ).readAsBytes(),
        LayerExportFormat.png when record.isSvgLayered =>
          edited == null && hasPreview
              ? await File(record.previewImagePath!).readAsBytes()
              : await saver.renderSvgPng(
                  svgSource ??
                      await File(record.resultImagePath!).readAsString(),
                ),
        LayerExportFormat.png => await exporter.exportCompositePngBytes(layers),
        LayerExportFormat.svg =>
          edited == null
              ? await File(record.resultImagePath!).readAsBytes()
              : utf8.encode(edited),
        LayerExportFormat.psd =>
          record.isSvgLayered && edited != null
              ? await ref
                    .read(psdExportServiceProvider)
                    .encodePsdFromSvgRecord(
                      record,
                      renderedPreview: await saver.renderSvgPng(edited),
                    )
              : await exporter.exportPsdBytes(
                  exportRecord,
                  layerOverrides: layers,
                ),
        LayerExportFormat.zip => await exporter.exportLayersZipBytes(
          exportRecord,
          layerOverrides: layers,
          editedSvgSource: edited,
        ),
      };
      if (!context.mounted) return;
      final path = await saver.saveBytes(
        bytes: bytes,
        suggestedFileName: '$name.${format.name}',
      );
      if (!context.mounted) return;
      _showExportMessage(
        context,
        path == null || path.isEmpty ? '已取消保存。' : '已保存到：$path',
      );
    } catch (error) {
      if (context.mounted) _showExportMessage(context, '导出失败：$error');
    } finally {
      exporting = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _showExportMessage(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 72),
          content: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
        ),
      );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }
}

/// Dark inspector for both the desktop rail and a draggable bottom sheet.
class LayerInspectorPanel extends ConsumerWidget {
  const LayerInspectorPanel({
    super.key,
    required this.controller,
    this.onEditLayerPath,
    this.onCutoutLayerPath,
    this.scrollController,
  });

  final LayerInspectorController controller;
  final ValueChanged<String>? onEditLayerPath;
  final ValueChanged<String>? onCutoutLayerPath;
  final ScrollController? scrollController;

  static const _accent = Color(0xFF83E5CE);
  static const _muted = Color(0xFFB8BDC8);

  static final _theme = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: _accent,
      brightness: Brightness.dark,
    ).copyWith(primary: _accent),
    brightness: Brightness.dark,
    visualDensity: VisualDensity.compact,
    useMaterial3: true,
  );
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Theme(
      data: _theme,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Material(
            color: const Color(0xF21D2026),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: const BorderSide(color: Colors.white12),
            ),
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final svg = controller.record.isSvgLayered;
                final layers = controller.orderedLayers;
                final canvas = controller.canvasSize;
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  svg ? 'SVG 分层' : '图层 · ${layers.length}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                  ),
                                ),
                                Text(
                                  svg
                                      ? '${controller.nodes.length} 个节点'
                                      : '${canvas.width.round()}×${canvas.height.round()} px',
                                  style: const TextStyle(
                                    color: _muted,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (!svg || controller.editedSvg != null)
                            TextButton(
                              onPressed: controller.reset,
                              child: Text(svg ? '重置修改' : '重置'),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1, color: Colors.white12),
                    Expanded(
                      child: ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.all(10),
                        children: [
                          if (svg)
                            ..._svgList(context)
                          else
                            for (final (index, layer)
                                in layers.indexed.toList().reversed)
                              _rasterTile(
                                context,
                                ref,
                                layer,
                                index,
                                layers.length,
                              ),
                        ],
                      ),
                    ),
                    if (controller.exporting)
                      const LinearProgressIndicator(minHeight: 2)
                    else
                      const Divider(height: 2, color: Colors.white12),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          for (final format in controller.formats)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                ),
                                child: FilledButton.tonal(
                                  style: FilledButton.styleFrom(
                                    backgroundColor:
                                        format == controller.formats.first
                                        ? _accent
                                        : Colors.white12,
                                    foregroundColor:
                                        format == controller.formats.first
                                        ? const Color(0xFF16382F)
                                        : Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  onPressed: controller.exporting
                                      ? null
                                      : () => controller.save(
                                          context,
                                          ref,
                                          format,
                                        ),
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      format.shortTitle,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _icon(
    String tooltip,
    IconData icon,
    VoidCallback? action, {
    bool active = false,
    Key? key,
  }) => IconButton(
    key: key,
    tooltip: tooltip,
    icon: Icon(icon, size: 18),
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 38, height: 38),
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    color: active ? _accent : _muted,
    onPressed: action,
  );

  Widget _rasterTile(
    BuildContext context,
    WidgetRef ref,
    ImageLayer layer,
    int index,
    int count,
  ) {
    final selected = controller.selectedId == layer.id;
    final solo = controller.soloId == layer.id;
    return Padding(
      key: ValueKey('layer-${layer.id}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: selected
            ? _accent.withValues(alpha: .10)
            : Colors.white.withValues(alpha: .045),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected
                ? _accent.withValues(alpha: .5)
                : Colors.transparent,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => controller.select(layer),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 6, 4),
            child: Column(
              children: [
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox.square(
                        dimension: 44,
                        child: CheckerboardBackground(
                          tileSize: 6,
                          child: Image.file(
                            File(layer.filePath),
                            fit: BoxFit.contain,
                            cacheWidth: 112,
                            errorBuilder: (_, _, _) => const Icon(
                              Icons.broken_image_outlined,
                              color: Colors.black54,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            layer.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: controller.isVisible(layer)
                                  ? Colors.white
                                  : _muted,
                            ),
                          ),
                          Text(
                            layer.width == null || layer.height == null
                                ? layer.kind.label
                                : '${layer.width}×${layer.height}',
                            style: const TextStyle(color: _muted, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    _icon(
                      layer.visible ? '隐藏图层' : '显示图层',
                      layer.visible
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                      () => controller.toggleLayer(layer),
                      key: ValueKey('visibility-${layer.id}'),
                    ),
                  ],
                ),
                Row(
                  children: [
                    _icon(
                      solo ? '退出独奏' : '仅看此层',
                      Icons.center_focus_strong_rounded,
                      () => controller.solo(layer),
                      active: solo,
                      key: ValueKey('solo-${layer.id}'),
                    ),
                    Text(
                      solo ? '独奏' : '${(layer.opacity * 100).round()}%',
                      style: TextStyle(
                        color: solo ? _accent : _muted,
                        fontSize: 11,
                      ),
                    ),
                    const Spacer(),
                    _icon(
                      '上移',
                      Icons.keyboard_arrow_up_rounded,
                      index == count - 1
                          ? null
                          : () => controller.move(layer, 1),
                      key: ValueKey('up-${layer.id}'),
                    ),
                    _icon(
                      '下移',
                      Icons.keyboard_arrow_down_rounded,
                      index == 0 ? null : () => controller.move(layer, -1),
                      key: ValueKey('down-${layer.id}'),
                    ),
                  ],
                ),
                if (selected) ...[
                  const Divider(color: Colors.white12, height: 1),
                  Row(
                    children: [
                      const Text('不透明度', style: TextStyle(fontSize: 12)),
                      Expanded(
                        child: Slider(
                          value: layer.opacity.clamp(0.0, 1.0),
                          divisions: 100,
                          label: '${(layer.opacity * 100).round()}%',
                          onChanged: (value) =>
                              controller.setOpacity(layer, value),
                          onChangeEnd: (_) => controller.commit(),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      _action(
                        '保存此层',
                        controller.exporting
                            ? null
                            : () => controller.save(
                                context,
                                ref,
                                LayerExportFormat.png,
                                single: layer,
                              ),
                      ),
                      _action(
                        '以此改图',
                        onEditLayerPath == null
                            ? null
                            : () => onEditLayerPath!(layer.filePath),
                      ),
                      _action(
                        '以此抠图',
                        onCutoutLayerPath == null
                            ? null
                            : () => onCutoutLayerPath!(layer.filePath),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _action(String text, VoidCallback? onPressed) => Expanded(
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(padding: EdgeInsets.zero),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(text, style: const TextStyle(fontSize: 12)),
      ),
    ),
  );

  List<Widget> _svgList(BuildContext context) => [
    if (controller.hasPreview) ...[
      SegmentedButton<bool>(
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 4),
        ),
        segments: const [
          ButtonSegment(
            value: false,
            label: FittedBox(child: Text('矢量图 (SVG)')),
          ),
          ButtonSegment(
            value: true,
            label: FittedBox(child: Text('扁平预览 (PNG)')),
          ),
        ],
        selected: {controller.showPreview},
        onSelectionChanged: (values) => controller.setPreview(values.first),
      ),
      const SizedBox(height: 8),
    ],
    if (controller.loadError != null)
      Text(controller.loadError!)
    else if (controller.svgSource == null)
      const LinearProgressIndicator()
    else if (controller.nodes.isEmpty)
      const Text('未找到可编辑的 SVG 节点。'),
    for (final node in controller.nodes.reversed)
      Padding(
        key: ValueKey('svg-node-${node.id}'),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Icon(
              node.hasEmbeddedImage
                  ? Icons.image_outlined
                  : node.editableText != null
                  ? Icons.text_fields
                  : node.tagName == 'g'
                  ? Icons.folder_outlined
                  : Icons.polyline_outlined,
              size: 19,
              color: _muted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    node.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    controller.nodeText(node) ?? '<${node.tagName}>',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            if (node.editableText != null)
              _icon('编辑文字', Icons.edit_rounded, () => _editText(context, node)),
            _icon(
              controller.nodeVisible(node) ? '隐藏节点' : '显示节点',
              controller.nodeVisible(node)
                  ? Icons.visibility_rounded
                  : Icons.visibility_off_rounded,
              () => controller.toggleNode(node),
              key: ValueKey('svg-visibility-${node.id}'),
            ),
          ],
        ),
      ),
  ];

  Future<void> _editText(BuildContext context, SvgLayerNode node) async {
    var value = controller.nodeText(node)!;
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('编辑文字'),
        content: TextFormField(
          initialValue: value,
          autofocus: true,
          maxLines: 4,
          minLines: 1,
          onChanged: (text) => value = text,
          decoration: InputDecoration(
            labelText: node.label,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, value),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (context.mounted && result != null) controller.editText(node, result);
  }
}
