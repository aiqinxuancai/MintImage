import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/image_record.dart';
import '../../core/providers/generation_provider.dart';
import '../../core/providers/settings_provider.dart';
import '../../core/services/image_clipboard_service.dart';
import '../../shared/theme.dart';
import '../../shared/widgets/checkerboard_background.dart';
import '../../shared/widgets/record_svg_image.dart';
import 'image_preview_page.dart';

class ImageCell extends ConsumerWidget {
  const ImageCell({
    super.key,
    required this.record,
    required this.imageHeight,
    this.previewRecords = const [],
    this.previewInitialIndex,
    required this.onReusePrompt,
    required this.onReuseEdit,
    this.onCutout,
    this.onDecomposeLayers,
    this.onEditLayerPath,
    this.onCutoutLayerPath,
    this.onCutoutRecord,
    required this.onRegenerate,
    required this.onRetry,
    required this.onCancel,
    required this.onDelete,
    required this.onToggleFavorite,
    required this.onPreviewNavigation,
    required this.selectionMode,
    required this.selected,
    required this.onSelectionToggle,
    required this.currentAttachmentCount,
    required this.onAppendCurrentImageToAttachments,
  });

  final ImageRecord record;
  final double imageHeight;
  final List<ImageRecord> previewRecords;
  final int? previewInitialIndex;
  final VoidCallback onReusePrompt;
  final VoidCallback onReuseEdit;
  final VoidCallback? onCutout;
  final VoidCallback? onDecomposeLayers;
  final ValueChanged<String>? onEditLayerPath;
  final ValueChanged<String>? onCutoutLayerPath;
  final ValueChanged<ImageRecord>? onCutoutRecord;
  final VoidCallback onRegenerate;
  final VoidCallback onRetry;
  final VoidCallback onCancel;
  final VoidCallback onDelete;
  final VoidCallback onToggleFavorite;
  final Future<void> Function(Future<void> Function() navigate)
  onPreviewNavigation;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onSelectionToggle;
  final int currentAttachmentCount;
  final VoidCallback onAppendCurrentImageToAttachments;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final requestStartedAt = ref.watch(
      generationProvider.select((state) => state.requestStartedAts[record.id]),
    );

