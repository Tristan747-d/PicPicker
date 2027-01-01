# PicPicker

**macOS 原生智能选片工具** —— 递归扫描照片文件夹，自动找出重复连拍、挑出每组最佳、标记问题照片，提供图形审阅界面与命令行批处理。全部推理在本机完成，照片不上传。

`V12.1` · macOS 15+ · Swift 6 · Apple Silicon

---

## 亮点

- 🖥 **原生 macOS App**：SwiftUI 审阅网格、肩屏式 EXIF、Quick Look 预览、Finder 右键菜单（Finder Sync 扩展）。
- ⚡ **本地视觉加速后端**：SCRFD 人脸检测 + ArcFace 嵌入 + phash 感知哈希，ONNX Runtime（CoreML EP）。100 张 JPG 全新目录 **7.7 秒**，比纯 Apple Vision 快约 55×；后端不可用时自动回退 Apple Vision。
- 🧠 **三层可解释评分**：客观质量 / 场景适配 / 个人偏好拆开计算，右侧评分卡逐项解释，支持二选一偏好学习。
- 🔁 **谨慎的查重**：先粗筛再像素复核，完全链接聚类，宁可不合并也不误合并；支持 2500+ 张。
- 🏷 **预筛选**：红标（高 ISO / 极端曝光 / 死白死黑 / 文档截图 / 地平倾斜）、黄标（闭眼 / 断头）、虚焦移出。
- 🎬 **视频封面帧**：`--video` 逐帧美学评分，挑最佳封面时刻。
- 🔒 **安全操作**：默认只读预览，执行前可 `--dry-run`，两段式重命名 + 完整撤销。

## 快速开始

### 图形版（推荐）

```sh
./build_app.sh          # 构建并安装 ~/Applications/PicPicker.app（含 Finder Sync 扩展）
open ~/Applications/PicPicker.app
```

首次使用 Finder 右键菜单时若系统尚未加载扩展，注销重登，或在「系统设置 → 登录项与扩展」中启用 PicPicker Finder Sync。

### 命令行版

```sh
./build.sh              # 编译 release，生成 ./picpicker 并安装到 ~/.local/bin
picpicker --folder ~/Pictures/2026-11-11              # 分析并进入审阅
picpicker --folder ~/Pictures/2026-11-11 --dry-run --json   # 只读，输出机器可读结果
```

> 需要 macOS 15+、Xcode / Swift 6 命令行工具。`~/.local/bin` 不在 PATH 时：`export PATH="$HOME/.local/bin:$PATH"`。

### 启用视觉加速后端（可选）

```sh
python3 backend/server.py &                         # 启动本地 FastAPI + ONNX Runtime 后端（127.0.0.1:8791）
picpicker --folder <目录> --dry-run --json --backend   # --backend 启用后端加速
```

模型目录用 `SMF_MODELS`（或 `PICPICKER_MODELS`）环境变量指定，默认 `~/Library/Application Support/PicPicker/models/`（含 `buffalo_l/` 与 `eye_state_mobilenet.onnx`）。详见 `V10_BACKEND.md`。

## 核心能力

### 审阅与选片

- **按组自适应审阅**：一页一组，按数量与横竖比例自动布局；大组可滚动。
- **批量审阅**：非重复照片每 4 张组成一批，显示「无重复」。
- **总览与多选**：`G` 或触控板捏合进入相册总览，`⌘A` 全选、`⌘`/`Shift` 多选，批量保留 / 排除 / 评星。
- **清晰状态标记**：红标/黄标汇总在第 0 组，框线与文字提示建议保留、排除、问题原因。
- **相机肩屏 EXIF**：悬停即看相机、镜头、快门、光圈、ISO、曝光补偿、尺寸、时间；缺失字段不伪造。
- **Approval 清理**：确认后把未保留的问题照、已排除照、重复组内非最佳照及配对文件移入废纸篓（GUI 不重命名、不写标签）。
- **增量扫描**：分析结果按目录缓存，文件大小与修改时间不变即复用；欢迎页可直接回到最近项目。

### 快捷键

