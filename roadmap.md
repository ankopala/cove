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

P2a 实施记录（2026-12-08）：
- 新增 `CovePageCache`：每文档窗口独立、按 `CGImage.bytesPerRow × height` 计费的 96MB 字节预算 LRU；key 包含页码、0.25 步长 zoom bucket、旋转和屏幕 scale。双向链表前向指针为 weak，避免节点环。
- 阅读控制器可见页优先，前后各预取 2 页；缓存命中直接上屏，未命中走原有代际调度。离屏 page layer 释放图片引用，页码 `CATextLayer` 仅在预取范围内且无图片时懒创建。
- 页面 view 使用 layer-hosting（先赋 `CALayer` 再 `wantsLayer`），根文档不做 layer-backed；每个 MuPDF context 的 store 限制为 32MB（主文档 + 两个 worker 共 96MB）。
- 自动验收通过：LRU 命中/顺序/替换/淘汰/清空/缩放量化；Core 渲染、scheduler 与代际取消、120 次窗口 resize、140 次跨页滚动扫过 1000 页 fixture。
- 1000 页滚动最终峰值 RSS 413,319,168 bytes（约 394.2MiB），peak memory footprint 350,340,248 bytes（约 334.1MiB）；Release universal 构建和签名通过。
- 截至 P2a 尚未实现 display-list 缓存、搜索、目录、链接、文本选择、阅读位置恢复和多格式；复杂真实文档的视觉流畅度与内存仍需人工验收。

P2b 实施记录（2026-12-08）：
- `CoveDocument` 使用 `fz_new_stext_page_from_page` + `fz_search_stext_page_cb` 提取大小写不敏感命中；每次命中保留多个 quads 与原始 page bounds，C 回调动态收集数据，不让 ARC 对象生命周期跨入 `fz_try/fz_catch`。
- `CoveSearchSession` 使用单 worker 独立 document/context 顺序扫描；逐页主线程回调、代际取消和过期结果丢弃。取消在页面之间生效，不打断正在提取的单页。
- AppKit 搜索栏支持 ⌘F、⌘G/⇧⌘G、结果菜单、逐页进度与延迟输入搜索；首个命中自动定位，按命中纵向位置滚动，当前命中橙色/其他黄色半透明 quads 高亮。高亮仅挂可见页，并随缩放、旋转重算。结果菜单最多每 200ms 更新，完成时强制更新。
- 自动验收通过：英文 `MuPDF`、真实中文 PDF 的 22 处「雅安」、无命中与大小写测试、0/90/180/270° 坐标边界；2×/90° 英文和中文高亮 PNG 已实际查看且位置吻合。
- 500 页后台搜索含回调约 114.5–118.3ms（预算 1500ms），旧代际无回调；真实 AppKit 窗口完成第 500/1000 页跳转、结果切换、旋转和缩放；499 处结果的菜单/导航路径通过。
- 1000 页搜索窗口峰值 RSS 357,662,720 bytes（约 341.1MiB）；最终 1000 页滚动回归峰值 RSS 434,634,752 bytes（约 414.4MiB），均低于 500MB。Address Sanitizer 真实窗口搜索/高亮测试通过。
- 无文本层的扫描 PDF 需要 OCR，当前会返回无命中。display-list 缓存、目录、内链、文本选择、阅读位置恢复和多格式仍待后续阶段。
- Pinch 交互修正：手势中使用 `NSScrollView` 原生连续 magnification，不在每个事件量化 zoom、清图或提交渲染；结束/取消阶段恢复原生倍率为 1，按 viewport 锚点重排并只提交一次高清渲染。旧 `CGImage` 通过 `contentsGravity = .resize` 保留到新图到达。预览倍率下 viewport offset 必须乘回 magnification，避免提交后坐标偏移。
- `--reader-pinch-stress-test` 验证 60 帧预览零渲染、单次结束提交、锚点误差 0.0220（阈值 0.03）、缩小及未跨量化阈值不渲染；按钮缩放、搜索高亮、窗口 resize 与长文档回归一并复测。最终 1000 页滚动峰值 RSS 410,009,600 bytes（约 391.0MiB）。