    return Material(
      color: AppThemeTokens.surface,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: selectionMode ? onSelectionToggle : null,
        onSecondaryTap: () => _showActions(context),
        onLongPress: selectionMode
            ? onSelectionToggle
            : () => _showActions(context),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(
              color: AppThemeTokens.border.withValues(alpha: 0.7),
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: imageHeight,
                width: double.infinity,
                child: InkWell(
                  onTap: selectionMode
                      ? null
                      : _canPreview
                      ? () => _openPreview(context)
                      : null,
                  onLongPress: selectionMode
                      ? null
                      : () => _showActions(context),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (record.isTransparentBackground ||
                          record.isRasterLayered)
                        const CheckerboardBackground(
                          style: CheckerboardStyle.light,
                        ),
                      Hero(tag: 'image-${record.id}', child: _buildImage()),
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _ActualImageSizeChip(record: record),
                            const SizedBox(width: 4),
                            _buildStatusWidget(context),
                          ],
                        ),
                      ),
                      Positioned(
                        left: 6,
                        right: 6,
                        bottom: 6,
                        child: _MetaOverlay(
                          chips: [
                            if (record.hasLayers || record.isSvgLayered)
                              _OverlayChip(
                                icon: Icons.layers_rounded,
                                label: record.isSvgLayered
                                    ? 'SVG 分层'
                                    : '${record.layers.length} 层',
                              ),
                            if (record.isTransparentBackground)
                              const _OverlayChip(
                                icon: Icons.grid_on_rounded,
                                label: '透明',
                              ),
                            _OverlayChip(
                              icon: Icons.aspect_ratio_rounded,
                              label: record.sizeLabel,
                            ),
                            _OverlayChip(
                              icon: Icons.auto_awesome_rounded,
                              label: record.qualityLabel,
                            ),
                            _OverlayChip(
                              icon: Icons.api_rounded,
                              label: _compactLabel(_apiProfileName(ref)),
                            ),
                            _DurationChip(
                              record: record,
                              requestStartedAt: requestStartedAt,
                              elapsedSeconds: _elapsedSeconds,
                            ),
                            if (record.usedSingleImageFallback)
                              const _OverlayChip(
                                icon: Icons.filter_1_rounded,
                                label: '单图',
                              ),
                          ],
                        ),
                      ),
                      if (selectionMode)
                        Positioned.fill(
                          child: _SelectionOverlay(selected: selected),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        record.prompt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppThemeTokens.textPrimary,
                          fontWeight: FontWeight.w700,
                          height: 1.28,
                        ),
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    _formatTime(record.createdAt),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: AppThemeTokens.textSecondary,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0,
                                    ),
                                  ),
                                ),
                                if (record.isFavorite) ...[
                                  const SizedBox(width: 4),
                                  Icon(
                                    Icons.star_rounded,
                                    size: 14,
                                    color: Colors.orange.shade700,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (_showsInlineMenuButton) ...[
                            const SizedBox(width: 8),
                            _InlineMenuButton(
                              onPressed: () => _showActions(context),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _showsInlineMenuButton => Platform.isMacOS || Platform.isWindows;

  bool get _canPreview {
    return record.resultImagePath != null ||
        record.resultImageUrl != null ||
        record.sourceAttachmentPaths.isNotEmpty;
  }

  Widget _buildImage() {
    if (record.status == ImageRecordStatus.loading ||
        record.status == ImageRecordStatus.pending) {
      return const _LoadingThumb();
    }

    final preview = record.previewImagePath;
    if (record.isSvgLayered && preview != null && File(preview).existsSync()) {
      return Image.file(
        File(preview),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) =>
            RecordSvgImage(record: record, fit: BoxFit.cover),
      );
    }
    if (record.isSvg || record.isSvgLayered) {
      return RecordSvgImage(record: record, fit: BoxFit.cover);
    }
    if (record.resultImagePath != null &&
        File(record.resultImagePath!).existsSync()) {
      return Image.file(
        File(record.resultImagePath!),
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
      );
    }

    if (record.sourceImagePath != null &&
        File(record.sourceImagePath!).existsSync()) {
      return Image.file(
        File(record.sourceImagePath!),
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
      );
    }

    if (record.resultImageUrl != null) {
      return CachedNetworkImage(
        imageUrl: record.resultImageUrl!,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
        placeholder: (context, url) => const _LoadingThumb(),
        errorWidget: (context, url, error) =>
            const _FallbackThumb(icon: Icons.image_not_supported_rounded),
      );
    }

    return const _FallbackThumb(icon: Icons.broken_image_rounded);
  }

  Widget _buildStatusWidget(BuildContext context) {
    final chip = _StatusPill(status: record.status);
    if (record.status != ImageRecordStatus.error) {
      return chip;
    }

    return Tooltip(
      message: '查看失败原因',
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => _showErrorDetails(context),
        child: chip,
      ),
    );
  }

  Future<void> _openPreview(BuildContext context) async {
    final records = previewRecords.isEmpty ? [record] : previewRecords;
    final resolvedInitialIndex =
        previewInitialIndex ??
        records.indexWhere((item) => item.id == record.id);
    final navigator = Navigator.of(context);

    await onPreviewNavigation(
      () => navigator.push(
        MaterialPageRoute<void>(
          requestFocus: false,
          builder: (_) => ImagePreviewPage(
            record: record,
            records: records,
            onEditLayerPath: onEditLayerPath,
            onCutoutLayerPath: onCutoutLayerPath,
            onCutoutRecord:
                onCutoutRecord ??
                (onCutout == null
                    ? null
                    : (item) {
                        if (item.id == record.id) {
                          onCutout!();
                        } else if (item.resultImagePath != null) {
                          onCutoutLayerPath?.call(item.resultImagePath!);
                        }
                      }),
            initialIndex: resolvedInitialIndex < 0 ? 0 : resolvedInitialIndex,
          ),
        ),
      ),
    );
  }

  Future<void> _showActions(BuildContext context) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final canEdit = record.status == ImageRecordStatus.done;
    final canProcess = canEdit && !record.isSvg && !record.isSvgLayered;
    final pageContext = context;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.refresh_rounded),
                  title: const Text('复用提示词'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    onReusePrompt();
                  },
                ),
                if (canEdit)
                  ListTile(
                    leading: const Icon(Icons.refresh_rounded),
                    title: const Text('再生成一张'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      onRegenerate();
                    },
                  ),
                if (canEdit && !record.isSvg)
                  ListTile(
                    leading: const Icon(Icons.edit_rounded),
                    title: const Text('以此改图'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      onReuseEdit();
                    },
                  ),
                if (canProcess && onCutout != null)
                  ListTile(
                    leading: const Icon(Icons.content_cut_rounded),
                    title: const Text('一键抠图'),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      onCutout!();
                    },
                  ),
                if (canProcess && onDecomposeLayers != null)
                  ListTile(
                    leading: const Icon(Icons.layers_rounded),
                    title: const Text('拆分为图层 (Banana 3)'),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      onDecomposeLayers!();
                    },
                  ),
                if (_canAppendCurrentImageToAttachments)
                  ListTile(
                    leading: const Icon(Icons.add_photo_alternate_rounded),
                    title: Text('将此图添加到附件${currentAttachmentCount + 1}'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      onAppendCurrentImageToAttachments();
                    },
                  ),
                if (_showsCopyImageAction && _canCopyImage)
                  ListTile(
                    leading: const Icon(Icons.copy_rounded),
                    title: const Text('复制图片到剪贴板'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _copyImageToClipboard(pageContext);
                    },
                  ),
                ListTile(
                  leading: Icon(
                    Icons.star_border_rounded,
                    color: record.isFavorite ? Colors.orange.shade700 : null,
                  ),
                  title: const Text('收藏到...'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    onToggleFavorite();
                  },
                ),
                if (record.status == ImageRecordStatus.loading ||
                    record.status == ImageRecordStatus.pending)
                  ListTile(
                    leading: const Icon(Icons.close_rounded),
                    title: const Text('取消当前请求'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      onCancel();
                    },
                  ),
                if (record.status == ImageRecordStatus.error ||
                    record.status == ImageRecordStatus.cancelled)
                  ListTile(
                    leading: const Icon(Icons.refresh_rounded),
                    title: const Text('重试本次请求'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      onRetry();
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.delete_rounded),
                  title: const Text('删除这条记录'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    onDelete();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  bool get _showsCopyImageAction {
    return Platform.isMacOS || Platform.isWindows;
  }

  bool get _canCopyImage {
    if (record.isSvg) return false;
    return record.resultImagePath != null ||
        record.sourceImagePath != null ||
        record.resultB64 != null ||
        record.resultImageUrl != null;
  }

  bool get _canAppendCurrentImageToAttachments {
    if (record.isSvg) return false;
    final resultImagePath = record.resultImagePath;
    if (resultImagePath != null && File(resultImagePath).existsSync()) {
      return true;
    }

    final sourceImagePath = record.sourceImagePath;
    if (sourceImagePath != null && File(sourceImagePath).existsSync()) {
      return true;
    }

    return record.sourceAttachmentPaths.any((path) => File(path).existsSync());
  }

  Future<void> _copyImageToClipboard(BuildContext context) async {
    try {
      await const ImageClipboardService().copyRecordImage(record);
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已复制图片到剪贴板。')));
    } on ImageClipboardException catch (error) {
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('复制图片失败：$error')));
    }
  }

  Future<void> _showErrorDetails(BuildContext context) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final message = record.errorMessage?.trim();
    final displayMessage = message == null || message.isEmpty
        ? '没有记录到具体失败原因。'
        : message;

    await showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('失败原因'),
          scrollable: true,
          content: SelectableText(displayMessage),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
    FocusManager.instance.primaryFocus?.unfocus();
  }

  String _formatTime(DateTime time) {
    final month = time.month.toString().padLeft(2, '0');
    final day = time.day.toString().padLeft(2, '0');
    final hour = time.hour.toString().padLeft(2, '0');
    final minute = time.minute.toString().padLeft(2, '0');
    return '${time.year}-$month-$day $hour:$minute';
  }

  int _elapsedSeconds(DateTime startedAt) {
    final elapsed = DateTime.now().difference(startedAt).inSeconds;
    return elapsed < 0 ? 0 : elapsed;
  }

  String _apiProfileName(WidgetRef ref) {
    final profiles = ref.watch(settingsProvider).profiles;
    for (final p in profiles) {
      if (p.id == record.apiProfileId) return p.name;
    }
    return '未知';
  }

  String _compactLabel(String value) {
    final trimmed = value.trim();
    if (trimmed.length <= 8) {
      return trimmed;
    }
    return '${trimmed.substring(0, 7)}…';
  }
}

