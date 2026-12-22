<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB 输入法图标">
</p>

<h1 align="center">NB 输入法</h1>

<p align="center">
  原生 macOS 语音输入法。按住说话，松开输入，同一个听写键也能用在远程桌面上。<br>
  <b>通过 RustDesk 在 Windows 选中文字，在 Mac 上说出修改要求、预览改稿，确认后才写回。</b>
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift / AppKit" src="https://img.shields.io/badge/Swift-AppKit-111111?style=flat-square&logo=swift&logoColor=white">
  <img alt="无第三方依赖" src="https://img.shields.io/badge/dependencies-none-111111?style=flat-square">
  <img alt="MIT 协议" src="https://img.shields.io/badge/license-MIT-111111?style=flat-square">
</p>

<p align="center">
  <a href="#用-rustdesk-在远程-windows-上听写和改稿">远程桌面</a> ·
  <a href="#皮肤与界面">皮肤与界面</a> ·
  <a href="#交给-ai-当上下文">交给 AI 用</a> ·
  <a href="#工作架构">工作架构</a> ·
  <a href="#工程细节与踩坑记录">工程笔记</a> ·
  <a href="#致谢与协议">协议</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="四款原生 macOS 胶囊皮肤：Antigravity、AI 流光、通透玻璃、极简平面">
  </picture>
</p>

## 用 RustDesk 在远程 Windows 上听写和改稿

**光标在 Windows，麦克风在 Mac。** 打开 RustDesk 的剪贴板同步，把光标放进远端输入框，按住听写键说话，松手就能输入。普通听写无需在 Windows 上安装 NB，也不用把麦克风转接到远端。

**选中文字，就能接着改。** 配好 [Windows 选区助手](windows-selection/README.md) 后，在远端选中「我们明天下午三点开会。」这句话。按住听写键，等 Mac 面板显示原文并问「你想怎么改？」，说「把三点改成五点」。松手就能看到下面的预览，Windows 里的原文仍然保留。

<p align="center">
  <img src="design/readme/rustdesk-voice-edit.png" width="418" alt="Mac 上的实际改稿预览。五点的五以蓝色标出，下方提示短按或回车确认、长按继续改。">
</p>

临时又改了时间？**长按**说「把五点改成六点」，接着改上一稿。**短按听写键或按回车**确认后，输入法才会替换远端选区。如果窗口、选区或正文已变，输入法会停止写回。

远程选区编辑需要通过 SSH 绑定 Windows 11 电脑，支持能提供可编辑选区的输入框，当前只写回单行改稿。若面板仍显示「正在听」，当前是普通听写。

---

## 为什么自己做一款输入法

> 未来的个人工具不一定是一键安装的成品，而是一份可以交给 AI 的参考上下文。

- **隐私可控，本地自建** — 录音经 SSH 隧道直连局域网显卡机跑识别（`CapsWriter-Offline` + `Qwen3-ASR-1.7B`）和本地 Q4 润色；手动切换 DeepSeek Flash 时也只发送待润色文字，录音始终留在本地。
- **缩短松键后的等待** — 自适应尾音缩短、首段静音裁剪、前端 128 窗 LRU 编码缓存（长句实省 100–345ms）、`temperature = 0.0` 确定性解码（一致率 100%），以及干净短句直出快路径。
- **上下文感知与自动学词** — 按下热键时后台读取当前应用类别、窗口标题与光标前文，动态补全技术热词；从本机改字记录生成建议，在「热词」调优详情中确认「始终替换」、撤销或忽略。已知专名和有多种改法的词会受到保护。
- **零依赖原生 AppKit** — 纯 Swift 常驻菜单栏，没有任何第三方依赖，从同心圆角、文字基线到临界阻尼动效逐项打磨。

---

## 选中文字再说修改要求

选中文字，按住听写键，看到「你想怎么改？」后，可以直接说新文案，也可以说「把 Claude 全部换成 Codex」「精简这段话」或「翻译成英文」。没说话就松开，面板会收起。没有选中文字时仍然是普通听写。

