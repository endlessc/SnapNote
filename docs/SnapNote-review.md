# SnapNote 项目审查 · 2026 年 12 月 14 日

**先修首次保存、目录切换和写入失败处理，再优化浮窗唤起。** 保留现有 Markdown 文件格式和 SwiftUI + AppKit 结构即可。问题集中在 `NoteStore` 如何合并磁盘内容、管理笔记身份和处理保存结果。

审查基于 2026 年 12 月 14 日的本地源码。测试使用临时副本，没有改动应用代码或真实笔记。Release 构建成功。原有 8 个测试在 Debug、Release 均通过。额外 5 个保护数据的测试在两种配置下均失败，对应以下 4 个问题。同名文件测试同时检查 A 和 B，所以日志记录 6 条失败断言。

[5 个回归用例](review-2026-12-14/NoteSafetyTests.swift) · [性能用例](review-2026-12-14/LoadProbeTests.swift) · [测试记录](review-2026-12-14/verification.txt)

## 1　优先修复 4 项 P0 数据风险

修复前建议固定使用一个存储目录，减少跨目录误写的风险。

### 新便签在第一次保存前可能消失

[首次输入](../Sources/SnapNoteCore/NoteStore.swift#L304)就把 `isNewDraft` 改成 false，磁盘写入还要等 350 毫秒。[目录事件](../Sources/SnapNoteCore/NoteStore.swift#L663)只等 250 毫秒就会重载。[重载时](../Sources/SnapNoteCore/NoteStore.swift#L196)只保留标记为草稿的内存条目，导致新内容从列表消失，随后[保存任务](../Sources/SnapNoteCore/NoteStore.swift#L335)找不到对应条目。

**实测**　输入后立刻重载，再强制保存，目标文件不存在。另一个用例在全新目录保存首个附件并写入图片链接，等待 1 秒让真实的目录监听和自动保存运行，再强制保存，目标 Markdown 仍不存在。测试使用模拟附件数据，覆盖了存储流程，未执行剪贴板操作。

**建议**　用首次成功写入区分草稿与已保存文件。重载时保留所有未保存修改，已有文件消失或读取失败时保留可恢复版本。只改两个延迟值仍会留下重载窗口。验收时还要确认空草稿不会生成文件。

### 切换目录可能写错文件

**实测**　A、B 各放一个 `日记.md`。从 A 切换到 B 后，当前笔记在内存中的正文是“B 原文”。保存“B 修改后”时，A 的正文变成了“B 修改后”，B 仍是“B 原文”。

[切换目录](../Sources/SnapNoteCore/NoteStore.swift#L79)没有清空旧笔记列表。[读取新目录](../Sources/SnapNoteCore/NoteStore.swift#L132)按文件名复用旧条目，更新内容却保留旧 URL。[保存](../Sources/SnapNoteCore/NoteStore.swift#L359)和[移入废纸篓](../Sources/SnapNoteCore/NoteStore.swift#L420)都使用这个 URL，后者仅做了源码检查。

**建议**　先确认旧目录已保存、新目录可读，再用新文件 URL 重建列表，一次性切换。目录与文件名共同确定笔记身份，置顶、最后打开项和撤销记录也随目录隔离。验收时核对 A、B 两份文件的内容。

### 冲突副本写入失败仍提示已保存

**实测**　使用 250 个英文字母加 `.md` 的有效文件名，模拟本地和外部同时修改。追加冲突后缀后写入失败，程序仍提示“已安全另存”。磁盘和笔记列表里都找不到本地修改。

[创建冲突副本](../Sources/SnapNoteCore/NoteStore.swift#L578)忽略了写入结果。[重载路径](../Sources/SnapNoteCore/NoteStore.swift#L144)随后用外部版本替换本地内容。[主动保存路径](../Sources/SnapNoteCore/NoteStore.swift#L355)也可能在副本失败后覆盖外部版本。原有[冲突测试](../Tests/SnapNoteCoreTests/NoteStoreTests.swift#L146)只核对消息和文件名。

**建议**　让副本写入返回结果，必要时缩短文件名。副本失败时保留内存修改和磁盘原件，提供重试或另存。两条路径都要校验两份正文。

### 普通保存失败后仍允许切换目录

**实测**　在临时库用同名目录阻止文件写入，状态显示“保存失败”。切到另一目录后，未保存正文从列表消失。

[批量保存](../Sources/SnapNoteCore/NoteStore.swift#L324)没有把失败反馈给调用方。[切换目录](../Sources/SnapNoteCore/NoteStore.swift#L79)继续清空待保存记录，[设置界面](../Sources/SnapNote/UI/SettingsView.swift#L220)直接提示成功。[退出逻辑](../Sources/SnapNote/App/AppDelegate.swift#L91)也没有提供恢复步骤，退出场景未实测。

**建议**　让保存操作返回失败的笔记和原因。失败时保留原目录和可重试的正文，确认保存成功或有可恢复副本后再允许切换或退出。

## 2　缩短浮窗出现前的等待

Release 模式，使用本机临时目录，文件均为 1 KiB，加载完成后分别测 5 次，取中位数。搜索词“想法”命中全部文件。下表只计存储层函数执行时间，不含界面绘制、动画或 iCloud 网络延迟。

| 文件数 | 显示前重载 | 单次全文过滤 |
| ---: | ---: | ---: |
| 100 | 109.5 ms | 2.4 ms |
| 500 | 565.6 ms | 11.5 ms |
| 1,000 | 1,123.5 ms | 23.7 ms |

1. **先缩短唤起时间。** [显示窗口](../Sources/SnapNote/Window/FloatingPanel.swift#L153)之前，在主线程[逐文件读取全文](../Sources/SnapNoteCore/NoteStore.swift#L123)，即便目录没有变化。启动时初始化和首次显示也各读一次。先显示缓存，再后台检查变化，按文件标识建立索引。合并结果时重新核对当前目录、编辑版本和待保存状态，避免旧结果覆盖新输入。
2. **搜索每次只算一份结果。** [快捷切换器](../Sources/SnapNote/UI/QuickSwitcherView.swift#L17)的计算属性每次都会重新过滤，[每一行](../Sources/SnapNote/UI/QuickSwitcherView.swift#L173)又为判断选中状态重新取列表。按查询和笔记变化复用结果，选中项直接比较 ID。表中的 23.7 ms 只代表一次过滤。
3. **长文按段更新高亮。** [每次编辑](../Sources/SnapNote/Editor/MarkdownTextView.swift#L101)都会[重置全文样式并遍历所有行](../Sources/SnapNote/Editor/MarkdownHighlighter.swift#L93)。先处理变动段落，遇到代码块边界再扩大范围。图片按显示尺寸生成缩略图，并限制缓存内存占用。此项仅做了源码审查。

## 3　后续交互检查

以下来自源码，未启动应用或变更系统设置。

| 场景 | 建议 |
| --- | --- |
| [中文输入时按 Esc](../Sources/SnapNote/Window/FloatingPanel.swift#L304) | 当前会直接处理隐藏命令。组字期间优先让输入法处理 Esc，并验证候选文字不会提前保存。 |
| [两份便签正文相同](../Sources/SnapNote/Editor/MarkdownTextView.swift#L554) | 只有正文不同时才清空撤销栈。按笔记身份隔离撤销，验证切换后 ⌘Z 不影响另一份便签。 |
| [更换快捷键失败](../Sources/SnapNote/Services/GlobalHotKeyManager.swift#L30) | 目前先注销旧键，设置也提前保存。新键注册成功后再替换旧键，失败时继续使用原绑定。 |
| [登录启动](../Sources/SnapNote/App/AppDelegate.swift#L87) | 设置写着“静默常驻菜单栏”，启动代码却直接显示正文。区分登录和手动启动，按实际注册状态显示开关。 |
| [浮窗失去焦点](../Sources/SnapNote/Window/FloatingPanel.swift#L187) | 从应用 A 唤起便签，再点击应用 B，隐藏动画结束时可能重新激活 A。仅在主动隐藏时恢复原应用焦点，失焦时尊重用户刚选中的窗口。 |

## 4　建议实施顺序

工时为初步估算，实际耗时取决于复测结果。

| 阶段 | 工作内容 | 预估开发时间 |
| --- | --- | ---: |
| 1 | 修复首次保存、目录切换和冲突保护，验证四类失败场景 | 2–4 小时 |
| 2 | 实现增量同步，复用搜索结果 | 2–3 小时 |
| 3 | 按段更新高亮，优化缩略图和缓存 | 2–4 小时 |
| 4 | 检查交互体验并完成回归测试 | 1–2 小时 |

## 5　独立复测

在 SnapNote 项目根目录运行以下命令，创建临时副本。在该副本里运行测试，原项目保持不变。回归测试在当前版本会返回失败。修复后应同时通过原有 8 项和新增 5 项。

```zsh
(
  set -e
  project="$PWD"
  review="$project/docs/review-2026-12-14"
  scratch=$(mktemp -d)
  cp -R "$project/Package.swift" "$project/Sources" "$project/Tests" "$scratch/"
  cp "$review/NoteSafetyTests.swift" "$review/LoadProbeTests.swift" "$scratch/Tests/SnapNoteCoreTests/"
  cd "$scratch"
  swift test -c release
)
```

**下一步（约 1 分钟）**　先看[首次保存前重载测试](review-2026-12-14/NoteSafetyTests.swift#L41)，把“重载后仍能保存原文”作为第一条验收条件。

