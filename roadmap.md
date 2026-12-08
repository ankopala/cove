# Cove — 路线图与交接文档

> 本文档是自包含的：接手者不需要任何前置对话即可开工。  
> 最后更新：2026-12-07

---

## 1. 一句话定位

**Cove 是一个 macOS 原生的多格式文档阅读器，对标 SumatraPDF 的定位：启动快、体积小、无干扰、键盘驱动、多格式、完全开源。**

不是 "macOS 版 PDF Expert"，也不是 "另一个 Preview"。它唯一的卖点是把注意力还给读者：  
打开即读，读完即走。

名字来源：Cove = 安静的小海湾 / 一隅。承接 SumatraPDF 的"岛"隐喻，但落在心理空间而非地理。

---

## 2. 已定决策（不要再重新讨论）

| #  | 决策                                              | 理由                                                                |
| -- | ----------------------------------------------- | ----------------------------------------------------------------- |
| D1 | UI 框架用 **AppKit**，不用 SwiftUI                    | 连续滚动 + 精确还原滚动位置 + 数千页，SwiftUI 性能与滚动控制不可靠                          |
| D2 | 渲染引擎用 **MuPDF**                                 | 一次接入覆盖 PDF/XPS/EPUB/FB2/CBZ/图片，与 Sumatra 同源，启动与渲染快                |
| D3 | 项目许可证 **AGPLv3**                                | MuPDF 是 AGPLv3/商业双轨，静态链接后整个作品必须是 AGPLv3                           |
| D4 | Swift ⇄ C++ 之间加一层 **ObjC++ 门面**                 | MuPDF 的 `fz_try/fz_catch` 是 setjmp/longjmp，绝不能让长跳转穿过 Swift/ARC 栈帧 |
| D5 | 最低系统 **macOS 13.0**，Universal（arm64 + x86_64）   | 覆盖范围与构建成本平衡                                                       |
| D6 | 分发走 **官网/GitHub Releases + Homebrew cask + 公证** | AGPL 与 Mac App Store 的 DRM/分发条款不兼容                                |
| D7 | 首版格式：**PDF / EPUB / CBZ / 图片 / XPS**            | 覆盖 Sumatra 用户约九成场景，且全部由 MuPDF 一个引擎搞定                              |
| D8 | **不做 CBR**（RAR 压缩漫画）                            | 需要非自由的 unrar；2014 年 FSFE 正是因此撤销了对 SumatraPDF 的自由软件推荐。教训别重犯        |
| D9 | 项目名 **Cove**，bundle id `com.ankopala.cove`      | 短、Finder/CLI 好敲、中英对得上                                             |

---

## 3. 非目标（明确不做，防止范围膨胀）

- 云同步、账号、在线书库
- 注释/批注编辑器（首版只做只读 + 高亮显示已有注释）
- OCR
- 表单填写（MuPDF 有 MuJS 可做，但排到 v2）
- Windows / Linux 移植
- Mac App Store 上架
- PDF 生成 / 编辑 / 合并 / 拆分

---

## 4. 许可证与分发（这是硬约束，先读）

1. `LICENSE` 放 **AGPL-3.0** 全文，`README.md` 顶部写明。
2. MuPDF 静态链接 → 整个 Cove 必须是 AGPLv3。不能闭源，不能只发二进制。
3. AGPL 的"网络服务"条款对桌面阅读器不触发，实际负担约等于 GPLv3。但仍需：
   - 公开完整源码
   - 保留 MuPDF/Artifex 的版权声明
   - 在"关于"窗口里放源码链接
4. 引入的其他库必须与 AGPLv3 兼容：
   - DjVuLibre（GPL-2.0-or-later）→ 可以（可升级到 GPLv3，与 AGPLv3 组合无碍）
   - chmlib（LGPL-2.1）→ 可以
   - libmobi（LGPL-3.0）→ 可以
   - **unrar / rarlab 源码 → 不可以**（这正是 D8 的原因）
   - Sparkle（MIT）→ 可以
