# PicPicker

**macOS 原生智能选片工具** —— 递归扫描照片文件夹，自动找出重复连拍、挑出每组最佳、标记问题照片，提供图形审阅界面与命令行批处理。全部推理在本机完成，照片不上传。

`V10.1` · macOS 15+ · Swift 6 · Apple Silicon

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

### V10.1
- 融合 V8.0.2 像素层指标（曝光/色调/清晰度/色彩/噪声/dHash/缩略图签名）到后端，后端一次返回完整结果，Swift 直接复用、跳过重复计算；缩略图 448px 传输优化。

### V10
- 本地视觉加速后端（SCRFD + ArcFace + phash，ONNX Runtime CoreML EP），`--backend` 启用，后端不可用自动回退 Apple Vision。

### V8.0
- 安全加固（路径校验、CSV 公式注入、XMP 转义、终端控制字符）；逻辑修正（人工选择恢复、keep 语义、删除确认数量）；并发修正。
- 三层评分与评分可解释；场景识别；连拍时序；个人偏好学习；增量扫描与持久化；项目管理；工作流导出；统计；构图与 RAW 指标。

### V7.5 / V5 / V2.0
- 死黑/死白判定提速与边缘修正；EXIF 读取合并；预览机制；高像素 RAW；查重精度提升；审阅工作流。

## 许可

见 `LICENSE`。
