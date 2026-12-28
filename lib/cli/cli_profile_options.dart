import 'dart:convert';

import 'package:args/args.dart';
import 'package:uuid/uuid.dart';

import '../core/models/settings_model.dart';
import 'cli_error.dart';
import 'cli_options.dart';

ArgParser createProfileAddParser() => createProfileListParser()
  ..addOption('name', abbr: 'n', help: '配置名称（必填），不能与已有配置重名。')
  ..addOption(
    'api-mode',
    allowed: ImageGenerationApiMode.values.map((mode) => mode.storageValue),
    defaultsTo: ImageGenerationApiMode.images.storageValue,
    help: 'API 协议。',
  )
  ..addOption(
    'base-url',
    help: 'API 地址（可包含 /v1），默认使用协议的官方地址。环境变量 MINT_IMAGE_BASE_URL。',
  )
  ..addOption(
    'model',
    abbr: 'm',
    help: '模型名，默认使用协议的默认模型。环境变量 MINT_IMAGE_MODEL。',
  )
  ..addOption(
    'api-key',
    help: 'API 密钥；会留在命令历史中，建议改用 --api-key-stdin 或环境变量 MINT_IMAGE_API_KEY。',
  )
  ..addFlag('api-key-stdin', negatable: false, help: '从标准输入读取 API 密钥。')
  ..addFlag('stream', negatable: false, help: '启用流式请求，不适用于 images_async。')
  ..addOption(
    'reasoning-effort',
    allowed: ResponsesReasoningEffort.values.map((e) => e.value),
    help: 'Responses 模型思考等级。',
  )
  ..addFlag(
    'size-in-prompt',
    negatable: false,
    help: '将尺寸和宽高比加入提示词，仅适用于 responses。',
  )
  ..addOption(
    'thinking-level',
    allowed: GeminiThinkingLevel.values.map((level) => level.value),
    help: 'Gemini 思考等级。',
  )
  ..addOption('safety-identifier', help: '可选匿名安全标识，最多 128 字符。')
  ..addFlag('activate', negatable: false, help: '添加后设为当前配置；默认保持原有选择。');

String cliProfileAddUsage(ArgParser parser) =>
    '''添加一个生图配置并保存到 MintImage（桌面端与 CLI 共用）

用法:
  mint-image profiles add --name "配置名称" [选项]
  mint-image profiles add -n "我的中转" --base-url https://example.com -m gpt-image-2 --activate
  mint-image profiles add -n "Banana 3" --api-mode gemini --api-key-stdin < key.txt

${parser.usage}

API 密钥必填，优先级: --api-key 或 --api-key-stdin > MINT_IMAGE_API_KEY。
本命令不联网，不校验密钥是否有效。添加前请先退出 MintImage 桌面端，否则会拒绝写入。
''';

/// Builds the profile to save. Nothing is inherited from existing profiles.
Future<ApiProfile> profileFromArguments(
  ArgResults args,
  Map<String, String> environment,
  Stream<List<int>> input,
) async {
  Never invalid(String message) =>
      throw CliException('invalid_arguments', message);

  final name = (args['name'] as String? ?? '').trim();
  if (name.isEmpty) invalid('请使用 --name 指定配置名称。');

  final mode = ImageGenerationApiMode.fromStorageValue(args['api-mode']);
  final model =
      (args['model'] as String? ??
              environment['MINT_IMAGE_MODEL'] ??
              mode.defaultModel)
          .trim();
  if (model.isEmpty) invalid('模型名不能为空。');
  final baseUrl =
      (args['base-url'] as String? ??
              environment['MINT_IMAGE_BASE_URL'] ??
              mode.defaultBaseUrl)
          .trim();
  final baseError = validateApiBaseUrl(baseUrl);
  if (baseError != null) invalid(baseError);

  final safetyIdentifier = (args['safety-identifier'] as String? ?? '').trim();
  if (safetyIdentifier.length > 128) invalid('安全标识最多 128 个字符。');
  final keyFromInput = args['api-key-stdin'] as bool;
  if (keyFromInput && args.wasParsed('api-key')) {
    invalid('--api-key 和 --api-key-stdin 不能同时使用。');
  }

  // Loading a profile may migrate its protocol, so report and validate what the
  // desktop application will actually see.
  final profile = ApiProfile.fromJson(
    ApiProfile(
      id: const Uuid().v4(),
      name: name,
      baseUrl: baseUrl,
      apiKey: '',
      model: model,
      apiMode: mode,
      useStreaming: args['stream'] as bool,
      includeSizeInPrompt: args['size-in-prompt'] as bool,
      reasoningEffort: ResponsesReasoningEffort.parse(args['reasoning-effort']),
      geminiThinkingLevel: GeminiThinkingLevel.parse(args['thinking-level']),
      safetyIdentifier: safetyIdentifier,
    ).toJson(),
  );
  if (profile.apiMode != ImageGenerationApiMode.responses &&
      (args.wasParsed('reasoning-effort') || profile.includeSizeInPrompt)) {
    invalid('--reasoning-effort 和 --size-in-prompt 仅适用于 Responses API。');
  }
  if (profile.apiMode != ImageGenerationApiMode.gemini &&
      args.wasParsed('thinking-level')) {
    invalid('--thinking-level 仅适用于 Gemini API。');
  }
  if (profile.apiMode == ImageGenerationApiMode.imagesAsync &&
      profile.useStreaming) {
    invalid('images_async 会自动查询任务结果，不支持 --stream。');
  }

  final String key;
  if (keyFromInput) {
    try {
      key = (await utf8.decoder.bind(input).join())
          .replaceFirst(RegExp(r'^\uFEFF'), '')
          .trim();
    } on FormatException {
      // The original exception carries the undecodable input.
      invalid('标准输入中的 API Key 必须是有效的 UTF-8 文本。');
    }
  } else {
    key =
        (args['api-key'] as String? ?? environment['MINT_IMAGE_API_KEY'] ?? '')
            .trim();
  }
  if (key.isEmpty) {
    invalid(
      '缺少 API Key，请使用 --api-key-stdin、MINT_IMAGE_API_KEY 或 --api-key 提供。',
    );
  }
  if (key.contains(RegExp(r'[\r\n]'))) invalid('API Key 不能包含换行。');
  return profile.copyWith(apiKey: key);
}