5. 发布签名：Developer ID Application + `notarytool` 公证 + staple。开发期用 ad-hoc 签名即可。

---

## 5. 技术架构

```
┌──────────────────────────────────────────────────────────┐
│ App/  Swift + AppKit                                     │
│   CoveWindowController    标签页、窗口状态、全屏            │
│   CoveScrollView          连续滚动、缩放、可见页计算        │
│   CovePageLayerView       CALayer.contents = CGImage      │
│   CoveKeyHandler          快捷键分发（单一入口）            │
│   CoveSettingsWindow      偏好设置（明文 plist/JSON）      │
└───────────────────────┬──────────────────────────────────┘
                        │  ObjC 协议（无 C 类型外泄）
┌───────────────────────┴──────────────────────────────────┐
│ Core/  ObjC++ 门面                                        │
│   CoveDocument            打开/关闭、页数、元数据、目录      │
│   CoveRenderScheduler     请求队列、代际(gen)计数、取消      │
│   CovePageCache           位图 LRU + display list 缓存      │
│   CoveSearch              fz_stext 文本提取与命中            │
└───────────────────────┬──────────────────────────────────┘
                        │  C 调用
┌───────────────────────┴──────────────────────────────────┐
│ Engine/  C++（可留 C++，也可纯 C）                          │
│   fz_context 生命周期、fz_document、fz_page、fz_display_list │
│   每个渲染线程独立 fz_context（避免加锁地狱）                │
└───────────────────────┬──────────────────────────────────┘
                        │
              third_party/mupdf (submodule, AGPL)
```

### 渲染主循环（这是整个项目的心脏）

```
主线程                         渲染线程池 (N = 2~4)             缓存
-------                        -------------------             ----
可见页集合变化
   │
   ├─ 命中缓存 ──────────────→ 直接 layer.contents = CGImage
   │
   └─ 未命中：投递任务(gen++) ─→ 队列按"可见优先 + 距离排序"
                                  │
                                  ├─ display list 已缓存？
                                  │    ├─ 是 → fz_run_display_list
                                  │    └─ 否 → fz_new_display_list_from_page
                                  │             然后 run
                                  ├─ 渲染到 fz_pixmap
                                  ├─ 转 CGImage（拷贝，脱离 fz 内存）
                                  └─ 回主线程：gen 仍是最新？
                                        ├─ 是 → 上屏 + 写入 LRU
                                        └─ 否 → 丢弃（重要！）
```

三条决定成败的规则：

1. **位图按"当前缩放"缓存，不是按"页"缓存。** 缩放到 200% 后，100% 的位图不能复用。
2. **LRU 按字节数淘汰，不是按页数。** 一页 4K 位图 ≈ 48MB，按页数算内存会失控。
3. **提交渲染任务时带代际号。** 用户快速翻页时，旧任务回来必须丢弃，否则画面会"倒退"。

### display list 是性能关键

`fz_display_list` 是页面的中间绘制指令序列，与缩放无关。同一页换缩放级别时，重新 `fz_run_display_list` 比 `fz_new_display_list_from_page` 快一个量级。

- 缓存：按页号缓存 display list，上限按"页数"计（如 30 页）或按估算字节数，与位图缓存分开算。
- 注意：display list 内存不小，大文档要保守，可不做预取。

---

## 6. 格式支持矩阵

| 格式                           | 引擎        | 阶段 | 备注                      |
| ---------------------------- | --------- | -- | ----------------------- |
| PDF                          | MuPDF     | P1 | 主战场，先做透                 |
| XPS / OXPS                   | MuPDF     | P1 | 免费赠送                    |
| 图片 jpg/png/tiff/gif/bmp/webp | MuPDF     | P1 | 单页文档，顺手                 |
| CBZ / ZIP 漫画                 | MuPDF     | P2 | 多页图片容器                  |
| EPUB                         | MuPDF     | P2 | 重排引擎，中文断行是坑，见 §9        |
| FB2                          | MuPDF     | P2 | 顺手                      |
| DjVu                         | DjVuLibre | P4 | 独立门面 `CoveDjVuDocument` |
| CHM                          | chmlib    | P5 | 优先级低                    |
| MOBI / AZW3                  | libmobi   | P5 | MuPDF 的 MOBI 支持不可靠，别硬用  |
| CBR                          | —         | 永不 | 见 D8                    |
| PS / EPS                     | —         | 永不 | 需 Ghostscript，体积不值      |