class _InlineMenuButton extends StatelessWidget {
  const _InlineMenuButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 24,
      height: 22,
      child: IconButton(
        tooltip: '更多操作',
        onPressed: onPressed,
        icon: const Icon(Icons.more_horiz_rounded, size: 17),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 24, height: 22),
        visualDensity: VisualDensity.compact,
        splashRadius: 14,
        color: AppThemeTokens.textSecondary,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }
}

class _MetaOverlay extends StatelessWidget {
  const _MetaOverlay({required this.chips});

  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0),
            Colors.black.withValues(alpha: 0.58),
          ],
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(5, 14, 5, 5),
        child: Wrap(spacing: 4, runSpacing: 4, children: chips),
      ),
    );
  }
}

class _SelectionOverlay extends StatelessWidget {
  const _SelectionOverlay({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          color: selected
              ? AppThemeTokens.primary.withValues(alpha: 0.18)
              : Colors.black.withValues(alpha: 0.06),
          border: Border.all(
            color: selected ? AppThemeTokens.primary : Colors.transparent,
            width: 3,
          ),
        ),
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: _SelectionDot(selected: selected),
          ),
        ),
      ),
    );
  }
}

class _SelectionDot extends StatelessWidget {
  const _SelectionDot({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: selected ? AppThemeTokens.primary : Colors.white,
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? AppThemeTokens.primary : AppThemeTokens.border,
          width: 2,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x22000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: selected
          ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
          : null,
    );
  }
}

