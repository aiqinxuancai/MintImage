import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import '../core/models/gemini_banana_models.dart';
import '../core/models/generation_request.dart';
import '../core/models/settings_model.dart';
import '../core/version/app_version.dart';
import 'cli_runner.dart';

/// Raw bytes above this limit are returned only as file paths. 3.75 MiB keeps
/// the Base64 payload within the common 5 MiB per-image limit of MCP hosts.
const maxInlineImageBytes = 3840 * 1024;

const _serverInstructions = '''MintImage 本地生图服务，复用 mint-image CLI 与桌面端已保存的生图配置。
- list_profiles 只读取本地配置，不联网、不消耗额度；generate_image 默认使用桌面端当前选中的配置。
- cutout_image 可直接从 image 路径抠图。generate_image 支持 Gemini Nano Banana 协议，Banana 3 可用 layer_mode 分层并通过 export_psd 导出 PSD。
- 分层任务请使用 output_dir，读取 results[].layers、composite_file 与 psd_file 获取图层和合图。
- 路径参数建议使用绝对路径；相对路径基于本服务进程的工作目录。结果 results[].files 为已保存图片的绝对路径，请以此为准。
- 单次生图通常需要数十秒到数分钟。失败时根据 error.type 与 error.message 处理，不要自动反复重试付费请求。
- 服务端可能返回与 size 不同的分辨率；有精确尺寸要求时读取图片核对实际宽高。''';

const mcpUsage = '''以 stdio 启动 MintImage 本地 MCP 服务（不启动 UI，客户端关闭 stdin 后退出）

用法:
  mint-image mcp

可用工具有 list_profiles、generate_image 和 cutout_image。支持 Gemini Nano Banana 生图、抠图与 Banana 3 分层导出。
环境变量: MINT_IMAGE_SETTINGS_FILE、MINT_IMAGE_BASE_URL、MINT_IMAGE_API_KEY、MINT_IMAGE_MODEL
  覆盖已保存配置；MINT_IMAGE_OUTPUT_DIR 设置未指定输出位置时的默认目录。
''';