---

## 7. 目录结构

```
cove/
├─ roadmap.md              ← 本文档
├─ README.md
├─ LICENSE                 ← AGPL-3.0 全文
├─ .gitignore
├─ scripts/
│  ├─ build-mupdf.sh       ← 构建 universal 静态库
│  └─ notarize.sh          ← 发布用
├─ third_party/
│  └─ mupdf/               ← git submodule，不要改它
├─ build/mupdf/            ← 构建产物（gitignore）
│  ├─ arm64/{libmupdf.a, libmupdf-third.a}
│  ├─ x86_64/...
│  └─ universal/           ← lipo 结果，Xcode 链接这里
├─ Core/
│  ├─ CoveCore.h           ← umbrella header，Swift 只见这一个
│  ├─ include/
│  ├─ src/
│  └─ module.modulemap
├─ App/
│  ├─ Cove.xcodeproj
│  ├─ Sources/
│  └─ Resources/           ← Info.plist, 图标, .entitlements
└─ Tests/
   ├─ CoreTests/
   └─ fixtures/            ← 小体积测试文档（注意：别塞大文件进 git）
```

---

## 8. 阶段计划

每个阶段结束时**必须能跑**，不允许"先写完全部再调试"。

### P0 — 环境与引擎（半天到一天）

任务：

1. `git submodule add https://github.com/ArtifexSoftware/mupdf third_party/mupdf`，固定到一个 release tag（不要跟 master）。
2. 写 `scripts/build-mupdf.sh`，产出 arm64 / x86_64 / universal 三份静态库。
3. 写最小 C 程序验证引擎可用：打开 PDF、取页数、渲染第 1 页到 PNG。
4. 建 Xcode 工程，链接 universal 库，Swift 侧 `import CoveCore` 能打印页数。

验收：

- `lipo -info build/mupdf/universal/libmupdf.a` 显示 `arm64 x86_64`
- 命令行 demo 能导出 PDF 第一页 PNG，且图像正确
- Xcode 工程 Release 构建通过，`nm` 能看到 mupdf 符号

P0 实施记录（2026-12-07）：

- 已完成。MuPDF 固定为 tag `1.28.7`（commit `7f219ad`），两个静态库均通过 `arm64 + x86_64` 验证。
- `scripts/build-mupdf.sh` 使用独立 `OUT` 和显式 SDK 路径；`scripts/run-core-smoke.sh` 已生成并核验 360×220 PNG。
- Swift → `CoveCore` → ObjC++ → MuPDF 端到端测试输出 `1 page(s)`；缺失文件通过 `NSError` 返回，无崩溃。
- Release App 为 universal，ad-hoc 签名有效，entitlements 为空（无 `get-task-allow`）。
- 遗留：GitHub 下载 Brotli 持续失败，P0 暂设 `brotli=no`；P2 前需恢复 WOFF2 支持。当前 App 约 78MB，未达到 25MB 预算，后续需做体积分析与裁剪。

构建脚本要点：

```sh
MUPDF=third_party/mupdf
for ARCH in arm64 x86_64; do
  make -C "$MUPDF" build=release OUT="$PWD/build/mupdf/$ARCH" \
    XCFLAGS="-arch $ARCH -mmacosx-version-min=13.0" \
    XCXXFLAGS="-arch $ARCH -mmacosx-version-min=13.0" \
    XLDFLAGS="-arch $ARCH -mmacosx-version-min=13.0" \
    HAVE_X11=no HAVE_GLUT=no HAVE_CURL=no
done
lipo -create build/mupdf/arm64/libmupdf.a build/mupdf/x86_64/libmupdf.a \
  -output build/mupdf/universal/libmupdf.a
# libmupdf-third.a 同理
```

