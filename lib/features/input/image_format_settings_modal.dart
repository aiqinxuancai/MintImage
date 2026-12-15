import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/generation_request.dart';
import '../../core/models/settings_model.dart';
import '../../shared/theme.dart';
import 'generation_settings_modal.dart';
import 'image_model_capability_badge.dart';

typedef ImageFormatSettingsSelection = ({
  ImageOutputFormat format,
  int frameCount,
  int frameDurationMs,
  SvgOptions? svgOptions,
  ImageBackground background,
  ImageLayerMode layerMode,
  int? layerCount,
});

Future<ImageFormatSettingsSelection?> showImageFormatSettingsModal(
  BuildContext context, {
  required ImageOutputFormat format,
  required int frameCount,
  required int frameDurationMs,
  SvgOptions? svgOptions,
  ImageGenerationApiMode apiMode = ImageGenerationApiMode.images,
  ImageBackground background = ImageBackground.auto,
  ImageLayerMode layerMode = ImageLayerMode.none,
  int? layerCount,
}) => showGenerationSettingsModal<ImageFormatSettingsSelection>(
  context,
  builder: (compact) => _ImageFormatSettingsPanel(
    format: format,
    apiMode: apiMode,
    background: background,
    layerMode: layerMode,
    layerCount: layerCount,
    frameCount: frameCount,
    frameDurationMs: frameDurationMs,
    svgOptions: svgOptions,
    compact: compact,
  ),
);

class _ImageFormatSettingsPanel extends StatefulWidget {
  const _ImageFormatSettingsPanel({
    required this.format,
    required this.apiMode,
    required this.background,
    required this.layerMode,
    required this.layerCount,
    required this.frameCount,
    required this.frameDurationMs,
    required this.compact,
    this.svgOptions,
  });

  final ImageGenerationApiMode apiMode;
  final ImageBackground background;
  final ImageLayerMode layerMode;
  final int? layerCount;
  final ImageOutputFormat format;
  final int frameCount;
  final int frameDurationMs;
  final bool compact;
  final SvgOptions? svgOptions;

  @override
  State<_ImageFormatSettingsPanel> createState() =>
      _ImageFormatSettingsPanelState();
}

class _ImageFormatSettingsPanelState extends State<_ImageFormatSettingsPanel> {
  final _formKey = GlobalKey<FormState>();
  bool get _gemini => widget.apiMode == ImageGenerationApiMode.gemini;
  late ImageOutputFormat _format = widget.format;
  late ImageBackground _background = widget.background;
  late ImageLayerMode _layerMode = widget.layerMode;
  late int? _layerCount = widget.layerCount;
  bool _adjustedFormat = false;

  bool get _opaqueOnly =>
      _format == ImageOutputFormat.jpeg || _format == ImageOutputFormat.gif;

  @override
  void initState() {
    super.initState();
    if (_gemini) {
      if (_layerMode != ImageLayerMode.none) {
        _chooseLayer(_layerMode);
      } else if (_format == ImageOutputFormat.svg) {
        _chooseLayer(ImageLayerMode.svg);
      } else if (_format == ImageOutputFormat.gif) {
        _format = ImageOutputFormat.png;
      }
    }
    if (_opaqueOnly && _background == ImageBackground.transparent) {
      _format = ImageOutputFormat.png;
    }
  }

  void _chooseFormat(ImageOutputFormat format) {
    _adjustedFormat = false;
    _format = format;
    if (_opaqueOnly && _background == ImageBackground.transparent) {
      _background = ImageBackground.auto;
    }
    if (_gemini && format == ImageOutputFormat.svg) {
      _layerMode = ImageLayerMode.svg;
    } else if (_layerMode != ImageLayerMode.raster ||
        format != ImageOutputFormat.png) {
      _layerMode = ImageLayerMode.none;
    }
  }

  void _chooseLayer(ImageLayerMode mode) {
    _adjustedFormat = false;
    _layerMode = mode;
    if (mode == ImageLayerMode.raster) {
      _format = ImageOutputFormat.png;
      _background = ImageBackground.auto;
    } else if (mode == ImageLayerMode.svg) {
      _format = ImageOutputFormat.svg;
    } else if (_format == ImageOutputFormat.svg) {
      _format = ImageOutputFormat.png;
    }
  }

  void _chooseBackground(ImageBackground background) {
    _background = background;
    _adjustedFormat = _opaqueOnly && background == ImageBackground.transparent;
    if (_adjustedFormat) _format = ImageOutputFormat.png;
    if (_layerMode == ImageLayerMode.raster &&
        background != ImageBackground.auto) {
      _layerMode = ImageLayerMode.none;
    }
  }

