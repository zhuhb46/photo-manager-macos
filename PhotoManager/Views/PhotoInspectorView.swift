import SwiftUI

struct PhotoInspectorView: View {
    @Bindable var vm: PhotoLibraryViewModel

    @State private var previewImage: NSImage? = nil
    @State private var editCategory: String = ""
    @State private var editScene: String = ""
    @State private var editActivity: String = ""
    @State private var editLighting: String = ""
    @State private var editQuality: String = ""
    @State private var editHasText: Bool = false
    @State private var editShortTitle: String = ""
    @State private var editKeywords: String = ""
    @State private var editBrief: String = ""
    @State private var syncToGroup: Bool = true

    var body: some View {
        Group {
            if let photo = vm.focusedPhoto {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // Preview box
                        ZStack {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.secondary.opacity(0.12))
                                .frame(height: 210)
                            if let previewImage {
                                Image(nsImage: previewImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxHeight: 210)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                ProgressView()
                            }
                        }
                        .onTapGesture {
                            QuickLookCoordinator.shared.preview(url: photo.fileURL)
                        }
                        .help("点击或按空格键使用 QuickLook 预览原图")

                        // Quick Actions
                        HStack(spacing: 8) {
                            Button {
                                QuickLookCoordinator.shared.preview(url: photo.fileURL)
                            } label: {
                                Label("快速预览", systemImage: "eye")
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.small)

                            Button {
                                vm.revealInFinder(photo)
                            } label: {
                                Label("访达定位", systemImage: "folder")
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.small)
                        }

                        // Metadata Card
                        GroupBox("文件与拍摄信息") {
                            VStack(alignment: .leading, spacing: 6) {
                                metaRow("文件名", photo.fileName)
                                metaRow("创建时间", photo.effectiveDate.isEmpty ? "未知" : photo.effectiveDate)
                                metaRow("时间来源", Taxonomy.dateSourceLabel(photo.dateSource))
                                metaRow("分辨率", photo.resolutionText)
                                metaRow("大小", photo.formattedSize)
                                if !photo.cameraModel.isEmpty {
                                    metaRow("拍摄设备", "\(photo.cameraMake) \(photo.cameraModel)".trimmingCharacters(in: .whitespaces))
                                }
                                metaRow("重复状态", Taxonomy.dupRoleLabel(photo.dupRole) + (photo.matchGroup.isEmpty ? "" : " (\(photo.matchGroup))"))
                                metaRow("目标新名预览", ShortTitleGenerator.buildProposedFileName(
                                    photo: photo,
                                    shortTitle: editShortTitle.isEmpty ? photo.displayShortTitle : editShortTitle,
                                    dateFormat: vm.renameDateFormat,
                                    separator: vm.renameSeparator,
                                    maxLength: vm.renameMaxTitleLength
                                ))
                            }
                            .padding(.vertical, 4)
                        }

                        // Editable AI Tags Card
                        GroupBox("AI 多维标签（可直接编辑）") {
                            VStack(alignment: .leading, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("简短内容概括（用于重命名）")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    TextField("4~8字简短标题", text: $editShortTitle)
                                        .textFieldStyle(.roundedBorder)
                                }

                                tagPicker("主类别", selection: $editCategory, options: Taxonomy.categories)
                                tagPicker("场景环境", selection: $editScene, options: Taxonomy.scenes)
                                tagPicker("活动主题", selection: $editActivity, options: Taxonomy.activities)
                                tagPicker("光线氛围", selection: $editLighting, options: Taxonomy.lightings)
                                tagPicker("画质评估", selection: $editQuality, options: Taxonomy.qualities)

                                Toggle("画面包含可识别文字 / 截图 / 票据", isOn: $editHasText)
                                    .toggleStyle(.checkbox)
                                    .font(.caption)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("关键词（/ 分隔）")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    TextField("关键词", text: $editKeywords)
                                        .textFieldStyle(.roundedBorder)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("一句话描述")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    TextEditor(text: $editBrief)
                                        .font(.callout)
                                        .frame(height: 62)
                                        .padding(4)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                        )
                                }

                                if !photo.matchGroup.isEmpty {
                                    Toggle("同步修改至同组副本 (\(photo.matchGroup))", isOn: $syncToGroup)
                                        .toggleStyle(.checkbox)
                                        .font(.caption)
                                }

                                Button {
                                    Task {
                                        await vm.saveTags(
                                            for: photo,
                                            category: editCategory,
                                            scene: editScene,
                                            activity: editActivity,
                                            lighting: editLighting,
                                            quality: editQuality,
                                            hasText: editHasText,
                                            shortTitle: editShortTitle,
                                            keywords: editKeywords,
                                            brief: editBrief,
                                            syncToGroup: syncToGroup
                                        )
                                    }
                                } label: {
                                    Label("保存标签修改", systemImage: "checkmark.circle.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .padding(12)
                }
                .task(id: "\(photo.id)_\(photo.absPath)") {
                    syncFields(from: photo)
                    previewImage = nil
                    previewImage = await ThumbnailCache.shared.loadThumbnail(
                        url: photo.fileURL,
                        cacheKey: photo.cacheKey,
                        pixelSize: 720
                    )
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text("选中任意照片查看详情")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("提示：选中后按 空格键 可秒开原生大图预览")
                        .font(.caption)
                        .foregroundStyle(.secondary.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
        .frame(minWidth: 270, idealWidth: 310, maxWidth: 360)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func syncFields(from photo: PhotoRecord) {
        editCategory = photo.category
        editScene = photo.scene
        editActivity = photo.activity
        editLighting = photo.lighting
        editQuality = photo.quality
        editHasText = photo.hasText
        editShortTitle = photo.shortTitle.isEmpty ? photo.displayShortTitle : photo.shortTitle
        editKeywords = photo.keywords
        editBrief = photo.brief
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tagPicker(_ title: String, selection: Binding<String>, options: [String]) -> some View {
        let allOptions: [String] = {
            if !selection.wrappedValue.isEmpty && !options.contains(selection.wrappedValue) {
                return [selection.wrappedValue] + options
            }
            return options
        }()
        return HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Picker(title, selection: selection) {
                if selection.wrappedValue.isEmpty {
                    Text("未标注").tag("")
                }
                ForEach(allOptions, id: \.self) { opt in
                    Text(opt).tag(opt)
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }
    }
}