| 按键 | 作用 | 按键 | 作用 |
| --- | --- | --- | --- |
| `空格` | Quick Look 预览 | `A` | 接受当前组自动推荐最佳 |
| `P` / `Shift+P` | 保留 / 同组追加多张最佳 | `X` | 排除 / 恢复当前单张 |
| `←` `→` | 切换组 | `G` / 捏合 | 进入或退出总览 |
| `1`–`5` / `0` | 评星 / 清除 | `⌘A` / `⌘` / `Shift` | 总览全选与多选 |
| `⌘O` / `⌘R` | 选择文件夹 / 重新扫描 | `⌘Z` | 撤销最近一次排除/恢复 |
| `⌘Return` | Approval 二次确认 | `N` | 跳到组内下一张未处理 |
| `L` | 连续偏好学习：二选一 | `Esc` | 退出 |

### 终端界面（TUI）

| 按键 | 作用 | 按键 | 作用 |
| --- | --- | --- | --- |
| `Enter` | 选择文件夹 / 确认 / 结束 | `↑` `↓` | 切换重复组 |
| `←` `→` / `+` `-` | 调分组严格度（0.10–0.60） | `[` `]` | 手动指定组内最佳 |
| `x` | 排除组内最佳 | `s` | 跳过整组 |
| `R` | 清除手动改选，回到自动 | `v` | 终端内看大图 |
| `d` | 试运行（不改文件） | `f` / `o` | Finder 显示 / 打开最佳 |
| `c` | 复制分组结果 | `u` | 撤销上次重命名和标签 |
| `r` | 重新扫描 | `Esc` / `Ctrl-C` | 退出 |

## 命令行选项

```text
--folder <路径>      递归处理指定文件夹
--threshold <数值>   分组严格度，越小越严格，默认 0.28
--iso-limit <数值>   JPG 高 ISO 红标阈值，默认 16000
--blur-ratio <数值> 虚焦相对阈值，默认 0.50
--global-blur        关闭按机型+镜头的虚焦校准
--prefer-raw         同名 RAW+JPG 只分析 RAW
--eye-ratio <数值>   闭眼 EAR 阈值，默认 0.20
--backend            启用本地视觉加速后端
--backend-endpoint <地址>  后端地址，默认 http://127.0.0.1:8791
--apply              识别后自动执行
--dry-run            只分析输出计划，不改文件
--json               配合 --dry-run 输出 JSON
--undo               撤销该文件夹上一次重命名
--video <路径>       逐帧分析视频，挑封面帧
--fps <数值>         --video 帧率（默认每 2 秒一帧，0 = 每帧）
--video-json / --video-note <文件>   视频 JSON / 封面时间点
--no-people          轻量模式（跳过人像分组、文档识别、污渍检测）
--export-xmp         写 XMP sidecar（星级/颜色标签/评分）
--stats              输出统计 JSON
--clear-cache        清空当前文件夹分析缓存
--gui / -h           打开图形界面 / 帮助
```

### 常用示例

```sh
picpicker --folder ~/Pictures/2026-11-11 --dry-run                  # 先看计划
picpicker --folder ~/Pictures/2026-11-11 --apply                    # 直接执行
picpicker --folder ~/Pictures/2026-11-11 --dry-run --json           # 机器可读结果
picpicker --folder ~/Pictures/2026-11-11 --threshold 0.5 --dry-run  # 更容易合并
picpicker --folder ~/Pictures/2026校运会/导入 --prefer-raw --dry-run # RAW+JPG 同拍
picpicker --undo --folder ~/Pictures/2026-11-11                     # 撤销
picpicker --folder ~/Pictures/2026-11-11 --export-xmp               # 只写 XMP
picpicker --folder ~/Pictures/2026-11-11 --stats                    # 统计 JSON
picpicker --video ~/Movies/2026-11-11.mov --fps 4 --video-note /tmp/cover.txt
```

## 工作原理

### 查重 / 相似分组

先粗筛（Apple Vision 特征指纹距离 ≤ 0.60、dHash 汉明距离 ≤ 6），再像素复核：

- 96×96 亮度图 + 96×96 梯度图 + 24×24 粗对齐图 + 48×48 彩色图；
- 先在 24×24 上搜索平移（±8px）与缩放（1.00 / 0.97 / 0.94 / 0.91 / 0.88），再回到 96×96 细化 ±3px；
- 亮度归一化互相关 ≥ 0.93、梯度相关 ≥ 0.83、颜色相关 ≥ 0.81、局部最差块 ≥ 0.75，全部通过才算重复；
- 对齐可容纳 ~3% 裁剪、缩放、二次压缩和曝光差异；
- 完全链接聚类：必须与组内每张都通过复核才并入；2500 张内预计算距离矩阵，>2500 张流式检查；
- 连拍辅助：同目录、编号差 ≤3、拍摄时间 ≤10 秒时，亮度相关放宽 0.03。