P2c 实施记录（2026-12-08）：
- `CoveDocument` 新增 `fz_load_outline`、`fz_load_links`、`fz_resolve_link_dest`、原始 page bounds 和 `fz_highlight_selection` / `fz_copy_selection` 封装；目录树、链接 URI、目标页/坐标和选择文本均独立复制到 Objective-C 对象，C 缓冲区在转换后释放，不让 ARC 对象进入 `fz_try/fz_catch`。
- 新增可切换的层级目录侧栏（⌘Shift+D），首次打开时才加载 outline；页链接与 page bounds 仅在页面可见时加载。内链支持页码和 XYZ 目标定位，HTTP(S)/mailto 交给系统打开，其他外部 scheme 忽略。
- 鼠标拖拽支持单页内跨行选择，⌘A 选择当前页，⌘C 复制；选择 quads 与搜索高亮分层，旋转/缩放只重算显示坐标，仅保留一页选择。复制/全选保留 AppKit responder chain，不破坏搜索框文本编辑。
- 修正当前页判定为可见面积最大页，避免跨页滚动时页码停留于前一页；旋转后恢复当前页，避免页面长宽交换造成阅读位置漂移。
- 专用 3 页 fixture 验证嵌套目录、内部/外部链接、目标解析、整页文本和 0/90/180/270° 坐标往返。英文选择精确复制 `MuPDF`（5 UTF-8 bytes），真实中文 PDF 精确复制「雅安」（6 bytes）；2×/90° 选择高亮 PNG 已查看，英文不再误扩为整行，中文位置吻合。
- 真实 AppKit 窗口回归通过目录侧栏、链接 hit test、内链跳页、90° 旋转选择、剪贴板、全页选择和 resize；搜索（500 页含回调 125.1ms）、cache、scheduler、pinch（锚点误差 0.0222）、120 次窗口 resize 全部通过。Address Sanitizer 同路径通过。
- 1000 页滚动最终峰值 RSS 428,244,992 bytes（约 408.4MiB），peak memory footprint 354,501,880 bytes（约 338.1MiB）；Release universal 构建和签名通过。
- 当前选择一次限一页，扫描 PDF 仍需 OCR；display-list 缓存、阅读位置恢复和多格式仍待后续阶段。

P2d 实施记录（2026-12-13）：

- 关闭窗口或正常退出时按标准化文件路径原子写入 `~/Library/Application Support/Cove/recent.json`。恢复缩放、旋转后再定位，保存视口顶部相对当前页的有符号偏移和水平中心位置。首次打开、记录损坏或页码越界时适应宽度。
- 测试使用临时记录。双架构 Release 构建、阅读记录读写与位置换算、缓存、调度、500 页搜索和核心导航测试通过。
- 待桌面验收：`--reader-position-test` 与原有 pinch 测试在当前环境的 NSApplication 初始化阶段中止，尚未验证实际窗口关闭、重开及退出后的效果。测试命令见 README。
- 后续仍需处理 display-list 缓存及更多格式。当前按路径识别文档，改名或移动不会继承进度，异常退出不会保存本次位置。

P2e 实施记录（2026-12-13）：

- 每个渲染 worker 的独立 CoveDocument 按最近使用顺序保留 4 页绘制指令，缩放与旋转复用。淘汰和文档关闭时释放，构建或回放失败时回退到直接渲染。按页数限制，复杂文档仍需实际测量内存。
- 双架构 Release 构建、双线程调度、导航、1000 页连续渲染的 Address Sanitizer 测试通过。导航和矢量样本各 4 组旋转与缩放组合的 PNG 与旧版逐字节一致。
- 单线程 3 页循环变换共 120 次，三轮中位数：每页 1000 个矩形的样本 43.51 → 27.81 ms，简单样本 15.77 → 14.91 ms。矢量样本含后续顺序扫描的进程峰值 RSS 中位数 13.61 → 13.97 MiB。数据仅代表独立测试程序，窗口交互与整机内存待桌面验收。

P2f 实施记录（2026-12-13）：

- 新增 CBZ、EPUB、FB2 打开面板和 Finder 类型声明。可重排文档在各上下文统一为 A5、11 pt，缩放和调整窗口大小不重新分页。
- 修复 EPUB 双线程排版崩溃。MuPDF 的 HarfBuzz 分配器使用进程级上下文指针，因此所有独立文档都必须共用同一套 fz_locks_context 锁。修复后 EPUB 调度连续通过 30 轮。
- FreeType 通过 macOS Compression 解码 WOFF2，MuPDF 自身的 Brotli 编码仍关闭。已有构建需重新执行 scripts/build-mupdf.sh。双架构 Release 构建、签名和同一 EPUB 的嵌入字体前后对照通过。
- 已验证 CBZ 自然页序、EPUB 末章目录目标解析、EPUB/FB2 中文搜索和旋转高亮生成、PDF 调度和导航回归。MuPDF 对 EPUB 3.0 仍提示版本未知，复杂排版、Finder 关联和实际窗口交互待桌面验收。测试命令见 README。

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

