import SwiftUI

struct DuplicateReviewView: View {
    @Bindable var vm: PhotoLibraryViewModel

    @State private var groupFilter: DuplicateGroupFilter = .all
    @State private var selectedGroupName: String? = nil
    @State private var confirmQuarantineGroup: DuplicateGroupItem? = nil
    @State private var confirmBulkExactLowRes = false
    @State private var confirmRestoreAll = false

    private var filteredGroups: [DuplicateGroupItem] {
        switch groupFilter {
        case .all: return vm.duplicateGroups
        case .exact: return vm.duplicateGroups.filter(\.hasExactDup)
        case .lowRes: return vm.duplicateGroups.filter(\.hasLowResDup)
        case .similar: return vm.duplicateGroups.filter(\.hasSimilarDup)
        }
    }

    private var selectedGroup: DuplicateGroupItem? {
        if let name = selectedGroupName, let hit = filteredGroups.first(where: { $0.groupName == name }) {
            return hit
        }
        return filteredGroups.first
    }

    private var totalReclaimableText: String {
        let bytes = filteredGroups.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var exactAndLowResCopies: [PhotoRecord] {
        vm.duplicateGroups.flatMap { grp in
            grp.nonPrimaryPhotos.filter { $0.dupRole == "exact_dup" || $0.dupRole == "low_res_dup" }
        }
    }

    private var isWritable: Bool {
        vm.activeLibrary?.volumeState == .onlineWritable
    }

    var body: some View {
        VStack(spacing: 0) {
            // MARK: - Top Summary & Safe Bulk Quarantine Bar
            HStack(spacing: 12) {
                Picker("筛选", selection: $groupFilter) {
                    ForEach(DuplicateGroupFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 360)

                Text("共 \(filteredGroups.count) 组 · 副本约 \(totalReclaimableText)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                if !vm.moveLogs.isEmpty {
                    Button {
                        confirmRestoreAll = true
                    } label: {
                        Label("还原已隔离 (\(vm.moveLogs.count))", systemImage: "arrow.uturn.backward")
                    }
                    .controlSize(.small)
                    .disabled(!isWritable || vm.isRenaming)
                }

                Button {
                    confirmBulkExactLowRes = true
                } label: {
                    Label("隔离全部完全重复+低清副本 (\(exactAndLowResCopies.count))", systemImage: "archivebox.fill")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(!isWritable || exactAndLowResCopies.isEmpty || vm.isRenaming)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))

            if !isWritable {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    Text("当前图库处于离线或只读状态，仅支持查看对比，已自动锁定隔离移动操作。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
            }

            Divider()

            if filteredGroups.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 40))
                        .foregroundStyle(.green)
                    Text("当前筛选条件下没有重复图片组")
                        .font(.headline)
                    Text("所有图片均为唯一高清原图，或副本已安全移入 _待清理副本 隔离区。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                HSplitView {
                    // MARK: - Left: Group List
                    List(filteredGroups) { grp in
                        let isSel = (selectedGroup?.groupName == grp.groupName)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(grp.groupName)
                                    .font(.callout.monospaced().weight(.semibold))
                                Spacer()
                                Text("\(grp.photos.count) 张")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            HStack(spacing: 4) {
                                if grp.hasExactDup {
                                    tinyTag("完全重复", .red)
                                }
                                if grp.hasLowResDup {
                                    tinyTag("低清副本", .orange)
                                }
                                if grp.hasSimilarDup {
                                    tinyTag("高度相似", .blue)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: grp.reclaimableBytes, countStyle: .file))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(isSel ? Color.accentColor.opacity(0.12) : Color.clear))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedGroupName = grp.groupName
                        }
                    }
                    .listStyle(.inset)
                    .frame(minWidth: 220, idealWidth: 250, maxWidth: 290)

                    // MARK: - Right: Side-by-Side Comparison Stage
                    if let grp = selectedGroup {
                        VStack(spacing: 0) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("重复组对比：\(grp.groupName)")
                                        .font(.headline)
                                    Text("默认保留分辨率最高、元数据最完整的主图；点击「移入隔离区」只会把副本移动到 `_待清理副本/`，绝不直接删除。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    confirmQuarantineGroup = grp
                                } label: {
                                    Label(
                                        "隔离本组 \(grp.nonPrimaryPhotos.count) 张副本",
                                        systemImage: "archivebox"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!isWritable || grp.nonPrimaryPhotos.isEmpty || vm.isRenaming)
                            }
                            .padding(14)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

                            Divider()

                            ScrollView {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 270, maximum: 360), spacing: 16)],
                                    spacing: 16
                                ) {
                                    ForEach(grp.photos) { photo in
                                        DuplicatePhotoCard(
                                            photo: photo,
                                            isWritable: isWritable,
                                            onSetPrimary: {
                                                Task { await vm.setDuplicateGroupPrimary(groupName: grp.groupName, newPrimaryId: photo.id) }
                                            },
                                            onQuarantineSingle: {
                                                Task { await vm.quarantineDuplicates([photo]) }
                                            },
                                            onReveal: {
                                                vm.revealInFinder(photo)
                                            }
                                        )
                                    }
                                }
                                .padding(16)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            Task { await vm.reloadDuplicatesAndMoves() }
        }
        .confirmationDialog(
            "安全隔离本组非主图副本？",
            isPresented: Binding(
                get: { confirmQuarantineGroup != nil },
                set: { if !$0 { confirmQuarantineGroup = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let grp = confirmQuarantineGroup {
                Button("移入 _待清理副本/\(grp.groupName)（\(grp.nonPrimaryPhotos.count) 张）") {
                    Task { await vm.quarantineDuplicates(grp.nonPrimaryPhotos) }
                    confirmQuarantineGroup = nil
                }
            }
            Button("取消", role: .cancel) { confirmQuarantineGroup = nil }
        } message: {
            Text("原文件不会被删除，只会被移动到当前图库下的 `_待清理副本` 目录并记录在 move_log，随时可一键还原。")
        }
        .confirmationDialog(
            "一键隔离全部「完全重复 + 低清副本」？",
            isPresented: $confirmBulkExactLowRes,
            titleVisibility: .visible
        ) {
            Button("移入 _待清理副本（共 \(exactAndLowResCopies.count) 张）") {
                Task { await vm.quarantineDuplicates(exactAndLowResCopies) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将仅移动完全重复（SHA-256 一致）与低分辨率副本，保留每组的高清主图，且保留高度相似图供你人工复核。随时可一键还原。")
        }
        .confirmationDialog(
            "还原全部已隔离的副本文件？",
            isPresented: $confirmRestoreAll,
            titleVisibility: .visible
        ) {
            Button("确认还原 \(vm.moveLogs.count) 个文件") {
                Task { await vm.restoreAllQuarantined() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将根据 move_log 把 `_待清理副本` 中的文件全部放回原始位置并恢复数据库路径。")
        }
    }

    private func tinyTag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.16)))
            .foregroundStyle(color)
    }
}

private struct DuplicatePhotoCard: View {
    let photo: PhotoRecord
    let isWritable: Bool
    let onSetPrimary: () -> Void
    let onQuarantineSingle: () -> Void
    let onReveal: () -> Void

    @State private var image: NSImage? = nil

    private var roleColor: Color {
        switch photo.dupRole {
        case "primary": return .green
        case "exact_dup": return .red
        case "low_res_dup": return .orange
        default: return .blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(height: 210)
                    .overlay {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxHeight: 210)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onTapGesture {
                        QuickLookCoordinator.shared.preview(url: photo.fileURL)
                    }

                HStack(spacing: 4) {
                    Image(systemName: photo.isPrimary ? "crown.fill" : "doc.on.doc.fill")
                    Text(photo.isPrimary ? "高清主图 · 保留" : Taxonomy.dupRoleLabel(photo.dupRole))
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(roleColor))
                .foregroundStyle(.white)
                .padding(8)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(photo.fileName)
                    .font(.callout.monospaced().weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack {
                    Text(photo.resolutionText)
                        .font(.caption)
                    Spacer()
                    Text(photo.formattedSize)
                        .font(.caption.monospacedDigit().weight(.medium))
                }
                HStack {
                    Text(photo.effectiveDate)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Taxonomy.dateSourceLabel(photo.dateSource))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if !photo.brief.isEmpty {
                    Text(photo.brief)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                Button {
                    QuickLookCoordinator.shared.preview(url: photo.fileURL)
                } label: {
                    Image(systemName: "eye")
                }
                .controlSize(.small)
                .help("QuickLook 原图预览")

                Button {
                    onReveal()
                } label: {
                    Image(systemName: "folder")
                }
                .controlSize(.small)
                .help("在访达中显示")

                Spacer()

                if !photo.isPrimary {
                    Button("设为主图") {
                        onSetPrimary()
                    }
                    .controlSize(.small)

                    Button("隔离此副本") {
                        onQuarantineSingle()
                    }
                    .controlSize(.small)
                    .disabled(!isWritable)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(photo.isPrimary ? Color.green.opacity(0.65) : Color.secondary.opacity(0.2), lineWidth: photo.isPrimary ? 2 : 1)
                )
        )
        .task(id: "\(photo.cacheKey)_\(photo.absPath)") {
            image = await ThumbnailCache.shared.loadThumbnail(
                url: photo.fileURL,
                cacheKey: photo.cacheKey,
                pixelSize: 520
            )
        }
    }
}
