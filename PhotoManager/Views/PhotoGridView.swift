import AppKit
import SwiftUI

struct PhotoGridView: View {
    @Bindable var vm: PhotoLibraryViewModel

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: vm.thumbnailScale, maximum: vm.thumbnailScale + 36), spacing: 12)]
    }

    var body: some View {
        VStack(spacing: 0) {
            // MARK: - Top Filter & Search Bar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索关键词、描述、文件名、相机（空格分隔多词）...", text: Binding(
                        get: { vm.filter.searchText },
                        set: {
                            vm.filter.searchText = $0
                            vm.scheduleSearchFilter()
                        }
                    ))
                    .textFieldStyle(.plain)

                    if !vm.filter.searchText.isEmpty {
                        Button {
                            vm.filter.searchText = ""
                            vm.applyFilters()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                )

                Picker("排序", selection: Binding(
                    get: { vm.filter.sortOption },
                    set: {
                        vm.filter.sortOption = $0
                        vm.applyFilters()
                    }
                )) {
                    ForEach(PhotoSortOption.allCases) { opt in
                        Text(opt.rawValue).tag(opt)
                    }
                }
                .labelsHidden()
                .frame(width: 165)

                HStack(spacing: 4) {
                    Image(systemName: "photo")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Slider(value: $vm.thumbnailScale, in: 120...260)
                        .frame(width: 85)
                    Image(systemName: "photo.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // MARK: - Active Selection / Action Strip
            HStack(spacing: 10) {
                Text("共显示 \(vm.photos.count) 张图片")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                if !vm.selectedPhotoIDs.isEmpty {
                    Text("· 已选 \(vm.selectedPhotoIDs.count) 张")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }

                Spacer()

                if !vm.photos.isEmpty {
                    Button(vm.selectedPhotoIDs.count == vm.photos.count ? "取消全选" : "全选当前") {
                        if vm.selectedPhotoIDs.count == vm.photos.count {
                            vm.clearSelection()
                        } else {
                            vm.selectAllFiltered()
                        }
                    }
                    .controlSize(.small)

                    Button {
                        vm.renameScope = vm.selectedPhotoIDs.isEmpty ? .filtered : .selected
                        vm.activeTab = .batchRename
                        vm.rebuildRenamePreview()
                    } label: {
                        Label(
                            vm.selectedPhotoIDs.isEmpty ? "重命名当前结果" : "重命名已选 (\(vm.selectedPhotoIDs.count))",
                            systemImage: "pencil.and.list.clipboard"
                        )
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))

            Divider()

            // MARK: - Grid Body
            if vm.isLoading && vm.photos.isEmpty {
                Spacer()
                ProgressView("正在加载图库...")
                Spacer()
            } else if vm.photos.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text(vm.filter.hasActiveFilters ? "当前筛选条件下没有匹配的图片" : "尚未加载图片")
                        .font(.headline)
                    if vm.filter.hasActiveFilters {
                        Button("重置筛选条件") {
                            vm.resetFilters()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(vm.photos) { photo in
                            PhotoGridCell(
                                photo: photo,
                                size: vm.thumbnailScale,
                                isSelected: vm.selectedPhotoIDs.contains(photo.id),
                                isFocused: vm.focusedPhotoID == photo.id
                            )
                            .onTapGesture(count: 2) {
                                vm.selectPhoto(photo, extending: false)
                                QuickLookCoordinator.shared.preview(url: photo.fileURL)
                            }
                            .onTapGesture {
                                let extending = NSEvent.modifierFlags.contains(.command)
                                vm.selectPhoto(photo, extending: extending)
                            }
                            .contextMenu {
                                Button("快速预览（空格）") {
                                    vm.selectPhoto(photo, extending: false)
                                    QuickLookCoordinator.shared.preview(url: photo.fileURL)
                                }
                                Button("在访达中显示") {
                                    vm.revealInFinder(photo)
                                }
                                Divider()
                                Button("去批量重命名此图") {
                                    vm.selectPhoto(photo, extending: false)
                                    vm.renameScope = .selected
                                    vm.activeTab = .batchRename
                                    vm.rebuildRenamePreview()
                                }
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}

private struct PhotoGridCell: View {
    let photo: PhotoRecord
    let size: Double
    let isSelected: Bool
    let isFocused: Bool

    @State private var image: NSImage? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(height: size * 0.78)
                    .overlay {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(height: size * 0.78)
                                .clipped()
                        } else {
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(.secondary.opacity(0.5))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                // Subtle status badges
                HStack(spacing: 4) {
                    if photo.dupRole != "unique" && photo.dupRole != "primary" {
                        badgePill("副本", color: .orange)
                    }
                    if photo.quality == "严重模糊/废片" || photo.quality == "过曝/过暗" {
                        badgePill("废片", color: .red)
                    }
                    if photo.hasText {
                        badgePill("文", color: .blue)
                    }
                }
                .padding(5)

                if isSelected {
                    VStack {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.body)
                                .shadow(radius: 2)
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(6)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(
                        isFocused ? Color.accentColor : (isSelected ? Color.accentColor.opacity(0.75) : Color.clear),
                        lineWidth: isFocused ? 2.5 : 2
                    )
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(photo.displayShortTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                HStack(spacing: 4) {
                    Text(photo.effectiveDate.prefix(10))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Text(photo.category.isEmpty ? "未分类" : photo.category)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.5))
        )
        .task(id: "\(photo.cacheKey)_\(photo.absPath)") {
            let targetPx = 360
            if let cached = ThumbnailCache.shared.cachedImage(cacheKey: photo.cacheKey, pixelSize: targetPx) {
                image = cached
            } else {
                image = await ThumbnailCache.shared.loadThumbnail(
                    url: photo.fileURL,
                    cacheKey: photo.cacheKey,
                    pixelSize: targetPx
                )
            }
        }
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.85)))
            .foregroundStyle(.white)
    }
}
