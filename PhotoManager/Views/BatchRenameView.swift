import SwiftUI

struct BatchRenameView: View {
    @Bindable var vm: PhotoLibraryViewModel

    @State private var showConfirmDialog = false
    @State private var searchInPreview = ""

    private var selectedReadyCount: Int {
        vm.renameRows.filter { $0.isSelected && $0.fileExists && $0.hasChanged }.count
    }

    private var displayedIndices: [Int] {
        let q = searchInPreview.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return Array(vm.renameRows.indices)
        }
        return vm.renameRows.indices.filter { idx in
            let r = vm.renameRows[idx]
            return r.photo.fileName.lowercased().contains(q)
                || r.proposedFileName.lowercased().contains(q)
                || r.customShortTitle.lowercased().contains(q)
                || r.photo.brief.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // MARK: - Top Configuration Panel
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Picker("作用范围", selection: Binding(
                        get: { vm.renameScope },
                        set: {
                            vm.renameScope = $0
                            vm.rebuildRenamePreview()
                        }
                    )) {
                        ForEach(RenameScope.allCases) { scope in
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                    .frame(width: 210)

                    Picker("时间格式", selection: Binding(
                        get: { vm.renameDateFormat },
                        set: {
                            vm.renameDateFormat = $0
                            vm.recomputeProposedNamesKeepingEdits()
                        }
                    )) {
                        ForEach(RenameDateFormat.allCases) { fmt in
                            Text(fmt.rawValue).tag(fmt)
                        }
                    }
                    .frame(width: 260)

                    Stepper(value: Binding(
                        get: { vm.renameMaxTitleLength },
                        set: {
                            vm.renameMaxTitleLength = $0
                            vm.regenerateAllRuleTitles()
                        }
                    ), in: 4...14) {
                        Text("概括字数：≤ \(vm.renameMaxTitleLength) 字")
                            .font(.callout.monospacedDigit())
                    }

                    Toggle("跳过已按时间格式命名", isOn: Binding(
                        get: { vm.skipAlreadyFormatted },
                        set: {
                            vm.skipAlreadyFormatted = $0
                            vm.rebuildRenamePreview()
                        }
                    ))
                    .toggleStyle(.checkbox)

                    Spacer()
                }

                // Second row: Title extraction tools + Execute button
                HStack(spacing: 10) {
                    Button {
                        vm.regenerateAllRuleTitles()
                    } label: {
                        Label("规则一键生成短标题", systemImage: "wand.and.stars")
                    }
                    .controlSize(.small)
                    .help("零模型瞬时从已有描述和关键词中提取精简短标题")

                    Divider().frame(height: 18)

                    HStack(spacing: 6) {
                        Picker("Ollama 模型", selection: $vm.selectedOllamaModel) {
                            if vm.availableOllamaModels.isEmpty {
                                Text(vm.selectedOllamaModel).tag(vm.selectedOllamaModel)
                            } else {
                                ForEach(vm.availableOllamaModels, id: \.self) { m in
                                    Text(m).tag(m)
                                }
                            }
                        }
                        .labelsHidden()
                        .frame(width: 175)
                        .controlSize(.small)

                        if vm.isRefiningTitles {
                            Button(role: .destructive) {
                                vm.cancelOllamaRefinement()
                            } label: {
                                Label("停止提炼", systemImage: "stop.circle.fill")
                            }
                            .controlSize(.small)

                            Text(vm.refineProgressText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Button {
                                vm.startOllamaTitleRefinement()
                            } label: {
                                Label("Ollama 纯文本精炼已勾选", systemImage: "sparkles")
                            }
                            .controlSize(.small)
                            .help("不重新看图，仅把已有描述发给本地 Ollama 提炼更自然流畅的短标题")
                        }
                    }

                    Spacer()

                    Button("全选") { vm.setAllRenameRowsSelected(true) }
                        .controlSize(.small)
                    Button("全不选") { vm.setAllRenameRowsSelected(false) }
                        .controlSize(.small)

                    Button {
                        showConfirmDialog = true
                    } label: {
                        if vm.isRenaming {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("执行批量重命名 (\(selectedReadyCount) 张)", systemImage: "checkmark.seal.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedReadyCount == 0 || vm.isRenaming || vm.isRefiningTitles)
                }

                // Info strip + inline search
                HStack(spacing: 10) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(Color.accentColor)
                    Text("默认格式：YYYYMMDD_HHMMSS_简短概括.扩展名 · 无 EXIF 时直接使用文件修改时间（不加前缀）· 每次执行均写入 rename_log 支持一键撤销")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()

                    TextField("在预览表中过滤...", text: $searchInPreview)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                        .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // MARK: - Table Header
            HStack(spacing: 10) {
                Text("选")
                    .frame(width: 24, alignment: .center)
                Text("缩略图")
                    .frame(width: 48, alignment: .center)
                Text("原文件名 & 时间来源")
                    .frame(minWidth: 190, maxWidth: 230, alignment: .leading)
                Text("内容概括（可直接双击编辑）")
                    .frame(width: 150, alignment: .leading)
                Text("→ 新文件名预览")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("状态")
                    .frame(width: 110, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // MARK: - Preview Rows
            if displayedIndices.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "doc.badge.ellipsis")
                        .font(.system(size: 38))
                        .foregroundStyle(.secondary)
                    Text("当前范围内没有待预览的图片")
                        .font(.headline)
                    if vm.renameScope == .selected {
                        Button("切换为当前筛选结果 (\(vm.photos.count) 张)") {
                            vm.renameScope = .filtered
                            vm.rebuildRenamePreview()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                Spacer()
            } else {
                List {
                    ForEach(displayedIndices, id: \.self) { idx in
                        RenamePreviewRowView(
                            row: $vm.renameRows[idx],
                            onTitleEdited: { newVal in
                                vm.updateRowShortTitle(rowId: vm.renameRows[idx].id, newTitle: newVal)
                            },
                            onSelectPhoto: {
                                vm.selectPhoto(vm.renameRows[idx].photo, extending: false)
                            }
                        )
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .onAppear {
            vm.rebuildRenamePreview()
            Task { await vm.refreshOllamaModels() }
        }
        .confirmationDialog(
            "确认执行批量重命名？",
            isPresented: $showConfirmDialog,
            titleVisibility: .visible
        ) {
            Button("确认重命名这 \(selectedReadyCount) 张图片", role: .destructive) {
                Task { await vm.executeSelectedRenames() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将修改磁盘上的 \(selectedReadyCount) 个文件名，并同步更新 catalog.db。\n完整映射会写入 rename_log，随时可在「重命名历史 / 撤销」页面整批一键还原。")
        }
    }
}

private struct RenamePreviewRowView: View {
    @Binding var row: RenamePreviewRow
    let onTitleEdited: (String) -> Void
    let onSelectPhoto: () -> Void

    @State private var thumb: NSImage? = nil

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $row.isSelected)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(!row.fileExists || !row.hasChanged)
                .frame(width: 24)

            RoundedRectangle(cornerRadius: 5)
                .fill(Color.secondary.opacity(0.12))
                .frame(width: 48, height: 38)
                .overlay {
                    if let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 48, height: 38)
                            .clipped()
                    } else {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .onTapGesture {
                    onSelectPhoto()
                    QuickLookCoordinator.shared.preview(url: row.photo.fileURL)
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(row.photo.fileName)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 5) {
                    Text(row.photo.effectiveDate)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(Taxonomy.dateSourceLabel(row.photo.dateSource))
                        .font(.system(size: 9))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(
                                row.photo.dateSource == "mtime"
                                    ? Color.orange.opacity(0.18)
                                    : Color.green.opacity(0.16)
                            )
                        )
                        .foregroundStyle(row.photo.dateSource == "mtime" ? .orange : .green)
                }
            }
            .frame(minWidth: 190, maxWidth: 230, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onSelectPhoto() }

            TextField("短标题", text: Binding(
                get: { row.customShortTitle },
                set: { onTitleEdited($0) }
            ))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .frame(width: 150)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.proposedFileName)
                    .font(.callout.monospaced().weight(.medium))
                    .foregroundStyle(row.hasChanged ? Color.accentColor : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !row.photo.brief.isEmpty {
                    Text(row.photo.brief)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(row.note.isEmpty ? (row.isSelected ? "待重命名" : "已忽略") : row.note)
                .font(.caption2)
                .foregroundStyle(
                    !row.fileExists ? .red : (row.note.contains("序号") ? .orange : .secondary)
                )
                .frame(width: 110, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .task(id: row.photo.cacheKey) {
            thumb = await ThumbnailCache.shared.loadThumbnail(
                url: row.photo.fileURL,
                cacheKey: row.photo.cacheKey,
                pixelSize: 120
            )
        }
    }
}
