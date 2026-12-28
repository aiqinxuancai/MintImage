---
name: mint-image-cli
description: >-
  使用 MintImage CLI（mint-image / mint-image.exe）通过命令行生成、编辑或抠图，支持文生图、图生图、AI 原生透明背景与一键主体抠图（--cutout）、透明 PNG 标注引导、批量并行、GIF 动画与 SVG 矢量图、Gemini Nano Banana 系列原生生图（--api-mode gemini）以及 Banana 3 栅格/SVG 双模式分层与 PSD 导出，以及列出、选择和添加 MintImage 已保存的 API 配置。当用户需要通过命令行或 MintImage CLI 调用 AI 生图/改图/抠图/分层、添加生图配置、临时切换模型或配置、批量出图、或解析其 JSON 输出与错误码时使用此 skill。
---

# MintImage CLI

使用 `mint-image`（Windows 为 `mint-image.exe`，macOS 为 `mint-image`）在无 GUI 模式下执行 AI 生图与改图。CLI 不启动 Flutter 界面、不写入应用历史数据库、生图时也不修改桌面端已保存配置（仅 `profiles add` 会写入新配置），所有任务完成后立即退出。

> 如果当前环境已接入 MintImage MCP 服务（可以看到 `list_profiles`、`generate_image`、`cutout_image` 工具），可直接调用这些工具；参数与本文 CLI 选项一一对应（如 `output_format` ↔ `--format`、`reference_images` ↔ `--image`、`markup_image` ↔ `--markup`，`cutout_image` 对应一键 `--cutout`），返回相同的 JSON 结果，并在单任务图片或合图 ≤ 3.75 MiB 时附带内联预览图。本 skill 介绍通过 shell 调用 CLI 的方式。

## 1. 定位或获取 CLI 入口

按以下优先级确定可执行命令（下文统一以 `mint-image` 代称）：

1. **随包 CLI（首选，与本 skill 版本一致）**：本 skill 随桌面发行包一起发布，与 `cli/` 同处解压根目录。以下路径**相对于本 `SKILL.md` 所在目录**（不是当前工作目录），请先解析为绝对路径并确认文件存在：

   | 平台 | 可执行文件相对路径 |
   | --- | --- |
   | Windows x64 | `../../cli/bin/mint-image.exe` |
   | macOS arm64 | `../../cli/bin/mint-image` |

   ```text
   <解压根目录>/
     mint_image.exe               # Windows 图形界面（macOS 为 .app），不是 CLI，不要用它执行命令
     cli/
       bin/mint-image.exe         # CLI 入口；macOS 为 bin/mint-image
       lib/                       # CLI 依赖的原生库，必须保留
     skills/
       mint-image-cli/SKILL.md    # 本文件
   ```

   如果本 skill 已被单独复制到其他目录（如 `~/.claude/skills/`），或位于源码仓库内，上述相对路径不存在，请继续按下面的顺序查找。
2. **系统 PATH**：检查是否已可直接运行 `mint-image`（PowerShell：`Get-Command mint-image`；macOS：`command -v mint-image`）。
3. **本地已解压的桌面发行包 / 默认安装目录**：
   - Windows：用户已解压目录或 `%LOCALAPPDATA%\MintImage\cli\bin\mint-image.exe`
   - macOS：用户已解压目录或 `~/.local/share/mint-image/cli/bin/mint-image`
   - **必须保留完整 `cli/` 目录结构**（依赖同级 `cli/lib/` 中的原生库，不要只单独复制可执行文件）。
4. **当前源码仓库内**：
   - 优先使用已构建产物：`build/cli/bundle/bin/mint-image.exe`（Windows）或 `build/cli/bundle/bin/mint-image`（macOS）。
   - 未构建时可在项目根目录直接运行 `dart run bin/mint_image.dart ...`，或执行 `dart run tool/build_cli.dart` 构建。
