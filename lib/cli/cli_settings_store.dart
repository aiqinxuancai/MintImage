import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/models/settings_model.dart';
import 'cli_error.dart';

/// Reads the desktop application's preferences without Flutter. [addProfile] is
/// the only operation that writes them.
class CliSettingsStore {
  CliSettingsStore({
    required this.environment,
    String? operatingSystem,
    Future<String> Function(File)? readPlist,
    Future<bool> Function(String path)? isDesktopUsing,
  }) : operatingSystem = operatingSystem ?? Platform.operatingSystem,
       _readPlist = readPlist ?? _convertPlistToJson,
       _isDesktopUsing = isDesktopUsing ?? _isRunningDesktopFile;

  final Map<String, String> environment;
  final String operatingSystem;
  final Future<String> Function(File) _readPlist;
  final Future<bool> Function(String path) _isDesktopUsing;

  static const _nativeKey = 'flutter.${SettingsModel.storageKey}';

  List<String> get preferencePaths {
    if (operatingSystem == 'windows') {
      final appData = environment['APPDATA'];
      final userProfile = environment['USERPROFILE'];
      final root = appData?.isNotEmpty == true
          ? appData
          : userProfile?.isNotEmpty == true
          ? p.join(userProfile!, 'AppData', 'Roaming')
          : null;
      return root == null
          ? []
          : [p.join(root, 'com.aiqin', 'MintImage', 'shared_preferences.json')];
    }
    if (operatingSystem == 'macos') {
      final home = environment['HOME'];
      if (home == null || home.isEmpty) return [];
      const bundleId = 'com.aiqin.mintImage';
      return [
        p.join(
          home,
          'Library',
          'Containers',
          bundleId,
          'Data',
          'Library',
          'Preferences',
          '$bundleId.plist',
        ),
        p.join(home, 'Library', 'Preferences', '$bundleId.plist'),
      ];
    }
    return [];
  }

  Future<CliSavedSettings?> load({String? settingsFile}) async =>
      (await _find(_explicitPath(settingsFile)))?.saved;

  /// Appends [profile] while keeping every other stored preference untouched.
  Future<CliSavedSettings> addProfile(
    ApiProfile profile, {
    bool activate = false,
    String? settingsFile,
  }) async {
    // Serializes read-modify-write cycles of concurrent CLI processes. Closing
    // the handle, or the process exiting, releases the lock.
    final lock = await File(
      p.join(Directory.systemTemp.path, 'mint-image-settings.lock'),
    ).open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.blockingExclusive);
      final document = await _find(_explicitPath(settingsFile));
      final file = document?.file ?? _newPreferencesFile();
      if (await _isDesktopUsing(file.path)) {
        throw const CliException(
          'config_error',
          'MintImage 桌面端正在运行，会用内存中的设置覆盖新配置。请先退出桌面端（包括日志窗口）再添加。',
        );
      }
      final saved = document?.saved;
      if (saved != null &&
          saved.profiles.any((item) => item.name.trim() == profile.name)) {
        throw CliException(
          'config_error',
          '已存在同名生图配置“${profile.name}”，请换用其他名称。',
        );
      }
      final existing = document?.settings;
      final settings = existing == null
          ? SettingsModel(
              profiles: [profile],
              activeProfileId: profile.id,
            ).toJson()
          : {
              ...existing,
              'profiles': [...existing['profiles'] as List, profile.toJson()],
              if (activate || saved?.activeProfileId == null)
                'activeProfileId': profile.id,
            };
      try {
        await _write(file, document, settings);
      } on FileSystemException catch (error) {
        throw CliException(
          'config_error',
          '无法写入 MintImage 配置文件 ${file.path}：${error.osError?.message ?? error.message}',
        );
      }
      // macOS flushes preferences to disk asynchronously.
      for (var attempt = 0; attempt < 20; attempt++) {
        final updated = (await _find(null, candidates: [file.path]))?.saved;
        if (updated != null &&
            updated.profiles.any((item) => item.id == profile.id)) {
          return updated;
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      throw CliException('config_error', '写入后未能读取到新配置，请检查：${file.path}');
    } finally {
      await lock.close();
    }
  }

