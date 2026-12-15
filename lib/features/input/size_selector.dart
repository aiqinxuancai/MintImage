import 'package:flutter/material.dart';

import '../../core/models/settings_model.dart';
import '../../shared/theme.dart';
import 'size_picker_modal.dart';

class SizeSelector extends StatelessWidget {
  const SizeSelector({
    super.key,
    this.apiMode = ImageGenerationApiMode.images,
    this.model,
    required this.currentWidth,
    required this.currentHeight,
    required this.onSizeSelected,
  });

  final ImageGenerationApiMode apiMode;
  final String? model;
  final int currentWidth;
  final int currentHeight;
  final void Function(int width, int height) onSizeSelected;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () async {
        FocusManager.instance.primaryFocus?.unfocus(
          disposition: UnfocusDisposition.scope,
        );
        final result = await showSizePickerModal(
          context,
          apiMode: apiMode,
          model: model,
          currentWidth: currentWidth,
          currentHeight: currentHeight,
        );
        if (result != null) {
          onSizeSelected(result.$1, result.$2);
        }
        if (context.mounted) {
          FocusManager.instance.primaryFocus?.unfocus(
            disposition: UnfocusDisposition.scope,
          );
        }
      },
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
              Icons.aspect_ratio_rounded,
              size: 13,
              color: AppThemeTokens.primaryStrong,
            ),
            const SizedBox(width: 4),
            Text(
              currentWidth == 0 ? '自动' : '$currentWidth×$currentHeight',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: AppThemeTokens.primaryStrong,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
