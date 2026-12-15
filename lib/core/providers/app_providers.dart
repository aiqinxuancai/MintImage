import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/image_edit_api.dart';
import '../api/image_generation_api.dart';
import '../api/model_list_api.dart';
import '../api/prompt_optimization_api.dart';
import '../database/app_database.dart';
import '../database/favorite_folder_dao.dart';
import '../database/image_record_dao.dart';
import '../models/image_record.dart';
import '../models/settings_model.dart';
import '../services/attachment_picker_service.dart';
import '../services/background_generation_service.dart';
import '../services/backup_service.dart';
import '../services/image_save_service.dart';
import '../services/image_storage_service.dart';
import '../services/layer_compositor_service.dart';
import '../services/layer_export_service.dart';
import '../services/notification_service.dart';
import '../services/psd_export_service.dart';
import '../services/request_log_service.dart';
import '../services/storage_cleanup_service.dart';
import '../services/svg_layer_service.dart';
import '../services/webdav_backup_service.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('sharedPreferencesProvider not overridden'),
);

final appDatabaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError('appDatabaseProvider not overridden'),
);

final requestLogServiceProvider = Provider<RequestLogService>(
  (ref) => throw UnimplementedError('requestLogServiceProvider not overridden'),
);

final imageRecordDaoProvider = Provider<ImageRecordDao>(
  (ref) => ImageRecordDao(ref.watch(appDatabaseProvider)),
);

final favoriteFolderDaoProvider = Provider<FavoriteFolderDao>(
  (ref) => FavoriteFolderDao(ref.watch(appDatabaseProvider)),
);

final imageGenerationApiProvider = Provider<ImageGenerationApi>(
  (ref) => ImageGenerationApi(
    requestLogService: ref.watch(requestLogServiceProvider),
  ),
);

final imageEditApiProvider = Provider<ImageEditApi>(
  (ref) =>
      ImageEditApi(requestLogService: ref.watch(requestLogServiceProvider)),
);

final promptOptimizationApiProvider = Provider<PromptOptimizationApi>(
  (ref) => PromptOptimizationApi(
    requestLogService: ref.watch(requestLogServiceProvider),
  ),
);

final modelListApiProvider = Provider<ModelListApi>(
  (ref) =>
      ModelListApi(requestLogService: ref.watch(requestLogServiceProvider)),
);

final layerCompositorServiceProvider = Provider(
  (ref) => const LayerCompositorService(),
);
final svgLayerServiceProvider = Provider((ref) => const SvgLayerService());
final psdExportServiceProvider = Provider((ref) => const PsdExportService());
final layerExportServiceProvider = Provider(
  (ref) => LayerExportService(
    compositor: ref.watch(layerCompositorServiceProvider),
    psd: ref.watch(psdExportServiceProvider),
    svg: ref.watch(svgLayerServiceProvider),
    renderSvg: ref.watch(imageSaveServiceProvider).renderSvgPng,
  ),
);

final imageStorageServiceProvider = Provider<ImageStorageService>(
  (ref) => ImageStorageService(
    compositor: ref.watch(layerCompositorServiceProvider),
  ),
);

final imageSaveServiceProvider = Provider<ImageSaveService>(
  (ref) => const ImageSaveService(),
);

final notificationServiceProvider = Provider<NotificationService>(
  (ref) => notificationService,
);

final backgroundGenerationServiceProvider =
    Provider<BackgroundGenerationService>((ref) => backgroundGenerationService);

final attachmentPickerServiceProvider = Provider<AttachmentPickerService>(
  (ref) => AttachmentPickerService(),
);

final backupServiceProvider = Provider<BackupService>(
  (ref) => BackupService(
    database: ref.watch(appDatabaseProvider),
    imageRecordDao: ref.watch(imageRecordDaoProvider),
    favoriteFolderDao: ref.watch(favoriteFolderDaoProvider),
    requestLogService: ref.watch(requestLogServiceProvider),
  ),
);

final storageCleanupServiceProvider = Provider<StorageCleanupService>(
  (ref) =>
      StorageCleanupService(imageRecordDao: ref.watch(imageRecordDaoProvider)),
);

final webDavBackupServiceProvider = Provider<WebDavBackupService>(
  (ref) => WebDavBackupService(),
);

final initialSettingsModelProvider = Provider<SettingsModel>(
  (ref) => SettingsModel.initial(),
);

final initialImageRecordsProvider = Provider<List<ImageRecord>>(
  (ref) => const [],
);

final initialFavoriteFolderSnapshotProvider = Provider<FavoriteFolderSnapshot>(
  (ref) => const FavoriteFolderSnapshot(folders: [], memberships: []),
);