McpServer createMintImageMcpServer({
  Map<String, String>? environment,
  Duration progressInterval = const Duration(seconds: 10),
}) {
  final env = Map<String, String>.unmodifiable(
    environment ?? Platform.environment,
  );
  final server = McpServer(
    Implementation(name: 'mint-image', version: AppVersion.current),
    options: const McpServerOptions(
      capabilities: ServerCapabilities(tools: ServerCapabilitiesTools()),
      instructions: _serverInstructions,
    ),
  );

  server.registerTool(
    'list_profiles',
    title: 'List image profiles',
    description:
        '列出 MintImage 桌面端已保存的生图配置（名称、ID、Base URL、模型、API 协议、是否为当前配置、是否已填写密钥），不返回 API 密钥，也不调用网络接口。',
    inputSchema: JsonSchema.object(
      properties: {
        'settings_file': JsonSchema.string(
          description: '可选的 MintImage 配置文件路径；默认自动查找桌面端配置。',
          minLength: 1,
        ),
      },
    ),
    annotations: const ToolAnnotations(
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    ),
    callback: (arguments, _) {
      final settingsFile = arguments['settings_file'];
      return _runCliTool([
        'profiles',
        if (settingsFile is String) '--settings-file=$settingsFile',
      ], env);
    },
  );

  final shared = <String, JsonSchema>{
    'prompt': JsonSchema.string(description: '生图或编辑说明，抠图时可省略。', minLength: 1),
    'profile': JsonSchema.string(
      description: '已保存配置的名称或 ID，可通过 list_profiles 查询；省略时使用当前配置。',
      minLength: 1,
    ),
    'settings_file': JsonSchema.string(
      description: '可选的 MintImage 配置文件路径。',
      minLength: 1,
    ),
    'model': JsonSchema.string(
      description: '仅本次调用使用的模型名，覆盖所选配置的模型。',
      minLength: 1,
    ),
    'api_mode': JsonSchema.string(
      description: 'API 协议；省略时继承配置。',
      enumValues: ImageGenerationApiMode.values
          .map((mode) => mode.storageValue)
          .toList(),
    ),
    'quality': JsonSchema.string(
      description: '图片质量，默认 auto。',
      enumValues: ['auto', 'low', 'medium', 'high', 'xhigh', 'max'],
    ),
    'markup_image': JsonSchema.string(
      description: '与第一张参考图同尺寸的透明 PNG 标注层，支持 Images 和 Gemini。',
      minLength: 1,
    ),
    'timeout_seconds': JsonSchema.integer(
      description: '每个任务的网络总超时秒数；默认继承 MintImage 设置或 600。',
      minimum: 1,
      maximum: 3600,
    ),
    'output_path': JsonSchema.string(
      description:
          '单张图片的目标文件路径，扩展名需与 output_format 一致；文件已存在时调用失败。不能与 output_dir 或 count > 1 同时使用。',
      minLength: 1,
    ),
    'output_dir': JsonSchema.string(
      description:
          '输出目录，自动生成唯一文件名。默认使用 MINT_IMAGE_OUTPUT_DIR 环境变量，未设置时为服务工作目录下的 mint-image-output。',
      minLength: 1,
    ),
    'stream': JsonSchema.boolean(description: '是否启用流式 API；默认继承配置。'),
    'include_image': JsonSchema.boolean(
      description: '是否在结果中附带图片内容，默认 true。只需要文件路径时设为 false 可减少响应体积。',
    ),
    'thinking_level': JsonSchema.string(
      description: 'Gemini 思考等级，省略时继承配置。',
      enumValues: GeminiThinkingLevel.values.map((e) => e.value).toList(),
    ),
  };
  const annotations = ToolAnnotations(
    readOnlyHint: false,
    destructiveHint: false,
    idempotentHint: false,
    openWorldHint: true,
  );

  Future<CallToolResult> generate(
    Map<String, dynamic> arguments,
    RequestHandlerExtra extra,
  ) async {
    final heartbeat = _startProgressHeartbeat(extra, progressInterval);
    try {
      return await _runCliTool(
        _generationArguments(arguments, env),
        env,
        includeImage: arguments['include_image'] != false,
      );
    } finally {
      heartbeat?.cancel();
    }
  }

  server.registerTool(
    'generate_image',
    title: 'Generate or edit an image',
    description:
        '生成、编辑或抠图，支持 Gemini Nano Banana 与 Banana 3 栅格或 SVG 分层。'
        '除 cutout 为 true 外必须提供 prompt。参考图请使用 reference_images。'
        '返回 CLI JSON 和绝对路径，单次任务可附带不超过 3.75 MiB 的图片或合图预览。',
    inputSchema: JsonSchema.object(
      properties: {
        ...shared,
        'background': JsonSchema.string(
          description: '背景模式，透明背景仅适用于支持透明通道的格式。',
          enumValues: ImageBackground.values.map((e) => e.apiValue).toList(),
        ),
        'cutout': JsonSchema.boolean(
          description: '一键抠图，需要 reference_images，可省略 prompt。',
        ),
        'layer_mode': JsonSchema.string(
          description:
              'Gemini Banana 3 分层，raster 输出 PNG 图层，svg 输出分层 SVG。请使用 output_dir。',
          enumValues: ImageLayerMode.values.map((e) => e.storageValue).toList(),
        ),
        'layer_count': JsonSchema.integer(
          description: '栅格分层的目标层数。',
          minimum: 3,
          maximum: 6,
        ),
        'aspect_ratio': JsonSchema.string(
          description: 'Gemini 宽高比，不能同时指定像素尺寸。',
          enumValues: GeminiAspectRatio.values.map((e) => e.apiValue).toList(),
        ),
        'image_size': JsonSchema.string(
          description: 'Gemini 分辨率档位，不能同时指定像素尺寸。',
          enumValues: GeminiImageSizeTier.values
              .map((e) => e.apiValue)
              .toList(),
        ),
        'export_psd': JsonSchema.boolean(
          description: '分层时额外导出 PSD，需要 output_dir 或 MINT_IMAGE_OUTPUT_DIR。',
        ),
        'reasoning_effort': JsonSchema.string(
          description: 'Responses API 的推理强度，仅适用于 responses 协议。',
          enumValues: [
            'none',
            'minimal',
            'low',
            'medium',
            'high',
            'xhigh',
            'max',
            'default',
          ],
        ),
        'size': JsonSchema.string(
          description: '目标像素尺寸“宽x高”或 auto，默认 1024x1024。',
          minLength: 1,
        ),
        'output_format': JsonSchema.string(
          description: '默认 png。GIF 需要 Images 文生图，Gemini 矢量分层自动使用 svg。',
          enumValues: ['png', 'jpeg', 'webp', 'gif', 'svg'],
        ),
        'complexity': JsonSchema.string(
          description: 'GPT Image 2.6 规划复杂度，仅 Images API。',
          enumValues: ['low', 'medium', 'high'],
        ),
        'frame_count': JsonSchema.integer(
          description: 'GIF 帧数，范围 2–64，默认 9；仅用于 gif。',
          minimum: 2,
          maximum: 64,
        ),
        'frame_duration_ms': JsonSchema.integer(
          description: 'GIF 每帧时长，范围 20–2000 毫秒，默认 200；仅用于 gif。',
          minimum: 20,
          maximum: 2000,
        ),
        'svg_model': JsonSchema.string(
          description: '可选的 Images API SVG 绘制模型 ID。',
          minLength: 1,
        ),
        'svg_reasoning_effort': JsonSchema.string(
          description: 'SVG 绘制模型推理强度，需同时指定 svg_model。',
          enumValues: [
            'none',
            'minimal',
            'low',
            'medium',
            'high',
            'xhigh',
            'max',
          ],
        ),
        'safety_identifier': JsonSchema.string(
          description: '可选匿名安全标识，最多 128 个字符；默认继承配置。',
          maxLength: 128,
        ),
        'reference_images': JsonSchema.array(
          description: '参考图片路径列表，提供后执行图生图。',
          items: JsonSchema.string(minLength: 1),
        ),
        'count': JsonSchema.integer(
          description: '独立请求数，默认 1。',
          minimum: 1,
          maximum: 20,
        ),
        'parallel': JsonSchema.integer(
          description: '最大并发请求数，默认 1。',
          minimum: 1,
          maximum: 10,
        ),
      },
    ),
    annotations: annotations,
    callback: generate,
  );

  server.registerTool(
    'cutout_image',
    title: 'Cut out subject to transparent PNG',
    description:
        '一键抠图，将图片中的主体提取到透明 RGBA PNG 背景中。可用 prompt 说明目标主体与边缘风格，用 markup_image 圈选目标区域。',
    inputSchema: JsonSchema.object(
      properties: {
        ...shared,
        'image': JsonSchema.string(description: '待抠图的本地图片路径。', minLength: 1),
      },
      required: const ['image'],
    ),
    annotations: annotations,
    callback: (arguments, extra) => generate({
      for (final key in shared.keys)
        if (arguments.containsKey(key)) key: arguments[key],
      'cutout': true,
      'reference_images': [arguments['image']],
    }, extra),
  );

  return server;
}