  late bool _customSvg = widget.svgOptions != null;
  late final _svgModel = TextEditingController(
    text: widget.svgOptions?.model ?? '',
  );
  late SvgReasoningEffort? _svgEffort = widget.svgOptions?.reasoningEffort;
  late final _frames = TextEditingController(text: '${widget.frameCount}');
  late final _duration = TextEditingController(
    text: '${widget.frameDurationMs}',
  );

  @override
  void dispose() {
    _frames.dispose();
    _duration.dispose();
    _svgModel.dispose();
    super.dispose();
  }

  void _apply() {
    final isGif = _format == ImageOutputFormat.gif;
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(context, (
      format: _format,
      frameCount: isGif ? int.parse(_frames.text) : widget.frameCount,
      frameDurationMs: isGif
          ? int.parse(_duration.text)
          : widget.frameDurationMs,
      background: _background,
      layerMode: _layerMode,
      layerCount: _layerMode == ImageLayerMode.raster ? _layerCount : null,
      svgOptions: !_gemini && _customSvg
          ? SvgOptions(
              model: _svgModel.text.trim(),
              reasoningEffort: _svgEffort,
            )
          : null,
    ));
  }

  @override
  Widget build(BuildContext context) => GenerationSettingsPanel(
    keyPrefix: 'format-settings',
    title: '图片格式',
    subtitle: '选择输出格式、背景与分层方式',
    icon: Icons.image_rounded,
    compact: widget.compact,
    onApply: _apply,
    child: Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionHeading(title: '静态图像', description: '按使用场景选择合适的文件格式'),
          const SizedBox(height: 12),
          _formatChoices(const [
            ImageOutputFormat.png,
            ImageOutputFormat.jpeg,
            ImageOutputFormat.webp,
          ], columns: 3),
          const SizedBox(height: 16),
          const _SectionHeading(
            title: '动画与矢量',
            description: '让画面动起来，或使用可缩放的矢量图',
          ),
          const SizedBox(height: 12),
          _formatChoices(const [
            ImageOutputFormat.gif,
            ImageOutputFormat.svg,
          ], columns: 2),
          const SizedBox(height: 10),
          Text(
            _gemini
                ? 'GIF 需要 OpenAI Images API。SVG 使用 Banana 3 矢量分层。'
                : 'GIF / SVG 需 GPT Image 2.6 或兼容模型 · Images API 文生图',
            key: const Key('format-model-support-hint'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontSize: 11,
              color: AppThemeTokens.textSecondary,
              height: 1.5,
            ),
          ),
          if (_format == ImageOutputFormat.gif) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Divider(height: 1, color: AppThemeTokens.border),
            ),
            _animationSettings(),
          ],
          if (!_gemini && _format == ImageOutputFormat.svg) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Divider(height: 1, color: AppThemeTokens.border),
            ),
            _svgSettings(),
          ],
          const Divider(height: 32),
          const _SectionHeading(
            title: '背景与透明通道',
            description: '透明背景适合抠图和素材合成，建议使用 PNG。',
          ),
          const SizedBox(height: 10),
          _choices([
            for (final value in ImageBackground.values)
              _choice(
                key: ValueKey('background-${value.apiValue}'),
                label: value.label,
                icon: switch (value) {
                  ImageBackground.auto => Icons.auto_awesome_outlined,
                  ImageBackground.opaque => Icons.square_rounded,
                  ImageBackground.transparent => Icons.grid_on_rounded,
                },
                selected: _background == value,
                onTap: () => _chooseBackground(value),
              ),
          ]),
          if (_adjustedFormat) const Text('JPEG 和 GIF 不支持透明背景，已切换为 PNG。'),
          const Divider(height: 32),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Banana 3 分层输出',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (_gemini)
                const ImageModelCapabilityBadge(
                  feature: '分层输出',
                  badgeText: 'Banana 3',
                  modelRequirement: 'Nano Banana 3',
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (_gemini) ...[
            _choices([
              for (final value in ImageLayerMode.values)
                _choice(
                  key: ValueKey('layer-mode-${value.storageValue}'),
                  label: value == ImageLayerMode.raster
                      ? '栅格分层 PNG'
                      : value.label,
                  icon: switch (value) {
                    ImageLayerMode.none => Icons.image_outlined,
                    ImageLayerMode.raster => Icons.layers_outlined,
                    ImageLayerMode.svg => Icons.polyline_outlined,
                  },
                  selected: _layerMode == value,
                  onTap: () => _chooseLayer(value),
                ),
            ]),
            if (_layerMode == ImageLayerMode.raster) ...[
              const SizedBox(height: 12),
              const Text('目标层数 · 不透明底图与透明前景'),
              Wrap(
                spacing: 6,
                children: [
                  for (final n in const <int?>[null, 3, 4, 5, 6])
                    ChoiceChip(
                      label: Text(n == null ? '自动 (3–6 层)' : '$n 层'),
                      selected: _layerCount == n,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _layerCount = n),
                    ),
                ],
              ),
            ],
            if (_layerMode == ImageLayerMode.svg)
              _hint(
                'SVG_LAYERING 支持文生图和参考图转分层 SVG。可编辑 <text> 文字、切换 <g> 分组显隐，并查看扁平 PNG 预览。',
              ),
          ] else ...[
            _hint('切换到 Gemini API 配置即可使用 Banana 3 栅格与矢量分层。'),
            if (_layerMode != ImageLayerMode.none)
              TextButton(
                onPressed: () =>
                    setState(() => _chooseLayer(ImageLayerMode.none)),
                child: const Text('恢复单图'),
              ),
          ],
        ],
      ),
    ),
  );

  Widget _choices(List<Widget> cards) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final card in cards) ...[
        if (card != cards.first) const SizedBox(width: 6),
        Expanded(child: card),
      ],
    ],
  );

  Widget _choice({
    required Key key,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) => Semantics(
    key: key,
    selected: selected,
    button: true,
    child: Material(
      color: selected ? AppThemeTokens.surfaceSoft : AppThemeTokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? AppThemeTokens.primary : AppThemeTokens.border,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(onTap),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 12),
          child: Column(
            children: [
              Icon(
                icon,
                size: 20,
                color: selected
                    ? AppThemeTokens.primaryStrong
                    : AppThemeTokens.textSecondary,
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    color: selected
                        ? AppThemeTokens.primaryStrong
                        : AppThemeTokens.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _hint(String text) => Container(
    margin: const EdgeInsets.only(top: 6),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppThemeTokens.surfaceSoft,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.55),
    ),
  );

  Widget _formatChoices(
    List<ImageOutputFormat> formats, {
    required int columns,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final count = constraints.maxWidth < 260 ? 2 : columns;
        final width = (constraints.maxWidth - (count - 1) * 8) / count;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final format in formats)
              SizedBox(
                width: width,
                child: _FormatCard(
                  format: format,
                  compact: constraints.maxWidth < 340,
                  selected: _format == format,
                  gemini: _gemini,
                  onTap: _gemini && format == ImageOutputFormat.gif
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          setState(() => _chooseFormat(format));
                        },
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _svgSettings() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppThemeTokens.surfaceSoft,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: AppThemeTokens.border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile.adaptive(
          key: const Key('svg-custom-model-toggle'),
          contentPadding: EdgeInsets.zero,
          title: const Text('自定义 SVG 绘制模型'),
          subtitle: const Text('默认交由服务端选择；开启后需有对应模型权限'),
          value: _customSvg,
          onChanged: (value) => setState(() => _customSvg = value),
        ),
        if (_customSvg) ...[
          const SizedBox(height: 12),
          TextFormField(
            key: const Key('svg-model-field'),
            controller: _svgModel,
            decoration: const InputDecoration(
              labelText: 'SVG 绘制模型',
              hintText: '填写服务商支持的模型 ID',
              helperText: '与主生图模型分开，用于编写 SVG',
              helperMaxLines: 2,
              filled: true,
              fillColor: AppThemeTokens.surface,
            ),
            validator: (value) =>
                _format == ImageOutputFormat.svg &&
                    _customSvg &&
                    (value == null || value.trim().isEmpty)
                ? '请输入模型 ID，或关闭自定义模型'
                : null,
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            key: const Key('svg-reasoning-effort'),
            initialValue: _svgEffort?.name ?? 'default',
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'SVG 推理强度',
              helperText: '可用档位取决于绘制模型与服务商',
              helperMaxLines: 2,
              filled: true,
              fillColor: AppThemeTokens.surface,
            ),
            items: [
              const DropdownMenuItem(value: 'default', child: Text('服务端默认')),
              for (final effort in SvgReasoningEffort.values)
                DropdownMenuItem(value: effort.name, child: Text(effort.name)),
            ],
            onChanged: (value) => setState(() {
              _svgEffort = SvgReasoningEffort.fromApiValue(value);
            }),
          ),
        ],
      ],
    ),
  );

  Widget _animationSettings() {
    final frames = int.tryParse(_frames.text);
    final duration = int.tryParse(_duration.text);
    final valid =
        frames != null &&
        frames >= 2 &&
        frames <= 64 &&
        duration != null &&
        duration >= 20 &&
        duration <= 2000;
    final total = valid ? (frames * duration / 1000).toStringAsFixed(2) : '—';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: _SectionHeading(
                title: 'GIF 动画',
                description: '设置帧数与每帧停留时间',
              ),
            ),
            const Tooltip(
              message: '帧时长由服务端按 10 ms 取整。大尺寸、多帧超出预算时，请减少帧数或选择自动尺寸。',
              child: Padding(
                padding: EdgeInsets.all(8),
                child: Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: AppThemeTokens.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final fields = [
              _numberField(
                label: '帧数',
                hint: '2–64 帧',
                suffix: '帧',
                controller: _frames,
                fieldKey: 'gif-frame-count',
                min: 2,
                max: 64,
              ),
              _numberField(
                label: '每帧时长',
                hint: '20–2000 毫秒',
                suffix: 'ms',
                controller: _duration,
                fieldKey: 'gif-frame-duration',
                min: 20,
                max: 2000,
              ),
            ];
            if (constraints.maxWidth < 320) {
              return Column(
                children: [fields[0], const SizedBox(height: 14), fields[1]],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: fields[0]),
                const SizedBox(width: 12),
                Expanded(child: fields[1]),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: AppThemeTokens.surfaceSoft,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.loop_rounded,
                size: 18,
                color: AppThemeTokens.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '单轮播放约 $total 秒',
                  key: const Key('gif-duration-summary'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: AppThemeTokens.primaryStrong,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _numberField({
    required String label,
    required String hint,
    required String suffix,
    required TextEditingController controller,
    required String fieldKey,
    required int min,
    required int max,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: AppThemeTokens.textPrimary,
          ),
        ),
        const SizedBox(height: 7),
        TextFormField(
          key: ValueKey(fieldKey),
          controller: controller,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (_) => setState(() {}),
          autovalidateMode: AutovalidateMode.onUserInteraction,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
            fontWeight: FontWeight.w600,
            color: AppThemeTokens.textPrimary,
          ),
          decoration: InputDecoration(
            hintText: hint,
            suffixText: suffix,
            filled: true,
            fillColor: AppThemeTokens.surface,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 14,
            ),
            border: _inputBorder(AppThemeTokens.border),
            enabledBorder: _inputBorder(AppThemeTokens.border),
            focusedBorder: _inputBorder(AppThemeTokens.primary),
            errorBorder: _inputBorder(AppThemeTokens.dangerText),
            focusedErrorBorder: _inputBorder(AppThemeTokens.dangerText),
          ),
          validator: (value) {
            final number = int.tryParse(value ?? '');
            return number == null || number < min || number > max
                ? '请输入 $min–$max'
                : null;
          },
        ),
      ],
    );
  }

  OutlineInputBorder _inputBorder(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: color),
  );
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title, required this.description});
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: AppThemeTokens.textPrimary,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        description,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: AppThemeTokens.textSecondary,
          height: 1.5,
        ),
      ),
    ],
  );
}