P3a 实施记录（2026-12-13）：

- 使用 AppKit 原生标签页。⌘T / ⌘O 可多选文档，⌘W 关闭当前标签，⌘Shift+[ / ] 与 Ctrl+Tab / Ctrl+Shift+Tab 切换。重复打开同一路径会选中已有标签，支持将标签移至独立窗口。
- 正常退出时保存窗口分组、标签顺序和选中项至 session.json，按文档批量保存阅读位置至 recent.json。未指定文件启动时恢复会话，跳过已移走的文件。主动关闭的标签不参与恢复。
- 双架构 Release 构建、签名及独立会话读写测试通过，覆盖同名文件、缺失选中项、空会话、损坏记录与去重。当前环境在 NSApplication 注册阶段中止，尚需桌面运行 --reader-tabs-test，人工验证快捷键、拖动排序、拆分窗口及退出重启。

P3b 实施记录（2026-12-13）：

- 阅读导航键由 CoveKeyHandler 集中匹配。PgUp/PgDn 按页，空格按屏。搜索输入、目录及跳页对话框保留原生按键处理。支持 ⌘L 跳页、⌘+ 放大、Ctrl+⌘F 或 F11 切换全屏。阅读区 Esc 先关搜索再退出全屏。
- 增补文本框剪切、粘贴菜单。修改查询后立即按 ⌘G 或 ⇧⌘G 会启动新搜索。⌘, 留待 P3c 设置窗口接入。
- 双架构 Release 构建、签名、键盘映射、页码边界和后台搜索测试通过。窗口搜索测试在系统注册应用时中止，真实按键、输入法、菜单焦点和全屏切换待桌面验收。

P3c 实施记录（2026-12-13）：

- ⌘, 打开原生设置窗口。默认缩放可选适应宽度、适应页面和 100%。有有效阅读记录时优先恢复原缩放。适应缩放按当前页面尺寸向下取档，避免四舍五入造成溢出。
- 页面周围的背景可选系统、白色、米黄、深灰，实时应用到所有阅读窗口，保留原文档颜色。记住位置和恢复会话分别控制对应记录的读写，关闭不会删除旧记录。使用 UserDefaults 保存偏好，支持恢复默认值。
- 双架构 Release 构建、签名、独立偏好存取与横竖版缩放测试通过。真实设置窗口、跨标签联动与重启效果待桌面验收。单页、双页和连续模式的选择留给 P3d。

P3d 实施记录（2026-12-13）：

- ⌘1 连续、⌘2 单页、⌘3 双页。View 菜单切换当前标签，Settings 设定默认布局。启用阅读位置记忆时按文档保存布局，旧记录按连续模式恢复。
- 双页按 1–2、3–4 配对，奇数末页居中。适应宽度与页面按整组计算，页键整组翻动，搜索、目录和链接按目标页切换。单页和双页支持空格或滚轮到边界翻页。
- ⌘Shift+P 进入黑底单页演示，方向键、空格、鼠标左右键翻页，Esc 返回阅读器。演示复用原窗口渲染队列。
- 双架构构建、签名、布局几何与 1–101 页双页遍历、偏好、历史、按键映射、调度与核心导航测试通过。--reader-layout-test 在 NSApplication 注册时中止，真实布局切换、滚轮手感、搜索定位和全屏演示进出仍待桌面验收。

P3e 实施记录（2026-12-13）：

- 界面外观可选跟随系统、浅色或深色。⌘Shift+N 独立切换夜间阅读，滤镜仅作用于页面位图，保留搜索和选择覆盖层的颜色，图片与漫画也会变色。演示使用原色。
- ⌘/ 切换底部状态栏，显示布局、当前页或双页范围、总页数及缩放。隐藏时页码和缩放回到窗口标题。View 菜单与设置同步到所有标签。
- 双架构构建、签名、偏好持久化和颜色矩阵样本测试通过。当前环境的 Core Image 无法渲染无滤镜对照图，跳过像素测试。窗口测试在 NSApplication 注册阶段中止，需桌面验证实际滤镜、搜索高亮、缩放预览与状态栏切换。

P3f 实施记录（2026-12-13）：