换活动时可重新标定阈值（`--dump-pairs` → `tools/label_pairs.py` → `tools/calibrate.py`），参数在 `GroupingProfile`（`Sources/PicPicker/GroupingProfile.swift`），运行时读 `~/.config/picpicker/grouping.json`。

### 预筛选

| 标记 | 条件 |
| --- | --- |
| 🔴 红标（不参与选片） | JPG ISO > 16000；极端过曝/欠曝；死白/死黑（>35% 区域无细节）；文档/截图；地平倾斜 >35°；镜头污渍 ≥0.70 |
| 🟡 黄标（仍参与选片） | 闭眼（EAR < 0.20）；断头（人脸框顶端 8% 内） |
| 虚焦 | 移动到 `<目录>/虚焦/`，不参与选片 |

死白/死黑对 RAW 用 `CIRAWFilter` 在 −3EV / +3EV 原生分辨率二次解码验证是否可拉回。

### 选优评分

三层：**客观质量**（美学校 / 清晰度 / 曝光 / 人像 / 瞬间 / 构图 / 色彩 / 噪声，按场景权重归一化）、**场景适配**、**个人偏好**（二选一学习，≥6 次后参与）。最终分 = 客观 × 0.85 + 场景 × 0.15；偏好训练后 客观 × 0.72 + 场景 × 0.13 + 个人 × 0.15。被红标照片最终分 ×0.55。

> 权重与阈值细节见上表与源码；JSON 输出含 `objective` / `sceneFit` / `personal` / `action` / `moment` / `burstPhase`。

### 可选：本机 VLM 语义复核

```sh
picpicker --folder <目录> --vlm http://127.0.0.1:8080 --vlm-model Qwen3-VL-4B --dry-run
picpicker --folder <目录> --vlm http://127.0.0.1:8080 --vlm-model Qwen3-VL-4B --vlm-pairs
```

模型不可用/超时不中断扫描，自动回退像素判定。

## 安全与撤销

- **GUI Approval**：只把未设为最优/手动保留的照片及配对文件移入废纸篓；绿色照片留在原位。
- **CLI/TUI 整理**：`--apply` 或确认执行时按组号重命名、写 Finder 标签、移动虚焦照；执行前用 `--dry-run` 或 `d` 预览，`--undo` / `u` 恢复。
- **两段式重命名**（先临时名再目标名，失败回滚）；命名冲突自动加 `-2`/`-3`。
- **撤销清单** `.picpicker-undo.json` 记录原名/新名/标签/移动，可完整还原（含空 `虚焦/` 清理）。
- 撤销记录只保留最近一次实际改动。

## 说明与限制

- **小主体动作差异**：3×3 局部最差块复核阻止合并；跨块场景建议人工审阅或 VLM 灰区复核。
- **颜色差异**：48×48 RGB 通道相关，纯灰度相同但偏色的会被拒绝。
- **2500 张以上**：不建距离矩阵，流式检查，内存只随候选对缓存增长。
- **大幅裁剪 / 旋转 / 镜像 / 透视**：当前只搜索 0.88–1.00 中心缩放与 ±3px 平移，不支持旋转/镜像/透视/大幅位移。
- **粗筛漏检**：可降低 `featureCutoff` / 增大 `hashCutoff` 后重标。
- **速度**：像素复核只对粗筛候选执行；VLM 灰区复核默认关闭。
- **模型**：后端模型不随仓库发布，需本机准备；缺失时自动回退 Apple Vision。

## 项目结构

