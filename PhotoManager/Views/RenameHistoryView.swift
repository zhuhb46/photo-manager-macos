import SwiftUI

private enum UndoSubTab: String, CaseIterable, Identifiable {
    case renames = "批量重命名撤销"
    case moves = "归档与隔离回滚"

    var id: String { rawValue }
}

struct RenameHistoryView: View {
    @Bindable var vm: PhotoLibraryViewModel

    @State private var subTab: UndoSubTab = .renames
    @State private var confirmUndoRenameBatchId: String? = nil
    @State private var confirmUndoMoveBatchId: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            // Top sub-tab bar
            HStack(spacing: 12) {
                Picker("历史类型", selection: $subTab) {
                    Text("批量重命名撤销 (\(vm.renameBatches.count))").tag(UndoSubTab.renames)
                    Text("归档与隔离回滚 (\(vm.moveBatches.count))").tag(UndoSubTab.moves)
                }
                .pickerStyle(.segmented)
                .frame(width: 380)

                Spacer()

                Button {
                    Task { await vm.reloadAll() }
                } label: {
                    Label("刷新日志", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            switch subTab {
            case .renames:
                renameUndoSplitView
            case .moves:
                moveUndoSplitView
            }
        }
        .confirmationDialog(
            "确认撤销该批次的全部重命名？",
            isPresented: Binding(
                get: { confirmUndoRenameBatchId != nil },
                set: { if !$0 { confirmUndoRenameBatchId = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let bid = confirmUndoRenameBatchId {
                Button("确认还原原始文件名", role: .destructive) {
                    Task { await vm.undoBatch(batchId: bid) }
                    confirmUndoRenameBatchId = nil
                }
            }
            Button("取消", role: .cancel) { confirmUndoRenameBatchId = nil }
        } message: {
            Text("将把磁盘文件恢复为重命名前的原始文件名，并同步恢复 catalog.db 记录。")
        }
        .confirmationDialog(
            "确认回滚该批次的全部归档/隔离移动？",
            isPresented: Binding(
                get: { confirmUndoMoveBatchId != nil },
                set: { if !$0 { confirmUndoMoveBatchId = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let bid = confirmUndoMoveBatchId {
                Button("确认全部移回原位置", role: .destructive) {
                    Task { await vm.undoMoveBatch(batchId: bid) }
                    confirmUndoMoveBatchId = nil
                }
            }
            Button("取消", role: .cancel) { confirmUndoMoveBatchId = nil }
        } message: {
            Text("将把该批次移动的文件全部安全放回原目录，同步恢复 catalog.db 路径，并自动清理留下的空子目录。")
        }
    }

    // MARK: - Rename Undo Split View

    private var renameUndoSplitView: some View {
        HSplitView {
            VStack(spacing: 0) {
                if vm.renameBatches.isEmpty {
                    Spacer()
                    emptyPlaceholder(
                        icon: "clock.arrow.circlepath",
                        title: "暂无批量重命名记录",
                        subtitle: "执行批量重命名后，所有原名与新名映射都会自动记录在这里，支持一键整批回滚。"
                    )
                    Spacer()
                } else {
                    List {
                        ForEach(vm.renameBatches) { batch in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(batch.batchId)
                                        .font(.callout.monospaced().weight(.semibold))
                                    Spacer()
                                    statusPill(
                                        text: batch.isFullyUndone ? "已全部撤销" : "生效中 \(batch.activeCount)/\(batch.totalCount)",
                                        active: !batch.isFullyUndone
                                    )
                                }
                                Text("时间：\(batch.renamedAt)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("示例：\(batch.sampleOldName) → \(batch.sampleNewName)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if !batch.isFullyUndone {
                                    HStack {
                                        Spacer()
                                        Button(role: .destructive) {
                                            confirmUndoRenameBatchId = batch.batchId
                                        } label: {
                                            Label("一键撤销此批次", systemImage: "arrow.uturn.backward.circle.fill")
                                        }
                                        .controlSize(.small)
                                        .buttonStyle(.bordered)
                                        .disabled(vm.isRenaming)
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(vm.selectedBatchId == batch.batchId ? Color.accentColor.opacity(0.10) : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                Task { await vm.loadBatchLogs(batchId: batch.batchId) }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 300, idealWidth: 360)

            VStack(spacing: 0) {
                HStack {
                    Text(vm.selectedBatchId.map { "重命名明细：\($0)（\(vm.selectedBatchLogs.count) 条）" } ?? "选择左侧批次查看明细")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()

                if vm.selectedBatchLogs.isEmpty {
                    Spacer()
                    Text("点击左侧任意批次查看每张照片的原名与新名对照")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List {
                        ForEach(vm.selectedBatchLogs) { item in
                            HStack(spacing: 8) {
                                Text(item.oldFileName)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Color.secondary)
                                    .frame(minWidth: 150, alignment: .leading)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                                Text(item.newFileName)
                                    .font(.caption.monospaced().weight(.medium))
                                    .foregroundStyle(item.undone ? Color.secondary : Color.primary)
                                    .strikethrough(item.undone)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(item.undone ? "已还原" : "已生效")
                                    .font(.caption2)
                                    .foregroundStyle(item.undone ? Color.secondary : Color.green)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
            }
            .frame(minWidth: 360)
        }
    }

    // MARK: - Move / Organize Rollback Split View

    private var moveUndoSplitView: some View {
        HSplitView {
            VStack(spacing: 0) {
                if vm.moveBatches.isEmpty {
                    Spacer()
                    emptyPlaceholder(
                        icon: "tray.and.arrow.up",
                        title: "暂无归档或隔离移动记录",
                        subtitle: "在「智能归档」或「重复对比」中移动文件后，每批记录都会保存在这里，随时支持一键回滚。"
                    )
                    Spacer()
                } else {
                    List {
                        ForEach(vm.moveBatches) { batch in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(batch.batchId)
                                        .font(.callout.monospaced().weight(.semibold))
                                    Spacer()
                                    statusPill(
                                        text: batch.isFullyUndone ? "已全部回滚" : "生效中 \(batch.activeCount)/\(batch.totalCount)",
                                        active: !batch.isFullyUndone
                                    )
                                }
                                Text("时间：\(batch.movedAt) · \(batch.sampleReason)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text("目标示例：\(batch.sampleDstPath)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                if !batch.isFullyUndone {
                                    HStack {
                                        Spacer()
                                        Button(role: .destructive) {
                                            confirmUndoMoveBatchId = batch.batchId
                                        } label: {
                                            Label("一键回滚此批次", systemImage: "arrow.uturn.backward.circle.fill")
                                        }
                                        .controlSize(.small)
                                        .buttonStyle(.bordered)
                                        .disabled(vm.isOrganizing || vm.isRenaming)
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(vm.selectedMoveBatchId == batch.batchId ? Color.accentColor.opacity(0.10) : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                Task { await vm.loadMoveBatchLogs(batchId: batch.batchId) }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 300, idealWidth: 360)

            VStack(spacing: 0) {
                HStack {
                    Text(vm.selectedMoveBatchId.map { "移动明细：\($0)（\(vm.selectedMoveBatchLogs.count) 条）" } ?? "选择左侧批次查看移动明细")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()

                if vm.selectedMoveBatchLogs.isEmpty {
                    Spacer()
                    Text("点击左侧任意归档/隔离批次查看完整源路径与目标路径")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List {
                        ForEach(vm.selectedMoveBatchLogs) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(URL(fileURLWithPath: item.srcPath).lastPathComponent)
                                        .font(.caption.monospaced().weight(.semibold))
                                    Text("· \(item.reason)")
                                        .font(.caption2)
                                        .foregroundStyle(Color.secondary)
                                    Spacer()
                                    Text(item.undone ? "已回滚" : "已移动")
                                        .font(.caption2)
                                        .foregroundStyle(item.undone ? Color.secondary : Color.green)
                                }
                                Text("从：\(item.srcPath)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("到：\(item.dstPath)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(item.undone ? Color.secondary : Color.accentColor)
                                    .strikethrough(item.undone)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
            }
            .frame(minWidth: 360)
        }
    }

    private func statusPill(text: String, active: Bool) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(active ? Color.green.opacity(0.18) : Color.secondary.opacity(0.18)))
            .foregroundStyle(active ? Color.green : Color.secondary)
    }

    private func emptyPlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
    }
}