- File → Print…（⌘P）接入 NSPrintOperation，按原始文档页码分页，支持预览、选页、纸张和方向。沿用当前旋转，按可打印区域居中等比缩放。双页布局、夜间显示和临时高亮不进入打印内容。
- 按需经 MuPDF 光栅化，目标 300 dpi，限制约 1600 万像素和 8192 像素长边。通过系统打印保存的 PDF 为图像页，不保留文本层和链接。
- 双架构 Release 构建、签名与 scripts/run-print-smoke.sh 通过。内存 PDF 回读验证非首页起印、乱序页码、四个旋转方向、非对称留白、无边距和大纸张。尚待桌面验证系统面板、选择范围、取消及真实打印机输出。

### P3.5 — 性能与稳定性

P3.5a 长文档滚动（2026-12-13）：

- 连续模式保留全部页面尺寸与位置，按纵向二分查找可见页。仅为可见页及前后各两页创建视图，离开范围后移除，链接和页边界缓存也随之清理。单页和双页模式只在当前页组内创建视图。
- 1000 页混合尺寸、4000 个视口的可见页及当前页与全量扫描一致。一次本机优化构建中，三轮整批可见页查询的中位耗时由 7.620 ms 降至 0.316 ms。该测试不含排版、渲染和窗口绘制。
- 独立 AppKit 视图测试通过，1000 页文档仅一页可见时最多挂载 5 个页面视图，覆盖复用、跳转和切换布局。双架构 Release 构建、签名检查、调度、搜索、缓存和核心导航测试通过。
- 完整窗口滚动的峰值内存、帧率与捏合体验待桌面验收。双架构发布包约 79.5 MiB，仍超出预算，暂时保留内嵌中文字体。

P3.5b 发布包瘦身（2026-12-14）：

- Xcode 目标把原版思源宋体 TTC 和许可证放进应用资源目录，两种架构共用一份。首次创建 MuPDF 上下文前映射字体，保留原来的语言与子字体选择。独立核心测试仍使用静态库内嵌字体。升级 MuPDF 时需复查 noto.c 的内部字体表。
- Release 移除可执行文件的符号，保留独立 dSYM。双架构应用占用从 81,412 KiB 降至 55,524 KiB（减少 31.8%）。其中原版 TTC 约 23.7 MiB，可执行文件约 30.5 MiB，仍超过 25 MB 预算。
- Debug 和 Release 双架构构建通过，Release 签名及两套 dSYM UUID 已核对。arm64 和 Rosetta x86_64 下简中、繁中、日文、韩文 EPUB 搜索通过，各自与 P3.5a 渲染的 PNG 逐字节一致。PDF 导航、调度、500 页搜索以及 CBZ、EPUB、FB2 测试通过。

P3.5c 启动、首张位图与内存基准（2026-12-14）：

- 新增 scripts/benchmark.py。下表为本机 arm64 Release、1× A4 合成 PDF、单文档顺序渲染，每组 5 个新进程，未清空系统文件缓存。时间取中位数，RSS 为各进程峰值。矢量样本每页额外绘制 1000 个矩形。

| 样本 | 进程创建至首张位图 | 首次渲染 | 全文渲染 | 峰值 RSS 中位数 / 最大值 |
| --- | ---: | ---: | ---: | ---: |
| 100 页 | 7.49 ms | 0.70 ms | 13.14 ms | 112.3 / 112.3 MiB |
| 500 页 | 8.66 ms | 0.70 ms | 50.34 ms | 112.7 / 112.7 MiB |
| 100 页矢量 | 8.06 ms | 1.02 ms | 41.92 ms | 112.8 / 112.9 MiB |
| 500 页矢量 | 9.26 ms | 0.99 ms | 190.30 ms | 113.2 / 166.3 MiB |

- 500 页矢量组有一次 RSS 达 166.25 MiB，原因待查。所有样本结束时位图缓存均在 96 MiB 上限内。
- --desktop 测量启动回调及首屏可见页位图全部就绪后的窗口提交。当前环境在 NSApplication 注册时终止，尚未实测。核心结果不代表完整窗口冷启动、首屏或滚动内存预算达标。

### P4 — 补齐格式与打磨

1. DjVu（DjVuLibre，独立 `CoveDjVuDocument` 实现同一协议）
2. 旋转 / 裁剪边距 / 反向阅读（左右页对调，Sumatra 有）
3. 自动滚动（可调速）
4. 页面缩略图侧边栏
5. 最近文件、书签

P4a DjVu 基础阅读（2026-12-14）：

