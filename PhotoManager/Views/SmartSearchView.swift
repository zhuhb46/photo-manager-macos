import SwiftUI

struct SmartSearchView: View {
    @Bindable var vm: PhotoLibraryViewModel

    private let examplePrompts: [String] = [
        "双显示器工作台和电脑编程",
        "穿粉色外套在院子里干活",
        "关于USB或电路板的技术书籍",
        "和朋友吃火锅或者聚餐的清晰照片",
        "海边日落或者山林风景照",
        "微信聊吃饭的聊天截图"
    ]

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 220, maximum: 270), spacing: 14)]
    }

    var body: some View {
        VStack(spacing: 0) {
            // MARK: - Top AI Prompt Input Bar
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color.accentColor)
                            .font(.body.weight(.semibold))
                        TextField(
                            "告诉 Qwen 你想找什么样的照片（支持场景、人物衣着、物体、氛围、年份等自然语言描述）...",
                            text: $vm.smartSearchQuery
                        )
                        .textFieldStyle(.plain)
                        .font(.body)
                        .onSubmit {
                            vm.startSmartSearch()
                        }

                        if !vm.smartSearchQuery.isEmpty && !vm.isSmartSearching {
                            Button {
                                vm.smartSearchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.accentColor.opacity(0.45), lineWidth: 1.2)
                            )
                    )

                    if vm.isSmartSearching {
                        Button(role: .destructive) {
                            vm.cancelSmartSearch()
                        } label: {
                            Label("停止", systemImage: "stop.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            vm.startSmartSearch()
                        } label: {
                            Label("AI 找图", systemImage: "sparkle.magnifyingglass")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            vm.smartSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || !vm.ollamaConnected
                                || vm.isVisuallyVerifying
                        )
                    }
                }

                // Controls strip: Model, Primaries toggle, Ollama health, Stage-3 Visual Verify
                HStack(spacing: 12) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(vm.ollamaConnected ? Color.green : Color.red)
                            .frame(width: 7, height: 7)
                        Text("模型：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("模型", selection: $vm.selectedOllamaModel) {
                            if vm.availableOllamaModels.isEmpty {
                                Text(vm.selectedOllamaModel).tag(vm.selectedOllamaModel)
                            } else {
                                ForEach(vm.availableOllamaModels, id: \.self) { m in
                                    Text(m).tag(m)
                                }
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 185)
                    }

                    Toggle("仅搜高清主图", isOn: $vm.smartSearchOnlyPrimaries)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Spacer()

                    if !vm.smartSearchHits.isEmpty {
                        if vm.isVisuallyVerifying {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(vm.visualVerifyStatus)
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                Button(role: .destructive) {
                                    vm.cancelVisualVerify()
                                } label: {
                                    Text("停止复核")
                                }
                                .controlSize(.small)
                            }
                        } else {
                            let verifyCount = min(12, vm.smartSearchHits.count)
                            Button {
                                vm.startVisualVerifyTopHits(limit: verifyCount)
                            } label: {
                                Label("让 Qwen-VL 逐张看图复核前 \(verifyCount) 张", systemImage: "eye.trianglebadge.exclamationmark")
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .disabled(!vm.ollamaConnected || vm.isSmartSearching || vm.activeLibrary?.volumeState == .offline)
                            .help("将候选缩略图真实发送给 Qwen-VL 视觉模型逐张看图打分，精准核验颜色、衣着、角落细节等")
                        }
                    }
                }

                // AI parsed intent summary bar
                if let plan = vm.smartSearchPlan {
                    HStack(spacing: 6) {
                        Image(systemName: "brain.head.profile")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        Text("AI 理解：\(plan.intentSummary)")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(plan.years, id: \.self) { y in
                                    intentPill("\(y)年", color: .purple)
                                }
                                ForEach(plan.categories, id: \.self) { c in
                                    intentPill(c, color: .blue)
                                }
                                ForEach(plan.mustKeywords.prefix(5), id: \.self) { k in
                                    intentPill(k, color: .orange)
                                }
                                ForEach(plan.relatedKeywords.prefix(6), id: \.self) { k in
                                    intentPill(k, color: .secondary)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
                }
            }
            .padding(14)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // MARK: - Results Area
            if vm.isSmartSearching {
                Spacer()
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text(vm.smartSearchStageText)
                        .font(.headline)
                    Text("本地 Qwen 正在理解语义、全库召回并精排最接近的照片...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else if vm.smartSearchHits.isEmpty {
                Spacer()
                VStack(spacing: 16) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 46))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                    Text(vm.smartSearchPlan == nil ? "描述你想找的画面，让本地 Qwen 帮你找图" : "没有找到与描述相近的照片")
                        .font(.title3.weight(.semibold))
                    Text(
                        vm.smartSearchPlan == nil
                            ? "支持口语化描述人物、场景、物体、活动、情绪、时间或图片中的文字，先语义精排，还可一键让 Qwen-VL 逐张看图复核细节。"
                            : "可以尝试放宽年份或换更通用的关键词再搜一次。"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)

                    // Example prompt chips
                    VStack(spacing: 8) {
                        Text("试试这些描述：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 8)], spacing: 8) {
                            ForEach(examplePrompts, id: \.self) { ex in
                                Button {
                                    vm.smartSearchQuery = ex
                                    vm.startSmartSearch()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "magnifyingglass")
                                            .font(.caption2)
                                        Text(ex)
                                            .font(.caption)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color(nsColor: .controlBackgroundColor))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8)
                                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(!vm.ollamaConnected)
                            }
                        }
                        .frame(maxWidth: 640)
                    }
                }
                .padding()
                Spacer()
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text("共找到 \(vm.smartSearchHits.count) 张符合或接近的照片（按相关度降序）")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("提示：双击或按 空格键 看原图 · 右键可单独让 Qwen-VL 看图复核")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))

                    Divider()

                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(vm.smartSearchHits) { hit in
                                SmartSearchHitCard(
                                    hit: hit,
                                    isFocused: vm.focusedPhotoID == hit.photo.id,
                                    onSelect: {
                                        vm.selectSmartSearchPhoto(hit.photo)
                                    },
                                    onQuickLook: {
                                        vm.selectSmartSearchPhoto(hit.photo)
                                        QuickLookCoordinator.shared.preview(url: hit.photo.fileURL)
                                    },
                                    onReveal: {
                                        vm.revealInFinder(hit.photo)
                                    },
                                    onVerifySingle: {
                                        Task { await vm.visuallyVerifySingleHit(photoId: hit.photo.id) }
                                    },
                                    onSendToRename: {
                                        vm.selectSmartSearchPhoto(hit.photo)
                                        vm.renameScope = .selected
                                        vm.activeTab = .batchRename
                                        vm.rebuildRenamePreview()
                                    }
                                )
                            }
                        }
                        .padding(14)
                    }
                }
            }
        }
        .onAppear {
            Task { await vm.refreshOllamaModels() }
        }
    }

    private func intentPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color == .secondary ? Color.secondary : color)
    }
}