松开后，输入法面板直接显示改好的句子，局部改动用蓝色标出。**短按听写键或按回车确认，长按听写键继续改**。追改时没说话就松开，会保留上一稿。按 D 查看或收起原文对照，按 ← 回到上一稿。按 Esc 取消或等待 60 秒会保留原文。确认后只替换一次，支持撤销的应用可按 ⌘Z 恢复。

同一个词出现多次时，可以说「全部换成…」，或等面板列出位置后，按数字键或长按说「第二个」来预览。也可以说「换个更文艺的词，给三个我挑」。选好后仍需确认。

明确的字面替换在 Mac 上完成。需要模型处理时，即使听写选用了 Flash，选区和口述指令也会发给自托管的 Q4。在 Mac 本地编辑器中，选区不超过 24 个字符时，请求还可能包含同一句内前后各最多 20 个字符，帮助模型选词。

选区最多 1500 字，编辑器正文最多 32768 个 UTF-16 单元。焦点、选区或原文变化后会停止写回。部分自绘控件和远程桌面无法读取选区，若仍显示「正在听」，会按普通听写处理。关闭「通用」里的「语音编辑选区」可用常规听写覆盖选区。

## 皮肤与界面

提供五款定位清晰的原生皮肤——**小幽灵**（常驻桌角的桌面伴侣：待机半透明可拖动并支持右键呼出完整菜单，按下说话弧线飞至输入光标上方、纯图形表达收音与星轨识别，确认落字后从文字头冲刺到文字尾，绽放薄荷绿 `✓` 涟漪再返航）、**Antigravity**（无波形精简卡片 + 随音量扩散的拱形光晕）、**AI 流光**（Liquid Glass + 连续轨道光学边光）、**通透玻璃**（原生 `NSVisualEffectView` 实时磨砂 + 方向性菲涅尔高光边）与 **极简平面**（1px 精密轮廓 + 微雕波形与呼吸红点），配合全新侧栏式极简设置窗口与实景预览舞台。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ghost-showcase-zh-dark.png">
    <img src="design/readme/ghost-showcase-zh.png" width="880" alt="小幽灵桌面伴侣：待机半透明、追焦收音、星轨识别、写字冲刺与完成返航">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/settings-showcase-zh-dark.png">
    <img src="design/readme/settings-showcase-zh.png" width="880" alt="全新侧栏极简设置窗口，内置实景皮肤预览舞台与 AI 调优面板">
  </picture>
</p>

- **菜单栏即状态** — 录音变红、识别中轮流亮、离线变灰。普通听写被其他窗口抢焦点后，若没有主动切换，会在上屏前尝试回到原窗口、输入框和光标位置，最多等 4 秒。点击或切换应用后不会主动抢回。单击回到原框且正文和光标未变时可继续输入。无法核对时可从菜单栏复制未发送的原句，在可核验的编辑器中也能选择「重新输入未发送结果」。
- **三连短按重贴** — 1 秒内连续短按快捷键三次，焦点核对无误后直接重贴上一句结果。
- **说话时平滑压低音量** — 可选开启后台媒体避让，按下即淡出其它 App 音量，松开后柔缓恢复，不干预播放器进度。

---

## 交给 AI 当上下文

直接 clone 多半跑不起来，因为默认配置对应的是**我的**机器（macOS 26、局域网 Windows 显卡机、中英混说）。最省事的做法是把仓库整份交给 Claude Code、Codex 或 Cursor：

```text
https://github.com/libin1528/nb-ime 是别人只为自己做的 Mac 语音输入法
（按住快捷键说话，松开输入）。请先把它 clone 到本地，再按里面的
docs/setup-with-agent.md 帮我在这台 Mac 上搭一个能用的版本：
先读它和 README，一次把要问我的问清楚，再替我选一条最省事的路
（没有显卡机就用 macOS 自带的离线识别），编译、配置、自己验证每一步，
只有授权和按快捷键这类必须我亲手做的事再交给我。
```

> 没有显卡机也能用：macOS 26 自带的离线语音识别支持普通话、粤语、英语、日语等语言，[`docs/setup-with-agent.md`](docs/setup-with-agent.md) 写了完整接入方式。