- 新增 CovePageSource 协议和独立 CoveDjVuDocument。通过 CoveDocument 接入阅读窗口、后台渲染、缓存和打印路径。按 DPI 换算页面尺寸，保留原始方向并叠加用户旋转。打开面板和 Finder 类型声明已加入 .djvu 与 .djv。
- 首次构建需在 MuPDF 之后运行 scripts/build-djvu.sh。锁定 DjVuLibre 3.5.30.1 和 SHA-256，构建 arm64 / x86_64 静态库。发布包含上游许可和版权声明，约 55.6 MiB。
- 支持独立单页、单文件多页合订本。暂不支持外部分卷、文本搜索和选择、目录与链接。每个工作线程向解码器提供完整文件，大文件内存仍需测试。
- Release 双架构构建与签名检查通过。单页、合订本、四向旋转像素比对、双倍缩放、并发渲染、损坏输入和 Rosetta 渲染通过。Finder 与实际窗口交互待桌面验收。

P4b 反向双页与手动裁边（2026-12-14）：

- ⌘4 进入 Two Pages (RTL)，较小页码在右侧，保留文档页序、双页分组、跨页导航与末页居中。支持设为默认布局。
- View → Crop Margins 可按每边 5%、10%、15% 固定比例裁切或关闭。重新适配页面，按文档记忆，兼容旧记录。不修改文件、打印或演示内容。未实现自动识别白边。
- 完整位图留在缓存中，阅读视图裁切位图和标注。鼠标命中、选区、内部跳转和搜索定位按完整页面坐标换算。被遮挡的搜索结果提示 Cropped。
- 混合尺寸双页、历史兼容、页面索引、独立 AppKit 视图四向旋转和裁边坐标往返测试通过。真实菜单、拖选、点击链接与搜索提示仍需桌面验收。

P4c 可调速自动滚动（2026-12-14）：

- 在阅读区按 A 或通过 View 菜单启动和停止。每个标签页独立选择 15、30、60、90、120 pt/s，默认 30。运行中用 [ 和 ] 调速，状态栏或窗口标题显示速度。
- 连续模式到底停止。单页和双页模式在底部停留一个视口的阅读时间，再按原文档顺序翻页。按实际经过时间累计小数位移，延迟回调最多补 100 ms，等待可见页位图超过 15 秒则停止。
- 空格、Esc、鼠标操作、调整窗口和失去焦点时停止。不会保存运行状态。双架构 Release、签名、模拟计时、按键、页面视图、调度和 DjVu 回归通过。实际桌面滚动流畅度与标签页焦点切换尚待验收。

P4d 页面缩略图侧边栏（2026-12-14）：

- View → Page Thumbnails（⌘⇧T）与目录共用左栏，选中缩略图跳页，正文页码改变时同步选中行。切换面板时按原阅读位置和缩放恢复视口。
- 复用表格行，仅请求可见页和前后各一页。预览保留完整原页和原色，跟随旋转。每个打开的缩略图面板独立使用一个渲染线程和 8 MiB 位图缓存，切换目录或关闭时释放。
- 双架构 Release 与独立 1000 页测试通过，覆盖过期请求、邻页预取、缓存复用、旋转尺寸和释放。桌面布局测试已加入选页与侧栏切换，窗口交互仍待实测。

P4e 最近文件与书签（2026-12-14）：

- File → Open Recent 使用 macOS 最近文档列表，重名时显示父目录。仅显式打开成功时登记，会话恢复和自动化测试不登记。Clear Menu 独立于阅读历史和书签。
- ⌘D 添加或移除当前页书签，页码旁显示星号。Bookmarks 按页码列出当前文档的书签，支持重命名和跳转，恢复页内位置、缩放、旋转、布局与裁边。
- bookmarks.json 按标准化文件路径独立保存，每页一个。关闭自动记忆阅读位置仍可使用书签。文档缩短后隐藏越界书签，损坏的书签文件不会被后续编辑覆盖。
- 双架构 Release 与签名通过。历史、会话、同名文档隔离、排序、重命名、越界和损坏保护测试通过。实际系统最近列表、菜单和跨窗口跳转待桌面验收。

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
| `Cmd+Shift+N`                     | 夜间阅读 |
| `Cmd+/`                           | 显示或隐藏状态栏 |
| `Cmd+1/2/3`                       | 连续、单页、双页 |
| `Cmd+P`                           | 打印活动文档 |
| `Cmd+Shift+P`                     | 演示模式 |
| `Cmd+L`                            | 跳到指定页         |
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