  String? _explicitPath(String? settingsFile) {
    final path = settingsFile ?? environment['MINT_IMAGE_SETTINGS_FILE'];
    if (path != null && path.trim().isEmpty) {
      throw const CliException('config_error', '配置文件路径不能为空。');
    }
    return path;
  }

  File _newPreferencesFile() {
    final path = preferencePaths.firstOrNull;
    if (path == null) {
      throw const CliException(
        'config_error',
        '无法确定 MintImage 配置文件位置，请使用 --settings-file 指定已有的配置文件。',
      );
    }
    if (operatingSystem == 'macos') {
      // The system creates the sandbox container on the first launch.
      throw const CliException(
        'config_error',
        '未找到 MintImage 配置文件，请先启动并退出一次桌面端再添加。',
      );
    }
    return File(path).absolute;
  }

  Future<void> _write(
    File file,
    _SettingsDocument? document,
    Map<String, dynamic> settings,
  ) async {
    final key = document?.key ?? _nativeKey;
    final isRoot = document?.settings != null && document?.key == null;
    if (p.extension(file.path).toLowerCase() == '.plist') {
      if (isRoot) {
        throw CliException('config_error', '不支持写入此格式的 plist 文件：${file.path}');
      }
      return _writePlistString(
        file,
        key,
        jsonEncode(settings),
        document?.preferences.keys ?? const [],
      );
    }
    final isObject = document?.preferences[key] is Map;
    final content = isRoot
        ? settings
        : {
            ...?document?.preferences,
            key: isObject ? settings : jsonEncode(settings),
          };
    final target = await FileSystemEntity.isLink(file.path)
        ? File(await file.resolveSymbolicLinks())
        : file;
    await target.parent.create(recursive: true);
    // Replace atomically: a crash must not truncate the user's settings.
    final temporary = File('${target.path}.$pid.tmp');
    try {
      // Copying first keeps the original permissions on POSIX systems.
      if (await target.exists()) await target.copy(temporary.path);
      await temporary.writeAsString(jsonEncode(content), flush: true);
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  /// Returns the first document with MintImage settings, or else the first
  /// readable one without them.
  Future<_SettingsDocument?> _find(
    String? explicitPath, {
    List<String>? candidates,
  }) async {
    _SettingsDocument? withoutSettings;
    for (final path
        in candidates ??
            (explicitPath == null ? preferencePaths : [explicitPath])) {
      final file = File(path).absolute;
      try {
        final type = await FileSystemEntity.type(file.path);
        if (type == FileSystemEntityType.notFound && explicitPath == null) {
          continue;
        }
        final text = p.extension(file.path).toLowerCase() == '.plist'
            ? await _readPlist(file)
            : await file.readAsString(encoding: utf8);
        final preferences = jsonDecode(
          text.replaceFirst(RegExp(r'^\uFEFF'), ''),
        );
        if (preferences is! Map<String, dynamic>) {
          throw const FormatException();
        }
        final key = const [
          _nativeKey,
          SettingsModel.storageKey,
        ].where((key) => preferences[key] != null).firstOrNull;
        final raw = key != null
            ? preferences[key]
            : preferences.containsKey('profiles')
            ? preferences
            : null;
        if (raw == null && explicitPath == null) {
          withoutSettings ??= _SettingsDocument(
            file: file,
            preferences: preferences,
          );
          continue;
        }
        if (raw == null) {
          throw CliException(
            'config_error',
            '配置文件未包含 MintImage 生图设置：${file.path}',
          );
        }
        final decoded = raw is String ? jsonDecode(raw) : raw;
        if (decoded is! Map<String, dynamic> || decoded['profiles'] is! List) {
          throw const FormatException();
        }
        final profiles = <ApiProfile>[];
        for (final value in decoded['profiles'] as List) {
          if (value is! Map ||
              value['id'] is! String ||
              (value['id'] as String).isEmpty) {
            throw const FormatException();
          }
          profiles.add(ApiProfile.fromJson(Map<String, dynamic>.from(value)));
        }
        final activeId = decoded['activeProfileId'];
        final active = profiles.where((profile) => profile.id == activeId);
        final timeout = decoded['requestTimeoutSeconds'];
        return _SettingsDocument(
          file: file,
          preferences: preferences,
          key: key,
          settings: decoded,
          saved: CliSavedSettings(
            profiles: profiles,
            activeProfileId: active.isNotEmpty
                ? active.first.id
                : profiles.firstOrNull?.id,
            timeoutSeconds: timeout is int && timeout > 0
                ? timeout
                : SettingsModel.defaultRequestTimeoutSeconds,
            sourcePath: file.path,
          ),
        );
      } on CliException {
        rethrow;
      } on FileSystemException catch (error) {
        throw CliException(
          'config_error',
          '无法读取 MintImage 配置文件 ${file.path}：${error.osError?.message ?? error.message}',
        );
      } catch (_) {
        // A JSON/typing error may contain the original text, including keys.
        throw CliException('config_error', 'MintImage 配置文件格式无效：${file.path}');
      }
    }
    return withoutSettings;
  }
}

class _SettingsDocument {
  const _SettingsDocument({
    required this.file,
    required this.preferences,
    this.key,
    this.settings,
    this.saved,
  });

  final File file;
  final Map<String, dynamic> preferences;

  /// Null when [preferences] itself is a raw SettingsModel document, or when
  /// the file has no MintImage settings yet ([settings] is null as well).
  final String? key;
  final Map<String, dynamic>? settings;
  final CliSavedSettings? saved;
}

class CliSavedSettings {
  const CliSavedSettings({
    required this.profiles,
    required this.activeProfileId,
    required this.timeoutSeconds,
    required this.sourcePath,
  });

  final List<ApiProfile> profiles;
  final String? activeProfileId;
  final int timeoutSeconds;
  final String sourcePath;

  ApiProfile? selectProfile(String? selector) {
    if (selector == null) {
      return profiles
          .where((profile) => profile.id == activeProfileId)
          .firstOrNull;
    }
    final value = selector.trim();
    if (value.isEmpty) {
      throw const CliException('invalid_arguments', '--profile 配置名称或 ID 不能为空。');
    }
    final ids = profiles.where((profile) => profile.id == value).toList();
    final matches = ids.isNotEmpty
        ? ids
        : profiles.where((profile) => profile.name == value).toList();
    if (matches.isEmpty) {
      throw const CliException(
        'config_error',
        '未找到指定的生图配置，请运行 mint-image profiles 查看可用的名称和 ID。',
      );
    }
    if (matches.length != 1) {
      throw const CliException(
        'config_error',
        '存在多个同名生图配置，请运行 mint-image profiles 并使用配置 ID 选择。',
      );
    }
    return matches.single;
  }

  String _safe(String value) =>
      redactCliSecrets(value, profiles.map((profile) => profile.apiKey.trim()));

  Map<String, Object?> _publicProfile(ApiProfile profile) => {
    'id': _safe(profile.id),
    'name': _safe(profile.name),
    'base_url': _safe(profile.baseUrl),
    'model': _safe(profile.model),
    'api_mode': profile.apiMode.storageValue,
    if (profile.apiMode == ImageGenerationApiMode.gemini)
      'gemini_thinking_level': profile.geminiThinkingLevel.value,
    'stream': profile.useStreaming,
    'is_active': profile.id == activeProfileId,
    'has_api_key': profile.apiKey.trim().isNotEmpty,
  };

  Map<String, Object?> _publicHeader() => {
    'ok': true,
    'settings_file': _safe(sourcePath),
    'active_profile_id': activeProfileId == null
        ? null
        : _safe(activeProfileId!),
  };

  Map<String, Object?> publicJson() => {
    ..._publicHeader(),
    'request_timeout_seconds': timeoutSeconds,
    'profiles': [for (final profile in profiles) _publicProfile(profile)],
  };

  /// The result of adding a profile, without unrelated existing ones.
  Map<String, Object?> addedJson(String id) => {
    ..._publicHeader(),
    'profile': _publicProfile(
      profiles.firstWhere((profile) => profile.id == id),
    ),
  };
}

/// Whether the running desktop application holds [path] in memory. It rewrites
/// the whole file on every change, discarding edits made by other processes.
Future<bool> _isRunningDesktopFile(String path) async {
  final defaults = CliSettingsStore(
    environment: Platform.environment,
  ).preferencePaths;
  if (!defaults.any((item) => p.equals(item, path))) return false;
  try {
    if (Platform.isWindows) {
      final result = await Process.run(
        p.join(
          Platform.environment['SystemRoot'] ?? r'C:\Windows',
          'System32',
          'tasklist.exe',
        ),
        ['/FI', 'IMAGENAME eq mint_image.exe', '/FO', 'CSV', '/NH'],
        // The "no tasks" notice is localized; only the ASCII name matters.
        stdoutEncoding: latin1,
        stderrEncoding: latin1,
      );
      return (result.stdout as String).toLowerCase().contains('mint_image.exe');
    }
    final result = await Process.run('/usr/bin/pgrep', ['-x', 'MintImage']);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

String _plistKey(String key) => '<key>${_xmlEscape.convert(key)}</key>';
const _xmlEscape = HtmlEscape(HtmlEscapeMode(escapeLtGt: true));

/// Sets a top-level string of an XML property list, preserving other values.
String setPlistString(String xml, String key, String value) {
  final entry =
      '${_plistKey(key)}\n\t<string>${_xmlEscape.convert(value)}</string>';
  final current = RegExp(
    '${RegExp.escape(_plistKey(key))}\\s*<string>[^<]*</string>',
  ).firstMatch(xml);
  if (current != null) {
    return xml.replaceRange(current.start, current.end, entry);
  }
  final end = xml.lastIndexOf('</dict>');
  if (end >= 0) return xml.replaceRange(end, end, '\t$entry\n');
  final empty = RegExp(r'<dict\s*/>').firstMatch(xml);
  if (empty == null) {
    throw const CliException('config_error', '无法识别 macOS 配置格式，已取消写入。');
  }
  return xml.replaceRange(empty.start, empty.end, '<dict>\n\t$entry\n</dict>');
}

/// Goes through `defaults` because cfprefsd caches preferences and ignores
/// direct edits. The value contains API keys, so it is never put in arguments.
Future<void> _writePlistString(
  File file,
  String key,
  String value,
  Iterable<String> knownKeys,
) async {
  if (!Platform.isMacOS) {
    throw const CliException('config_error', '写入 .plist 配置文件需要在 macOS 上运行。');
  }
  final domain = p.withoutExtension(file.path);
  Future<String> defaults(String command, {String? input}) => _runPlistTool(
    '/usr/bin/defaults',
    [command, domain, '-'],
    file: file,
    action: '写入',
    input: input,
  );
  final xml = await defaults('export');
  // An unreadable domain exports as empty; importing it back would lose data.
  if (knownKeys.any((key) => !xml.contains(_plistKey(key)))) {
    throw CliException('config_error', '无法完整读取 macOS 配置，已取消写入：${file.path}');
  }
  await defaults('import', input: setPlistString(xml, key, value));
}

Future<String> _convertPlistToJson(File file) async {
  if (!Platform.isMacOS) {
    throw const CliException('config_error', '读取 .plist 配置文件需要在 macOS 上运行。');
  }
  return _runPlistTool(
    '/usr/bin/plutil',
    ['-convert', 'json', '-o', '-', '--', file.path],
    file: file,
    action: '读取',
  );
}

Future<String> _runPlistTool(
  String executable,
  List<String> arguments, {
  required File file,
  required String action,
  String? input,
}) async {
  final process = await Process.start(executable, arguments);
  final output = utf8.decoder.bind(process.stdout).join();
  // Never forward a native tool's output: malformed plists can contain secrets.
  final errors = process.stderr.drain<void>();
  if (input != null) {
    process.stdin.add(utf8.encode(input));
    await process.stdin.close();
  }
  final code = await process.exitCode.timeout(
    const Duration(seconds: 5),
    onTimeout: () {
      process.kill();
      throw CliException('config_error', '$action macOS MintImage 配置文件超时。');
    },
  );
  final text = await output;
  await errors;
  if (code != 0) {
    throw CliException(
      'config_error',
      '无法$action macOS 配置文件（退出码 $code）：${file.path}',
    );
  }
  return text;
}