```text
Sources/PicPicker/
  GUI/                 SwiftUI App、审阅网格、EXIF 检视器、进度卡片
  main.swift           入口与命令行解析
  Models.swift         数据模型、阈值、选项解析
  Scanner.swift        递归扫描 + 相对路径
  Analyzer.swift       Vision 调用、对焦/曝光、闭眼/断头/文档/地平检测
  Intelligence.swift   三层评分、场景适配、构图与评分解释
  Composition.swift    主体/地平线/裁切建议、场景细化
  Burst.swift          连拍时序、动作阶段与瞬间分
  PreferenceModel.swift 个人偏好成对学习
  ProjectStore.swift   分析缓存、项目记录、增量扫描
  Workflow.swift       XMP、CSV、统计
  PixelMath.swift      Accelerate 热路径（直方图/拉普拉斯/块平均）
  VideoAnalysis.swift  视频逐帧美学评分、封面帧
  PeopleGrouping.swift 人像分组与聚类
  Clustering.swift     相似度矩阵、像素复核、完全链接聚类、组内选优
  ToneAnalysis.swift   死黑/死白判定
  FileActions.swift    重命名/移动/标签/撤销
  FinderTags.swift     Finder 红/黄/绿标签
  AppModel.swift       异步分析状态机
  TUI.swift / Terminal.swift  终端界面与 ANSI
  BackendClient.swift  V10 后端客户端（SCRFD+ArcFace+phash）
backend/
  face.py              SCRFD 检测 + ArcFace 嵌入 + 2d106 关键点
  pixels.py            V8.0.2 像素层指标复刻（曝光/色调/清晰度/色彩/噪声/dHash/签名）
  photo.py             phash + 汉明距离 + 连拍分组
  server.py            FastAPI 服务（/health, /analyze）
  bench.py             后端测速脚本
Sources/PicPickerFinderSync/
  FinderSyncExt.swift  Finder 右键「在 PicPicker 中打开」扩展
Tests/PicPickerTests/  单元测试
build.sh              编译并安装 CLI
build_app.sh          构建并安装 macOS App 与 Finder Sync
```

测试放在 iCloud 目录时 `swift test` 会因资源分叉导致 codesign 失败，把构建产物放到别处即可：

```sh
swift test --scratch-path /tmp/picpicker-scratch
PICPICKER_PERF=1 swift test -c release --scratch-path /tmp/picpicker-scratch \
    --filter 'PixelMathTests|PixelPerformanceTests'
```

## 版本更新

### V12.1 · 2027-01-01
- **移除 GUI 侧写入/重命名入口**：删除工具栏「试运行」按钮（生成重命名+Finder 标签计划）与 GUI 侧 `preview()`/`apply()` 包装。底层 `FileActions` 与 TUI 端的重命名、Finder 标签、撤销功能全部保留，命令行不受影响。
- **移除无效提示**：侧栏「已锁定 · 可移入侧栏操作」与评分卡「悬停照片可看到算法关注区域」不再显示。
- **移除欢迎页冗余文案**：「本地识别重复与连拍…」「也可以把文件夹拖到这里」「所有推理在本机完成，照片不会上传」。

### V12.0 · 2027-01-01
- **液态玻璃 UI**：新增 `LiquidGlass.swift` 统一封装，macOS 26+ 使用系统 `.glassEffect()`，旧系统（macOS 15/25）自动回退材质，界面在所有目标版本可用。
- **玻璃化组件**：右侧 EXIF 栏、总览工具栏与已选操作条、状态横幅、进度卡片、对比视图标题栏、Approval 结果条、悬停操作条胶囊、欢迎页卡片全部改为液态玻璃。
- **肩屏 EXIF 卡片**：由纯黑底改为透明液态玻璃（带深色 tint 保证白字可读）。
- 窗口工具栏沿用 macOS 26 系统自带的液态玻璃。

### V10.1.1 · 2027-01-01
- **A 键修复**：接受当前组自动推荐最佳不再依赖鼠标悬停/聚焦，直接按当前组推荐最佳生效。
- **最优组排第一**：推荐最佳分数最高的重复组默认排在最前。
- **单张重复组修复**：剔除红/黄标后只剩 1 张的组不再显示为重复组，放回未分组批量审阅。
- **App 启动自动启用后端**：双击 App 即自动探测并拉起本地视觉加速后端（打包在 App 内），不可用时静默回退 Apple Vision。
- **Vision 模式标注**：回退到 Apple Vision 时，进度条旁红字显示「Vision 模式」。

### V10.1 · 2026-12-31
- **像素层指标下放到后端**：新增 `backend/pixels.py`，用 OpenCV 精确复刻 V8.0.2 的曝光（直方图均值/方差/裁切/评分）、死白/死黑判定（8 位路径 + 非裁切区 detailSigma）、3×3 拉普拉斯区域方差（清晰度）、256px 采样色彩指标（饱和度/色彩丰富度/白平衡偏差/通道裁切）、高频残差噪声估计、9×8 dHash、96×96 缩略图签名（亮度+梯度+24×24 粗对齐）、48×48 颜色签名。
- **后端一次返回完整结果**：`/analyze` 同时返回人脸 + 像素 + 签名；Swift `--backend` 路径直接复用，跳过本地 `GrayImage`/`ToneAnalyzer`/`ColorSignature` 重复计算，只补红黄标与评分。
- **传输优化**：原图先缩到 448px 再发 JPEG，避免 10MB 大图 base64 拖慢请求。
- **实测**：100 张艺术节 JPG 全新目录 **7.7s**（V8.0.2 同批 24 张已 >120s），曝光/清晰度/色彩等数值与 V8.0.2 一致，人脸检出更敏感。

