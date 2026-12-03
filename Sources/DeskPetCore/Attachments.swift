import AppKit

struct ChatFileRef: Codable, Sendable, Equatable {
    let id: String
    let expires: TimeInterval
}

@MainActor
final class ChatAttachment {
    static let extensions = ["md", "txt", "csv", "json", "xls", "xlsx", "doc", "docx", "pdf", "ppt", "pptx", "png", "jpg", "jpeg", "gif", "webp"]
    let name: String
    let url: URL?
    private let pasted: Data?
    private var uploaded: ChatFileRef?
    private let purpose: String
    private let limit: Int

    init(url: URL) throws {
        let ext = url.pathExtension.lowercased()
        guard Self.extensions.contains(ext) else { throw ExtensionError("暂不支持附件：" + url.lastPathComponent) }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true else { throw ExtensionError("请选择普通文件。") }
        let rich = ["pdf", "doc", "docx", "ppt", "pptx"].contains(ext)
        let image = ["png", "jpg", "jpeg", "gif", "webp"].contains(ext)
        purpose = rich ? "rich_layout_recognition" : "user_data"
        limit = (rich ? 100 : image ? 64 : 32) * 1024 * 1024
        guard let size = info.fileSize, size > 0, size <= limit else { throw ExtensionError("文件为空或超过大小限制：" + url.lastPathComponent) }
        self.url = url
        name = url.lastPathComponent
        pasted = nil
    }

    init(png: Data) throws {
        limit = 64 * 1024 * 1024
        guard !png.isEmpty, png.count <= limit else { throw ExtensionError("粘贴图片为空或超过 64 MiB。") }
        name = "截图.png"
        url = nil
        pasted = png
        purpose = "user_data"
    }

    func upload(key: String, session: URLSession) async throws -> ChatFileRef {
        if let uploaded, uploaded.expires > Date().timeIntervalSince1970 { return uploaded }
        let boundary = UUID().uuidString
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("deskpet-upload-\(boundary).multipart")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let filename = name.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\"\\"))).joined(separator: "_")
        try Self.writeMultipartBody(to: tempURL, boundary: boundary, purpose: purpose, filename: filename, sourceURL: url, pastedData: pasted, limit: limit, displayName: name)

        var request = URLRequest(url: DeepSeekConfig.filesURL)
        request.httpMethod = "POST"
        request.timeoutInterval = purpose == "user_data" ? 600 : 250
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")

        let (reply, response) = try await session.upload(for: request, fromFile: tempURL)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        struct UploadResponse: Decodable {
            let id: String?
            let expires_at: Double?
        }
        guard (200..<300).contains(status),
              let parsed = try? JSONDecoder().decode(UploadResponse.self, from: reply),
              let id = parsed.id, !id.isEmpty else {
            throw ExtensionError("附件上传失败（HTTP \(status)）：" + name)
        }
        let ref = ChatFileRef(id: id, expires: parsed.expires_at ?? Date().timeIntervalSince1970 + 2592000)
        uploaded = ref
        return ref
    }

    nonisolated static func writeMultipartBody(
        to destination: URL,
        boundary: String,
        purpose: String,
        filename: String,
        sourceURL: URL?,
        pastedData: Data?,
        limit: Int,
        displayName: String
    ) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        func writeText(_ text: String) throws { try writer.write(contentsOf: Data(text.utf8)) }

        for (field, value) in [("purpose", purpose), ("expires_after[anchor]", "created_at"), ("expires_after[seconds]", "2592000")] {
            try writeText("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"\r\n\r\n\(value)\r\n")
        }
        try writeText("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: application/octet-stream\r\n\r\n")

        if let sourceURL {
            let reader = try FileHandle(forReadingFrom: sourceURL)
            defer { try? reader.close() }
            var total = 0
            while true {
                let chunk = try reader.read(upToCount: 256 * 1024) ?? Data()
                if chunk.isEmpty { break }
                total += chunk.count
                guard total <= limit else { throw ExtensionError("附件大小已改变：" + displayName) }
                try writer.write(contentsOf: chunk)
            }
            guard total > 0 else { throw ExtensionError("附件大小已改变：" + displayName) }
        } else if let pastedData {
            guard !pastedData.isEmpty, pastedData.count <= limit else { throw ExtensionError("附件大小已改变：" + displayName) }
            try writer.write(contentsOf: pastedData)
        } else {
            throw ExtensionError("附件已不可用。")
        }
        try writeText("\r\n--\(boundary)--\r\n")
    }
}