**重要**：变量名（`XCFLAGS` / `XCXXFLAGS` / `OUT` / `HAVE_X11`）在不同 mupdf 版本间会漂移。动手前先 `grep -n 'XCFLAGS\|^OUT\|HAVE_X11' third_party/mupdf/Makefile` 确认，不要照抄。

### P1 — 能读（核心体验）

任务：

1. `CoveDocument`：`fz_new_context` → `fz_register_document_handlers` → `fz_open_document`，ObjC++ 内用 `fz_try/fz_catch` 全包，错误转 `NSError`。
2. `CoveRenderScheduler`：固定线程池 + 按可见优先级的任务队列 + 代际号。
3. AppKit 连续滚动：
   - `NSScrollView` + flipped `documentView`
   - 每页一个 `CALayer`，`contents = CGImage`
   - 未渲染页先画浅灰占位 + 页号
4. 打开方式：拖拽 / `application:openFile:` / 命令行参数 / Finder "打开方式"。
5. 缩放（`Cmd +/-/0`、`NSScrollView.allowsMagnification`）、旋转、适应宽度/页面。

验收：

- 100 页 PDF 冷启动到首屏 < 500ms（M1，Release）
- 快速拖动滚动条不白屏、不闪回旧页
- 缩放后文字清晰（按新 zoom 重渲染，不是放大低清位图）
- 内存峰值 < 500MB

P1 实施记录（2026-12-07）：
- 代码已实现：`CoveDocument` 页面尺寸/CGImage 渲染、双 worker 独立 context/document、优先级队列与代际丢弃、连续滚动页面层、占位页、缩放/旋转/适应宽度与页面、触控板 pinch 重渲染。
- 已接入 Cmd+O、拖拽、命令行路径、`application:openFile:` 和 Finder 文档类型；键盘导航集中在 `CoveKeyHandler`。
- 自动验收通过：2×/90° CGImage 输出为 440×720 且图像正确；100 页 fixture 打开约 1.7ms、首次渲染约 4.6ms；scheduler 4 页渲染与旧代际取消通过；Release universal 构建和 ad-hoc 签名通过。
- 仍需人工 GUI 验收：快速滚动视觉表现、实际窗口缩放清晰度、拖拽/Finder 交互和内存峰值。未运行自动化 GUI，不提前宣称这些项目完成。

### P2 — 好用（缓存、搜索、导航）

任务：

1. `CovePageCache`：位图 LRU（按字节淘汰）+ display list 缓存 + 邻页预取（±2）。
2. 缩放级别量化（如 0.25 为步长）以提高缓存命中率。
3. 搜索：`fz_new_stext_page_from_page` + 命中矩形 → 滚动定位 + 半透明高亮框。
4. 目录（`fz_load_outline`）、内链跳转（`fz_load_links`）、文本选择（复制）。
5. 记住每份文档的上次阅读位置（`~/Library/Application Support/Cove/recent.json`）。
6. 多格式接入：CBZ / EPUB / FB2 / 图片。

验收：

- 1000 页文档滚动流畅，内存不随页数线性增长
- 搜索 500 页文档 < 1.5s，命中可跳转
- 关闭再打开，位置还原到同一页同一偏移

### P3 — 像个工具（标签页、快捷键、设置）

任务：

1. 标签页（`Cmd+T` / `Cmd+W` / `Cmd+Shift+[ ]`），会话恢复。
2. `CoveKeyHandler`：单一入口分发快捷键，见 §11。
3. 设置窗口：默认缩放、背景色（白/米黄/深灰）、单页/双页/连续、是否记住位置。
4. 全屏（`F11` 或 `Ctrl+Cmd+F`）、演示模式（隐藏全部 chrome）、夜间/深色主题。
5. 状态栏：页码 / 总页数 / 缩放百分比，可隐藏。
6. 打印（`NSPrintOperation` + mupdf 渲染），低优先级。

