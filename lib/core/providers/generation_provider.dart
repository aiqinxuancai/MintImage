import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Ref;
import 'package:flutter_riverpod/legacy.dart';
import 'package:uuid/uuid.dart';

import '../api/openai_client.dart';
import '../models/gemini_banana_models.dart';
import '../models/generation_request.dart';
import '../models/generation_result.dart';
import '../models/image_layer.dart';
import '../models/image_record.dart';
import '../models/settings_model.dart';
import 'app_providers.dart';
import 'favorite_folders_provider.dart';
import 'image_list_provider.dart';
import 'settings_provider.dart';

const _uuid = Uuid();

final generationProvider =
    StateNotifierProvider<GenerationController, GenerationState>((ref) {
      return GenerationController(ref);
    });

class GenerationState {
  const GenerationState({
    this.activeRequestIds = const <String>{},
    this.requestStartedAts = const <String, DateTime>{},
  });

  final Set<String> activeRequestIds;
  final Map<String, DateTime> requestStartedAts;

  bool get isGenerating => activeRequestIds.isNotEmpty;

  GenerationState copyWith({
    Set<String>? activeRequestIds,
    Map<String, DateTime>? requestStartedAts,
  }) {
    return GenerationState(
      activeRequestIds: activeRequestIds ?? this.activeRequestIds,
      requestStartedAts: requestStartedAts ?? this.requestStartedAts,
    );
  }
}

class GenerationController extends StateNotifier<GenerationState> {
  GenerationController(this._ref) : super(const GenerationState());

  final Ref _ref;
  final _layerRevisions = <String, int>{};
  final _layerWrites = <String, Future<void>>{};
  final Map<String, CancelToken> _cancelTokens = {};
  final Set<String> _deletedRequestIds = <String>{};

  Future<void> submit(
    GenerationRequest request, {
    String? favoriteFolderId,
  }) async {
    final settings = _ref.read(settingsProvider);
    final profile = settings.profileById(request.apiProfileId);
    if (profile == null) {
      throw const ApiException('当前 API 配置不存在，请重新选择。');
    }

    final validation =
        request.validate(apiMode: profile.apiMode) ??
        (profile.apiMode == ImageGenerationApiMode.gemini
            ? validateGeminiModelCapabilities(
                request: request,
                model: profile.model,
                thinkingLevel: profile.geminiThinkingLevel,
              )
            : null);
    if (validation != null) throw ApiException(validation);
    final records = List.generate(
      request.count,
      (index) => ImageRecord.pending(
        id: _uuid.v4(),
        request: request,
        model: profile.model,
        createdAt: DateTime.now().add(Duration(milliseconds: index)),
        isFavorite: favoriteFolderId != null,
      ),
    );

    await _ref.read(imageListProvider.notifier).addPending(records);
    if (favoriteFolderId != null) {
      await _ref
          .read(favoriteFoldersProvider.notifier)
          .addRecordsToFolder(
            folderId: favoriteFolderId,
            recordIds: records.map((record) => record.id).toList(),
          );
    }
    await _ref.read(backgroundGenerationServiceProvider).startIfNeeded();
    state = state.copyWith(
      activeRequestIds: {
        ...state.activeRequestIds,
        ...records.map((record) => record.id),
      },
    );

    for (final record in records) {
      unawaited(
        _executeSingle(
          record: record,
          request: request,
          profile: profile,
          responseFormat: settings.responseFormat,
          timeoutSeconds: settings.requestTimeoutSeconds,
        ),
      );
    }
  }

  Future<void> retryRecord(ImageRecord record) async {
    await _submitFromRecord(record);
  }

  Future<void> regenerateRecord(ImageRecord record) async {
    await _submitFromRecord(record);
  }

