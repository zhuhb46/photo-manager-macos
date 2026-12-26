import SwiftUI

struct OrganizeView: View {
    @Bindable var vm: PhotoLibraryViewModel

    @State private var selectedBucketFilter: String? = nil
    @State private var searchInPlan = ""
    @State private var showApplyConfirm = false

    private var readyToMoveItems: [OrganizePlanItem] {
        vm.organizePlanItems.filter { $0.isSelected && $0.fileExists && !$0.alreadyAtTarget }
    }

    private var displayedIndices: [Int] {
        let q = searchInPlan.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return vm.organizePlanItems.indices.filter { idx in
            let item = vm.organizePlanItems[idx]
            if let bucket = selectedBucketFilter, item.topBucket != bucket {
                return false
            }
            if !q.isEmpty {
                return item.photo.fileName.lowercased().contains(q)
                    || item.targetRelPath.lowercased().contains(q)
                    || item.reason.lowercased().contains(q)
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // MARK: - Top Rule & Target Controls
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Label("归档目标根目录：", systemImage: "folder.badge.gearshape")
                        .font(.callout.weight(.medium))
                    Text(vm.organizeConfig.targetRoot)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))

                    Button("更改目标目录...") {
                        vm.promptSelectOrganizeTargetRoot()
                    }
                    .controlSize(.small)

                    Picker("常规照片目录结构", selection: Binding(
                        get: { vm.organizeConfig.photoLayout },
                        set: {
                            vm.organizeConfig.photoLayout = $0
                            vm.rebuildOrganizePlan()
                        }
                    )) {
                        ForEach(OrganizePhotoLayout.allCases) { layout in
                            Text(layout.rawValue).tag(layout)
                        }
                    }
                    .frame(width: 260)

                    Spacer()
                }

                // Rule toggles
                HStack(spacing: 14) {
                    ruleToggle("拆分屏幕截图", keyPath: \.separateScreenshots)
                    ruleToggle("拆分文档证件与票据", keyPath: \.separateDocumentsAndReceipts)
                    ruleToggle("隔离完全重复", keyPath: \.separateExactDups)
                    ruleToggle("隔离低清副本", keyPath: \.separateLowResDups)
                    ruleToggle("隔离疑似废片", keyPath: \.separateBlurry)
                    ruleToggle("单列仅修改时间(mtime)", keyPath: \.separateUnreliableDates)
                    Spacer()
                }