5. **本地未找到时，从 GitHub Releases 下载**：
   - 发布页：`https://github.com/aiqinxuancai/MintImage/releases`
   - CLI 随完整桌面压缩包一起分发（无独立单文件 exe），解压后使用包内的 `cli/bin/mint-image.exe`（Windows）或 `cli/bin/mint-image`（macOS），并保留 `cli/lib/`：
     - Windows x64：`https://github.com/aiqinxuancai/MintImage/releases/latest/download/MintImage-windows-x64.zip`
     - macOS Apple Silicon (arm64)：`https://github.com/aiqinxuancai/MintImage/releases/latest/download/MintImage-macos-arm64.zip`（其他 macOS 架构请从源码运行 `dart run tool/build_cli.dart`）

```powershell
# Windows PowerShell：下载最新 Release 并解压到 %LOCALAPPDATA%\MintImage
$dest = Join-Path $env:LOCALAPPDATA 'MintImage'
$zip  = Join-Path $env:TEMP 'MintImage-windows-x64.zip'
Invoke-WebRequest -Uri 'https://github.com/aiqinxuancai/MintImage/releases/latest/download/MintImage-windows-x64.zip' -OutFile $zip
Expand-Archive -Path $zip -DestinationPath $dest -Force
Remove-Item $zip -Force
& (Join-Path $dest 'cli\bin\mint-image.exe') --help
```

```bash
# macOS (Apple Silicon)：下载最新 Release 并解压到 ~/.local/share/mint-image
DEST="$HOME/.local/share/mint-image"
ZIP="/tmp/MintImage-macos-arm64.zip"
mkdir -p "$DEST"
curl -fL "https://github.com/aiqinxuancai/MintImage/releases/latest/download/MintImage-macos-arm64.zip" -o "$ZIP"
unzip -o "$ZIP" -d "$DEST"
rm -f "$ZIP"
chmod +x "$DEST/cli/bin/mint-image"
xattr -dr com.apple.quarantine "$DEST/cli" 2>/dev/null || true
"$DEST/cli/bin/mint-image" --help
```

- 下载并解压后运行 `--help` 验证退出码为 `0`；后续调用直接复用该目录，无需重复下载。
- 若当前环境无法联网或访问 GitHub 失败，请告知用户前往 `https://github.com/aiqinxuancai/MintImage/releases` 手动下载对应平台压缩包并解压后提供 `cli/bin/` 路径。

## 2. 标准执行流程

### 第一步：查看可用配置（可选，零费用、不联网）

CLI 默认自动读取当前系统用户在 MintImage 桌面端保存并选中的生图配置（继承 Base URL、API Key、模型、API 协议、流式开关、思考等级、安全标识、尺寸提示词开关与全局超时），无需重复传递密钥。

```bash
mint-image profiles
```

