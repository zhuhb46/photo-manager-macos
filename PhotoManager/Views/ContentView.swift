import SwiftUI

struct ContentView: View {
    @Bindable var vm: PhotoLibraryViewModel

    private var inspectorAllowed: Bool {
        vm.activeTab == .gallery || vm.activeTab == .smartSearch || vm.activeTab == .batchRename
    }

    var body: some View {
        NavigationSplitView {
            SidebarFilterView(vm: vm)
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let banner = vm.statusBanner {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(banner)
                                .font(.caption)
                                .lineLimit(2)
                            Spacer()
                            Button {
                                vm.statusBanner = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.green.opacity(0.12))
                        Divider()
                    }

                    switch vm.activeTab {
                    case .gallery:
                        PhotoGridView(vm: vm)
                    case .smartSearch:
                        SmartSearchView(vm: vm)
                    case .scanAndTag:
                        ScanAndTagView(vm: vm)
                    case .duplicates:
                        DuplicateReviewView(vm: vm)
                    case .batchRename:
                        BatchRenameView(vm: vm)
                    case .organize:
                        OrganizeView(vm: vm)
                    case .renameHistory:
                        RenameHistoryView(vm: vm)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if vm.showInspector && inspectorAllowed {
                    Divider()
                    PhotoInspectorView(vm: vm)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("工作区", selection: Binding(
                    get: { vm.activeTab },
                    set: { newTab in
                        vm.activeTab = newTab
                        if newTab == .batchRename {
                            vm.rebuildRenamePreview()
                        } else if newTab == .organize {
                            Task { await vm.prepareOrganizePlan() }
                        } else if newTab == .duplicates {
                            Task { await vm.reloadDuplicatesAndMoves() }
                        } else if newTab == .renameHistory {
                            Task { await vm.reloadAll() }
                        } else if newTab == .scanAndTag || newTab == .smartSearch {
                            Task { await vm.refreshOllamaModels() }
                        }
                    }
                )) {
                    ForEach(WorkspaceTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 600)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await vm.reloadAll() }
                } label: {
                    Label("刷新图库", systemImage: "arrow.clockwise")
                }
                .help("重新加载数据库与筛选统计")

                Button {
                    vm.toggleQuickLookForFocused()
                } label: {
                    Label("快速预览", systemImage: "eye")
                }
                .disabled(vm.focusedPhoto == nil)
                .help("快速预览当前选中照片（空格键）")

                Button {
                    vm.showInspector.toggle()
                } label: {
                    Label("详情面板", systemImage: "sidebar.right")
                }
                .disabled(!inspectorAllowed)
                .help("显示或隐藏右侧照片详情与标签编辑面板")
            }
        }
        .alert("操作提示", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) {
                vm.errorMessage = nil
            }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .frame(minWidth: 1120, minHeight: 700)
    }
}