                // Action Row
                HStack(spacing: 10) {
                    Button {
                        Task { await vm.normalizeDriftedCategories() }
                    } label: {
                        Label("清洗异常漂移类目", systemImage: "wand.and.rays")
                    }
                    .controlSize(.small)
                    .help("将模型偶尔填错的极少数非标准类目（如 办公/学校、居家 等）归一化回标准 15 类")

                    Button {
                        vm.exportOrganizePlanCSV()
                    } label: {
                        Label("导出归档计划 CSV", systemImage: "tablecells")
                    }
                    .controlSize(.small)
                    .disabled(vm.organizePlanItems.isEmpty)

                    Button {
                        Task { await vm.exportFullCatalogCSV() }
                    } label: {
                        Label("导出全库标签 CSV", systemImage: "square.and.arrow.up")
                    }
                    .controlSize(.small)

                    Spacer()

                    TextField("过滤归档预览...", text: $searchInPlan)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                        .controlSize(.small)

                    Button("全选") { vm.setAllOrganizeItemsSelected(true) }
                        .controlSize(.small)
                    Button("全不选") { vm.setAllOrganizeItemsSelected(false) }
                        .controlSize(.small)

                    Button {
                        showApplyConfirm = true
                    } label: {
                        if vm.isOrganizing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("执行归档移动 (\(readyToMoveItems.count) 张)", systemImage: "tray.full.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(readyToMoveItems.isEmpty || vm.isOrganizing || vm.activeLibrary?.volumeState != .onlineWritable)
                }
            }
            .padding(12)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // MARK: - Bucket Summary Strip
            if !vm.organizeBuckets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        bucketCard(
                            name: "全部归档项",
                            count: vm.organizePlanItems.count,
                            bytes: vm.organizePlanItems.reduce(0) { $0 + $1.photo.sizeBytes },
                            isSelected: selectedBucketFilter == nil,
                            color: .accentColor
                        ) {
                            selectedBucketFilter = nil
                        }

                        ForEach(vm.organizeBuckets) { b in
                            bucketCard(
                                name: b.name,
                                count: b.count,
                                bytes: b.totalBytes,
                                isSelected: selectedBucketFilter == b.name,
                                color: bucketColor(b.name)
                            ) {
                                selectedBucketFilter = (selectedBucketFilter == b.name) ? nil : b.name
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                Divider()
            }

            // MARK: - Dry-Run Preview Header
            HStack(spacing: 10) {
                Text("选").frame(width: 24, alignment: .center)
                Text("当前文件名").frame(minWidth: 180, maxWidth: 220, alignment: .leading)
                Text("→ 目标相对路径").frame(maxWidth: .infinity, alignment: .leading)
                Text("归档原因").frame(width: 190, alignment: .leading)
                Text("状态").frame(width: 80, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // MARK: - Dry-Run Preview Table
            if displayedIndices.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("当前视图没有可预览的归档项")
                        .font(.headline)
                }
                Spacer()
            } else {
                List {
                    ForEach(displayedIndices, id: \.self) { idx in
                        let item = vm.organizePlanItems[idx]
                        HStack(spacing: 10) {
                            Toggle("", isOn: $vm.organizePlanItems[idx].isSelected)
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                .disabled(!item.fileExists || item.alreadyAtTarget)
                                .frame(width: 24)

                            Text(item.photo.fileName)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(minWidth: 180, maxWidth: 220, alignment: .leading)

                            Text(item.targetRelPath)
                                .font(.caption.monospaced().weight(.medium))
                                .foregroundStyle(item.alreadyAtTarget ? Color.secondary : bucketColor(item.topBucket))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Text(item.reason)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(width: 190, alignment: .leading)

                            Text(!item.fileExists ? "原图缺失" : (item.alreadyAtTarget ? "已到位" : "待移动"))
                                .font(.caption2)
                                .foregroundStyle(!item.fileExists ? .red : (item.alreadyAtTarget ? .green : .secondary))
                                .frame(width: 80, alignment: .trailing)
                        }
                        .padding(.vertical, 1)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .onAppear {
            Task { await vm.prepareOrganizePlan() }
        }
        .confirmationDialog(
            "确认执行智能归档移动？",
            isPresented: $showApplyConfirm,
            titleVisibility: .visible
        ) {
            Button("确认移动这 \(readyToMoveItems.count) 张图片（可一键回滚）", role: .destructive) {
                Task { await vm.executeOrganizePlan() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把 \(readyToMoveItems.count) 张图片安全移动到：\n\(vm.organizeConfig.targetRoot)\n支持跨盘复制大小校验，绝不删除任何原图，完整记录写入 move_log，随时可在「撤销历史」一键整批回滚。")
        }
    }

    private func ruleToggle(_ title: String, keyPath: WritableKeyPath<OrganizeConfig, Bool>) -> some View {
        Toggle(title, isOn: Binding(
            get: { vm.organizeConfig[keyPath: keyPath] },
            set: {
                vm.organizeConfig[keyPath: keyPath] = $0
                vm.rebuildOrganizePlan()
            }
        ))
        .toggleStyle(.checkbox)
        .font(.caption)
    }

    private func bucketColor(_ name: String) -> Color {
        if name == "照片" { return .blue }
        if name == "屏幕截图" { return .purple }
        if name == "文档与票据" { return .teal }
        if name.contains("完全重复") { return .red }
        if name.contains("低清") || name.contains("废片") { return .orange }
        return .secondary
    }

    private func bucketCard(
        name: String,
        count: Int,
        bytes: Int64,
        isSelected: Bool,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSelected ? .white : color)
                HStack(spacing: 6) {
                    Text("\(count) 张")
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(isSelected ? .white : .primary)
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? color : Color(nsColor: .windowBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(color.opacity(isSelected ? 0 : 0.35), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
