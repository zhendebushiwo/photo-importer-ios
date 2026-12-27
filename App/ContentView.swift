import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var model = ImportModel()
    @State private var showFiles = false
    @State private var showFolder = false

    private var byteFormatter: ByteCountFormatter {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    headerCard

                    pickerButtons

                    summaryCard

                    importCard

                    if !model.failures.isEmpty {
                        failuresCard
                    }

                    helpCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("图库导入助手")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showFiles) {
                DocumentPicker(mode: .files) { urls in
                    model.handlePicked(urls, folder: false)
                }
            }
            .sheet(isPresented: $showFolder) {
                DocumentPicker(mode: .folder) { urls in
                    model.handlePicked(urls, folder: true)
                }
            }
        }
    }

    // MARK: - 顶部说明
    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("从“文件”批量导入系统照片图库", systemImage: "photo.on.rectangle.angled")
                .font(.headline)
            Text("可一次多选照片/视频，或直接选择整个文件夹自动递归读取。只向图库新增，不会删除或修改原文件。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - 选择按钮
    private var pickerButtons: some View {
        VStack(spacing: 12) {
            Button {
                showFiles = true
            } label: {
                Label("选择照片 / 视频文件（可多选）", systemImage: "doc.on.doc")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(model.isImporting || model.isReadingFolder)

            Button {
                showFolder = true
            } label: {
                Label("选择整个文件夹（自动读取全部）", systemImage: "folder")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.bordered)
            .disabled(model.isImporting || model.isReadingFolder)

            if model.isReadingFolder {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取文件列表，请稍候…").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 已选摘要
    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已选文件").font(.headline)
                Spacer()
                if !model.items.isEmpty && !model.isImporting {
                    Button("清空", role: .destructive) { model.clear() }
                        .font(.subheadline)
                }
            }

            if model.items.isEmpty {
                Text("尚未选择文件。点上面按钮，从“文件”App 里选择。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    statBox(title: "总数", value: "\(model.items.count)", color: .primary)
                    statBox(title: "照片", value: "\(model.imageCount)", color: .blue)
                    statBox(title: "视频", value: "\(model.videoCount)", color: .purple)
                    statBox(title: "不支持", value: "\(model.skipCount)", color: .orange)
                }
                Text("总大小约 \(byteFormatter.string(fromByteCount: model.totalSize))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func statBox(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.bold)).foregroundStyle(color)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 导入
    private var importCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                Task { await model.startImport() }
            } label: {
                HStack {
                    if model.isImporting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.down.fill")
                    }
                    Text(model.isImporting ? "正在导入…" : "开始导入到系统图库")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(model.supportedItems.isEmpty || model.isImporting || model.isReadingFolder)

            if model.isImporting || model.progress > 0 {
                ProgressView(value: model.progress)
                Text("\(Int(model.progress * 100))%  \(model.currentName)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(model.statusText)
                .font(.subheadline)
                .foregroundStyle(model.permissionDenied ? .red : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.permissionDenied {
                Button("去系统设置开启相册权限") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.subheadline)
            }

            if model.successCount > 0 || model.failCount > 0 {
                HStack(spacing: 16) {
                    Label("成功 \(model.successCount)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Label("失败 \(model.failCount)", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - 失败清单
    private var failuresCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("失败文件（\(model.failures.count)）").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.failures.enumerated()), id: \.offset) { _, name in
                        Text("• \(name)")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 160)
            Button("复制失败文件名") {
                UIPasteboard.general.string = model.failures.joined(separator: "\n")
            }
            .font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - 帮助
    private var helpCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("使用说明").font(.headline)
            bullet("支持照片：JPG、JPEG、PNG、HEIC、HEIF、GIF、WebP、DNG 等。")
            bullet("支持视频：MP4、MOV、M4V、3GP。")
            bullet("MKV、AVI、TS、FLV、WMV 等格式系统图库不支持，会自动跳过，可用视界 MPV、VLC 播放。")
            bullet("若文件在 iCloud 云盘且未下载到本机，请先在“文件”App 里等待下载完成再导入。")
            bullet("选文件夹时若已进入文件夹内部，请点左上角返回，选中文件夹本身后再点右上角“打开”。")
            bullet("文件较多时导入需要几分钟，进度条会显示当前文件，请保持 App 在前台、不要锁屏。")
            bullet("2000 个以上建议分批选择；导入时保持 App 在前台，不要锁屏。")
            bullet("导入只新增到“照片”，不会删除“文件”里的原始文件。")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("·").font(.subheadline)
            Text(text).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#Preview {
    ContentView()
}
