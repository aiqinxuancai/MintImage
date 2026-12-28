# MintImage CLI 与 MCP 服务

MintImage 完整桌面包附带的命令行功能，适合 Agent、脚本和自动化工具调用。支持 Windows x64 和 macOS arm64；也可以在其他 macOS 架构上从源码构建。`generate`、`profiles` 命令不会启动 Flutter UI、应用历史数据库、桌面通知或后台服务，任务完成后即退出。

同一个程序也可以通过 `mint-image mcp` 作为本地 MCP（Model Context Protocol）服务运行，供 Claude Code、Codex、Claude Desktop、Cursor 等客户端直接调用生图工具，详见 [本地 MCP 服务](#本地-mcp-服务)。

## 获取与运行

下载完整桌面包 `MintImage-windows-x64.zip` 或 `MintImage-macos-arm64.zip`，保留解压后的文件结构。CLI 位于包内的 `cli/` 目录，供 Agent 使用的 skill 位于同级的 `skills/` 目录：

```text
cli/
  bin/mint-image.exe    # Windows；macOS 对应 bin/mint-image
  bin/README.md        # 快速使用说明（命令示例以 bin 目录为当前目录）
  lib/                 # 构建工具生成的原生依赖
  README.md            # 本文档
skills/
  mint-image-cli/      # Agent skill（SKILL.md 与 references/）
```

`SKILL.md` 中标注了随包 CLI 相对于 skill 目录的路径：`../../cli/bin/mint-image.exe`（Windows）或 `../../cli/bin/mint-image`（macOS）。请保持 `skills/` 与 `cli/` 同级；如果只把 skill 复制到其他位置，相对路径会失效，此时可将 `cli/bin` 加入 PATH。

不单独发布 CLI 包，也不提供自动释放缓存的单文件封装。图形界面和命令行均随完整应用包分发。Agent 直接调用 `cli/bin` 中的控制台入口；将该目录加入 PATH 后可使用 `mint-image` 命令。下文示例默认从 `cli/` 目录运行。运行发布包无需安装 Dart 或 Flutter。

从源码开发或构建（在项目根目录）：

```bash
flutter pub get
dart run bin/mint_image.dart --help
dart run tool/build_cli.dart
```

内部构建产物为 `build/cli/bundle/bin/mint-image.exe`（Windows）或 `build/cli/bundle/bin/mint-image`（macOS）。发布流程将整个 `build/cli/bundle/` 复制到完整桌面包的 `cli/` 目录，并将仓库的 `skills/` 复制到同级目录。在目标操作系统和 CPU 架构上构建，默认使用当前架构。

## 文生图与并行

默认直接读取当前系统用户在 MintImage 中保存的生图配置，不需要重复填写密钥、Base URL 或模型名。不传 `--profile` 时使用桌面端当前选中的配置；API 协议、流式开关和全局请求超时也会继承。每次调用重新读取已保存设置，不要求桌面端正在运行。生图时 CLI 只读配置，不改写桌面端的选择、历史或其他设置；只有 [`profiles add`](#添加配置) 会写入新配置。

PowerShell：

```powershell
.\bin\mint-image.exe generate --prompt "薄荷绿背景上的一只猫" --count 4 --parallel 2 --output-dir .\images
$LASTEXITCODE
```

macOS：

```bash
./bin/mint-image generate --prompt '薄荷绿背景上的一只猫' --count 4 --parallel 2 --output-dir ./images
echo $?
```

`--count 4 --parallel 2` 会提交 4 个独立请求，最多同时运行 2 个任务。分层模式下，每个请求可生成多个文件。某个任务失败后，其他任务继续执行。任务的超时从该任务开始执行时计算，包括生成、异步轮询和图片下载所用的网络时间。可以同时启动多个 CLI 进程，使用各自的提示词和参数。

`--output-dir` 默认 `./mint-image-output`，自动生成包含随机运行 ID 的文件名，支持多个进程共用目录。自动文件名的扩展名按实际返回的 PNG/JPEG/WebP/GIF/SVG 格式决定。

GPT Image 2.6 支持 `--format gif` 和 `--format svg`，会自动关闭单次请求的流式返回。GIF 可传 `--frame-count 9 --frame-duration-ms 200`；GPT Image 的这两种格式均需要 Images API 文生图。Gemini 生成 SVG 请使用 `--layer-mode svg`。`--complexity low|medium|high` 设置规划复杂度，`--quality xhigh|max` 选择新增质量档位。支持范围和动画像素预算见 [GPT Image 2.6 调查](GPT_IMAGE_2_6.md)。

单张图也可通过 `--output ./cat.png` 指定文件路径。它只支持 `--count 1`，不能同时使用 `--output-dir`。文件已存在时会报错，多个进程争用同一路径时也不会覆盖已有内容。指定路径的扩展名必须匹配 `--format`，服务端实际返回其他格式时会报告错误。

## 选择与列出 MintImage 配置

列出已保存的生图配置，不输出 API Key，也不调用网络接口：

```bash
./bin/mint-image profiles
```

输出一份 JSON，包含配置来源、当前选中 ID 和公开配置字段：

```json
{
  "ok": true,
  "settings_file": "/absolute/path/to/preferences.plist",
  "active_profile_id": "profile-id",
  "request_timeout_seconds": 600,
  "profiles": [
    {
      "id": "profile-id",
      "name": "我的生图配置",
      "base_url": "https://api.tryaigc.cn",
      "model": "gpt-image-2",
      "api_mode": "images",
      "stream": false,
      "is_active": true,
      "has_api_key": true
    }
  ]
}
```

`has_api_key` 仅表示是否已填写密钥。Gemini 配置还会显示 `gemini_thinking_level`，可用 `--thinking-level` 临时覆盖。没有保存配置时，命令成功返回空 `profiles` 数组和提示信息。不会输出提示词优化配置、WebDAV 密码或其他非生图设置。

### 添加配置

`profiles add` 把新的生图配置保存到 MintImage，桌面端和 CLI 共用。命令不联网，不校验密钥是否有效。

```powershell
# PowerShell：从文件读取密钥，避免留在命令历史中
Get-Content .\key.txt | .\bin\mint-image.exe profiles add --name "我的中转" --base-url https://example.com --model gpt-image-2 --api-key-stdin
```

```bash
# macOS：添加 Gemini 配置，并设为当前配置
./bin/mint-image profiles add --name 'Banana 3' --api-mode gemini --thinking-level high --activate --api-key-stdin < key.txt
```

| 参数 | 说明 |
| --- | --- |
| `--name`、`-n` | 必填，不能与已有配置重名 |
| `--api-mode` | `images`（默认）、`images_async`、`responses` 或 `gemini` |
| `--base-url`、`--model`（`-m`） | 默认使用所选协议的官方地址和默认模型；也读取 `MINT_IMAGE_BASE_URL`、`MINT_IMAGE_MODEL` |
| `--api-key-stdin`、`--api-key` | 二选一；都未提供时使用 `MINT_IMAGE_API_KEY`。密钥必填，`--api-key` 会留在命令历史中 |
| `--stream` | 启用流式请求，不适用于 `images_async` |
| `--reasoning-effort`、`--size-in-prompt` | 思考等级、将尺寸加入提示词，仅适用于 `responses` |
| `--thinking-level` | 思考等级，仅适用于 `gemini` |
| `--safety-identifier` | 可选匿名安全标识，最多 128 字符 |
| `--activate` | 设为当前配置；默认保持桌面端原有选择，没有任何配置时自动选中 |
| `--settings-file` | 写入指定的已有配置文件 |

成功时返回新配置的公开字段，不输出密钥：

```json
{
  "ok": true,
  "settings_file": "/absolute/path/to/preferences.plist",
  "active_profile_id": "profile-id",
  "profile": {
    "id": "new-profile-id",
    "name": "我的中转",
    "base_url": "https://example.com",
    "model": "gpt-image-2",
    "api_mode": "images",
    "stream": false,
    "is_active": false,
    "has_api_key": true
  }
}
```

- **添加前请退出桌面端**（包括日志窗口）。桌面端会用内存中的设置覆盖配置文件，因此运行期间命令会拒绝写入，返回 `config_error` 和退出码 `2`。
- Windows 上可以在首次启动桌面端之前添加配置；macOS 需要先启动并退出一次桌面端，由系统创建应用数据目录。
- 其他配置和设置保持不变。多个进程可以同时添加配置。

### 选择配置

按名称选择配置（名称包含空格时加引号）：

```bash
./bin/mint-image generate --profile '我的生图配置' --prompt '水彩风格的山间小屋'
```

也可传列表中的 ID：`--profile profile-id`。配置名称按完整名称精确匹配；存在同名配置时要求使用 ID，不会任意选择。指定配置不存在、文件不可读或格式损坏时返回 `config_error` 和退出码 `2`。

自动读取的位置：

| 系统 | 偏好文件 |
| --- | --- |
| Windows | `%APPDATA%\com.aiqin\MintImage\shared_preferences.json` |
| macOS | `~/Library/Containers/com.aiqin.mintImage/Data/Library/Preferences/com.aiqin.mintImage.plist`；兼容 `~/Library/Preferences/com.aiqin.mintImage.plist` |

特殊安装位置可以用 `--settings-file 路径` 或环境变量 `MINT_IMAGE_SETTINGS_FILE` 指定。支持 Windows 偏好 JSON、macOS 偏好 plist 或 `SettingsModel` 原始 JSON。该选项可用于 `generate`、`profiles` 和 `profiles add`。

仍支持完全独立的连接参数，并可覆盖配置中的部分字段。优先级为：**命令行参数 > 对应环境变量 > MintImage 保存的配置 > 默认值**。例如，`--model other-model --no-stream` 只覆盖本次调用使用的模型和流式开关。

临时切换模型时使用 `--model`（简写 `-m`）：Base URL、API Key、API 协议等仍沿用所选配置，仅本次调用有效，不会改写已保存的配置：

```bash
./bin/mint-image generate --profile '我的生图配置' -m other-model --prompt '薄荷色的猫'
```

需要完全忽略桌面端配置时使用 `--no-app-config`：

```bash
export MINT_IMAGE_API_KEY='你的密钥'
export MINT_IMAGE_BASE_URL='https://api.tryaigc.cn'
./bin/mint-image generate --no-app-config --model gpt-image-2 --prompt '薄荷色的猫'
```

`--no-app-config` 不能与 `--profile` 或 `--settings-file` 同时使用。图片尺寸、质量、输出格式继续使用 CLI 参数及默认值，不继承桌面端上一次生成的参数。

## 图生图与长提示词

提供 `--image` 会自动调用图生图接口；重复参数可传多张参考图。路径中含空格或逗号时用引号包围。

```bash
./bin/mint-image generate --prompt '改成水彩画，保留原构图' --image './reference one.png' --image ./reference-two.png --output ./edited.png
```

从 UTF-8 文件读取多行提示词（支持 BOM）：

```bash
./bin/mint-image generate --prompt-file ./prompt.txt --output-dir ./images
```

`--prompt-file -` 从标准输入读取 UTF-8 文本，直到 EOF。Agent 通过管道传入后应关闭 stdin。

```bash
cat prompt.txt | ./bin/mint-image generate --prompt-file -
```

## 透明背景、抠图与 Gemini 分层

使用 `--background transparent` 请求透明背景。已有图片可用 `--cutout` 直接提取主体，默认使用 PNG、透明背景和自动尺寸。需要保留特定对象时，可补充提示词，或用 `--markup` 传入与第一张参考图方向校正后尺寸相同、包含透明像素的 PNG 标注层。

```bash
./bin/mint-image generate --cutout --image ./product.png --output ./subject.png
./bin/mint-image generate --profile 'Banana 3' --cutout --image ./shelf.png --markup ./circle.png -p '只保留左侧玻璃瓶'
```

以下示例使用已保存的 Gemini 配置 `Banana 3`。若只设置了 `MINT_IMAGE_API_KEY`，可用 `--no-app-config --api-mode gemini` 代替 `--profile 'Banana 3'`。单独切换协议会保留已有配置中的地址、密钥和模型，请确认三者匹配。

```bash
./bin/mint-image generate --profile 'Banana 3' -p '透明背景的薄荷叶' --background transparent --aspect-ratio 4:3 --image-size 2K --thinking-level medium
./bin/mint-image generate --profile 'Banana 3' -p '分离背景、花瓶、花束和标题' --image ./poster.png --size auto --layer-mode raster --layer-count 4 --export-psd --output-dir ./layers
./bin/mint-image generate --profile 'Banana 3' -p '将海报转换为文字可编辑的 SVG' --image ./poster.png --layer-mode svg --output-dir ./vector
```

- `--cutout` 至少需要一个 `--image`，可省略提示词。它与不透明背景、分层、JPEG、GIF 和 SVG 互斥。显式 `--size` 可覆盖自动尺寸。
- 分层模式拒绝 `--output`。栅格模式只接受 PNG，背景固定为自动，保留不透明底图和透明前景。矢量模式自动选择 SVG 和非流式请求，支持文生图和图生图。
- 两种分层模式均可用 `--export-psd`，须指定 `--output-dir`。命令行导出 SVG 的 PSD 需要 PNG 预览或可解码的内嵌位图。纯矢量文档缺少这些资源时，任务返回 `invalid_response`，已保存的 SVG 仍可从 `files` 获取。
- Gemini 不发送 `outputMimeType`，单图指定 `--output` 时请使用 `.png`，使用 `--output-dir` 则按返回内容识别格式。模型、比例档位、图层编辑和 ZIP 导出见 [Gemini Nano Banana 指南](GEMINI_BANANA.md)。

## 配置参数

配置优先级为命令行、对应环境变量、MintImage 已保存配置、默认值。

| 参数 | 环境变量 | 默认值 / 说明 |
| --- | --- | --- |
| `--profile` | — | 已保存配置的名称或 ID；默认使用当前配置 |
| `--settings-file` | `MINT_IMAGE_SETTINGS_FILE` | 默认自动查找桌面端配置；也适用于 `profiles` 命令 |
| `--no-app-config` | — | 禁止自动读取已保存配置 |
| `--base-url` | `MINT_IMAGE_BASE_URL` | Gemini 默认 `https://generativelanguage.googleapis.com`，其他协议默认 `https://api.openai.com`。Images 可带 `/v1`，Responses 请填追加 `/v1/responses` 前的地址 |
| `--api-key` | `MINT_IMAGE_API_KEY` | 继承配置；可通过参数或环境变量覆盖 |
| `--model` / `-m` | `MINT_IMAGE_MODEL` | 继承配置；无配置时使用应用现有的协议默认模型。仅替换本次请求的模型，不改变 Base URL 和 Key |
| `--api-mode` | — | 继承配置，未配置时 `images`，可选 `images_async`（异步任务）、`responses`、`gemini` |
| `--prompt` / `-p` | — | 提示词，与 `--prompt-file` 二选一，抠图可省略 |
| `--prompt-file` | — | UTF-8 文件，`-` 表示 stdin |
| `--image` | — | 参考图路径，可重复 |
| `--markup` | — | 透明 PNG 标注层，适用于支持标注的 Images 接口和 Gemini |
| `--thinking-level` | — | Gemini 专用，继承配置。可选 `default`（模型默认）、`minimal`、`medium`、`high` |
| `--background` | — | `auto`（默认）、`opaque`、`transparent`。透明背景不支持 JPEG 和 GIF |
| `--cutout` | — | 从参考图抠图，默认透明 PNG，也可显式指定 `--format webp` |
| `--layer-mode` | — | 默认 `none`。Gemini 支持 `raster`（PNG 图层）和 `svg`（分层 SVG） |
| `--layer-count` | — | 仅 `raster`，目标层数为 3–6 的整数，省略时由模型决定 |
| `--aspect-ratio` | — | Gemini 宽高比，如 `1:1`、`16:9`。与显式像素尺寸互斥 |
| `--image-size` | — | Gemini 档位 `512`、`1K`、`2K`、`4K`、`8K`。可与宽高比或 `--size auto` 搭配，与显式像素尺寸互斥 |
| `--export-psd` | — | 为分层任务额外保存 PSD，需要 `--output-dir` |
| `--reasoning-effort` | — | Responses 思考等级；省略时继承配置，`default` 使用模型默认值 |
| `--size` | — | `1024x1024`，也支持其他正整数 `宽x高` 或 `auto` |
| `--quality` | — | `auto`，可选 `low`、`medium`、`high`、`xhigh`、`max`，取决于模型 |
| `--format` | — | `png`，可选 `jpeg`、`webp`、`gif`、`svg` |
| `--complexity` | — | 不传则使用服务端默认；可选 `low`、`medium`、`high`，仅 Images API |
| `--frame-count` | — | GIF 帧数 2–64，默认 9 |
| `--frame-duration-ms` | — | GIF 每帧 20–2000 毫秒，默认 200 |
| `--count` | — | `1`，独立请求数，正整数 |
| `--parallel` | — | `1`，并发任务数，正整数；实际不超过 count |
| `--timeout` | — | 继承 MintImage 全局设置；无配置时 `600` 秒 |
| `--output` / `-o` | — | 单张图的目标文件，拒绝覆盖 |
| `--output-dir` | — | `./mint-image-output`，自动创建目录 |
| `--stream` / `--no-stream` | — | 继承配置；无配置时默认关闭 |
| `--help` / `-h` | — | 参数帮助 |

具体模型、像素尺寸、质量和格式的支持范围由 API 服务商决定。RightAPI 使用 `https://api.site` 和 `--api-mode images_async`，复用桌面端的异步提交与任务轮询。异步模式按协议工作，适用于任何支持 `async: true`、`task_id` 和 `/v1/tasks/{task_id}` 的地址；普通 `images` 模式收到任务号时也会自动轮询。TryAIGC 使用 `https://api.tryaigc.cn`，`gpt-image-2` 默认按非流式 Images 协议提交。Responses 模式可用 `--api-mode responses --model 你的模型` 指定服务商支持的模型。

## Agent 输出协议与错误

`--size` 指定请求的目标像素尺寸。部分 Responses 服务会自行决定输出分辨率。例如，实测请求 `1024x1024` 并在提示词中要求正方形时，服务端返回了 `1254x1254`。桌面端 Responses 配置中的「将尺寸和宽高比加入提示词」默认关闭，CLI 会继承该开关。开启后，文生图和图生图都会将具体尺寸及宽高比追加到提示词；选择 `--size auto` 时使用原提示词。该功能可引导构图比例，实际像素仍由服务端决定。

任务要求精确尺寸时，Agent 应逐一读取 `results[].files[]` 中的图片并核对宽高，再报告是否满足要求。`ok: true` 表示任务成功，实际尺寸与请求值存在偏差时也可返回成功。

除 `--help` 外，`stdout` 只输出一份 UTF-8 JSON 文档。`profiles` 返回配置列表，`profiles add` 返回新配置，`generate` 返回任务结果。任务按编号排列；`index` 从 1 开始。`files` 是已完整保存的图片绝对路径。不要依赖文件名格式来推断任务编号，使用返回的 JSON 字段。

全部成功示例：

```json
{
  "ok": true,
  "requested": 2,
  "succeeded": 2,
  "failed": 0,
  "results": [
    {"index": 1, "ok": true, "files": ["/absolute/images/mint-id-1-1.png"], "elapsed_ms": 18200},
    {"index": 2, "ok": true, "files": ["/absolute/images/mint-id-2-1.png"], "elapsed_ms": 19100}
  ]
}
```

分层任务在每个 `results[]` 对象中增加以下字段。单图的成功结果仍只有 `index`、`ok`、`files` 和 `elapsed_ms`。

| 字段 | 含义 |
| --- | --- |
| `files` | 按接口返回顺序保存的文件路径。栅格图层和 SVG 预览统一保存为 PNG |
| `layers` | 与 `files` 一一对应，包含从 1 开始的 `index`、层名 `name`、类型 `kind`、`mime_type` 和绝对路径 `path` |
| `composite_file` | 栅格模式下额外生成的合图 PNG。SVG 有扁平预览时指向 `files` 中的预览 PNG |
| `psd_file` | 仅成功导出 PSD 时出现。PSD 与栅格合图均单列路径，不重复计入返回图层 |

栅格图层按从底到顶排列，第一层为 `background`，其余为 `raster`。SVG 模式可按 `kind` 区分文档和预览，不依赖返回顺序。下方展示一个 SVG 任务的结果。

```json
{
  "index": 1,
  "ok": true,
  "files": ["/out/mint-id-1-1.svg", "/out/mint-id-1-2.png"],
  "layers": [
    {"index": 1, "name": "矢量层", "kind": "svg", "mime_type": "image/svg+xml", "path": "/out/mint-id-1-1.svg"},
    {"index": 2, "name": "合图预览", "kind": "composite", "mime_type": "image/png", "path": "/out/mint-id-1-2.png"}
  ],
  "composite_file": "/out/mint-id-1-2.png",
  "psd_file": "/out/mint-id-1.psd",
  "elapsed_ms": 18200
}
```

任务错误同时出现在最终 JSON 和 `stderr`。`stderr` 每个失败任务一行 JSON，完成顺序可能与编号不同。HTTP 错误保留状态码和服务端原因，密钥会脱敏：

```json
{"index":1,"error":{"type":"api_error","message":"HTTP 401：Invalid API key","http_status":401}}
```

输入校验失败或无法创建输出目录等整体错误示例（同时写到 stdout、stderr）：

```json
{"ok":false,"error":{"type":"invalid_arguments","message":"缺少 API Key，请先在 MintImage 中保存生图配置，或设置 MINT_IMAGE_API_KEY / --api-key。"}}
```

错误类型包括 `invalid_arguments`、`invalid_input`、`config_error`、`api_error`、`timeout`、`network_error`、`download_error`、`invalid_response`、`io_error` 和 `internal_error`。图片为空、Base64 无效、下载失败或返回 HTML 页面都不会报告成功。`http_status` 只在可获取 HTTP 状态时出现。服务端自行结束的请求超时也可能属于 `api_error`，具体原因保留在 `message` 中。

| 退出码 | 含义 |
| --- | --- |
| `0` | 全部任务成功，或显示帮助 |
| `1` | 接口、网络、超时、下载、保存失败，或批量任务中至少一个失败 |
| `2` | 参数错误、配置不存在或损坏、输入文件无效 |

批量部分失败时保留已生成图片，并在 `results` 中逐项报告成功和失败；`ok` 为 `false`，`succeeded` 和 `failed` 给出统计。单个请求返回多张图时，结果的 `files` 包含所有已保存图片；若其中一张保存失败，该任务为失败，但仍返回之前已保存的路径。CLI 不自动重试生图请求，Agent 可根据具体错误决定后续操作。

## 本地 MCP 服务

`mint-image mcp` 以 stdio 方式启动本地 [MCP](https://modelcontextprotocol.io) 服务。Agent 通过工具调用生图，不需要拼接命令行或解析 stdout。工具复用 CLI 的配置读取、参数校验、文生图/图生图和本地保存逻辑，返回与 `generate`、`profiles` 相同的 JSON 结果。

- 进程由 MCP 客户端启动和关闭，客户端关闭 stdin 后服务退出。服务不启动桌面 UI，不写入应用历史或设置。
- stdout 只传输 MCP 协议消息，SDK 诊断日志写入 stderr。
- 每次工具调用都会重新读取已保存配置。桌面端修改配置后无需重启 MCP 服务。
- 支持同时处理多个工具调用，各调用相互独立。
- `mint-image mcp --help` 显示简要说明。

### 客户端配置

`command` 填写发布包中 CLI 的**绝对路径**，`args` 填写 `["mcp"]`，并保留完整的 `cli/` 目录结构。

Claude Desktop、Cursor 等使用 `mcpServers` 格式的客户端（Windows 示例，`env` 可省略）：

```json
{
  "mcpServers": {
    "mint-image": {
      "command": "D:\\Apps\\MintImage\\cli\\bin\\mint-image.exe",
      "args": ["mcp"],
      "env": {
        "MINT_IMAGE_OUTPUT_DIR": "D:\\Pictures\\MintImage"
      }
    }
  }
}
```

Claude Code：

```bash
# 默认只在当前项目中生效；加 --scope user 后对所有项目生效
claude mcp add mint-image -- "D:\Apps\MintImage\cli\bin\mint-image.exe" mcp
claude mcp add --scope user mint-image -- /Users/你的用户名/Apps/MintImage/cli/bin/mint-image mcp
```

Codex（`~/.codex/config.toml`）：

```toml
[mcp_servers.mint-image]
command = 'D:\Apps\MintImage\cli\bin\mint-image.exe'
args = ["mcp"]
tool_timeout_sec = 900  # 默认 60 秒，通常不够一次生图

[mcp_servers.mint-image.env]
MINT_IMAGE_OUTPUT_DIR = 'D:\Pictures\MintImage'
```

macOS 的 `command` 应指向解压目录中 `cli/bin/mint-image` 的绝对路径（`cli/` 与 `MintImage.app` 同级）。首次配置前，建议在终端运行一次 `cli/bin/mint-image mcp --help`。如果程序被系统拦截，可以执行 `xattr -dr com.apple.quarantine <解压目录>/cli` 后重试。

从源码调试时，先运行 `dart run tool/build_cli.dart`，再让 `command` 指向 `build/cli/bundle/bin/` 中的程序。不要用 `dart run bin/mint_image.dart mcp` 作为启动命令：`dart run` 会向 stdout 输出构建提示，破坏 MCP 消息。

### 环境变量

MCP 进程继承客户端配置的 `env` 和客户端自身的环境变量：

| 环境变量 | 作用 |
| --- | --- |
| `MINT_IMAGE_SETTINGS_FILE` | 指定 MintImage 配置文件；默认自动查找桌面端配置 |
| `MINT_IMAGE_BASE_URL` / `MINT_IMAGE_API_KEY` / `MINT_IMAGE_MODEL` | 覆盖所选配置中的地址、密钥、模型 |
| `MINT_IMAGE_OUTPUT_DIR` | 仅 MCP：调用未传 `output_path` 和 `output_dir` 时的默认输出目录 |

API Key、Base URL 和 `--no-app-config` 不作为工具参数，模型调用工具时无法读取或改写连接凭据。推荐在桌面端保存配置。如需写入客户端配置的 `env`，请注意这类文件通常以明文保存。

### 工具

**`list_profiles`**：等同 `mint-image profiles`，列出已保存的生图配置。可选参数 `settings_file`。不联网，不消耗额度，不返回密钥。

**`cutout_image`** 将主体提取到透明 PNG。只需提供本地路径 `image`，可用 `prompt` 和 `markup_image` 指明保留区域。其他可选参数为 `profile`、`settings_file`、`model`、`api_mode`、`thinking_level`、`quality`、`timeout_seconds`、`output_path`、`output_dir`、`stream` 和 `include_image`。

```json
{"image":"/in/product.png","markup_image":"/in/circle.png","prompt":"保留瓶身和瓶盖","output_path":"/out/product.png"}
```

**`generate_image`** 生成、编辑、抠图或拆分图层。除 `cutout: true` 外，调用都需要 `prompt`。缺少提示词时返回 `invalid_arguments`。下方示例请求四层 PNG 和 PSD。

```json
{"profile":"Banana 3","api_mode":"gemini","prompt":"分离背景、花瓶、花束和标题","reference_images":["/in/poster.png"],"layer_mode":"raster","layer_count":4,"export_psd":true,"output_dir":"/out"}
```

| MCP 参数 | CLI 选项 | 说明 |
| --- | --- | --- |
| `prompt` | `--prompt` | 提示词，抠图时可省略 |
| `profile` | `--profile` | 配置名称或 ID，可通过 `list_profiles` 查询；默认使用当前配置 |
| `settings_file` | `--settings-file` | 配置文件路径 |
| `model` | `--model` | 仅本次调用使用的模型 |
| `api_mode` | `--api-mode` | `images`、`images_async`、`responses`、`gemini`，默认继承配置 |
| `thinking_level` | `--thinking-level` | 仅 Gemini，`default`、`minimal`、`medium`、`high` |
| `background` | `--background` | `auto`、`opaque`、`transparent` |
| `cutout` | `--cutout` | 设为 `true` 时需提供非空 `reference_images` |
| `layer_mode` | `--layer-mode` | `none`、`raster`、`svg`，分层需要 Gemini |
| `layer_count` | `--layer-count` | 仅栅格分层，整数 3–6 |
| `aspect_ratio` / `image_size` | `--aspect-ratio` / `--image-size` | Gemini 比例与档位，不能同时指定像素尺寸 |
| `export_psd` | `--export-psd` | 分层时可设为 `true`，需要 `output_dir` 或 `MINT_IMAGE_OUTPUT_DIR` |
| `reasoning_effort` | `--reasoning-effort` | 仅 Responses API |
| `size` | `--size` | 默认 `1024x1024`，也可为其他 `宽x高` 或 `auto` |
| `quality` | `--quality` | 默认 `auto` |
| `output_format` | `--format` | 默认 `png`；可选 `jpeg`、`webp`、`gif`、`svg` |
| `complexity` | `--complexity` | 仅 Images API |
| `frame_count` / `frame_duration_ms` | `--frame-count` / `--frame-duration-ms` | 仅 GIF |
| `svg_model` / `svg_reasoning_effort` | `--svg-model` / `--svg-reasoning-effort` | 仅 Images API 的 SVG 绘制模型 |
| `safety_identifier` | `--safety-identifier` | 最多 128 个字符 |
| `reference_images` | `--image`（可重复） | 参考图路径数组，提供后执行图生图 |
| `markup_image` | `--markup` | 第一张参考图的透明 PNG 标注层 |
| `count` / `parallel` | `--count` / `--parallel` | 默认均为 1；MCP 中分别限制为 1–20 和 1–10 |
| `timeout_seconds` | `--timeout` | 每个任务的网络总超时，1–3600 秒 |
| `output_path` | `--output` | 单张图片的目标文件，拒绝覆盖 |
| `output_dir` | `--output-dir` | 默认使用 `MINT_IMAGE_OUTPUT_DIR`，未设置时为 `./mint-image-output` |
| `stream` | `--stream` / `--no-stream` | 默认继承配置 |
| `include_image` | — | 仅 MCP：是否附带图片内容，默认 `true` |

参数组合规则与 CLI 相同。`output_path` 不能与分层模式、`output_dir` 或 `count > 1` 同时使用。校验失败时，服务不会发出付费请求。

### 返回结果

- `content` 的第一项是 JSON 文本，`structuredContent` 是同一个对象，内容与 CLI 的 stdout 相同，字段含义见 [Agent 输出协议与错误](#agent-输出协议与错误)。
- CLI 退出码不为 `0` 时（参数错误、接口失败、批量部分失败），`isError` 为 `true`。错误详情位于 `error` 或 `results[].error`；部分失败时，已保存的文件路径仍会返回。
- 成功生成单张 PNG、JPEG、WebP 或 GIF，且文件不超过 3.75 MiB 时，结果还会附带 MCP 图像内容，模型可以直接查看。文件超过上限时，结果附带一条说明，图片只通过路径返回。单个分层任务优先附带 `composite_file` 指向的 PNG，沿用同一大小上限。SVG 文档、PSD 和批量任务只返回路径。传 `include_image: false` 可以关闭图片内容。

### 路径与工作目录

相对路径（`image`、`output_path`、`output_dir`、`reference_images`、`markup_image`、`settings_file`）以 MCP 服务进程的工作目录为基准。该目录由客户端决定：编程类 Agent 通常使用启动时的项目目录，部分桌面客户端可能使用系统目录或不可写目录。Agent 应尽量传绝对路径，也可以在客户端配置中设置 `MINT_IMAGE_OUTPUT_DIR`。返回的 `files` 始终是绝对路径。

### 超时与进度

单次生图通常需要数十秒到数分钟。任务超时默认继承 MintImage 设置（无配置时为 600 秒），可通过 `timeout_seconds` 调整。如果客户端在请求中提供 `progressToken`，服务会每 10 秒发送一次进度通知，告知已等待的秒数。客户端若支持“收到进度后重置超时”，可以据此持续等待。

客户端自身的工具调用超时应不小于生图超时：

- Codex：`tool_timeout_sec`，默认 60 秒。
- Claude Code：环境变量 `MCP_TOOL_TIMEOUT`，单位为毫秒。

客户端超时或取消调用后，已发出的生图请求仍会继续执行，图片照常保存到输出目录，费用也照常产生。Agent 可以先检查输出目录，再决定是否重新调用。

## 开发验证

普通测试使用本地模拟接口，不消耗 API 额度：

```bash
flutter test test/cli/cli_runner_test.dart
flutter test test/cli/cli_settings_store_test.dart
flutter test test/cli/cli_mcp_server_test.dart
```

这些测试也可以验证编译后的真实进程，覆盖 stdin/stdout/stderr、并行请求、退出码，以及 `mcp` 模式下的 stdio 握手与工具列表。构建后将 `MINT_IMAGE_CLI_BINARY` 设为可执行文件的绝对路径，再运行 `flutter test test/cli`。Windows 和 macOS 发布工作流都会验证包内的命令行入口。

手动调试 MCP 工具时，可以使用 [MCP Inspector](https://github.com/modelcontextprotocol/inspector)：

```bash
npx @modelcontextprotocol/inspector build/cli/bundle/bin/mint-image mcp   # Windows 使用 mint-image.exe
```
