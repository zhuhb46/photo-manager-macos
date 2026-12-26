import SwiftUI

struct ScanAndTagView: View {
    @Bindable var vm: PhotoLibraryViewModel

    private let maxSideOptions: [(label: String, px: Int)] = [
        ("512px（极速）", 512),
        ("768px（推荐均衡）", 768),
        ("1024px（高细节）", 1024)
    ]

    private let batchLimitOptions: [(label: String, limit: Int)] = [
        ("全部待打标主图", 0),
        ("先试跑 20 张", 20),
        ("先试跑 50 张", 50),
        ("先试跑 100 张", 100)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // MARK: - Section 1: Library Folder & Incremental Image Scan
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("第一步：目标目录增量扫描与智能去重（仅图片）", systemImage: "folder.badge.gearshape")
                                .font(.headline)
                            Spacer()
                            if let lib = vm.activeLibrary {
                                volumeStatusBadge(lib.volumeState)
                            }
                        }

                        if let lib = vm.activeLibrary {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text("当前图库目录：")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(lib.sourceRoot)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                    if lib.isExternalDrive {
                                        Text("移动硬盘")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.purple.opacity(0.18)))
                                            .foregroundStyle(.purple)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Text("索引数据库：")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(lib.dbPath)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                vm.promptAddPhotoFolder()
                            } label: {
                                Label("添加本地目录 / 移动硬盘...", systemImage: "externaldrive.badge.plus")
                            }
                            .disabled(vm.isScanning || vm.isTagging)

                            if vm.isScanning {
                                Button(role: .destructive) {
                                    vm.cancelScan()
                                } label: {
                                    Label("停止扫描", systemImage: "stop.circle.fill")
                                }
                                .buttonStyle(.borderedProminent)
                            } else {
                                Button {
                                    vm.startIncrementalScan()
                                } label: {
                                    Label("开始增量扫描（仅图片）", systemImage: "magnifyingglass.circle.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(vm.activeLibrary == nil || vm.activeLibrary?.volumeState == .offline || vm.isTagging)

                                Button {
                                    Task { await vm.runRefineOnly() }
                                } label: {
                                    Label("重新去重与时间修复", systemImage: "sparkles.rectangle.stack")
                                }
                                .disabled(vm.activeLibrary == nil || vm.isTagging)
                            }
                        }

                        // Scan progress area
                        if vm.isScanning || vm.scanProgress.discoveredImages > 0 {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(vm.scanProgress.phase)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    if vm.scanProgress.discoveredImages > 0 {
                                        Text("\(vm.scanProgress.processed) / \(vm.scanProgress.discoveredImages)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                if vm.scanProgress.discoveredImages > 0 {
                                    ProgressView(
                                        value: Double(vm.scanProgress.processed),
                                        total: Double(max(1, vm.scanProgress.discoveredImages))
                                    )
                                } else if vm.isScanning {
                                    ProgressView()
                                        .controlSize(.small)
                                }

                                HStack(spacing: 14) {
                                    statChip("新增", "\(vm.scanProgress.added)", .green)
                                    statChip("更新", "\(vm.scanProgress.updated)", .blue)
                                    statChip("未变跳过", "\(vm.scanProgress.skipped)", .secondary)
                                    statChip("已忽略视频/其他", "\(vm.scanProgress.ignoredNonImages)", .orange)
                                    if vm.scanProgress.errors > 0 {
                                        statChip("错误", "\(vm.scanProgress.errors)", .red)
                                    }
                                }

                                if !vm.scanProgress.currentFile.isEmpty && vm.isScanning {
                                    Text("正在处理：\(vm.scanProgress.currentFile)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                        }

                        Text("说明：扫描严格只索引图片与 RAW 格式（自动跳过视频、压缩包、._* 系统隐藏文件与 Photos Library 包），移动硬盘的索引与缩略图缓存保存在 Mac 内置 SSD，拔盘后依然可搜索浏览。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(6)
                }

                // MARK: - Section 2: Local Ollama AI Vision Tagger
                GroupBox {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Label("第二步：本地 Ollama 视觉多维打标（仅主图，副本自动同步）", systemImage: "cpu")
                                .font(.headline)
                            Spacer()
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(vm.ollamaConnected ? Color.green : Color.red)
                                    .frame(width: 8, height: 8)
                                Text(vm.ollamaConnected ? "Ollama 已连接" : "Ollama 未连接")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(vm.ollamaConnected ? .green : .red)
                                Button {
                                    Task { await vm.refreshOllamaModels() }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .controlSize(.small)
                                .help("重新检测本地 Ollama 服务与模型列表")
                            }
                        }

                        // Summary counters
                        HStack(spacing: 12) {
                            metricCard("图片总数", "\(vm.facets.totalImages)", "photo.stack", .primary)
                            metricCard("已完成打标", "\(vm.facets.taggedImages)", "checkmark.seal.fill", .green)
                            metricCard("待打标主图", "\(vm.facets.pendingPrimaryImages)", "clock.fill", vm.facets.pendingPrimaryImages > 0 ? .orange : .secondary)
                            metricCard("失败待重试", "\(vm.facets.errorImages)", "exclamationmark.triangle.fill", vm.facets.errorImages > 0 ? .red : .secondary)
                        }

                        // Ollama Settings Row
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                HStack(spacing: 6) {
                                    Text("Ollama 地址")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    TextField("http://127.0.0.1:11434", text: $vm.ollamaHost)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 210)
                                        .disabled(vm.isTagging)
                                }

                                HStack(spacing: 6) {
                                    Text("视觉模型")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Picker("视觉模型", selection: $vm.selectedOllamaModel) {
                                        if vm.availableOllamaModels.isEmpty {
                                            Text(vm.selectedOllamaModel).tag(vm.selectedOllamaModel)
                                        } else {
                                            ForEach(vm.availableOllamaModels, id: \.self) { model in
                                                Text(model).tag(model)
                                            }
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 220)
                                    .disabled(vm.isTagging)
                                }

                                Spacer()
                            }

                            HStack(spacing: 14) {
                                Picker("输入图长边", selection: $vm.tagMaxSide) {
                                    ForEach(maxSideOptions, id: \.px) { opt in
                                        Text(opt.label).tag(opt.px)
                                    }
                                }
                                .frame(width: 210)
                                .disabled(vm.isTagging)

                                Picker("本次数量", selection: $vm.tagBatchLimit) {
                                    ForEach(batchLimitOptions, id: \.limit) { opt in
                                        Text(opt.label).tag(opt.limit)
                                    }
                                }
                                .frame(width: 210)
                                .disabled(vm.isTagging)

                                Toggle("重试失败项", isOn: $vm.tagRetryErrors)
                                    .toggleStyle(.checkbox)
                                    .disabled(vm.isTagging)

                                Spacer()

                                if vm.isTagging {
                                    Button(role: .destructive) {
                                        vm.cancelTagging()
                                    } label: {
                                        Label("暂停打标（断点已存）", systemImage: "pause.circle.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                } else {
                                    Button {
                                        vm.startVisionTagging()
                                    } label: {
                                        Label(
                                            vm.facets.pendingPrimaryImages > 0 || (vm.tagRetryErrors && vm.facets.errorImages > 0)
                                                ? "开始 AI 打标"
                                                : "当前图片已全部打标",
                                            systemImage: "play.circle.fill"
                                        )
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(
                                        !vm.ollamaConnected
                                            || vm.isScanning
                                            || vm.activeLibrary?.volumeState == .offline
                                            || (vm.facets.pendingPrimaryImages == 0 && !(vm.tagRetryErrors && vm.facets.errorImages > 0))
                                    )
                                }
                            }
                        }

                        if !vm.ollamaConnected {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("请先确认本机 Ollama 正在运行（终端执行 `ollama serve` 或打开 Ollama 应用），再点击右上角刷新按钮。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Live Tagging Progress & Preview Card
                        if vm.isTagging || vm.tagTotalInRun > 0 {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(vm.isTagging ? "正在推理中..." : "本轮打标状态")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text("进度 \(vm.tagCompletedInRun) / \(vm.tagTotalInRun) · 成功 \(vm.tagSuccessInRun) · 失败 \(vm.tagErrorInRun)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                ProgressView(
                                    value: Double(vm.tagCompletedInRun),
                                    total: Double(max(1, vm.tagTotalInRun))
                                )

                                HStack(spacing: 16) {
                                    Text(String(format: "平均耗时：%.1f 秒/张", vm.tagAvgSeconds))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if vm.isTagging && vm.tagAvgSeconds > 0 {
                                        let remainMin = Double(max(0, vm.tagTotalInRun - vm.tagCompletedInRun)) * vm.tagAvgSeconds / 60.0
                                        Text(String(format: "预计剩余：约 %.1f 分钟", remainMin))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    Spacer()
                                }

                                if let current = vm.currentlyTaggingPhoto, vm.isTagging {
                                    CurrentTaggingCard(photo: current)
                                }
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                        }

                        // Recent Tagged Feed
                        if !vm.recentTagLogs.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("最近识别结果（实时刷新）")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(vm.recentTagLogs.prefix(12)) { log in
                                    HStack(spacing: 10) {
                                        MiniThumbView(url: URL(fileURLWithPath: log.absPath), cacheKey: log.cacheKey)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(log.fileName)
                                                    .font(.caption.monospaced())
                                                    .lineLimit(1)
                                                if let err = log.error {
                                                    Text("失败：\(err)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.red)
                                                        .lineLimit(1)
                                                } else {
                                                    Text(log.category)
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                                                        .foregroundStyle(Color.accentColor)
                                                    Text(log.shortTitle)
                                                        .font(.caption.weight(.semibold))
                                                }
                                            }
                                            if !log.brief.isEmpty {
                                                Text(log.brief)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Text(String(format: "%.1fs", log.seconds))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 3)
                                    Divider()
                                }
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(16)
        }
        .onAppear {
            Task { await vm.refreshOllamaModels() }
        }
    }

    private func volumeStatusBadge(_ state: LibraryVolumeState) -> some View {
        let color: Color = {
            switch state {
            case .onlineWritable: return .green
            case .onlineReadOnly: return .orange
            case .offline: return .red
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(state.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private func statChip(_ title: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(color)
        }
    }

    private func metricCard(_ title: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.title3.monospacedDigit().weight(.bold))
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

private struct CurrentTaggingCard: View {
    let photo: PhotoRecord
    @State private var img: NSImage? = nil

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.12))
                .frame(width: 72, height: 54)
                .overlay {
                    if let img {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 72, height: 54)
                            .clipped()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                Text("正在识别：\(photo.fileName)")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text("\(photo.resolutionText) · \(photo.formattedSize) · \(photo.effectiveDate)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ProgressView().controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
        .task(id: photo.cacheKey) {
            img = await ThumbnailCache.shared.loadThumbnail(
                url: photo.fileURL,
                cacheKey: photo.cacheKey,
                pixelSize: 160
            )
        }
    }
}

private struct MiniThumbView: View {
    let url: URL
    let cacheKey: String
    @State private var img: NSImage? = nil

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.secondary.opacity(0.12))
            .frame(width: 38, height: 30)
            .overlay {
                if let img {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 38, height: 30)
                        .clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .task(id: cacheKey) {
                img = await ThumbnailCache.shared.loadThumbnail(url: url, cacheKey: cacheKey, pixelSize: 96)
            }
    }
}