### 推荐阅读顺序（人和 AI 通用）

| 先看 | 内容 |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | 给 AI 看的搭建剧本：先问什么、选哪条路、怎么验收、常见坑 |
| [`docs/`](docs/) | 每一轮迭代的设计决策、A/B 实测数据与根因记录 |
| [`client-mac/Sources/`](client-mac/Sources/) | 按功能拆分的原生 Swift / AppKit 客户端源码（零依赖） |
| [`server/`](server/) | 自建识别服务、编码器缓存与本地润色部署脚本 |

---

## 工作架构

Mac 客户端负责收音、悬浮预览、本地纠错与焦点校验后的文本输入，经 SSH 隧道连接局域网显卡机上的识别与润色服务。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/arch-zh-dark.png">
    <img src="design/readme/arch-zh.png" width="840" alt="Mac 客户端经 SSH 隧道连接局域网显卡机，运行 CapsWriter-Offline (Qwen3-ASR) 与 llama.cpp (Qwen3.5-4B)">
  </picture>
</p>

---

## 工程细节与踩坑记录

<details>
<summary><b>代码导览 — 哪些模块值得直接借鉴</b></summary>

<br>

| 模块 | 文件 | 亮点 |
|---|---|---|
| 悬浮胶囊与五款皮肤 | [`CapsuleSkin.swift`](client-mac/Sources/CapsuleSkin.swift) · [`Capsule.swift`](client-mac/Sources/Capsule.swift) · [`GhostCompanion.swift`](client-mac/Sources/GhostCompanion.swift) · [`AppearancePane.swift`](client-mac/Sources/AppearancePane.swift) | 常驻**小幽灵**伴侣（60 FPS 二次贝塞尔追焦、字头→字尾写字冲刺、高置信度 Electron/Chromium/Flutter 光标定位、远程桌面静默避让与飞行全程鼠标穿透、待机统一离屏半透明与纯图形状态），以及 `NSGlassEffectView`、底层独立 `NSVisualEffectView`、拱形收音光晕与 1px 轮廓 |
| 全局快捷键 | [`Hotkey.swift`](client-mac/Sources/Hotkey.swift) | 基于 `CGEventTap` 同时监听键鼠：单按修饰键、F 键、鼠标侧键（可设两个）；钩子被系统停用后自动重对齐；RustDesk 中单按不透传、组合键完好保留 |
| 录音与音频前端 | [`Audio.swift`](client-mac/Sources/Audio.swift) · [`AdaptiveTail.swift`](client-mac/Sources/AdaptiveTail.swift) · [`AudioPreprocess.swift`](client-mac/Sources/AudioPreprocess.swift) | 指定麦克风与插拔/唤醒自动恢复、短按防误报无声、自适应尾音、前导静音裁剪（留 150ms 起音）、+12 dB 软限幅 AGC，本地保留最近 20 段 WAV |
| 流式预览与编码缓存 | [`AppController.swift`](client-mac/Sources/AppController.swift) · [`encoder_cache.py`](server/encoder_cache.py) | 音频单次上传共享给预览与定稿；服务端 128 窗 LRU Mel 缓存让定稿位一致复用预览算过的音频窗 |
| 上下文与自动学词 | [`InputContext.swift`](client-mac/Sources/InputContext.swift) · [`WordsPane.swift`](client-mac/Sources/WordsPane.swift) · [`EditLearner.swift`](client-mac/Sources/EditLearner.swift) | 异步抓取当前应用类别、窗口标题与光标前文，动态召回热词且不破坏 `cache_prompt`；从 `edits.jsonl` 自动挖掘高频改字（≥ 2 次）生成一键建议 |
| 确定性护栏与润色 | [`Replace.swift`](client-mac/Sources/Replace.swift) · [`Hotfix.swift`](client-mac/Sources/Hotfix.swift) · [`HotwordEcho.swift`](client-mac/Sources/HotwordEcho.swift) · [`Spelling.swift`](client-mac/Sources/Spelling.swift) · [`Polish.swift`](client-mac/Sources/Polish.swift) | 最长优先固定替换、声调同音热词纠正、防抄热词表重认、干净短句免润色快路径，以及机械输出核验兜底 |
| 文本投递与取回 | [NativeTextDelivery.swift](client-mac/Sources/NativeTextDelivery.swift) · [History.swift](client-mac/Sources/History.swift) | ClawChat 和 Codex 使用定向系统文字事件，其余支持的本地控件直接替换选区。自动输入保留剪贴板。未发出的原句可在可用编辑器中重新输入，发出后无法确认的原句可从历史复制。 |