  Future<void> _submitFromRecord(ImageRecord record) async {
    final settings = _ref.read(settingsProvider);
    final layerMode = ImageLayerMode.fromStorageValue(record.layerMode);
    final request = GenerationRequest(
      prompt: record.prompt,
      imagePaths: record.sourceAttachmentPaths,
      sizePreset: SizePreset.matchingDimensions(record.width, record.height),
      customWidth: record.width,
      customHeight: record.height,
      quality: ImageQuality.fromApiValue(record.quality),
      outputFormat: ImageOutputFormat.fromApiValue(record.outputFormat),
      background: layerMode == ImageLayerMode.raster
          ? ImageBackground.auto
          : ImageBackground.fromApiValue(record.background),
      layerMode: layerMode,
      layerCount: record.layerCount,
      frameCount: record.frameCount,
      frameDurationMs: record.frameDurationMs,
      svgOptions: record.svgOptions,
      markupPath: record.markupPath,
      complexity: ImageComplexity.fromApiValue(record.complexity),
      count: 1,
      apiProfileId: settings.activeProfileId,
    );
    if (request.layerMode == ImageLayerMode.none) return submit(request);
    bool compatible(ApiProfile profile) =>
        profile.apiMode == ImageGenerationApiMode.gemini &&
        profile.apiKey.trim().isNotEmpty &&
        validateGeminiModelCapabilities(
              request: request,
              model: profile.model,
              thinkingLevel: profile.geminiThinkingLevel,
            ) ==
            null;
    if (compatible(settings.activeProfile)) return submit(request);
    final original = settings.profileById(record.apiProfileId);
    final candidates = settings.profiles.where(compatible).toList();
    final profile = original != null && compatible(original)
        ? original
        : candidates.length == 1
        ? candidates.single
        : null;
    if (profile == null) {
      throw const ApiException(
        '请先在设置中选择已填写密钥且支持分层的 Gemini 配置（gemini-nano-banana-3）。',
      );
    }
    await submit(request.copyWith(apiProfileId: profile.id));
  }

  Future<void> updateRecordLayers(
    String recordId,
    List<ImageLayer> layers,
  ) async {
    final record = _recordById(recordId);
    if (record == null) return;
    final revision = (_layerRevisions[recordId] ?? 0) + 1;
    _layerRevisions[recordId] = revision;
    final snapshot = List<ImageLayer>.unmodifiable(layers);
    final storage = _ref.read(imageStorageServiceProvider);
    final list = _ref.read(imageListProvider.notifier);
    final composite = record.isRasterLayered
        ? await storage.writeRasterComposite(recordId, revision, snapshot)
        : null;
    // Encoding may finish out of order. Serialize only the database commits.
    final previous = _layerWrites[recordId];
    final done = Completer<void>();
    _layerWrites[recordId] = done.future;
    var committed = false;
    try {
      await previous;
      if (!mounted || _layerRevisions[recordId] != revision) return;
      final current = _recordById(recordId);
      if (current == null) return;
      await list.upsert(
        current.copyWith(layers: snapshot, resultImagePath: composite?.path),
      );
      committed = true;
      final old = current.resultImagePath;
      if (composite != null &&
          old != null &&
          old != composite.path &&
          ![
            ...current.layers,
            ...snapshot,
          ].any((layer) => layer.filePath == old) &&
          File(old).parent.path == composite.parent.path &&
          !_ref
              .read(imageListProvider)
              .any(
                (r) =>
                    r.resultImagePath == old ||
                    r.previewImagePath == old ||
                    r.markupPath == old ||
                    r.sourceAttachmentPaths.contains(old) ||
                    r.layers.any((layer) => layer.filePath == old),
              )) {
        await _removeComposite(File(old));
      }
    } finally {
      done.complete();
      if (_layerWrites[recordId] == done.future) _layerWrites.remove(recordId);
      if (!committed && composite != null) await _removeComposite(composite);
    }
  }