Future<void> runMintImageMcpServer({Map<String, String>? environment}) async {
  final server = createMintImageMcpServer(environment: environment);
  await server.connect(StdioServerTransport());
}

/// Maps tool arguments to CLI flags. `--name=value` keeps values that start
/// with `-` (prompts, paths) from being parsed as options.
List<String> _generationArguments(
  Map<String, dynamic> arguments,
  Map<String, String> environment,
) {
  final cliArguments = <String>[
    'generate',
    if (arguments['cutout'] == true) '--cutout',
    if (arguments['export_psd'] == true) '--export-psd',
  ];
  const optionNames = {
    'prompt': '--prompt',
    'profile': '--profile',
    'settings_file': '--settings-file',
    'model': '--model',
    'api_mode': '--api-mode',
    'thinking_level': '--thinking-level',
    'background': '--background',
    'layer_mode': '--layer-mode',
    'layer_count': '--layer-count',
    'aspect_ratio': '--aspect-ratio',
    'image_size': '--image-size',
    'reasoning_effort': '--reasoning-effort',
    'size': '--size',
    'quality': '--quality',
    'output_format': '--format',
    'complexity': '--complexity',
    'frame_count': '--frame-count',
    'frame_duration_ms': '--frame-duration-ms',
    'svg_model': '--svg-model',
    'svg_reasoning_effort': '--svg-reasoning-effort',
    'safety_identifier': '--safety-identifier',
    'markup_image': '--markup',
    'count': '--count',
    'parallel': '--parallel',
    'timeout_seconds': '--timeout',
    'output_path': '--output',
    'output_dir': '--output-dir',
  };
  for (final entry in optionNames.entries) {
    final value = arguments[entry.key];
    if (value != null) cliArguments.add('${entry.value}=$value');
  }
  final defaultOutputDir = environment['MINT_IMAGE_OUTPUT_DIR']?.trim();
  if (arguments['output_path'] == null &&
      arguments['output_dir'] == null &&
      defaultOutputDir != null &&
      defaultOutputDir.isNotEmpty) {
    cliArguments.add('--output-dir=$defaultOutputDir');
  }
  final images = arguments['reference_images'];
  if (images is List) {
    for (final image in images) {
      cliArguments.add('--image=$image');
    }
  }
  final stream = arguments['stream'];
  if (stream is bool) cliArguments.add(stream ? '--stream' : '--no-stream');
  return cliArguments;
}

