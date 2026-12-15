import 'package:flutter/material.dart';

import '../../core/models/generation_request.dart';
import '../../core/models/settings_model.dart';
import '../../shared/theme.dart';
import 'image_format_settings_modal.dart';

class ImageFormatSelector extends StatelessWidget {
  const ImageFormatSelector({
    super.key,
    required this.selectedFormat,
    required this.frameCount,
    required this.frameDurationMs,
    required this.onSelected,
    this.svgOptions,
    this.apiMode = ImageGenerationApiMode.images,
    this.background = ImageBackground.auto,
    this.layerMode = ImageLayerMode.none,
    this.layerCount,
  });

  final ImageOutputFormat selectedFormat;
  final int frameCount;
  final int frameDurationMs;
  final ImageGenerationApiMode apiMode;
  final ImageBackground background;
  final ImageLayerMode layerMode;
  final int? layerCount;

  String get _label {
    if (apiMode == ImageGenerationApiMode.gemini) {
      if (layerMode == ImageLayerMode.raster) {
        return layerCount == null ? '栅格分层' : '栅格 $layerCount层';
      }
      if (layerMode == ImageLayerMode.svg) return 'SVG 分层';
    }
    return background == ImageBackground.transparent
        ? '${selectedFormat.label} · 透明'
        : selectedFormat.label;
  }

  final SvgOptions? svgOptions;
  final ValueChanged<ImageFormatSettingsSelection> onSelected;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '图片格式、背景与分层设置',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('format-settings-button'),
          onTap: () => _showSettings(context),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            constraints: const BoxConstraints(minHeight: 28),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            decoration: BoxDecoration(
              color: AppThemeTokens.surfaceSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppThemeTokens.border.withValues(alpha: 0.7),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.image_rounded,
                  size: 13,
                  color: AppThemeTokens.primaryStrong,
                ),
                const SizedBox(width: 4),
                Text(
                  _label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppThemeTokens.primaryStrong,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 13,
                  color: AppThemeTokens.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSettings(BuildContext context) async {
    FocusManager.instance.primaryFocus?.unfocus(
      disposition: UnfocusDisposition.scope,
    );
    final result = await showImageFormatSettingsModal(
      context,
      format: selectedFormat,
      apiMode: apiMode,
      background: background,
      layerMode: layerMode,
      layerCount: layerCount,
      frameCount: frameCount,
      frameDurationMs: frameDurationMs,
      svgOptions: svgOptions,
    );
    if (result != null) onSelected(result);
    if (context.mounted) {
      FocusManager.instance.primaryFocus?.unfocus(
        disposition: UnfocusDisposition.scope,
      );
    }
  }
}
