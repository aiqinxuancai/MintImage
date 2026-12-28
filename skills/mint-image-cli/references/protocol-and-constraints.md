# API 协议差异、校验规则与本地构建验证

## 1. 五种 API 协议路径行为

| 模式 / 服务商 | 触发条件 | 文生图 / 图生图端点 | 关键行为 |
| --- | --- | --- | --- |
| `images` | `--api-mode images`（或配置继承） | `POST /v1/images/generations`（JSON）<br>`POST /v1/images/edits`（multipart，`image[]`） | 支持同步返回、流式 SSE 与 `background` 透明背景；若服务端响应包含 `task_id` 会自动转入 `/v1/tasks/{task_id}` 轮询 |
| `images_async` | `--api-mode images_async`（如 RightAPI `https://api.site`） | `POST /v1/images/generations`（JSON，`async: true`）<br>`POST /v1/images/edits`（JSON，`async: true`，参考图转 data URL） | 强制非流式，支持 `background`，通过 `/v1/tasks/{task_id}` 轮询结果 |
| `responses` | `--api-mode responses` | `POST /v1/responses`（JSON，使用 `image_generation` tool） | 支持 `--reasoning-effort` 与 `background`；继承桌面端 `includeSizeInPrompt` 开关（开启且 `--size` 非 `auto` 时向提示词追加像素尺寸与宽高比，但实际输出像素仍由服务端决定） |
| OpenRouter Images | 非 `responses`/`gemini` 且 `base_url` 主机为 `openrouter.ai` | 统一 `POST /api/v1/images`（JSON，图生图用 `input_references`） | 支持 `background`，自动将 `--safety-identifier` 映射至 `user`、`--complexity` 映射至 `provider.options.openai.complexity`；**发请求前拒绝 `gif`、`--markup`、`--svg-model` 及超过 16 张参考图** |
| `gemini`（Gemini Nano Banana） | `--api-mode gemini`（或配置继承） | `POST {baseUrl}[/v1beta]/models/{model}:generateContent`<br>流式：`:streamGenerateContent?alt=sse`（保留中转子路径与显式 `/v1` 或 `/v1beta`） | 使用 `x-goog-api-key` 鉴权（不发送 `Authorization: Bearer`）；设置 `responseModalities: ["TEXT", "IMAGE"]`、按需发送 `thinkingConfig.thinkingLevel` 与 `imageConfig`（`aspectRatio`/`imageSize`/`background`/`task: "SVG_LAYERING"`）；不发送 `outputMimeType`/`temperature`/`topP`/`topK`；自动过滤 `thought: true` 思考草图并在 SSE error 时中止 |

> 提示：从旧配置迁移的 `rightapi.ai` 地址会自动识别为 `images_async`。

### Gemini Nano Banana 已知模型能力前置校验

对以下已知官方模型家族，CLI 会在发起付费请求前做能力预检（不匹配时退出码 `2`）；**自定义中转模型别名会跳过预检并原样透传**。

| 模型家族 | 分辨率档位 / 尺寸 | 宽高比 | 思考等级 | 分层（`--layer-mode`） |
| --- | --- | --- | --- | --- |
| `gemini-nano-banana-3` | `1K`、`2K`、`4K`、`8K`、自定义像素 `WxH` | 常规 + 扩展（`1:4`/`4:1`/`1:8`/`8:1`） | `default`、`minimal`、`medium`、`high` | 支持（`raster` 与 `svg`） |
| `gemini-nano-banana-2.1` | `1K`、`2K`、`4K` | 常规 + 扩展 | `default`、`minimal`、`medium`、`high` | 不支持 |
| `gemini-3.1-flash-image`（Nano Banana 2） | `512`、`1K`、`2K`、`4K` | 常规 + 扩展 | `default`、`minimal`、`high`（**不支持 `medium`**） | 不支持 |
| `gemini-3.1-flash-lite-image` | 仅 `1K` | 仅常规比例 | `default`、`minimal`、`medium`、`high` | 不支持 |
| `gemini-3-pro-image` | `1K`、`2K`、`4K` | 仅常规比例 | `default`、`minimal`、`medium`、`high` | 不支持 |
| `gemini-2.5-flash-image`（Nano Banana 1） | 仅 `1K` | 仅常规比例 | 仅 `default`（不支持显式思考等级） | 不支持 |

## 2. 透明背景、抠图、分层与 GIF / SVG / Markup 本地前置校验

CLI 在发起付费 API 请求前复用与桌面端一致的校验逻辑：

- **透明背景与一键抠图（`--background` / `--cutout`）**
  - `--background transparent` 不支持 `jpeg` 和 `gif`；OpenAI/OpenRouter 请求发送 `background: "transparent"`，Gemini 请求发送 `imageConfig.background: "TRANSPARENT"`。
  - `--cutout` 必须提供至少一张 `--image`，可省略 `--prompt`/`--prompt-file`，强制启用透明背景，未显式传 `--size` 时自动设为 `auto`，仅允许 `png` / `webp`（在 `gemini` 下配合单文件 `--output` 仅允许 `.png`），禁止与 `--background opaque` 或 `--layer-mode raster|svg` 同时使用。
  - 可配合 `--prompt` 补充保留主体说明，或配合 `--markup` 圈选目标区域。