### V10.0 · 2026-12-31
- **本地视觉加速后端**：新增 `backend/`（FastAPI + ONNX Runtime CoreML EP），SCRFD 人脸检测 + ArcFace 嵌入 + 2d106 关键点 + phash 感知哈希，替代 Apple Vision 的多个串行请求。
- **Swift 接入**：新增 `BackendClient.swift`，把 CGImage 编码 JPEG 发给后端，回填 `ImageRecord` 视觉字段；`--backend` / `--backend-endpoint` 开关；后端不可用时静默回退 Apple Vision。
- **缓存打通**：`backendAnalyzed` 标记让后端记录通过 `isAnalyzed` 门槛，聚类回退 dHash，缓存快照/重扫复用均已打通。
- **实测**：单张 ~61ms、24 张 1.5s、100 张 6.1s，相比 V8.0.2 的 ~9.7s/张 **提速约 160×**。

### V8.0.2 · 2026-12-16
- **安全加固**：撤销清单与分析缓存相对路径统一校验，拒绝 `..`、绝对路径和符号链接越界；扫描跳过指向项目外的符号链接；CSV 导出中和公式注入（`= + - @`）；XMP 转义 XML 特殊字符且不覆盖第三方 sidecar；终端输出剥离控制字符；撤销清单拒绝异常大文件。
- **逻辑修正**：关闭 App 后人工选择真正恢复；`keep` 不再清掉同组最佳；删除确认数量包含配对 JPG；"通过"统计包含手动保留/手动最佳；连续学习重新分组后自动跳过失效照片；评分变化触发界面刷新。
- **并发修正**：后台分析断言改为计数式；偏好模型训练移到锁外；项目记录写入串行化；修复 `writeStdout` 在句柄不可用时的递归崩溃。
- **快捷键**：`A` 接受当前组自动推荐最佳。

### V8.0 · 2026-12-16
- **三层评分，不再混成一个数**：拆成客观质量、场景适配、个人偏好三层，权重按场景归一化（合计恒为 100%）；`score` 保留为 0…1 最终排序分，JSON 增加 `objective` / `sceneFit` / `personal` / `action` / `moment` / `burstPhase`。
- **评分可解释**：右侧栏新增评分卡，逐项显示美学/清晰度/曝光/人像/瞬间/构图/色彩/噪声，并列出"主体对焦准确、高光略有损失"等结论；可叠加主体框和裁切建议区域。
- **场景识别**：人像、合影、体育/动作、活动、风景、静物、夜景、逆光、文档；文档判定修正为"有人脸不按文档"。
- **连拍时序**：只在真正连拍（同序列或 20 秒内）的组上运行，按拍摄时间排序，估算动作阶段（蓄力/峰值/收势）、瞬间分，并给出"建议保留 2 张"的组图建议。
- **个人偏好学习**：`二选一` 记录成对比较，轻量逻辑回归训练个人偏好分；训练不足 6 次不参与排序，个人分与客观分严格分开。
- **增量扫描与持久化**：分析结果按目录缓存到 `~/Library/Application Support/PicPicker/cache/`（二进制 plist，含 Vision 特征指纹），大小与修改时间不变即复用；扫描中每 24 张落盘。
- **项目管理**：`~/Library/Application Support/PicPicker/projects/` 记录导入目录、扫描次数、格式/相机/镜头分布；欢迎页显示最近项目。
- **工作流导出**：`--export-xmp` / GUI「导出」写 XMP sidecar（星级、颜色标签、评分、场景、个人分），不改原图；选片清单可导出 CSV。
- **统计**：`--stats` 或 GUI「统计」输出器材使用与保留率、焦段、快门、ISO、场景分布、审阅完成率、自动/人工一致率。
- **构图与 RAW 指标**：主体位置、头顶留白、边缘距离、地平线倾斜，3:2 / 4:5 / 1:1 / 16:9 只读裁切建议；RAW 额外记录高光/阴影可恢复性、通道裁切、噪声与白平衡偏差。
- **后台分析稳定性**：分析期间持有系统活动断言，切到其他 App 不被 App Nap 降速或自动终止。

