<div align="center">

<img src="docs/screenshots/app-icon.png" width="112" height="112" alt="砚绘 InkStone 图标" />

# 砚绘 InkStone

**为 Apple 芯片 Mac 打造的原生 Metal 绘画应用**  
38 波段光谱颜料混色 · 亚毫秒级 GPU 笔刷引擎 · macOS 原生 Liquid Glass 工作区

[![Release](https://img.shields.io/badge/Release-v1.1.5-2563eb?style=flat-square)](https://github.com/aaronderek/InkStone-macOS-version/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Apple%20Silicon-111827?style=flat-square)](https://github.com/aaronderek/InkStone-macOS-version/releases/latest)
[![Tech](https://img.shields.io/badge/Swift%205-Metal%20%2B%20AppKit-f05138?style=flat-square)](#从源码构建与验证)
[![License](https://img.shields.io/badge/License-MIT-10b981?style=flat-square)](LICENSE)

[下载安装](#下载与安装) · [界面预览](#界面预览) · [核心特性](#核心特性) · [性能基准](#性能基准与引擎架构) · [常用快捷键](#常用快捷键) · [从源码构建](#从源码构建与验证)

<br />

<img src="docs/screenshots/studio-workspace.png" alt="砚绘 InkStone 画室工作区" width="92%" />

</div>

---

## 下载与安装

**v1.1.5 新增液化工具。** 在画室按 `Q`，即可推移线稿、调整局部轮廓或旋转纹理。[查看本版更新](docs/releases/v1.1.5.md)

安装包在版本发布后可从 [GitHub Releases](https://github.com/aaronderek/InkStone-macOS-version/releases) 下载。

| 安装包格式 | 适用场景 | 安装方式 |
| --- | --- | --- |
| **`InkStone-1.1.5-macOS-arm64.dmg`** | 推荐下载 | 双击挂载磁盘映像，将 `Inkstone.app` 拖入 `Applications`（应用程序）文件夹 |
| **`InkStone-1.1.5-macOS-arm64.zip`** | 压缩包直装 | 解压后将 `Inkstone.app` 拖入 `Applications`（应用程序）文件夹 |

### 系统要求

- **芯片**：Apple Silicon（M1 / M2 / M3 / M4 / M5 系列）
- **系统**：macOS 13.0 Ventura 及以上（在 macOS 26 / 27 上自动启用原生 Liquid Glass 控件外观）
- **数位板**：支持 Wacom macOS 驱动，直接读取 AppKit 平板压力、倾角与橡皮端接近事件；鼠标亦可恒定笔压流畅绘制

> [!NOTE]
> **首次启动说明（Gatekeeper）**  
> 本开源发行版采用本地自签名，尚未经过 Apple 公证（Notarization）。如果首次打开提示“无法验证开发者”或“已损坏”，可任选以下方式打开：
> 1. 在「应用程序」中按住 **Control** 点击（或右键点击）`Inkstone.app` → 选择 **打开**；或
> 2. 在终端运行以下命令移除隔离属性后正常启动：
>    ```sh
>    xattr -dr com.apple.quarantine /Applications/Inkstone.app
>    ```

---

## 界面预览

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/floating-panels.png" alt="悬浮工作区与自由停靠面板" />
      <br />
      <sub><b>悬浮工作区</b>：拖出颜色、笔刷设置、图层或笔刷库，收起侧栏也能专注作画</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/gallery-templates.png" alt="作品库、模板搜索与触控 ID 锁" />
      <br />
      <sub><b>作品库与模板</b>：堆叠整理、跨模板搜索、以及基于触控 ID / PBKDF2 的作品锁</sub>
    </td>
  </tr>
</table>

---

## 核心特性

### 🎨 光谱颜料混色（38 波段 Kubelka–Munk）
- 同一图层上用 **黄 + 蓝** 交叠自然呈 **绿**，**红 + 蓝** 交叠呈现丰富 **紫**，告别数码 RGB 混色发灰发暗的问题。
- 采用 38 波段反射率与 Kubelka–Munk 近似模型，并在红蓝交叠区间加入紫色校正。
- 画笔、涂抹（双轴锁定湿晕染）与 **柳叶笔（K）** 统一共用底栏「颜料混色」开关，也可随时切换回普通 RGB 叠色。

### 🖌️ 11 款出厂笔刷与真实手感

<div align="center">
  <img src="docs/screenshots/brush-proof.png" alt="砚绘出厂笔刷试色表" width="76%" />
</div>

<br />

| 分类 | 出厂笔刷 | 特点说明 |
| --- | --- | --- |
| **厚涂** | 19 号笔刷、硬边圆、扁平刷、实感鬃毛、喷枪 | 偏心钝三角尖可宽边铺面与尖角切边；鬃毛随笔压变化接触面积与毛束拖痕；喷枪采用距离补偿、钟形柔边衰减与 8-bit 抗断层抖动 |
| **素描** | 2H 结构铅笔、石墨铅笔、6B 石墨侧锋 | 支持倾斜侧锋铺灰与轻重压精细明暗过渡 |
| **质感** | 软炭条、干粉彩、干扫鬃毛 | 「炭笔颗粒」纸纹固定在画布上，每枚印记具备独立粉粒分布 |

- **独立压感开关**：大小、流量、不透明度三个压感开关可自由组合；自定义笔刷可在笔刷库「存为新笔刷」、改名或重置。
- **笔迹优化（独立分页）**：在检查器「笔迹优化」分页（支持独立悬浮）中分别开关与调节 **自适应平滑**（1–100%）与 **笔迹预测**（1–24 ms 实时预测预览，仅用于显示层，不污染实际落盘像素与撤销历史），新建与出厂预设默认双关。
- **外部笔刷导入与嵌套目录管理**：支持多选导入 `.abr`、`.sut`、`.brush`、`.brushset` 外部笔刷；支持自定义嵌套文件夹管理、按目录路径与名称快速搜索，并针对大型笔刷库优化预览缓存。
- **柳叶笔（`K`）**：沿轮廓快速铺色或削形，拖动时实时预览光谱混色与下层透出效果，按 `⇧K` 或使用 Wacom 橡皮端即可临时切换擦除。

### 🧱 图层、蒙版与参考图工作流
- **完整图层体系**：图层组折叠/拖拽归组（优化图层组展开箭头与可见性按钮间距）、剪切蒙版、透明像素锁定（`/`）、混合模式下拉悬停实时预览。
- **外部图片置入为图层**：支持通过菜单「文件 → 添加图片为图层…」或直接拖入画布将外部图片置入为独立图层，自动处理 EXIF 方向、等比缩放居中与单步撤销。
- **独立参考图浮窗**：从左侧工具栏或「视图 → 参考图」打开独立参考图浮窗，配备极简透明顶栏控件，支持窗口置顶切换、捏合缩放、拖拽平移与重启自动恢复快照。
- **非破坏性图层蒙版**：支持从选区生成、黑/白初始化、点击蒙版缩略图直接绘画/拉渐变、`⌥` 单击单独预览灰阶、`⇧` 单击停用、`⌘` 单击载入选区、反相与应用/合并。
- **精准选区与变换**：自由套索（`L`）、感知魔棒（`W`，拖动左右实时调节容差，支持连续选取 / 取样所有图层 / 平滑边缘 / 羽化与扩展）、自由变换（`⌘T`，移动 / 缩放 / 旋转 / `⌥` 斜切 / 水平垂直翻转 / 旋转 90°）。
- **液化（`Q`）** 在左侧「自由变换」上方选中液化，从底栏选择推移、膨胀、收缩或双向旋转。滑块、数值输入和 `[` / `]` 均可调整直径（8–1024 px）。推移跟随拖动，其他模式可按住持续作用。按 `Esc` 取消当前笔，抬笔后可逐笔撤销。

### 🌈 广色域、文件格式与作品保护
- **广色域工作流**：支持 **sRGB**、**Display P3**、**Adobe RGB** 色彩配置文件与色轮 / RGB / HSL / LAB 多模式取色。
- **无损工程与兼容导入导出**：原生 `.inkstone`（v2 稀疏分块无损格式，兼容读取 v1）保留全部图层、分组、蒙版与历史设置；支持分层 **PSD** 导入以及 PNG / JPEG / TIFF / HEIC / BMP / WebP 图片读写或导入。
- **脏画稿自动恢复与 Metal 命令异常保护**：未保存修改定期写入隔离恢复快照，异常退出后重启可选择恢复为草稿而不覆盖原文件；Metal 命令缓冲区异常时自动回滚进行中的笔迹并保护现有工程。
- **私密作品库**：支持作品堆叠管理、模板搜索与 **触控 ID + PBKDF2** 作品保险箱锁定。

---

## 性能基准与引擎架构

在 **Apple M5 Max（48 GB 统一内存）** 上以 `3000 × 4000` 画布、两层满幅绘画图层与一层纸张测试（每帧 2 个模拟笔输入样本，执行笔刷、脏块合成与 `2048 × 1800` 离屏显示并等待 GPU 完成；预热 8 帧后计时 120 帧）：

| 工具 | 笔尖尺寸 | P50 | P95 | P99 |
| --- | ---: | ---: | ---: | ---: |
| 硬边圆 | 64 px | 0.31 ms | 0.53 ms | 0.75 ms |
| 喷枪 | 128 px | 0.27 ms | 0.45 ms | 0.71 ms |
| 19 号笔刷 | 19 px | 0.26 ms | 0.42 ms | 0.69 ms |
| 实感鬃毛 | 70 px | 0.25 ms | 0.37 ms | 0.63 ms |
| 石墨铅笔 | 10 px | 0.21 ms | 0.31 ms | 0.39 ms |
| 双轴涂抹 | 96 px | 0.25 ms | 0.37 ms | 0.45 ms |
| 实感鬃毛 | 512 px | 0.27 ms | 0.49 ms | 0.60 ms |
| 双轴涂抹 | 512 px | 0.19 ms | 0.83 ms | 0.91 ms |

液化使用单独的推移测试。在同一台 M5 Max 的 3000 × 4000 单绘画层上，预热 10 次后计时 60 次，包含形变、图层合成和等待 GPU 完成。180、512、1024 px 三档直径的 P95 分别为 **0.56、0.47、1.22 ms**。屏幕呈现延迟与实体数位笔手感需在使用设备上测量。

- **256 × 256 稀疏分块引擎**：纯色整层与复制图层自动共享纹理，落笔后仅重算与合成触及块，优先渲染当前可视区域。
- **异步快照保存与分层撤销**：`⌘S` 基于固定画稿版本异步落盘，保存期间可继续绘制；最多保留 72 步历史并在内存紧张时将较早差分无损换页至有上限的临时磁盘缓存。

---

## 常用快捷键

<details>
<summary>点击展开完整快捷键对照表</summary>

<br />

| 操作 | 快捷键 |
| --- | --- |
| 画笔、橡皮、涂抹、吸管 | `B`、`E`、`S`、`I` |
| 柳叶笔、切换柳叶铺色/擦除 | `K`、`⇧K` |
| 套索、魔棒、移动、液化、自由变换 | `L`、`W`、`V`、`Q`、`⌘T` |
| 临时取色、画布平移 | 按住 `Option`、按住 `空格` 拖动 |
| 平滑缩放画布视图、切换缩放工具 | 按住 `Z` 上下/左右拖动、轻按 `Z` |
| 连续旋转画布视图、回正 | 按住 `R` 绕画布中心拖动、反斜杠 `\` |
| 视图水平 / 垂直翻转、旋转 ±15° | `F` / `⇧F`、`,` / `.` |
| 笔尖大小（8 次步进翻倍/减半）、不透明度 | `[` 和 `]`、数字 `1`–`9` 或 `0` |
| 降低 / 提高画笔硬度（每次 5 个百分点） | `⇧[`、`⇧]` |
| 交换前景与背景色、恢复黑白 | `X`、`D` |
| 适合窗口、实际像素、放大或缩小 | `⌘0`、`⌘1`、`⌘=` 或 `⌘−` |
| 新图层、复制图层、从当前层建立组 | `⇧⌘N`、`⌘J`、`⌘G` |
| 剪切蒙版、透明像素锁定 | `⌥⌘G`、`/` |
| 向下合并、合并可见图层 | `⌘E`、`⇧⌘E` |
| 载入图层像素选区 | `⌃` 或 `⌘` 点击图层缩略图 |
| 全选、取消选择、反选 | `⌘A`、`⌘D`、`⇧⌘I` |
| 剪切、复制、粘贴像素 | `⌘X`、`⌘C`、`⌘V` |
| 清除选区、以前景色填充 | `Delete`、`Option + Delete` |
| 确认或取消变换、撤销或重做 | `Return` 或 `Esc`、`⌘Z` 或 `⇧⌘Z` |
| 保存分层画稿、导出 PNG / JPEG | `⌘S`、`⌥⇧⌘E` |
| 打开笔刷库、显示笔刷参数 | `⇧⌘B`、`⌥⌘B` |
| 显示或隐藏检查器、搜索图库/模板 | `⌥⌘I`、`⌘F` |

</details>

---

## 从源码构建与验证

**前置要求**：Apple Silicon Mac、macOS 13.0+、Swift 编译器（命令行工具或 Xcode；纯系统框架 `AppKit` / `Metal` / `MetalKit` / `CryptoKit` / `SQLite3`，零外部包管理依赖）。

```sh
# 1. 编译 Inkstone.app（输出到仓库根目录）
./Scripts/build.sh

# 2. 打包发行版（生成 dist/InkStone-<version>-macOS-arm64.dmg、.zip 与 SHA256SUMS.txt）
./Scripts/release.sh

# 3. 运行自动化验证
./Scripts/build.sh --test --about       # 版本、版权与开源许可元数据校验
./Scripts/build.sh --test --interface   # 全量引擎 + 原生窗口交互测试
./Scripts/build.sh --test --liquify     # 液化像素、窗口交互与三档直径的性能测试
./Scripts/build.sh --test --workspace   # 工作区与浮动面板状态测试
```

> 应用图标源文件位于 [Resources/Inkstone.icon](Resources/Inkstone.icon)。在 Icon Composer 中修改后，可使用完整 Xcode 工具链运行 `./Scripts/build-icon.sh` 重新生成 `Assets.car` 与 `Inkstone.icns`。  
> 本仓库为 **InkStone macOS 桌面版**（`InkStone-macOS-version`）。

---

## 开源许可与致谢

- **项目版权与协议**：Copyright © 2026 TigerMaxxin · 基于 **[MIT License](LICENSE)** 开源。
- **第三方开源致谢**：
  - **[Spectral.js 3.0.0](https://github.com/rvanwijnen/spectral.js)**（MIT License · Copyright (c) 2025 Ronald van Wijnen）—— 提供 38 波段光谱反射率与 D65 积分查找数据，驱动砚绘的颜料混色着色器；许可全文见 [Resources/Spectral-LICENSE.txt](Resources/Spectral-LICENSE.txt)。