class _DurationChip extends StatelessWidget {
  const _DurationChip({
    required this.record,
    required this.requestStartedAt,
    required this.elapsedSeconds,
  });

  final ImageRecord record;
  final DateTime? requestStartedAt;
  final int Function(DateTime startedAt) elapsedSeconds;

  @override
  Widget build(BuildContext context) {
    final startedAt = requestStartedAt;
    if (record.status == ImageRecordStatus.loading && startedAt != null) {
      return StreamBuilder<int>(
        stream: Stream<int>.periodic(
          const Duration(seconds: 1),
          (tick) => tick,
        ),
        initialData: 0,
        builder: (context, snapshot) {
          return _OverlayChip(
            icon: Icons.timer_outlined,
            label: '${elapsedSeconds(startedAt)}s',
          );
        },
      );
    }

    final durationMs = record.durationMs;
    if (durationMs == null) {
      return const SizedBox.shrink();
    }

    return _OverlayChip(
      icon: Icons.timer_outlined,
      label: '${(durationMs / 1000).toStringAsFixed(1)}s',
    );
  }
}

class _ActualImageSizeChip extends StatelessWidget {
  const _ActualImageSizeChip({required this.record});

  final ImageRecord record;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _resolveSizeLabel(),
      builder: (context, snapshot) {
        return _OverlayChip(
          icon: Icons.photo_size_select_actual_rounded,
          label: snapshot.data ?? '--',
        );
      },
    );
  }

  Future<String?> _resolveSizeLabel() async {
    if (record.status == ImageRecordStatus.loading ||
        record.status == ImageRecordStatus.pending) {
      return null;
    }

    final preview = record.previewImagePath;
    final usePreview =
        record.isSvgLayered && preview != null && File(preview).existsSync();
    if (record.isSvg && !usePreview) {
      try {
        final size = await svgSizeForRecord(record);
        return size == null
            ? null
            : '${size.width.round()}×${size.height.round()}';
      } catch (_) {
        return null;
      }
    }
    final provider = usePreview ? FileImage(File(preview)) : _imageProvider();
    if (provider == null) {
      return null;
    }

    final info = await _resolveImageInfo(provider);
    final width = info.image.width;
    final height = info.image.height;
    info.dispose();
    return '$width×$height';
  }

  ImageProvider? _imageProvider() {
    final resultImagePath = record.resultImagePath;
    if (resultImagePath != null && File(resultImagePath).existsSync()) {
      return FileImage(File(resultImagePath));
    }

    final sourceImagePath = record.sourceImagePath;
    if (sourceImagePath != null && File(sourceImagePath).existsSync()) {
      return FileImage(File(sourceImagePath));
    }

    final resultImageUrl = record.resultImageUrl;
    if (resultImageUrl != null && resultImageUrl.isNotEmpty) {
      return CachedNetworkImageProvider(resultImageUrl);
    }

    return null;
  }

  Future<ImageInfo> _resolveImageInfo(ImageProvider provider) {
    final completer = Completer<ImageInfo>();
    final stream = provider.resolve(const ImageConfiguration());
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (image, synchronousCall) {
        if (!completer.isCompleted) {
          completer.complete(image);
        }
        stream.removeListener(listener);
      },
      onError: (error, stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }
}