验收：

- 全程不用鼠标能完成：打开 → 翻页 → 搜索 → 跳转 → 关闭
- 关掉再开，标签页与位置全部恢复

### P4 — 补齐格式与打磨

1. DjVu（DjVuLibre，独立 `CoveDjVuDocument` 实现同一协议）
2. 旋转 / 裁剪边距 / 反向阅读（左右页对调，Sumatra 有）
3. 自动滚动（可调速）
4. 页面缩略图侧边栏
5. 最近文件、书签

### P5 — 发布

1. 图标（用 `ImageGen` 生成候选，再手调成 macOS 圆角图标规范）
2. `README.md`（含截图、构建说明、AGPL 声明）
3. Developer ID 签名 + notarize + staple，出 `.dmg`
4. Homebrew cask
5. Sparkle 自动更新（注意：更新源也要开源，别放私有二进制）
6. 官网一页（可复用 `ankopala.com` 的子路径）

---

## 9. 已知坑（每条都是真会卡住你的）

| 现象                | 原因                                                          | 对策                                                            |
| ----------------- | ----------------------------------------------------------- | ------------------------------------------------------------- |
| 偶发崩溃、栈被破坏         | `fz_try/fz_catch` 是 setjmp/longjmp，穿过 ObjC ARC 或 Swift 栈帧会崩 | 所有 mupdf 调用封在 ObjC++ 的单个函数内，catch 后转 NSError；中间不放需要 ARC 释放的对象 |
| 多线程渲染崩溃           | `fz_context` 不是线程安全的                                        | 每个渲染线程 `fz_new_context` 独立一份；共享缓存靠 ObjC 层加锁                   |
| 快速翻页时画面倒退         | 旧渲染任务后到                                                     | 任务带 gen，回来时比对，过期直接丢                                           |
| 内存暴涨              | `fz_pixmap` 留在 mupdf 堆里被缓存                                  | 转成 `CGImage` 后立刻 `fz_drop_pixmap`，缓存只持 CGImage                |
| Universal 库只有一半架构 | 两次 make 复用了同一个 `OUT` 或中间产物                                  | 每个 arch 独立 `OUT`，构建前 `make clean` 或换目录                        |
| EPUB 中文断行诡异       | MuPDF 的 HTML/CSS 引擎对 CJK 断行、标点挤压支持弱                         | 接受现状做 P2；改善需改 mupdf 排版或换引擎，**不要在 P2 阶段纠缠**                    |
| 公证失败              | 静态库里的 mupdf 有 `get-task-allow` 或未签名 dylib                   | 全部静态链接，`codesign --deep` 后 `spctl -a -vv` 验证                  |
| 大 PDF 首屏慢         | 首屏前就预取太多页                                                   | 首屏只渲染可见页，预取延后 200ms 再启动                                       |

---

## 10. 性能预算（M1 MacBook Air，Release）

| 指标               | 目标      | 测量方法                               |
| ---------------- | ------- | ---------------------------------- |
| 冷启动到可交互          | < 300ms | 打点 `applicationDidFinishLaunching` |
| 打开 100 页 PDF 到首屏 | < 500ms | 打点                                 |
| 单页渲染（100%，A4）    | < 40ms  | 打点                                 |
| 滚动时掉帧            | 0 帧     | Instruments / Core Animation       |
| 500 页文档内存        | < 500MB | Activity Monitor                   |
| app 包体积          | < 25MB  | `du -sh`                           |

---


## 11. 快捷键基线（草案，待与 SumatraPDF 对齐）

这一层是 Sumatra 最值钱的部分，先定基线，之后可对照 Sumatra 文档微调。

