import AppKit
import SwiftUI

@main
struct PhotoManagerApp: App {
    @State private var vm = PhotoLibraryViewModel()

    var body: some Scene {
        WindowGroup("Photo Manager") {
            ContentView(vm: vm)
                .onAppear {
                    installSpacebarQuickLookMonitor()
                }
        }
        .defaultSize(width: 1380, height: 880)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加照片目录 / 移动硬盘...") {
                    vm.promptAddPhotoFolder()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("打开已有数据库 (catalog.db)...") {
                    vm.promptAddLibraryDB()
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button("刷新当前图库") {
                    Task { await vm.reloadAll() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("导出全库标签 CSV...") {
                    Task { await vm.exportFullCatalogCSV() }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }

            CommandMenu("工作区") {
                Button("图库浏览") {
                    vm.activeTab = .gallery
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("AI 智能找图") {
                    vm.activeTab = .smartSearch
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("扫描与 AI 打标") {
                    vm.activeTab = .scanAndTag
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("重复对比与隔离") {
                    vm.activeTab = .duplicates
                    Task { await vm.reloadDuplicatesAndMoves() }
                }
                .keyboardShortcut("4", modifiers: .command)

                Button("批量重命名") {
                    vm.activeTab = .batchRename
                    vm.rebuildRenamePreview()
                }
                .keyboardShortcut("5", modifiers: .command)

                Button("智能归档") {
                    vm.activeTab = .organize
                    Task { await vm.prepareOrganizePlan() }
                }
                .keyboardShortcut("6", modifiers: .command)

                Button("撤销历史") {
                    vm.activeTab = .renameHistory
                }
                .keyboardShortcut("7", modifiers: .command)

                Divider()

                Button("快速预览选中照片") {
                    vm.toggleQuickLookForFocused()
                }
                .disabled(vm.focusedPhoto == nil)

                Button("在访达中显示") {
                    if let p = vm.focusedPhoto {
                        vm.revealInFinder(p)
                    }
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(vm.focusedPhoto == nil)
            }
        }
    }

    private func installSpacebarQuickLookMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 49, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
                return event
            }
            if let responder = NSApp.keyWindow?.firstResponder,
               responder is NSTextView || responder is NSTextField
            {
                return event
            }
            if (vm.activeTab == .gallery || vm.activeTab == .smartSearch), vm.focusedPhoto != nil {
                vm.toggleQuickLookForFocused()
                return nil
            }
            return event
        }
    }
}
