import Foundation
import Photos
import UIKit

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

    private var securityRoot: URL?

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

    nonisolated static func enumerateFolder(_ folder: URL) -> [URL] {
        var result: [URL] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return result }

        for case let url as URL in enumerator {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
               !isDir.boolValue {
                result.append(url)
            }
        }
        return result
    }

    /// 文件多选（asCopy）或文件夹选择后的统一入口
    func handlePicked(_ urls: [URL], folder: Bool) {
        guard !urls.isEmpty else { return }

        if folder, let root = urls.first {
            if let oldRoot = securityRoot {
                oldRoot.stopAccessingSecurityScopedResource()
            }
            securityRoot = root
            _ = root.startAccessingSecurityScopedResource()
            isReadingFolder = true
            statusText = "正在读取文件夹，请稍候…"
            Task.detached {
                let files = Self.enumerateFolder(root)
                let mapped: [MediaItem] = files.map {
                    MediaItem(url: $0,
                              kind: Self.kind(for: $0.pathExtension),
                              size: Self.sizeOf($0))
                }
                await MainActor.run {
                    self.append(mapped)
                    self.isReadingFolder = false
                    let supported = self.items.filter { $0.kind != .unsupported }.count
                    self.statusText = "文件夹读取完成，共 \(self.items.count) 个文件，可导入 \(supported) 个"
                }
            }
        } else {
            let mapped: [MediaItem] = urls.map {
                MediaItem(url: $0,
                          kind: Self.kind(for: $0.pathExtension),
                          size: Self.sizeOf($0))
            }
            append(mapped)
            let supported = items.filter { $0.kind != .unsupported }.count
            statusText = "已选择 \(items.count) 个文件，可导入 \(supported) 个"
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
        if let root = securityRoot {
            root.stopAccessingSecurityScopedResource()
            securityRoot = nil
        }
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

        let auth = await PHPhotoLibrary.shared().requestAuthorization(for: .addOnly)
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

        let rootStarted = securityRoot?.startAccessingSecurityScopedResource() ?? false
        defer {
            if rootStarted { securityRoot?.stopAccessingSecurityScopedResource() }
        }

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