class _OverlayChip extends StatelessWidget {
  const _OverlayChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 94),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: AppThemeTokens.primaryStrong),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: AppThemeTokens.primaryStrong,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0,
                height: 1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});

  final ImageRecordStatus status;

  @override
  Widget build(BuildContext context) {
    late final Color backgroundColor;
    late final Color foregroundColor;

    switch (status) {
      case ImageRecordStatus.pending:
      case ImageRecordStatus.loading:
        backgroundColor = Colors.white.withValues(alpha: 0.92);
        foregroundColor = AppThemeTokens.primaryStrong;
      case ImageRecordStatus.done:
        backgroundColor = const Color(0xFFE4F6EE).withValues(alpha: 0.94);
        foregroundColor = const Color(0xFF177245);
      case ImageRecordStatus.error:
        backgroundColor = AppThemeTokens.dangerSurface.withValues(alpha: 0.96);
        foregroundColor = AppThemeTokens.dangerText;
      case ImageRecordStatus.cancelled:
        backgroundColor = const Color(0xFFFFF0D8).withValues(alpha: 0.96);
        foregroundColor = const Color(0xFF935E00);
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
        boxShadow: const [
          BoxShadow(
            color: Color(0x22000000),
            blurRadius: 10,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: Text(
          status.label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: foregroundColor,
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
            height: 1,
          ),
        ),
      ),
    );
  }
}

class _LoadingThumb extends StatelessWidget {
  const _LoadingThumb();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [AppThemeTokens.surfaceSoft, AppThemeTokens.primarySoft],
        ),
      ),
      child: const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      ),
    );
  }
}

class _FallbackThumb extends StatelessWidget {
  const _FallbackThumb({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppThemeTokens.surfaceSoft,
      child: Center(child: Icon(icon, color: AppThemeTokens.primary)),
    );
  }
}
