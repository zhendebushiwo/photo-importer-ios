import Foundation
import Photos

enum MediaKind: String {
    case image
    case video
    case unsupported
}

struct MediaItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let kind: MediaKind
    let size: Int64
    var name: String { url.lastPathComponent }
}

struct FolderScanResult {
    var items: [MediaItem] = []
    var errorMessage: String?
}

@MainActor
final class ImportModel: ObservableObject {
    @Published var items: [MediaItem] = []
    @Published var isReadingFolder = false
    @Published var isImporting = false
    @Published var progress: Double = 0
    @Published var currentName = ""
    @Published var successCount = 0
    @Published var failCount = 0
    @Published var skipCount = 0
    @Published var failures: [String] = []
    @Published var statusText = "还没有选择文件"
    @Published var permissionDenied = false

    /// 由系统文件选择器直接授权的 URL（多选文件或文件夹根目录），
    /// 在用户清空/切换前持续持有安全访问权限。
    private var scopedURLs: [URL] = []

    nonisolated static let imageExts: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tiff", "tif",
        "webp", "dng", "bmp"
    ]
    nonisolated static let videoExts: Set<String> = [
        "mp4", "mov", "m4v", "3gp", "3g2", "qt"
    ]

    var supportedItems: [MediaItem] {
        items.filter { $0.kind != .unsupported }
    }

    var imageCount: Int { items.filter { $0.kind == .image }.count }
    var videoCount: Int { items.filter { $0.kind == .video }.count }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    // MARK: - 安全范围

    private func retainAccess(to urls: [URL]) {
        for url in urls {
            if url.startAccessingSecurityScopedResource() {
                scopedURLs.append(url)
            }
        }
    }

    private func releaseAccess() {
        for url in scopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        scopedURLs.removeAll()
    }

    nonisolated static func kind(for ext: String) -> MediaKind {
        let e = ext.lowercased()
        if imageExts.contains(e) { return .image }
        if videoExts.contains(e) { return .video }
        return .unsupported
    }

    nonisolated static func sizeOf(_ url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return Int64(v ?? 0)
    }

    /// 使用 NSFileCoordinator 协调读取文件夹，兼容 iCloud / 文件提供商占位文件。
    /// 调用前需已对 folder 调用 startAccessingSecurityScopedResource。
    nonisolated static func scanFolder(_ folder: URL) -> FolderScanResult {
        var result = FolderScanResult()
        var coordError: NSError?

        NSFileCoordinator().coordinate(
            readingItemAt: folder,
            options: [],
            error: &coordError
        ) { coordinatedURL in
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
            guard let enumerator = FileManager.default.enumerator(
                at: coordinatedURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            var files: [URL] = []
            for case let url as URL in enumerator {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
                   !isDir.boolValue {
                    files.append(url)
                }
            }

            result.items = files.map {
                MediaItem(
                    url: $0,
                    kind: kind(for: $0.pathExtension),
                    size: sizeOf($0)
                )
            }
        }

        if let error = coordError {
            result.errorMessage = error.localizedDescription
        }
        return result
    }

    /// 文件多选（in-place）或文件夹选择后的统一入口
    func handlePicked(_ urls: [URL], folder: Bool) {
        guard let firstURL = urls.first else { return }

        if folder {
            // 切换文件夹：释放上一个目录的授权，持有新目录。
            releaseAccess()
            retainAccess(to: [firstURL])

            isReadingFolder = true
            statusText = "正在读取文件夹；若文件在 iCloud 或网盘，可能需要先等待下载…"

            let root = firstURL
            Task.detached {
                let scan = Self.scanFolder(root)
                await MainActor.run {
                    self.isReadingFolder = false

                    if let message = scan.errorMessage {
                        self.statusText = "读取文件夹失败：\(message)。可把文件夹移动到“我的 iPhone”本地后重试。"
                        return
                    }

                    self.append(scan.items)
                    let supported = self.supportedItems.count

                    if scan.items.isEmpty {
                        self.statusText = "这个文件夹里没有找到文件。若文件在 iCloud，请先在“文件”App 中下载完成再选。"
                    } else {
                        self.statusText = "文件夹读取完成：共 \(self.items.count) 个文件，可导入 \(supported) 个。"
                    }
                }
            }
        } else {
            // in-place 多选：立即持有每个文件的安全访问权，不再让系统整批复制。
            retainAccess(to: urls)

            isReadingFolder = true
            statusText = "正在读取所选文件…"

            let picked = urls
            Task.detached {
                let mapped = picked.map {
                    MediaItem(
                        url: $0,
                        kind: Self.kind(for: $0.pathExtension),
                        size: Self.sizeOf($0)
                    )
                }
                await MainActor.run {
                    self.isReadingFolder = false
                    self.append(mapped)
                    let supported = self.supportedItems.count
                    self.statusText = "已选择 \(self.items.count) 个文件，可导入 \(supported) 个。"
                }
            }
        }
    }

    private func append(_ newItems: [MediaItem]) {
        var existing = Set(items.map { $0.url.standardizedFileURL.path })
        for item in newItems {
            let path = item.url.standardizedFileURL.path
            if existing.contains(path) { continue }
            existing.insert(path)
            items.append(item)
        }
        skipCount = items.filter { $0.kind == .unsupported }.count
    }

    func clear() {
        releaseAccess()
        items.removeAll()
        successCount = 0
        failCount = 0
        skipCount = 0
        failures.removeAll()
        progress = 0
        currentName = ""
        permissionDenied = false
        statusText = "还没有选择文件"
    }

    func startImport() async {
        let toImport = supportedItems
        guard !toImport.isEmpty else {
            statusText = "没有可导入的图片或视频（MKV/AVI 等格式不支持）"
            return
        }

        let auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard auth == .authorized || auth == .limited else {
            permissionDenied = true
            statusText = "没有相册添加权限，请在系统设置中允许“图库导入助手”添加照片"
            return
        }
        permissionDenied = false

        isImporting = true
        successCount = 0
        failCount = 0
        failures.removeAll()
        progress = 0

        let total = toImport.count
        for (index, item) in toImport.enumerated() {
            currentName = item.name
            let ok = await Self.importOne(item)
            if ok {
                successCount += 1
            } else {
                failCount += 1
                failures.append(item.name)
            }
            progress = Double(index + 1) / Double(total)
        }

        isImporting = false
        currentName = ""
        var text = "导入完成：成功 \(successCount) 个，失败 \(failCount) 个"
        if skipCount > 0 { text += "，不支持格式跳过 \(skipCount) 个" }
        if failCount > 0 {
            text += "。失败多为文件尚未下载完成或格式异常，可在“文件”App 下载后重试。"
        }
        statusText = text
    }

    nonisolated static func importOne(_ item: MediaItem) async -> Bool {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                switch item.kind {
                case .image:
                    _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: item.url)
                case .video:
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: item.url)
                case .unsupported:
                    break
                }
            } completionHandler: { ok, error in
                if let error = error {
                    print("导入失败 \(item.url.lastPathComponent): \(error.localizedDescription)")
                }
                continuation.resume(returning: ok)
            }
        }
    }
}
