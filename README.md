<div align="center">
  <img src="Assets/AppIcon_preview.png" width="128" height="128" alt="Photo Manager Icon" />
  <h1>Photo Manager</h1>
  <p>macOS 原生离线 AI 照片一站式管理工具（纯 Swift / SwiftUI · 零第三方依赖 · 对接本地 Ollama）</p>
</div>

## 功能特性

1. **多图库与移动硬盘支持**：
   - 支持管理本地文件夹与外置移动硬盘（`/Volumes/...`）；
   - SQLite 索引与缩略图缓存存于 Mac 内置 SSD，拔盘离线仍可检索，遇只读 NTFS 分区自动锁定写入保护。
2. **图库浏览与多维筛选（`Cmd + 1`）**：
   - 基于 Apple `ImageIO` 原生硬件解码缩略图（支持 JPEG / PNG / HEIC / WebP 及 `.nef` 等 RAW 格式）；
   - 支持主类别、年份、画质、场景、活动、光线、时间来源、重复角色组合筛选、多关键词空格组合秒搜、`空格键` QuickLook 原图预览与右侧即时修标。
3. **AI 智能找图（`Cmd + 2`）**：
   - 支持自然语言口语描述找图，通过本地 Qwen 完成「意图扩词 → 全库多维召回 → 语义精排与推荐理由」；
   - 支持一键调用 **Qwen-VL 逐张看图复核**，真实观察像素级细节并实时重排。
4. **原生纯图片增量扫描 & AI 打标（`Cmd + 3`）**：
   - 严格只索引图片与 RAW，自动跳过视频、压缩包、`._*` 隐藏文件及 `.photoslibrary`；
   - 流式 `CryptoKit` SHA-256 + 64-bit dHash 智能去重聚类留高清；仅对高清主图调用本地 Ollama 视觉模型打标并自动同步同组副本，支持断点续跑。
5. **重复对比与安全隔离（`Cmd + 4`）**：
   - 并排对比重复组分辨率/大小/拍摄时间，手动切换主图，安全移入 `_待清理副本/`（绝不直接删除，支持一键还原）。
6. **智能批量重命名（`Cmd + 5`）**：
   - 默认按 `YYYYMMDD_HHMMSS_简短内容概括.扩展名` 批量重命名（无 EXIF 直接使用修改时间不加前缀）；
   - 支持规则瞬时生成 + 可选 Ollama 纯文本精炼 + 行内微调 + 同秒防重名序号。
7. **智能规则归档 & 跨卷安全移动（`Cmd + 6`）**：
   - 自动拆分屏幕截图、文档证件/发票小票、完全重复、低清副本与疑似废片；
   - 同盘原子移动，跨盘复制并校验字节大小后移除原文件；支持一键导出 UTF-8-SIG CSV 与异常类目清洗。
8. **统一撤销历史中心（`Cmd + 7`）**：
   - 所有批量重命名、隔离与归档移动均按批次记入 SQLite 日志，支持**一键整批撤销/回滚**。

## 运行要求
* macOS 14.0+（推荐 Apple Silicon）
* Xcode 15+
* 本地 Ollama 服务（推荐视觉模型：`qwen3-vl:8b-instruct` 或 `qwen3-vl:4b-instruct`）

## 编译运行
双击打开 `PhotoManager.xcodeproj` 按 `Cmd + R` 运行，或使用命令行编译 Release 版本：

```bash
xcodebuild -project "PhotoManager.xcodeproj" \
  -scheme PhotoManager \
  -configuration Release \
  -derivedDataPath .build/DerivedData \
  build
```

## License
[MIT](LICENSE)
