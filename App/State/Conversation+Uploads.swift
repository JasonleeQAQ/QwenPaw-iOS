import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum UploadPreparer {
    static let maxBytes = 45 * 1024 * 1024
    /// 服务端能直接校验的图片格式；其余（HEIC 等）转成 JPEG。
    private static let passthrough: Set<String> = [UTType.jpeg.identifier, UTType.png.identifier, UTType.gif.identifier, UTType.webP.identifier]

    struct Prepared: Sendable {
        var data: Data
        var name: String
        var kind: Attachment.Kind
        var mime: String
        var preview: Data?
    }

    static func prepare(_ data: Data, name: String, type: UTType?) throws -> Prepared {
        let base = (name as NSString).deletingPathExtension
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let id = CGImageSourceGetType(source) as String?,
           let imageType = UTType(id), imageType.conforms(to: .image), type?.conforms(to: .pdf) != true {
            var out = data
            var final = imageType
            if !passthrough.contains(id) {
                guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9) else { throw APIError.message("无法转换该图片") }
                out = jpeg
                final = .jpeg
            }
            try checkSize(out.count)
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160,
                           kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
            let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options).flatMap { UIImage(cgImage: $0).pngData() }
            return Prepared(data: out, name: base + "." + (final.preferredFilenameExtension ?? "jpg"), kind: .image,
                            mime: final.preferredMIMEType ?? "image/jpeg", preview: thumb)
        }
        try checkSize(data.count)
        let kind: Attachment.Kind = type?.conforms(to: .movie) == true ? .video : type?.conforms(to: .audio) == true ? .audio : .file
        return Prepared(data: data, name: name, kind: kind, mime: type?.preferredMIMEType ?? "application/octet-stream", preview: nil)
    }

    static func checkSize(_ n: Int) throws {
        if n > maxBytes { throw APIError.message("超过 45 MB，无法上传") }
        if n == 0 { throw APIError.message("文件为空") }
    }
}

extension Conversation {
    func attach(photo item: PhotosPickerItem) {
        let type = item.supportedContentTypes.first
        let isVideo = type?.conforms(to: .movie) == true
        let name = (isVideo ? "视频" : "图片") + "-\(Int(Date.now.timeIntervalSince1970))." + (type?.preferredFilenameExtension ?? "jpg")
        begin(name: name, kind: isVideo ? .video : .image) {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw APIError.message("无法读取所选内容") }
            return try UploadPreparer.prepare(data, name: name, type: type)
        }
    }

    func attach(camera image: UIImage) {
        let name = "照片-\(Int(Date.now.timeIntervalSince1970)).jpg"
        begin(name: name, kind: .image) {
            guard let data = image.jpegData(compressionQuality: 0.9) else { throw APIError.message("无法处理拍摄的照片") }
            return try UploadPreparer.prepare(data, name: name, type: .jpeg)
        }
    }

    /// 从剪贴板粘贴的图片、视频或文件。
    func attach(pasted provider: NSItemProvider) {
        guard PastedItem.accepts(provider) else { return }
        let known = PastedItem.type(in: provider.registeredTypeIdentifiers), type = known ?? .png
        let image = type.conforms(to: .image), video = type.conforms(to: .movie)
        let suggested = provider.suggestedName.map { ($0 as NSString).deletingPathExtension } ?? ""
        let base = suggested.isEmpty ? (image ? "图片" : video ? "视频" : "文件") + "-\(Int(Date.now.timeIntervalSince1970))" : suggested
        let name = base + (type.preferredFilenameExtension.map { "." + $0 } ?? "")
        // 必须在粘贴动作内立即开始读取，之后剪贴板可能已经变了。
        let (stream, sink) = AsyncThrowingStream<Data, any Error>.makeStream()
        let done: @Sendable (Data?, (any Error)?) -> Void = { data, error in
            if let data { sink.yield(data); sink.finish() } else { sink.finish(throwing: error ?? APIError.message("无法读取剪贴板内容")) }
        }
        if known != nil {
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier, completionHandler: done)
        } else {
            _ = provider.loadObject(ofClass: UIImage.self) { image, error in done((image as? UIImage)?.pngData(), error) }
        }
        begin(name: name, kind: image ? .image : video ? .video : .file) {
            for try await data in stream { return try UploadPreparer.prepare(data, name: name, type: type) }
            throw APIError.message("无法读取剪贴板内容")
        }
    }

    func attach(file url: URL) {
        begin(name: url.lastPathComponent, kind: .file) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .isDirectoryKey])
            if values.isDirectory == true { throw APIError.message("不能上传文件夹") }
            // 原图可能超限但转码后变小，图片放到转码后再检查。
            if let size = values.fileSize, values.contentType?.conforms(to: .image) != true { try UploadPreparer.checkSize(size) }
            return try UploadPreparer.prepare(try Data(contentsOf: url), name: url.lastPathComponent, type: values.contentType)
        }
    }

    private func begin(name: String, kind: Attachment.Kind, load: @escaping @Sendable () async throws -> UploadPreparer.Prepared) {
        let upload = Upload(name: name, kind: kind, state: .uploading)
        uploads.append(upload)
        Task {
            do {
                let p = try await Task.detached(priority: .userInitiated) { try await load() }.value
                edit(upload.id) { $0.preview = p.preview; $0.kind = p.kind; $0.name = p.name }
                guard uploads.contains(where: { $0.id == upload.id }) else { return }
                let url = try await uploadData(p)
                edit(upload.id) { $0.state = .ready(Attachment(kind: p.kind, url: url, name: p.name)) }
            } catch {
                edit(upload.id) { $0.state = .failed(error.userMessage) }
            }
        }
    }

    private func edit(_ id: UUID, _ change: (inout Upload) -> Void) {
        if let i = uploads.firstIndex(where: { $0.id == id }) { change(&uploads[i]) }
    }

    func removeUpload(_ id: UUID) { uploads.removeAll { $0.id == id } }
}
