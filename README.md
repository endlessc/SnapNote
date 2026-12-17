# SnapNote

[![Platform](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

轻量级原生 macOS 菜单栏悬浮便签与子弹笔记工具，基于 Swift、AppKit 与 SwiftUI 构建。按下全局快捷键即可在任意桌面或全屏应用上方瞬间记录想法，底层保存为纯本地 Markdown 文件，天然兼容 Obsidian 与 iCloud 同步。

## 核心特性

- **全屏上方秒开，用完即隐**：纯菜单栏常驻（`LSUIElement`，不占 Dock 和 `⌘Tab`），默认通过 Carbon 全局快捷键 `⌥⇧N` 呼出（无需辅助功能权限）；失焦、按 `Esc` 或再次按快捷键自动隐藏，按 `⇧⌘P` 可固定置顶对照查看。
- **纯本地 Markdown，兼容 Obsidian**：每张便签独立保存为时间戳命名的 `.md` 文件，不注入 YAML frontmatter；支持 iCloud 目录增量监听、双端编辑冲突自动另存副本、空草稿自动丢弃，以及删除进废纸篓后的 4 秒「撤销」恢复。
- **轻量实时 Markdown 与内联贴图**：原生 `NSTextView` 渲染，支持标题分级与 `#` 符号失焦折叠、圆角代码块卡片、列表与待办自动续行、直接点击勾选待办与打开链接；剪贴板粘贴或拖入截图自动存至 `attachments/` 并显示文内降采样缩略图（点击大图预览），同时兼容读取 Obsidian `![[...]]` 图片语法。
- **子弹笔记与并行专注胶囊**：内置每日子弹笔记（`⌘T`），支持自然语言识别日期/时间/标签与实时预览、从便签划词一键加入今日任务（`⇧⌘T`）、拖拽改期、连续顺延任务拆解「下一步」、未完成任务回顾（`⇧⌘M`）；支持将最多 3 项并行任务固定到独立常驻的专注胶囊，且与 `⌥⇧N` 悬浮便签完全共存互不打断。
- **三套高对比纸感主题**：内置「暖白茶棕」「雾白靛蓝」「墨灰薄荷绿」三套配色（支持跟随系统深浅切换），提供 13–16 pt 字号调节，支持紧凑窄窗自适应布局。

## 常用快捷键

### 全局与窗口

| 快捷键 | 说明 |
| --- | --- |
| `⌥⇧N` | 全局呼出 / 隐藏悬浮窗（可在偏好设置中自定义并检测冲突） |
| `⇧⌘P` | 固定 / 取消固定悬浮窗（固定后点击外部不自动隐藏） |
| `⌘,` | 打开偏好设置 |
| `Esc` / `⌘W` | 依次关闭当前弹层或隐藏悬浮窗（中文输入组字时优先取消候选栏） |

### 便签与检索

| 快捷键 | 说明 |
| --- | --- |
| `⌘N` | 新建空白便签 |
| `⌘K` | 打开速切与全文搜索浮层（支持 `↑↓` 选择、`⌘P` 置顶、`⌘⌫` 删除） |
| `⇧⌘C` | 复制当前便签或当天日记的全文 Markdown |
| `⌘V` | 粘贴纯文本或截图（截图自动落盘并内联预览） |
| `⇧⌘T` | 将选中文字或光标所在行加入今日子弹笔记任务 |

### 子弹笔记与专注条

| 快捷键 | 说明 |
| --- | --- |
| `⌘T` | 打开今日子弹笔记（已在今天时再按切回普通便签） |
| `⌘[` | 从子弹笔记或专注悬浮条返回普通便签 / 原句 |
| `⇧⌘M` | 打开任务回顾（查看今天及以前未完成的待办） |
| `⌘1` / `⌘2` / `⌘3` | 切换快速记录类型（任务 / 事件 / 笔记） |
| `⌘Z` | 撤销最近一次任务改期（在非编辑且输入框为空时生效） |

更多子弹笔记与专注条玩法，请查看 [子弹笔记使用指南](./docs/BulletJournal.md)。

## 快速开始

### 环境要求

- macOS 14.0 及以上（Apple Silicon 或 Intel）
- Xcode 16+ / Swift 6.0+

### 构建并安装到「应用程序」

```zsh
# 克隆仓库
git clone https://github.com/endlessc/SnapNote.git
cd SnapNote

# 编译 Release 版本、生成图标并安装到 /Applications/SnapNote.app
./scripts/build-app.sh --install

# 启动应用
open /Applications/SnapNote.app
```

仅本地打包而不覆盖 `/Applications` 时，去掉 `--install` 参数即可（产物位于 `dist/SnapNote.app`）：

```zsh
./scripts/build-app.sh
```

### 运行单元测试

```zsh
swift test
```

## 文件存储结构

所有数据均以开放的 Markdown 文件存储在你指定的目录中（可在偏好设置 `⌘,` 随时切换至任意本地文件夹或 Obsidian Vault 子目录）：

```text
<便签存储目录>/
├── 2026-12-14-164208.md        # 普通便签（时间戳固定命名，首行作为列表标题）
├── attachments/                # 粘贴或拖入的图片附件
│   └── 20261214-164310-a1b2c3.png
└── 子弹笔记/
    └── 2026-12-14.md           # 按天生成的子弹笔记文件
```

## 项目结构

```text
SnapNote/
├── Package.swift               # SwiftPM 工程配置
├── Sources/
│   ├── SnapNoteCore/           # 核心存储引擎、冲突保护、配置管理、子弹笔记模型与解析
│   └── SnapNote/               # macOS 应用入口、NSPanel 浮窗、菜单栏、Markdown 编辑器与 SwiftUI 界面
├── Tests/SnapNoteCoreTests/    # 核心存储、主题、快速记录、子弹笔记与专注条单元测试
├── scripts/
│   ├── build-app.sh            # Release 编译、图标打包、本地签名与安装脚本
│   └── generate-icon.swift     # CoreGraphics 矢量图标生成脚本
└── docs/
    └── BulletJournal.md        # 子弹笔记与「只看这件」专注条详细说明
```

## 许可证

本项目基于 [MIT License](./LICENSE) 开源。