| 键                                 | 动作             |
| --------------------------------- | -------------- |
| `Space` / `Shift+Space`           | 下翻一屏 / 上翻一屏    |
| `j` / `k` 或 `↓` / `↑`             | 小幅滚动           |
| `n` / `p` 或 `PgDn` / `PgUp`       | 下一页 / 上一页      |
| `g` / `G` 或 `Home` / `End`        | 首页 / 末页        |
| `Cmd+F` / `Cmd+G` / `Cmd+Shift+G` | 搜索 / 下一个 / 上一个 |
| `Cmd +` / `Cmd -` / `Cmd 0`       | 放大 / 缩小 / 实际大小 |
| `Cmd+9`                           | 适应宽度           |
| `Cmd+8`                           | 适应页面           |
| `Cmd+T` / `Cmd+W`                 | 新标签 / 关标签      |
| `Cmd+Shift+]` / `[`               | 下/上一个标签        |
| `Ctrl+Tab`                        | 切换标签           |
| `Cmd+O`                           | 打开             |
| `F11` 或 `Ctrl+Cmd+F`              | 全屏             |
| `Cmd+,`                           | 设置             |
| `Esc`                             | 关全屏 / 取消搜索     |
| `Cmd+Shift+←/→`                   | 逆时针/顺时针旋转 90°  |

实现要求：单一 `CoveKeyHandler`，先匹配自定义表，再交给 AppKit 默认处理；不要在多个视图里各写 `keyDown`。

---

## 12. 待确认事项（接手时先问用户）

1. **"Cove" 是否有同类 app 占用？** 需要搜 Mac App Store / GitHub / USPTO 商标库。若被占，备选：`Islet`、`Cove Read`。
2. **域名**：`cove.app` / `getcove.app` 是否可注册（不阻塞开发）。
3. **图标风格**：极简黑白灰（符合用户既有审美），还是暖色调？建议先做黑白灰。
4. **是否需要命令行工具** `cove-cli`（渲染/转图/取文本）？如果顺手可以加，Sumatra 没有但对开源项目有加分。
5. **EPUB 中文排版**：接受 MuPDF 现状，还是愿意为它单独投入？（默认：接受）

---

## 13. 给接手会话的开场语

在新工作区粘贴：

> 读 `cove/roadmap.md`，从 P0 开始。第一步先确认 `third_party/mupdf` 能否构建出 universal 静态库，把 `scripts/build-mupdf.sh` 写出来并跑通。动手前先用 `grep` 看一下 mupdf 的 Makefile 里 `XCFLAGS` / `OUT` / `HAVE_X11` 这些变量名到底是什么，不要照抄文档里的名字。跑通后再进 P1。

如果只想先看效果：

> 读 `cove/roadmap.md`，直接做 P1 的最小可运行版本：能打开一个 PDF、连续滚动、键盘翻页。缓存和预取先不做。

---

## 14. 参考资料

- SumatraPDF 源码：<https://github.com/sumatrapdfreader/sumatrapdf> （GPLv3，只读参考，**不要抄代码**；重点看 `src/DisplayModel.*`、`src/EngineMupdf.*` 的设计）
- MuPDF 源码与文档：<https://github.com/ArtifexSoftware/mupdf>
- MuPDF 示例（`docs/examples/`，含 `draw-device.c`、`multi-thread.c`，P0 阶段必读）
- 有意思的历史：2014 年 FSFE 因非自由 unrar 撤销对 SumatraPDF 的自由软件推荐，3.0 版换成自由替代后恢复——这就是 D8 的来由。

---

## 附：项目命名逻辑备忘

SumatraPDF 的作者明确说过，选 "Sumatra" 既不是致敬苏门答腊岛也不关咖啡，**没有特定理由**——他刻意让名字不描述功能，只承担记忆点。

对 Cove 的启示：名字不描述格式或功能（别叫 xxxPDF / xxxReader），否则多格式一上就自相矛盾。Cove 描述的是"读书时的状态"——退到一个安静的角落。状态不会因为加功能而过时。