/// Keeps clients that reset their request timeout on progress from giving up
/// on generations that take minutes. Only active when a token was supplied.
Timer? _startProgressHeartbeat(RequestHandlerExtra extra, Duration interval) {
  if (extra.meta?['progressToken'] == null) return null;
  final stopwatch = Stopwatch()..start();
  return Timer.periodic(interval, (timer) {
    final seconds = stopwatch.elapsed.inMilliseconds / 1000;
    extra
        .sendProgress(seconds, message: '正在生成图片，已等待 ${seconds.floor()} 秒')
        .catchError((_) => timer.cancel());
  });
}

Future<CallToolResult> _runCliTool(
  List<String> arguments,
  Map<String, String> environment, {
  bool includeImage = false,
}) async {
  final output = StringBuffer();
  final errorOutput = StringBuffer();
  final exitCode = await runMintImageCli(
    arguments,
    environment: environment,
    input: const Stream.empty(),
    output: output,
    errorOutput: errorOutput,
  );
  Object? decoded;
  try {
    decoded = jsonDecode(output.toString().trim());
  } on FormatException {
    decoded = null;
  }
  if (decoded is! Map<String, dynamic>) {
    final details = errorOutput.toString().trim();
    return CallToolResult(
      content: [
        TextContent(
          text: details.isEmpty
              ? 'MintImage CLI 返回了无效的 JSON 结果（退出码 $exitCode）。'
              : 'MintImage CLI 返回了无效的 JSON 结果（退出码 $exitCode）：$details',
        ),
      ],
      isError: true,
    );
  }

  final content = <Content>[TextContent(text: jsonEncode(decoded))];
  if (includeImage && exitCode == 0) {
    final image = await _inlineImage(decoded);
    if (image != null) content.add(image);
  }
  return CallToolResult(
    content: content,
    isError: exitCode != 0,
    structuredContent: decoded,
  );
}

/// Returns the image, a note explaining why it was not inlined, or null.
Future<Content?> _inlineImage(Map<String, dynamic> result) async {
  final tasks = result['results'];
  if (tasks is! List || tasks.length != 1) return null;
  final task = tasks.single;
  if (task is! Map) return null;
  final files = task['files'];
  final path =
      task['composite_file'] ??
      (files is List && files.length == 1 ? files.single : null);
  if (path is! String) return null;
  final mimeType = _imageMimeType(path);
  if (mimeType == null) return null;
  try {
    final file = File(path);
    final length = await file.length();
    if (length > maxInlineImageBytes) {
      final mebibytes = (length / (1024 * 1024)).toStringAsFixed(1);
      return TextContent(
        text: '图片大小 $mebibytes MiB，超过内联上限 3.75 MiB，未随结果返回；请读取结果中的文件路径。',
      );
    }
    return ImageContent(
      data: base64Encode(await file.readAsBytes()),
      mimeType: mimeType,
    );
  } on FileSystemException {
    // Keep the successful file-path result if the file was moved after save.
    return null;
  }
}

String? _imageMimeType(String path) =>
    switch (p.extension(path).toLowerCase()) {
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      _ => null,
    };
