# Gemini Nano Banana 生图、抠图与分层

在「设置 → 生图 API」中添加配置，协议选 **Gemini API**，填写密钥并选择模型。可从快捷选项填入模型名，也可刷新列表或手动输入中转站提供的名称。下文示例将配置命名为 `Banana 3`。

## 模型与尺寸

下表列出 MintImage 内置预设与尺寸映射。请按服务商的模型列表和账户权限选择，尤其要确认中转站支持透明通道、分层任务和所需分辨率。

| 预设 | 模型 ID | 选用建议 |
| --- | --- | --- |
| Nano Banana 3 | `gemini-nano-banana-3` | Gemini 默认模型，提供 8K、自定义像素、透明抠图与两种分层模式 |
| Nano Banana 2.1 | `gemini-nano-banana-2.1` | 常规生成与编辑，1K–4K |
| Nano Banana 2 | `gemini-3.1-flash-image` | 多种宽高比，0.5K–4K |
| Nano Banana 2 Lite | `gemini-3.1-flash-lite-image` | 轻量生成，像素尺寸映射到 1K |
| Nano Banana Pro | `gemini-3-pro-image` | 图文构图，1K–4K |
| Nano Banana 1 | `gemini-2.5-flash-image` | 基础生成，按像素设置尺寸时仅发送宽高比，省略思考等级 |

- **自动尺寸** 适合保留参考图构图。未指定比例或档位时，客户端不发送尺寸字段。最终像素由服务端决定。
- **比例与档位** 可组合使用 `--aspect-ratio 16:9 --image-size 2K`。比例可选 `1:1`、`2:3`、`3:2`、`3:4`、`4:3`、`4:5`、`5:4`、`9:16`、`16:9`、`21:9`、`1:4`、`4:1`、`1:8`、`8:1`。档位为 `512`、`1K`、`2K`、`4K`、`8K`。提交前检查已知模型的能力。仅 Nano Banana 2 支持 `512`，仅 Banana 3 支持 `8K`。超长比例限 Banana 2、2.1 和 3。自定义中转模型名不受预设限制。
- **自定义像素** 可用 `--size 1311x901`。Banana 3 对非标准尺寸只发送 `imageSize`，其他已知模型仅接受受支持的尺寸。显式像素尺寸不能与比例或档位同时指定。

## 原生协议与中转站

| 设置 | MintImage 的请求行为 |
| --- | --- |
| Base URL | 默认 `https://generativelanguage.googleapis.com`。中转站可填写 `https://relay.example.com/gemini`，保留子路径。地址不能包含凭据、查询参数或片段。地址末尾已有 `/v1beta` 或 `/v1` 时沿用该版本 |
| 生成与编辑 | 共用 `POST /v1beta/models/{model}:generateContent`。模型名可带 `models/` 前缀。Base URL 填到版本或网关路径即可 |
| 认证 | 使用 `x-goog-api-key`，不发送 Bearer 认证头。中转站须支持 Gemini 原生协议 |
| 流式 | 开启后使用 `:streamGenerateContent?alt=sse`。SVG 分层自动使用非流式请求，不改变保存的开关 |
| 思考等级 | Banana 1 仅支持默认，Banana 2 还可选 `minimal` 和 `high`。`--thinking-level default` 省略 `thinkingConfig`，其余档位映射为 `MINIMAL`、`MEDIUM`、`HIGH`。解析时忽略 `thought: true` 的文字和图片 |
| 返回内容 | 请求 `TEXT` 和 `IMAGE`，不发送 `imageConfig.outputMimeType`、`temperature`、`topP` 或 `topK`。请按实际文件格式处理结果 |

## 透明背景与一键抠图

**生成透明素材** 时，在输出格式的「背景与透明通道」选择「透明背景」。预览中切换棋盘格、黑底和白底，检查毛发、玻璃和阴影边缘。JPEG 和 GIF 不可配合透明背景使用。

**抠取已有主体** 时，添加参考图后点「一键抠图」，也可从历史图片的操作菜单发起。多个主体同框时，用「绘制标注」圈出目标，或在提示词中说明要保留的对象。Gemini 会同时收到原图和带标注的引导图，提示词会要求清除标注笔迹并保留真实透明通道。

```bash
mint-image generate --profile "Banana 3" --background transparent -p "一枝薄荷，保留叶尖水珠" --output-dir ./images
mint-image generate --profile "Banana 3" --cutout --image ./photo.png --output ./subject.png
mint-image generate --profile "Banana 3" --cutout --image ./photo.png --markup ./circle.png -p "只保留右边的花瓶" --output-dir ./cutouts
```

标注文件须为含透明像素的 PNG，尺寸与第一张参考图校正方向后相同。MCP 工具 **`cutout_image`** 只要求 `image`。下例附加目标提示和标注。

```json
{"profile":"Banana 3","image":"/in/photo.png","prompt":"保留玻璃花瓶的半透明边缘","markup_image":"/in/circle.png","output_dir":"/out"}
```

## Banana 3 分层与导出

在「输出格式 → Banana 3 分层输出」选择模式。上传参考图后也能直接点「一键拆层」。两种模式均可从文字生成，或从已有位图拆分。SVG 文件需先转成位图才能作为参考图。

| 模式 | 返回内容 | 预览页的图层面板 |
| --- | --- | --- |
| 栅格分层 PNG | 请求 3–6 个同画布、同坐标的 PNG。保持背景自动，底层为补全的不透明背景，其余为透明主体、物件或文字。以实际返回数量为准 | 从上到下显示前景至背景，可隐藏、单独查看、调序、调整透明度，或保存单层、以此改图或抠图 |
| 矢量分层 SVG | 使用 `imageConfig.task = SVG_LAYERING`，保存 SVG 文档和服务端返回的可选 PNG 预览 | 可切换矢量图与原始扁平预览，控制顶层 `<g>` 等节点显隐、原地修改 `<text>` 文本（自动穿透 `<use href="#...">` 解析 `<defs>` 中的文字与内嵌位图）。需要保留修改时选择「保存 SVG」 |

```bash
mint-image generate --profile "Banana 3" --image ./poster.png -p "分离背景、标题、商品和装饰" --size auto --layer-mode raster --layer-count 4 --export-psd --output-dir ./layers
mint-image generate --profile "Banana 3" -p "设计带可编辑标题的薄荷茶标签" --layer-mode svg --output-dir ./vector
```

在 MCP 中调用 `generate_image`，传入 `layer_mode`、`output_dir`，按需加 `layer_count` 和 `export_psd`。CLI 和 MCP 都按返回顺序列出 `files` 与 `layers`。栅格按从底到顶的顺序合成，`composite_file` 指向合图或 SVG 的 PNG 预览，`psd_file` 指向额外导出的 PSD。

- **PSD** 保留独立栅格图层。SVG 导出使用扁平预览和内嵌位图，文字与矢量路径请在 SVG 中继续编辑。命令行没有 SVG 渲染器，纯矢量文件缺少预览和内嵌位图时导出 PSD 会失败，已保存的 SVG 仍可使用。
- **ZIP** 可在图形界面导出，包含 `manifest.json`、合图、可用的图层 PNG，以及矢量模式下的 `layered.svg`。

更多示例见 [CLI 与 MCP 参数及返回协议](CLI.md)。