class _FormatCard extends StatelessWidget {
  const _FormatCard({
    required this.format,
    required this.compact,
    required this.selected,
    required this.onTap,
    required this.gemini,
  });
  final ImageOutputFormat format;
  final bool compact;
  final bool selected;
  final VoidCallback? onTap;
  final bool gemini;

  @override
  Widget build(BuildContext context) {
    final (icon, description) = switch (format) {
      ImageOutputFormat.png => (
        Icons.photo_outlined,
        compact ? '无损保存' : '无损 · 通用',
      ),
      ImageOutputFormat.jpeg => (
        Icons.landscape_outlined,
        compact ? '照片压缩' : '照片 · 体积小',
      ),
      ImageOutputFormat.webp => (
        Icons.language_rounded,
        compact ? '轻量图片' : '轻量 · 网络图片',
      ),
      ImageOutputFormat.gif => (
        Icons.animation_rounded,
        gemini ? 'Gemini 不可用' : '循环动画',
      ),
      ImageOutputFormat.svg => (Icons.polyline_rounded, '矢量 · 任意缩放'),
    };
    return Semantics(
      key: ValueKey('format-option-${format.apiValue}'),
      button: true,
      selected: selected,
      enabled: onTap != null,
      child: Material(
        color: selected ? AppThemeTokens.surfaceSoft : AppThemeTokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected ? AppThemeTokens.primary : AppThemeTokens.border,
            width: selected ? 1.4 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 22, color: AppThemeTokens.primary),
                    const Spacer(),
                    Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.circle_outlined,
                      size: 16,
                      color: selected
                          ? AppThemeTokens.primary
                          : AppThemeTokens.border,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text(
                      format.label,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: selected
                            ? AppThemeTokens.primaryStrong
                            : AppThemeTokens.textPrimary,
                      ),
                    ),
                    if (!gemini && format.requiresImagesGeneration) ...[
                      const SizedBox(width: 6),
                      ImageModelCapabilityBadge(
                        feature: '${format.label} 格式',
                        details: '仅限 Images API 文生图，自动关闭流式返回。',
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  maxLines: 2,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 11,
                    height: 1.4,
                    color: AppThemeTokens.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
