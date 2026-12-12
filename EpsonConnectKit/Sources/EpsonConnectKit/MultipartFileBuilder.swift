import Foundation

/// 把「一个文件 + multipart 头尾」流式写进临时文件。
///
/// 不把整个 PDF 读进内存 —— 一个 80 MB 的 PDF 在 iPhone 上直接 Data(contentsOf:)
/// 会把内存顶到 160 MB 以上（读一次 + 拼一次），很容易被 jetsam 干掉。
/// 这里 1 MB 一块搬运，峰值内存只有一个 chunk。
struct MultipartFileBuilder {

    let boundary: String
    private let chunkSize: Int

    init(boundary: String, chunkSize: Int = 1 << 20) {
        self.boundary = boundary
        self.chunkSize = chunkSize
    }

    /// 生成临时文件并返回其 URL。调用方负责删除。
    func build(fieldName: String,
               fileURL: URL,
               mimeType: String,
               filename: String) throws -> URL {

        let head = """
        --\(boundary)\r
        Content-Disposition: form-data; name="\(fieldName)"; filename="\(filename)"\r
        Content-Type: \(mimeType)\r
        \r

        """
        let tail = "\r\n--\(boundary)--\r\n"

        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("epson-upload-\(UUID().uuidString).multipart")

        guard FileManager.default.createFile(atPath: dest.path, contents: nil),
              let out = FileHandle(forWritingAtPath: dest.path) else {
            throw EpsonAPIError(kind: .localFile, message: "无法创建临时上传文件")
        }
        defer { try? out.close() }

        guard let input = FileHandle(forReadingAtPath: fileURL.path) else {
            try? FileManager.default.removeItem(at: dest)
            throw EpsonAPIError(kind: .localFile, message: "无法打开源文件 \(fileURL.lastPathComponent)")
        }
        defer { try? input.close() }

        try out.write(contentsOf: Data(head.utf8))

        while true {
            let chunk = try input.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            try out.write(contentsOf: chunk)
        }

        try out.write(contentsOf: Data(tail.utf8))
        try out.synchronize()
        return dest
    }
}