- 返回 JSON 中的 `profiles[]` 仅包含公开字段（`id`、`name`、`base_url`、`model`、`api_mode`、`stream`、`is_active`、`has_api_key`，以及 `gemini` 配置的 `gemini_thinking_level`），**绝不输出 API Key**。
- 检查目标配置的 `has_api_key` 为 `true`；若要切换非当前配置，使用 `--profile "<名称或ID>"`（存在同名配置时必须使用 `id`）。
- 用户要求新增配置时使用 `profiles add`（零费用、不联网、不校验密钥）：

  ```bash
  # 密钥从 stdin 或 MINT_IMAGE_API_KEY 传入；PowerShell 用 Get-Content key.txt | mint-image ...
  mint-image profiles add --name '我的中转' --api-mode images \
    --base-url https://example.com --model gpt-image-2 --api-key-stdin < key.txt
  ```

  - `--name` 不能与已有配置重名；默认不改变当前选中的配置，用户明确要求时才加 `--activate`。
  - 桌面端运行时会拒绝写入（`config_error`，退出码 `2`）。请让用户自行退出桌面端后重试，**不要强制结束进程**，否则可能中断正在进行的生图任务。
  - 完整参数见 [参数参考](./references/cli-options.md#profiles-add-参数)。
- 若未配置桌面端或需要完全隔离，使用 `--no-app-config` 并通过环境变量提供 `MINT_IMAGE_API_KEY`、`MINT_IMAGE_BASE_URL`、`MINT_IMAGE_MODEL`（尽量避免在命令行明文传递 `--api-key`）。
- 配置优先级：**命令行参数 > `MINT_IMAGE_*` 环境变量 > MintImage 已保存配置 > 默认值**。

### 第二步：执行生图 / 改图任务

#### 文生图（自动命名到目录）

```powershell
# PowerShell（在解压根目录运行）
.\cli\bin\mint-image.exe generate --prompt "薄荷绿背景上的一只猫" --output-dir .\images
```

```bash
# macOS / bash（在解压根目录运行）
./cli/bin/mint-image generate --prompt '薄荷绿背景上的一只猫' --output-dir ./images
```

#### 单张精确路径、尺寸与质量

```bash
mint-image generate \
  --prompt '水彩风格的山间小屋' \
  --size 1536x1024 \
  --quality high \
  --format png \
  --output ./house.png
```

- `--output` 仅用于 `--count 1`，不能与 `--output-dir` 同用，目标文件已存在时直接报错（不覆盖），且扩展名必须匹配 `--format`（`jpeg` 允许 `.jpg` 或 `.jpeg`）。

#### 批量并行

```bash
mint-image generate --prompt '极简风格图标' --count 4 --parallel 2 --output-dir ./images
```

- `--count N` 会提交 `N` 个独立请求（每次请求 `n=1`），最多同时运行 `min(parallel, count)` 个任务。
- `--output-dir` 默认为 `./mint-image-output`，文件名包含随机 UUID，多个 CLI 进程可安全共用同一目录。

#### 图生图（多参考图）

```bash
mint-image generate \
  --prompt '改成水彩画，保留原构图' \
  --image './reference one.png' \
  --image ./reference-two.png \
  --output ./edited.png
```

- 提供至少一个 `--image` 即自动调用图生图接口；可重复传递多个 `--image`（不按逗号分割，路径含空格或逗号时用引号包围）。

#### 长提示词 / 多行提示词

```bash
# 从 UTF-8 文件读取（自动去除 UTF-8 BOM）
mint-image generate --prompt-file ./prompt.txt --output-dir ./images

# 从 stdin 读取（传入后务必关闭 stdin）
cat prompt.txt | mint-image generate --prompt-file - --output-dir ./images
```

#### 临时切换模型或配置（仅本次生效）

```bash
# 沿用指定（或当前）配置的 Base URL、Key 与协议，仅替换本次模型
mint-image generate --profile '我的生图配置' -m gpt-image-2.6-sunburst --prompt '薄荷色的猫'
```

#### 透明背景与一键抠图

```bash
# AI 原生透明背景生成（支持 OpenAI Images / Responses / OpenRouter 与 Gemini；不适用 jpeg / gif）
mint-image generate --prompt '一只可爱的薄荷色卡通猫贴纸，主体居中' \
  --background transparent --format png \
  --output ./sticker.png

# 一键主体抠图（必须提供 --image；可省略 --prompt，默认透明背景与 --size auto）
mint-image generate --cutout --image ./product.jpg --output ./subject.png

# 结合提示词或透明 PNG 标注层圈选目标区域抠图（Images API 与 Gemini 均支持）
mint-image generate --cutout \
  --image ./photo.jpg --markup ./circle.png \
  --prompt '仅保留红圈中的陶瓷杯并保持干净边缘' \
  --output ./cup-cutout.png
```

#### Gemini Nano Banana 生图与 Banana 3 双模式分层

```bash
# Gemini 原生生图（默认模型 gemini-nano-banana-3，默认地址 https://generativelanguage.googleapis.com）
mint-image generate --api-mode gemini --model gemini-nano-banana-3 \
  --prompt '赛博朋克风格雨夜街头拉面摊，电影级光影' \
  --aspect-ratio 16:9 --image-size 2K --thinking-level medium \
  --output ./ramen.png

# Banana 3 栅格分层 + PSD 导出（输出 3–6 张独立全画幅 PNG 图层、合图与可编辑 PSD；必须用 --output-dir）
mint-image generate --api-mode gemini --model gemini-nano-banana-3 \
  --prompt '极简咖啡品牌海报，前景拿铁杯、中景飘浮咖啡豆、柔和背景' \
  --layer-mode raster --layer-count 4 --export-psd \
  --output-dir ./poster-layers

# Banana 3 矢量分层 SVG（imageConfig.task = SVG_LAYERING，支持文生图和图生图，自动关闭流式）
mint-image generate --api-mode gemini --model gemini-nano-banana-3 \
  --prompt '夏日音乐节海报，含大标题文字与渐变几何图形' \
  --layer-mode svg --output-dir ./svg-layers
```

#### GPT Image 2.6 高级输出（GIF / SVG / 标注引导）

```bash
# GIF 动画（Images API 文生图；宽高需为 16 的倍数或 auto）
mint-image generate --api-mode images --model gpt-image-2.6-flare \
  --prompt '一只招手的小猫，无缝循环' \
  --format gif --size auto --frame-count 9 --frame-duration-ms 200 \
  --output ./cat.gif

# SVG 矢量图（Images API 文生图；可选 --complexity / --svg-model / --svg-reasoning-effort）
mint-image generate --api-mode images --model gpt-image-2.6-sunburst \
  --prompt '薄荷叶标志，简洁矢量路径' \
  --format svg --complexity high \
  --output ./leaf.svg

# 透明 PNG 标注引导编辑（支持 Images API 与 Gemini 图生图；尺寸须与第一张参考图 EXIF 校正后一致）
mint-image generate --api-mode images \
  --prompt '将红圈区域改为薄荷绿陶瓷杯' \
  --image ./photo.jpg --markup ./markup.png \
  --output ./edited.png
```

### 第三步：解析结果与核验

除 `--help` 外，`stdout` 始终只输出**一份 UTF-8 JSON 文档**；`stderr` 对每个失败任务输出一行 JSON，整体错误同时写入 `stdout` 和 `stderr`。

#### 退出码处理

| 退出码 | 含义 | 处理建议 |
| --- | --- | --- |
| `0` | 全部任务成功（或显示帮助） | 解析 `stdout` 中的 `results[].files[]` |
| `1` | 运行失败（接口/网络/超时/下载/IO）或批量部分失败 | 读取 `results[]` 与 `stderr` 错误详情，已成功的图片已保留；**不要静默无限重试付费请求** |
| `2` | 参数错误、配置缺失/损坏/冲突、输入文件无效 | 请求尚未发出（未扣费）；按 `error.message` 修正参数后重跑 |

#### 必须执行的验证步骤

1. **核对 JSON 与文件路径**：解析 `stdout` JSON，检查 `ok`、`succeeded`、`failed` 及每个 `results[i].ok`；**始终使用 `results[i].files[]` 返回的绝对路径**，不要根据命名规则猜测文件路径。开启 `--layer-mode` 时，另读取 `results[i].layers[]`（含每层的 `index`、`name`、`kind`、`mime_type`、`path`）、`results[i].composite_file`（栅格分层的合成 PNG 或 SVG 分层的预览 PNG）及 `results[i].psd_file`（启用 `--export-psd` 时）。
2. **精确尺寸核验**：`--size` 仅表示请求目标尺寸，部分服务端（尤其是 Responses API 和 Gemini 按比例/档位返回时）可能返回不同分辨率且仍返回 `ok: true`。若用户要求精确像素宽高，**必须读取实际生成图片的像素尺寸核对后再回报**。
3. **透明通道 / 分层与 GIF 核验**：
   - 抠图或 `--background transparent` 任务，如需确认透明效果，应检查输出 PNG/WebP 是否包含有效透明像素（Alpha 通道）；分层任务核对 `layers[]` 数量及 `composite_file` / `psd_file` 是否落盘。
   - 部分中转服务可能忽略 `frame_count` / `frame_duration_ms` 并返回默认 9 帧 / 200 ms。若 GIF 任务对帧数或帧时长有严格要求，生成后应解码核对实际帧数与延迟。
4. **敏感信息保护**：CLI 会对错误输出中的密钥与 `Bearer` 令牌自动脱敏为 `[REDACTED]`；不要在回复或日志中暴露明文 API Key。

## 3. 关键约束速查（避免退出码 2）

- `--prompt` 与 `--prompt-file` 不能同时提供；**除 `--cutout` 外**必须提供其一，去空白后不能为空。
- `--no-app-config` 不能与 `--profile` 或 `--settings-file` 同时使用。
- `--size`、`--quality`、`--format` **不继承**桌面端上次生成选择，CLI 默认值固定为 `1024x1024`、`auto`、`png`；但启用 `--cutout`、或传入 `--aspect-ratio` / `--image-size` 且未显式指定 `--size` 时，尺寸自动为 `auto`；启用 `--layer-mode svg` 且未显式指定 `--format` 时，格式自动为 `svg`。
- `--background transparent` 禁止与 `--format jpeg` 或 `--format gif` 同时使用。
- `--cutout` 必须提供至少一张 `--image`，强制透明背景，仅允许 `png` 或 `webp`（在 `--api-mode gemini` 下使用单文件 `--output` 仅允许 `.png`），禁止与 `--background opaque` 或 `--layer-mode raster|svg` 组合。
- `--thinking-level`、`--aspect-ratio`、`--image-size`、`--layer-mode` 仅适用于 `--api-mode gemini`；`--aspect-ratio` / `--image-size` 不可与显式像素 `--size`（非 `auto`）同用。
- `--layer-mode raster|svg` 必须使用 `--output-dir`（禁与 `--output` 同用）；`--layer-count`（3–6）仅用于 `raster` 且必须为 `--format png`；`--export-psd` 必须同时指定 `--layer-mode raster|svg` 与 `--output-dir`。
- 已知官方 Gemini 模型会在发请求前校验能力（如分层 / `8K` / 自定义像素仅限 `gemini-nano-banana-3`，`512` 仅限 `gemini-3.1-flash-image`，`gemini-2.5-flash-image` 仅 `1K` 且不支持思考等级）；自定义中转模型别名跳过预检直接透传。
- `--format gif` 仅支持 Images API（`images` / `images_async`）文生图（禁 `--image`、`responses`、`gemini`）；OpenAI `--format svg` 仅支持 Images API 文生图；Gemini 的 SVG 须通过 `--api-mode gemini --layer-mode svg` 启用（支持文生图与图生图）。以上模式均会自动关闭本次流式。
- `--frame-count`（2–64）与 `--frame-duration-ms`（20–2000）仅适用于 `--format gif`。
- `--svg-reasoning-effort` 必须与 `--format svg` 和非空 `--svg-model` 同时使用（仅 OpenAI Images API，禁用于 `gemini`）。
- `--complexity` 仅适用于 Images API（禁用于 `responses` 与 `gemini`）；`--reasoning-effort` 仅适用于 `responses`；`--markup` 支持 Images API（`images` / `images_async`）与 `gemini` 图生图（含 `--cutout`），禁用于 `responses` 与 OpenRouter。
- 禁止将 `.svg` 文件作为 `--image` 参考图。
- OpenRouter（`openrouter.ai`）不支持 `gif`、`--markup`、`--svg-model`，且参考图最多 16 张。

## 4. 深入参考

需要完整参数表、JSON 输出结构、错误类型枚举、协议差异或本地源码构建/测试命令时，按需阅读：

- [完整参数、环境变量与 JSON 协议参考](./references/cli-options.md)
- [API 协议差异、校验规则与本地构建验证](./references/protocol-and-constraints.md)