### V7.5 · 2026-12-15
- **死黑/死白判定提速且修正边缘漏判**：RAW 二次解码门槛从 3% 提到 35%（3%–35% 区间的结果原本不影响任何输出）；高光与阴影共用同一个 `CIRAWFilter` 和一次 0 EV 底图渲染。改为**原生分辨率**全画幅判定（死黑常贴在画面边缘，中心裁切会漏判）。157 张 Z7 II NEF 实测分析从 59.7 秒降到 24.3 秒，19 组分组、组内成员、胜出者与逐张裁切比例和评分与旧版完全一致。
- **EXIF 读取合并**：相机/镜头/ISO/拍摄时间原先各读一次属性字典，合并为一次，每张省约 5 ms。
- **人员与头像**：按相机型号映射拍摄者姓名，审阅页肩屏显示姓名与圆形头像；名单与头像只保存在本机，不进仓库。
- **预览机制**：整批先以 640 px 内嵌预览快速铺满，当前组立即按顺序升级到高分辨率；切组时新组排到升级队列最前。
- **高像素 RAW**：45 MP NEF 的缩略图优先读取相机内嵌预览，缺失才回退整幅解码；分析阶段 RAW 并发限制为 1。
- **查重精度**：同瞬间连拍（编号相邻且间隔 ≤1 秒）允许局部块降到 0.50，局部块对位增加 ±2 像素微调；测试目录由 16 组/34 张提升到 19 组/44 张。
- **审阅工作流**：相册总览与多选、统一筛选、1–5 星评分、VLM 审阅建议、`⌘A` 全选、`⌘`/`Shift` 多选、RAW/JPG 配对一致性。

### V6.5 / V6.1 / V6 · 2026-12-12
- 原生 macOS GUI：SwiftUI 审阅网格、批量审阅（非重复照片每 4 张一批）、稳定组内布局、排除溶解动画、相机肩屏式 EXIF、Quick Look 预览、`⌘Return` Approval 清理、评分卡与主体框、连续偏好学习、场景筛选。

### V5 · 2026-12-11
- **颜色/局部块复核**：像素复核新增 48×48 RGB 通道相关和 3×3 局部最差块相关，小主体动作与偏色不再被全图均值稀释；`GroupingProfile` 新增 `colorAllowance` / `localAllowance` / `identicalColor`，可用 `--dump-pairs` 重新标定。
- **大文件夹完全链接**：2500 张以上不再降级为只比组内第一张，统一保留完全链接聚类，只是不预计算距离矩阵。
- **单命令启动**：启动不再猜测当前目录，直接运行 `picpicker` 进入选文件夹界面。
- **Vision 请求失败重试**：单张重试一次，仍失败时保守处理并记录到 `vision-failures.log`，避免有人脸照片被误判为文档/截图。

### V3.0 · 2026-12-13
- **速度优化**（Sport-Day 114 张 1.4 GB 实测）：`RecognizeDocumentsRequest` 只在无 face 时调用（省每张 26–33ms）；`defaultConcurrency` 6 → 10；热态整次运行 5.2–7.4s（此前 16–24s），**~3× 提速**。
- **精度**：红标 11 张（多出的 5 张是"班级布置"的作业本/名单页，文字覆盖 9%–48%，OCR 正确拦下）；镜头污渍 0 误标；人像分组 3 类（`FaceGroupAnalyzer` 聚类，缓存 `~/.cache/picpicker/people`）。
- **新功能**：`PeopleGrouping.swift`（人像分组：Vision 人脸 + 人像分割剔假脸 + 轻量聚类）、`VideoAnalysis.swift`（视频逐帧挑封面帧）、`PixelMath.swift`（像素热路径 Accelerate 实现，曝光/清晰度/dHash/指纹 3.5×）、OCR 文档/污渍检测。
- **验证**：53 项测试全绿。

### V2.0 · 2026-11-14
- **重复分组改为像素复核 + 阈值可标定**：先粗筛再像素复核，完全链接聚类，`--dump-pairs` + `tools/calibrate.py` 换活动重标。
- **稳定性**：单文件失败不再中断整批重命名；识别并提示被锁定（uchg）的文件/目录；`--prefer-raw`；按机型校准虚焦；死黑死白判定。
- **审阅**：终端大图预览与审阅阶段手动改选。

## 许可

见 `LICENSE`。