- **Gemini Banana 3 双模式分层与 PSD 导出（`--layer-mode` / `--layer-count` / `--export-psd`）**
  - 仅适用于 `--api-mode gemini`（已知模型中限 `gemini-nano-banana-3`），必须使用 `--output-dir`（不可与 `--output` 同用）。
  - **栅格分层（`--layer-mode raster`）**：仅支持 `--format png`，自动保持 `background=auto`（保证底图层为完整补绘实底，前景图层带透明通道）；`--layer-count` 可选 `3–6`；CLI 自动写入各层 PNG 并在本地合成为 `composite_file`。
  - **矢量分层（`--layer-mode svg`）**：默认 `--format svg`、自动关闭本次流式，支持文生图与图生图；请求设置 `imageConfig.task = "SVG_LAYERING"`，若响应不含 SVG 文档则报 `invalid_response`；若响应同时返回预览 PNG 则记入 `composite_file`。
  - **PSD 导出（`--export-psd`）**：必须同时指定 `--layer-mode raster|svg` 与 `--output-dir`；采用纯 Dart 编码 8-bit RGBA PSD（PackBits RLE 压缩、白底合成预览图 + 直通 RGBA 图层 + `8BIM/luni` UTF-16BE 图层名）。在 CLI 下对纯矢量且无预览图/内嵌位图 `<image>` 的 SVG 开启 `--export-psd` 会返回 `invalid_response`（已保存的 `.svg` 仍保留）。
- **GIF（`--format gif`）**
  - 仅支持 Images API 文生图（禁止 `--image`、`--api-mode responses` 与 `--api-mode gemini`）。
  - 自动关闭本次请求的流式模式（不改动已保存配置）。
  - `--frame-count` 范围 `2–64`（默认 `9`）；`--frame-duration-ms` 范围 `20–2000`（默认 `200`，服务端按 10 ms 取整）。
  - 若指定像素 `--size`，宽和高都必须是 **16 的正整数倍**；否则请使用 `--size auto`。
  - 原始动画字节原样落盘，不重编码；如使用中转服务，生成后建议解码确认实际帧数与帧延迟。
- **SVG（OpenAI Images API `--format svg`）**
  - 仅支持 Images API 文生图（禁止 `--image` 与 `--api-mode responses`），自动关闭本次流式；Gemini 协议请使用 `--layer-mode svg`。
  - `--count` 每次网络请求固定 `n: 1`，批量生成 SVG 不会违反单请求数量限制。
  - 仅在传入 `--svg-model` 时发送 `svg` 对象；`--svg-reasoning-effort` 不可脱离 `--svg-model` 单独使用（二者均禁用于 `gemini`）。
  - 原样保存 SVG XML；不可将 `.svg` 作为 `--image` 参考图传入图生图。
- **标注引导编辑（`--markup <file.png>`）**
  - 支持 Images API（`images` / `images_async`）与 `gemini` 图生图（含 `--cutout`），必须同时提供至少一个 `--image`，不支持 `responses` 与 OpenRouter。
  - 文件必须以 `.png` 结尾、大小不超过 **50 MB**、像素总数不超过 **16,777,216**（第一张参考图同样不得超过 16,777,216 像素）。
  - 必须是有效 PNG 且**至少包含一个透明像素**（`alpha < 1`）。
  - 像素宽高必须与**第一张参考图经 EXIF 方向校正后的尺寸完全一致**。
  - 传输方式：`images` 通过 multipart 字段 `markup` 上传；`images_async` 以 `markup.image_url` data URL 提交；`gemini` 将干净原图与本地叠绘后的标注视觉引导图作为两张 `inlineData` 传入并附带防描边复现引导提示。

## 3. 安全与并发保证

- **密钥脱敏**：命令行 `--api-key`、`MINT_IMAGE_API_KEY`、配置文件中所有 profile 的 `apiKey`（含 OpenAI 与 Gemini Key）以及任意 `Bearer <token>` 文本在错误输出和 `profiles` 输出中都会被替换为 `[REDACTED]`。
- **不向图片 CDN 泄露凭据**：服务端返回图片 URL 时，CLI 使用独立下载客户端抓取，不附带 API `Authorization` 或 `x-goog-api-key` 请求头。
- **防覆盖与并发安全**：
  - 使用 `--output` 时采用原子独占创建（`exclusive: true`），不会覆盖已有文件，多进程争用同一路径时仅一个成功。
  - 使用 `--output-dir` 时每次运行生成独立 UUID 前缀，多进程可安全并行写入同一目录。
  - 写盘前先探测目录可写性，目录不可写时在发起付费请求前失败并返回 `io_error`。
- **配置写入**：只有 `profiles add` 会写入桌面端配置文件，且仅追加新配置（加 `--activate` 时同时切换当前 profile）；其他命令只读。CLI 从不修改历史记录数据库。

## 4. 在源码仓库中构建与测试 CLI

在项目根目录执行：

```bash
# 安装依赖
flutter pub get

# 直接以 Dart 运行 CLI（免构建调试）
dart run bin/mint_image.dart --help

# 编译当前平台可执行包到 build/cli/bundle/
dart run tool/build_cli.dart
```

运行本地模拟测试（不消耗 API 额度）：

```bash
flutter test test/cli/cli_runner_test.dart test/cli/cli_settings_store_test.dart test/cli/cli_mcp_server_test.dart
```

验证编译后的真实二进制进程（stdin/stdout/stderr、并行与退出码）：

```powershell
# Windows PowerShell
$env:MINT_IMAGE_CLI_BINARY = (Resolve-Path build/cli/bundle/bin/mint-image.exe).Path
flutter test test/cli
```

```bash
# macOS
MINT_IMAGE_CLI_BINARY="$PWD/build/cli/bundle/bin/mint-image" flutter test test/cli
```
