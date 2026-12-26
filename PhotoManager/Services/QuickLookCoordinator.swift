import AppKit
import Foundation
import QuickLookUI

@MainActor
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()

    private var previewURLs: [URL] = []

    func preview(url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        previewURLs = [url]

        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.dataSource = self
            panel.delegate = self
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    func togglePreview(url: URL?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else if let url {
            preview(url: url)
        }
    }

    func updateIfVisible(url: URL?) {
        guard let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        if let url, FileManager.default.fileExists(atPath: url.path) {
            previewURLs = [url]
            panel.dataSource = self
            panel.reloadData()
        } else {
            panel.orderOut(nil)
        }
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewURLs.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            guard index >= 0 && index < previewURLs.count else { return nil }
            return previewURLs[index] as NSURL
        }
    }
}
