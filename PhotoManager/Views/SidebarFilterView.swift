import SwiftUI

struct SidebarFilterView: View {
    @Bindable var vm: PhotoLibraryViewModel

    @State private var expandCategories = true
    @State private var expandYears = true
    @State private var expandQuality = true
    @State private var expandScene = false
    @State private var expandActivity = false
    @State private var expandLighting = false
    @State private var expandDateSource = false
    @State private var expandDupRole = false

    var body: some View {
        List {
            // MARK: - Multi-Library & External Drive Switcher
            Section {
                ForEach(vm.libraries) { lib in
                    let isActive = (vm.activeLibrary?.id == lib.id)
                    let volState = lib.volumeState
                    Button {
                        Task { await vm.openLibrary(lib) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: lib.isExternalDrive ? "externaldrive.fill" : "folder.fill")
                                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(lib.name)
                                        .font(.subheadline.weight(isActive ? .semibold : .regular))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Circle()
                                        .fill(volState == .onlineWritable ? Color.green : (volState == .onlineReadOnly ? Color.orange : Color.red))
                                        .frame(width: 6, height: 6)
                                }
                                Text(volState == .offline ? "离线（可查索引）· \(lib.sourceRoot)" : lib.sourceRoot)
                                    .font(.caption2)
                                    .foregroundStyle(volState == .offline ? .orange : .secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(isActive ? Color.accentColor.opacity(0.10) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("扫描与 AI 打标") {
                            Task {
                                await vm.openLibrary(lib)
                                vm.activeTab = .scanAndTag
                            }
                        }
                        if vm.libraries.count > 1 {
                            Divider()
                            Button("从列表移除（不删文件）", role: .destructive) {
                                vm.removeLibraryBookmark(lib)
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        vm.promptAddPhotoFolder()
                    } label: {
                        Label("添加目录/硬盘", systemImage: "folder.badge.plus")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        vm.promptAddLibraryDB()
                    } label: {
                        Label("打开 .db", systemImage: "cylinder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.top, 2)
            } header: {
                HStack {
                    Text("图库源（仅图片）")
                    Spacer()
                    Text("\(vm.facets.totalImages) 张")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            // MARK: - Quick Status & Actions
            if vm.facets.pendingPrimaryImages > 0 || vm.facets.duplicateGroupCount > 0 {
                Section("快捷入口") {
                    if vm.facets.pendingPrimaryImages > 0 {
                        Button {
                            vm.activeTab = .scanAndTag
                        } label: {
                            HStack {
                                Label("待 AI 打标主图", systemImage: "cpu")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Spacer()
                                Text("\(vm.facets.pendingPrimaryImages)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if vm.facets.duplicateGroupCount > 0 {
                        Button {
                            vm.activeTab = .duplicates
                        } label: {
                            HStack {
                                Label("重复图对比清理", systemImage: "square.on.square")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                Spacer()
                                Text("\(vm.facets.duplicateGroupCount) 组")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // MARK: - Quick Toggles
            Section {
                Toggle(isOn: Binding(
                    get: { vm.filter.onlyPrimaries },
                    set: { vm.filter.onlyPrimaries = $0; vm.applyFilters() }
                )) {
                    HStack {
                        Text("仅高清主图")
                        Spacer()
                        Text("\(vm.facets.primaryCount)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)

                Toggle(isOn: Binding(
                    get: { vm.filter.onlyWithText },
                    set: { vm.filter.onlyWithText = $0; vm.applyFilters() }
                )) {
                    HStack {
                        Text("仅含文字 / 票据 / 截图")
                        Spacer()
                        Text("\(vm.facets.withTextCount)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)

                if vm.filter.hasActiveFilters {
                    Button(role: .destructive) {
                        vm.resetFilters()
                    } label: {
                        Label("清空全部筛选条件", systemImage: "xmark.circle.fill")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } header: {
                Text("快捷开关")
            }

            // MARK: - Faceted Filters
            facetSection(
                title: "主类别",
                isExpanded: $expandCategories,
                buckets: vm.facets.categories,
                selected: vm.filter.category,
                labelTransform: { $0 }
            ) { val in
                vm.filter.category = (vm.filter.category == val) ? nil : val
                vm.applyFilters()
            }

            facetSection(
                title: "拍摄年份",
                isExpanded: $expandYears,
                buckets: vm.facets.years,
                selected: vm.filter.year,
                labelTransform: { $0 == "未知" ? "未知年份" : "\($0) 年" }
            ) { val in
                vm.filter.year = (vm.filter.year == val) ? nil : val
                vm.applyFilters()
            }

            facetSection(
                title: "画质评估",
                isExpanded: $expandQuality,
                buckets: vm.facets.qualities,
                selected: vm.filter.quality,
                labelTransform: { $0 }
            ) { val in
                vm.filter.quality = (vm.filter.quality == val) ? nil : val
                vm.applyFilters()
            }

            facetSection(
                title: "场景环境",
                isExpanded: $expandScene,
                buckets: vm.facets.scenes,
                selected: vm.filter.scene,
                labelTransform: { $0 }
            ) { val in
                vm.filter.scene = (vm.filter.scene == val) ? nil : val
                vm.applyFilters()
            }

            facetSection(
                title: "活动主题",
                isExpanded: $expandActivity,
                buckets: vm.facets.activities,
                selected: vm.filter.activity,
                labelTransform: { $0 }
            ) { val in
                vm.filter.activity = (vm.filter.activity == val) ? nil : val
                vm.applyFilters()
            }

            facetSection(
                title: "光线氛围",
                isExpanded: $expandLighting,
                buckets: vm.facets.lightings,
                selected: vm.filter.lighting,
                labelTransform: { $0 }
            ) { val in
                vm.filter.lighting = (vm.filter.lighting == val) ? nil : val
                vm.applyFilters()
            }

            facetSection(
                title: "时间来源",
                isExpanded: $expandDateSource,
                buckets: vm.facets.dateSources,
                selected: vm.filter.dateSource,
                labelTransform: { Taxonomy.dateSourceLabel($0) }
            ) { val in
                vm.filter.dateSource = (vm.filter.dateSource == val) ? nil : val
                vm.applyFilters()
            }

            facetSection(
                title: "重复角色",
                isExpanded: $expandDupRole,
                buckets: vm.facets.dupRoles,
                selected: vm.filter.dupRole,
                labelTransform: { Taxonomy.dupRoleLabel($0) }
            ) { val in
                vm.filter.dupRole = (vm.filter.dupRole == val) ? nil : val
                vm.applyFilters()
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 235, idealWidth: 260)
    }

    @ViewBuilder
    private func facetSection(
        title: String,
        isExpanded: Binding<Bool>,
        buckets: [FacetBucket],
        selected: String?,
        labelTransform: @escaping (String) -> String,
        onToggle: @escaping (String) -> Void
    ) -> some View {
        Section {
            DisclosureGroup(isExpanded: isExpanded) {
                ForEach(buckets) { bucket in
                    let isSelected = (selected == bucket.value)
                    Button {
                        onToggle(bucket.value)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
                            Text(labelTransform(bucket.value))
                                .font(.callout)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(bucket.count)")
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12))
                                )
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    if let selected {
                        Text(labelTransform(selected))
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }
                }
            }
        }
    }
}