</details>

<details>
<summary><b>实测结论与踩过的坑</b></summary>

<br>

- **静音或弱音会让模型抄热词表**：需检测可疑热词串并去掉热词重认一次；重认仍空或可疑时直接停手，不回退脏结果。
- **“识别变差”八成是收音增益问题**：无线麦增益从 -47 dB 调到 -30 dB 后错字基本消失；纯静音绝不发送，短按误触（< 1.5 秒）静默收起不弹窗打扰。
- **`AVAudioEngine` 设备绑定坑**：切设备或休眠唤醒后必须重建引擎；tap 必须用麦克风自己的 `inputFormat`；停止时先停引擎再拆 tap，反过来必崩。
- **快捷键与辅助功能权限**：`NSEvent` 收不到单按修饰键，必须用 `CGEventTap`；在 `client-mac/sign-identity.local` 填入固定证书名签名，重编才不会丢辅助功能授权。
- **Qwen3-ASR `temperature = 0.0` 实测**：清理孤儿进程后无死循环，20 段真实录音 × 2 轮一致率从 85% 升至 100%，最大延迟从 1.92 秒降至 1.70 秒。
- **小模型润色别只靠提示词**：输出端必须做机械护栏（防补字、防丢热词/人称、防过度删减或超时），干净短句直接跳过模型最快最稳。
- **Vulkan 推测解码反慢**：RX 6700 XT 上对 Qwen3.5-4B 开无草稿 `ngram` 推测解码在补逗号时接受率仅 18%，反而比标准解码慢。
- **Windows 服务端三坑**：`llama.cpp` 必加 `--no-mmap`（内存从 5.7 GB 降到 834 MB）；`schtasks /end` 会留下占显存的孤儿子进程，重启前须清干净；计划任务优先级需从 7 提到 2。

</details>

<details>
<summary><b>自己编译、本地数据与调试命令</b></summary>

<br>

**编译客户端（需要 macOS 26 与 Xcode 命令行工具）**

```bash
cd client-mac && ./build.sh
```

自动编译、签名、安装到 `~/Applications/NB 输入法.app` 并启动（`--no-run` 只装不启动，`--icon` 重画图标）。

**服务端（可选局域网显卡机）**：见 [`server/README.md`](server/README.md)。

**本地数据**：全部保存在本机 `~/Library/Application Support/NBIME/`（`config.json`、`hotwords.txt`、`history.json`、`recordings/`、`edits/edits.jsonl`），日志在 `~/Library/Logs/NBIME.log`。

**常用自测命令**

```bash
# 在有麦克风的测试机连续计数 20 轮，可在轮次之间实际切换设备或睡眠唤醒
NBIME --mic-test --rounds 20

# 按实时节奏回放音频并对比预览开关
NBIME --test-file clip.wav --preview on

# 用本机真实改字录音跑一致率、字错率与延迟回归
python3 tools/eval_edits.py --limit 20 --runs 2
```

*这是个人工具，不接需求也不承诺长期维护。建议直接 fork，或交给你的 AI 按自己习惯重写一份。*

</details>

---

## 致谢与协议

基于 [CapsWriter-Offline](https://github.com/HaujetZhao/CapsWriter-Offline)（MIT）、[Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR)（Apache-2.0）、[Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B)（Apache-2.0）与 [llama.cpp](https://github.com/ggml-org/llama.cpp)（MIT），以上均未打包进本仓库。

采用 [MIT 协议](LICENSE)开源，代码、文档与设计素材均可自由拿去修改。
