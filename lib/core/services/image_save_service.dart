import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/openai_client.dart';

class ImageSaveService {
  const ImageSaveService();

  Future<String?> saveImage({
    required String suggestedFileName,
    String? localPath,
    String? imageUrl,
  }) async {
    final sourceFile = await _resolveSourceFile(
      suggestedFileName: suggestedFileName,
      localPath: localPath,
      imageUrl: imageUrl,
    );

    if (sourceFile == null) {
      throw const ApiException('没有可保存的图片文件。');
    }

    if (_usesDialogSaveOnMobile()) {
      return FlutterFileDialog.saveFile(
        params: SaveFileDialogParams(
          sourceFilePath: sourceFile.path,
          mimeTypesFilter: const [
            'image/png',
            'image/jpeg',
            'image/webp',
            'image/gif',
            'image/svg+xml',
          ],
          localOnly: true,
        ),
      );
    }

    final bytes = await sourceFile.readAsBytes();
    return FilePicker.saveFile(
      dialogTitle: '保存图片',
      fileName: suggestedFileName,
      type: FileType.custom,
      allowedExtensions: [p.extension(suggestedFileName).replaceFirst('.', '')],
      bytes: bytes,
      lockParentWindow: true,
    );
  }

  /// Only the Flutter app has a vector renderer. Keep the encoders usable
  /// from the standalone Dart CLI by injecting this callback at the app edge.
  Future<Uint8List> renderSvgPng(String source) async {
    final info = await vg.loadPicture(SvgStringLoader(source), null);
    try {
      final width = info.size.width.ceil();
      final height = info.size.height.ceil();
      if (width <= 0 || height <= 0 || width * height > 8192 * 8192) {
        throw const FormatException('SVG 画布尺寸超出可导出范围。');
      }
      final image = await info.picture.toImage(width, height);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw const FormatException('无法导出 SVG 预览。');
        return Uint8List.sublistView(data);
      } finally {
        image.dispose();
      }
    } finally {
      info.picture.dispose();
    }
  }

  Future<String?> saveBytes({
    required Uint8List bytes,
    required String suggestedFileName,
    String? mimeType,
  }) async {
    final extension = p
        .extension(suggestedFileName)
        .replaceFirst('.', '')
        .toLowerCase();
    if (_usesDialogSaveOnMobile()) {
      final type =
          mimeType ??
          switch (extension) {
            'png' => 'image/png',
            'svg' => 'image/svg+xml',
            'psd' => 'image/vnd.adobe.photoshop',
            'zip' => 'application/zip',
            _ => 'application/octet-stream',
          };
      return FlutterFileDialog.saveFile(
        params: SaveFileDialogParams(
          data: bytes,
          fileName: suggestedFileName,
          mimeTypesFilter: [type],
          localOnly: true,
        ),
      );
    }
    return FilePicker.saveFile(
      dialogTitle: '保存文件',
      fileName: suggestedFileName,
      type: FileType.custom,
      allowedExtensions: [extension],
      bytes: bytes,
      lockParentWindow: true,
    );
  }

  Future<File?> _resolveSourceFile({
    required String suggestedFileName,
    String? localPath,
    String? imageUrl,
  }) async {
    if (localPath != null && await File(localPath).exists()) {
      return File(localPath);
    }

    if (imageUrl == null || imageUrl.isEmpty) {
      return null;
    }

    final client = HttpClient();
    final request = await client.getUrl(Uri.parse(imageUrl));
    final response = await request.close();

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException('下载图片失败，状态码 ${response.statusCode}。');
    }

    final bytes = await consolidateHttpClientResponseBytes(response);
    final tempDirectory = await getTemporaryDirectory();
    final file = File(p.join(tempDirectory.path, suggestedFileName));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  bool _usesDialogSaveOnMobile() {
    return !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  }
}