  Future<void> _removeComposite(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Storage cleanup can reclaim an old composite still open in a viewer.
    }
  }

  void cancel(String recordId) {
    final currentRecord = _recordById(recordId);
    if (currentRecord != null && currentRecord.isInProgress) {
      unawaited(
        _ref
            .read(imageListProvider.notifier)
            .upsert(currentRecord.markCancelled()),
      );
    }

    _cancelTokens[recordId]?.cancel();
  }

  void cancelAll() {
    for (final recordId in state.activeRequestIds) {
      cancel(recordId);
    }
  }

  Future<void> deleteRecord(String recordId) async {
    _deletedRequestIds.add(recordId);
    _cancelTokens[recordId]?.cancel();
    await _ref.read(imageListProvider.notifier).removeRecord(recordId);

    if (!_cancelTokens.containsKey(recordId)) {
      _deletedRequestIds.remove(recordId);
      await _removeActiveRequestId(recordId);
    }
  }

  Future<void> _executeSingle({
    required ImageRecord record,
    required GenerationRequest request,
    required ApiProfile profile,
    required String? responseFormat,
    required int timeoutSeconds,
  }) async {
    final imageListController = _ref.read(imageListProvider.notifier);
    final storage = _ref.read(imageStorageServiceProvider);
    final cancelToken = CancelToken();
    _cancelTokens[record.id] = cancelToken;

    if (_isRecordDeleted(record.id)) {
      cancelToken.cancel();
      return;
    }

    await imageListController.upsert(
      record.copyWith(
        status: ImageRecordStatus.loading,
        clearErrorMessage: true,
      ),
    );
    _markRequestStarted(record.id, DateTime.now());

    final stopwatch = Stopwatch()..start();

    try {
      final results = request.hasAttachments
          ? await _generateEditResult(
              request,
              profile,
              responseFormat: responseFormat,
              timeoutSeconds: timeoutSeconds,
              cancelToken: cancelToken,
            )
          : await _generateTextResult(
              request,
              profile,
              responseFormat: responseFormat,
              timeoutSeconds: timeoutSeconds,
              cancelToken: cancelToken,
            );

      final layered = request.layerMode != ImageLayerMode.none;
      if (results.isEmpty ||
          !results.first.hasImageData ||
          (layered && results.any((r) => !r.hasImageData))) {
        throw const ApiException('接口已返回成功，但没有可展示的图片数据。');
      }

      if (_isRecordCancelled(record.id) || _isRecordDeleted(record.id)) {
        return;
      }

      final result = results.first;
      final storedImage = layered
          ? await storage.storeLayeredResults(
              record.id,
              results,
              layerMode: request.layerMode,
            )
          : await storage.storeResult(
              record.id,
              result,
              fileExtension: request.outputFormat.fileExtension,
            );
      stopwatch.stop();

      if (_isRecordCancelled(record.id) || _isRecordDeleted(record.id)) {
        return;
      }

      final currentRecord = _recordById(record.id) ?? record;
      final updatedRecord = currentRecord.copyWith(
        status: ImageRecordStatus.done,
        resultImagePath: storedImage.localPath,
        resultImageUrl: storedImage.imageUrl,
        outputFormat: storedImage.outputFormat,
        background: request.background.apiValue,
        layerMode: storedImage.layerMode.storageValue,
        clearLayerCount: storedImage.layerMode != ImageLayerMode.raster,
        layerCount: request.layerCount,
        layers: storedImage.layers,
        previewImagePath: storedImage.previewImagePath,
        resultB64: layered ? null : result.b64Json,
        rawApiResponseValue: layered ? null : result.rawResponseValue,
        durationMs: stopwatch.elapsedMilliseconds,
        clearErrorMessage: true,
        usedSingleImageFallback: result.retriedWithSingleImage,
      );
      await imageListController.upsert(updatedRecord);
      if (!_isRecordDeleted(record.id)) {
        await _ref.read(notificationServiceProvider).showResult(updatedRecord);
      }
    } on ApiException catch (error) {
      stopwatch.stop();
      if (_isRecordCancelled(record.id) || _isRecordDeleted(record.id)) {
        return;
      }

      final currentRecord = _recordById(record.id) ?? record;
      final updatedRecord = currentRecord.copyWith(
        status: ImageRecordStatus.error,
        errorMessage: error.message,
        durationMs: stopwatch.elapsedMilliseconds,
        clearResultImagePath: true,
        clearResultImageUrl: true,
        clearResultB64: true,
        clearRawApiResponseValue: true,
        usedSingleImageFallback: false,
      );
      await imageListController.upsert(updatedRecord);
      if (!_isRecordDeleted(record.id)) {
        await _ref.read(notificationServiceProvider).showResult(updatedRecord);
      }
    } on DioException catch (error) {
      stopwatch.stop();
      final currentRecord = _recordById(record.id) ?? record;
      final updatedRecord = error.type == DioExceptionType.cancel
          ? currentRecord.markCancelled().copyWith(
              durationMs: stopwatch.elapsedMilliseconds,
            )
          : currentRecord.copyWith(
              status: ImageRecordStatus.error,
              errorMessage: OpenAiClient.extractErrorMessage(error),
              durationMs: stopwatch.elapsedMilliseconds,
              clearResultImagePath: true,
              clearResultImageUrl: true,
              clearResultB64: true,
              clearRawApiResponseValue: true,
              usedSingleImageFallback: false,
            );

      if (updatedRecord.status != ImageRecordStatus.cancelled &&
          (_isRecordCancelled(record.id) || _isRecordDeleted(record.id))) {
        return;
      }

      if (_isRecordDeleted(record.id)) {
        return;
      }

      await imageListController.upsert(updatedRecord);
      await _ref.read(notificationServiceProvider).showResult(updatedRecord);
    } catch (error) {
      stopwatch.stop();
      if (_isRecordCancelled(record.id) || _isRecordDeleted(record.id)) {
        return;
      }

      final currentRecord = _recordById(record.id) ?? record;
      final updatedRecord = currentRecord.copyWith(
        status: ImageRecordStatus.error,
        errorMessage: error.toString(),
        durationMs: stopwatch.elapsedMilliseconds,
        clearResultImagePath: true,
        clearResultImageUrl: true,
        clearResultB64: true,
        clearRawApiResponseValue: true,
        usedSingleImageFallback: false,
      );
      await imageListController.upsert(updatedRecord);
      if (!_isRecordDeleted(record.id)) {
        await _ref.read(notificationServiceProvider).showResult(updatedRecord);
      }
    } finally {
      _cancelTokens.remove(record.id);
      await _removeActiveRequestId(record.id);
      _deletedRequestIds.remove(record.id);
    }
  }

  Future<List<GenerationResult>> _generateTextResult(
    GenerationRequest request,
    ApiProfile profile, {
    required String? responseFormat,
    required int timeoutSeconds,
    required CancelToken cancelToken,
  }) async {
    final results = await _ref
        .read(imageGenerationApiProvider)
        .generate(
          request,
          profile,
          responseFormat: responseFormat,
          timeoutSeconds: timeoutSeconds,
          cancelToken: cancelToken,
        );
    return results;
  }

  Future<List<GenerationResult>> _generateEditResult(
    GenerationRequest request,
    ApiProfile profile, {
    required String? responseFormat,
    required int timeoutSeconds,
    required CancelToken cancelToken,
  }) async {
    final editApi = _ref.read(imageEditApiProvider);

    try {
      final results = await editApi.edit(
        request,
        profile,
        responseFormat: responseFormat,
        timeoutSeconds: timeoutSeconds,
        cancelToken: cancelToken,
      );
      return results;
    } on MissingImageDataException {
      // The server accepted the multi-image request and may have billed it;
      // retrying with one image would bill again for a different result.
      rethrow;
    } on ApiException catch (error) {
      if (request.imagePaths.length <= 1 ||
          profile.apiMode == ImageGenerationApiMode.gemini ||
          (error.statusCode != 400 && error.statusCode != 422)) {
        rethrow;
      }

      final fallbackResults = await editApi.edit(
        request.copyWith(imagePaths: [request.imagePaths.first]),
        profile,
        responseFormat: responseFormat,
        timeoutSeconds: timeoutSeconds,
        cancelToken: cancelToken,
      );
      return [
        for (final result in fallbackResults)
          result.copyWith(retriedWithSingleImage: true),
      ];
    }
  }

  ImageRecord? _recordById(String recordId) {
    for (final record in _ref.read(imageListProvider)) {
      if (record.id == recordId) {
        return record;
      }
    }

    return null;
  }

  bool _isRecordCancelled(String recordId) {
    return _recordById(recordId)?.status == ImageRecordStatus.cancelled;
  }

  bool _isRecordDeleted(String recordId) {
    return _deletedRequestIds.contains(recordId);
  }

  Future<void> _removeActiveRequestId(String recordId) async {
    _clearRequestStarted(recordId);
    state = state.copyWith(
      activeRequestIds: {
        for (final item in state.activeRequestIds)
          if (item != recordId) item,
      },
    );

    if (state.activeRequestIds.isEmpty) {
      await _ref.read(backgroundGenerationServiceProvider).stop();
    }
  }

  void _markRequestStarted(String recordId, DateTime startedAt) {
    state = state.copyWith(
      requestStartedAts: {...state.requestStartedAts, recordId: startedAt},
    );
  }

  void _clearRequestStarted(String recordId) {
    if (!state.requestStartedAts.containsKey(recordId)) {
      return;
    }

    state = state.copyWith(
      requestStartedAts: {
        for (final entry in state.requestStartedAts.entries)
          if (entry.key != recordId) entry.key: entry.value,
      },
    );
  }
}