private struct SmartSearchHitCard: View {
    let hit: SmartSearchHit
    let isFocused: Bool
    let onSelect: () -> Void
    let onQuickLook: () -> Void
    let onReveal: () -> Void
    let onVerifySingle: () -> Void
    let onSendToRename: () -> Void

    @State private var thumb: NSImage? = nil

    private var scoreColor: Color {
        if hit.score >= 80 { return .green }
        if hit.score >= 60 { return .blue }
        if hit.score >= 40 { return .orange }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(height: 168)
                    .overlay {
                        if let thumb {
                            Image(nsImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(height: 168)
                                .clipped()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                // Match score badge
                HStack(spacing: 4) {
                    Text("\(hit.score)% · \(hit.matchLevel)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(scoreColor.opacity(0.92)))
                        .foregroundStyle(.white)

                    if hit.visuallyVerified {
                        HStack(spacing: 2) {
                            Image(systemName: "eye.fill")
                            Text("已看图")
                        }
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.purple.opacity(0.90)))
                        .foregroundStyle(.white)
                    }
                }
                .padding(7)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(hit.photo.displayShortTitle)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(hit.photo.effectiveDate.prefix(10))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                // AI reason pill
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: hit.visuallyVerified ? "eye.circle.fill" : "sparkles")
                        .font(.caption2)
                        .foregroundStyle(hit.visuallyVerified ? Color.purple : scoreColor)
                        .padding(.top, 1)
                    Text(hit.reason)
                        .font(.caption2)
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(scoreColor.opacity(0.10))
                )

                HStack {
                    Text(hit.photo.category.isEmpty ? "未分类" : hit.photo.category)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(hit.photo.fileName)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .stroke(isFocused ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: isFocused ? 2.5 : 1)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onQuickLook() }
        .onTapGesture { onSelect() }
        .contextMenu {
            Button("快速预览（空格）") { onQuickLook() }
            Button("在访达中显示") { onReveal() }
            Divider()
            Button("让 Qwen-VL 看图复核这一张") { onVerifySingle() }
            Button("去批量重命名此图") { onSendToRename() }
        }
        .task(id: "\(hit.photo.cacheKey)_\(hit.photo.absPath)") {
            thumb = await ThumbnailCache.shared.loadThumbnail(
                url: hit.photo.fileURL,
                cacheKey: hit.photo.cacheKey,
                pixelSize: 400
            )
        }
    }
}
