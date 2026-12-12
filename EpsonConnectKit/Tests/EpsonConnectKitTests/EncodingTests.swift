import XCTest
@testable import EpsonConnectKit

final class EncodingTests: XCTestCase {

    // MARK: 建单请求体

    func testDocumentJobBodyShape() throws {
        let s = EpsonPrintSettings.document(for: .a4)
        let req = CreateJobRequest(jobName: "发票.pdf", settings: s)
        let data = try JSONEncoder().encode(req)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(obj["job_name"] as? String, "发票.pdf")
        XCTAssertEqual(obj["print_mode"] as? String, "document")

        let ps = try XCTUnwrap(obj["print_settings"] as? [String: Any])
        XCTAssertNil(ps["photo"], "文档模式不该带 photo 段")

        let doc = try XCTUnwrap(ps["document"] as? [String: Any])
        XCTAssertEqual(doc["paper_size"] as? String, "ms_a4")
        XCTAssertEqual(doc["paper_type"] as? String, "pt_plain")
        XCTAssertEqual(doc["orientation"] as? String, "portrait")
        XCTAssertEqual(doc["print_quality"] as? String, "standard")
        XCTAssertEqual(doc["color_mode"] as? String, "color")
        XCTAssertEqual(doc["2_sided"] as? String, "none")
        XCTAssertEqual(doc["copies"] as? Int, 1)
        XCTAssertEqual(doc["fit_page"] as? Bool, true)
        XCTAssertEqual(doc["print_range"] as? String, "all")
        XCTAssertNil(doc["pages"], "全部页码时不该出现 pages 键")
    }

    func testDocumentJobBodyWithPageRange() throws {
        var s = EpsonPrintSettings.document(for: .letter)
        s.pages = "1-2,4"
        s.copies = 3
        s.duplex = .long
        let data = try JSONEncoder().encode(CreateJobRequest(jobName: "x", settings: s))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let doc = try XCTUnwrap((obj["print_settings"] as? [String: Any])?["document"] as? [String: Any])

        XCTAssertEqual(doc["pages"] as? String, "1-2,4")
        XCTAssertEqual(doc["print_range"] as? String, "range")
        XCTAssertEqual(doc["copies"] as? Int, 3)
        XCTAssertEqual(doc["collate"] as? Bool, true)
        XCTAssertEqual(doc["2_sided"] as? String, "long", "长边翻必须序列化成 long 而不是 long-edge")
    }

    func testPhotoJobBodyShape() throws {
        let s = EpsonPrintSettings.photo(for: .fourBySix)
        let data = try JSONEncoder().encode(CreateJobRequest(jobName: "p", settings: s))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["print_mode"] as? String, "photo")
        let ps = try XCTUnwrap(obj["print_settings"] as? [String: Any])
        XCTAssertNil(ps["document"])
        let photo = try XCTUnwrap(ps["photo"] as? [String: Any])
        XCTAssertEqual(photo["paper_size"] as? String, "ms_4x6")
        XCTAssertEqual(photo["print_quality"] as? String, "high")
    }

    // MARK: 令牌

    func testTokenDecodingAndExpiry() throws {
        let json = """
        {"access_token":"AT","refresh_token":"RT","expires_in":3600,"token_type":"bearer"}
        """.data(using: .utf8)!
        let t = try JSONDecoder().decode(EpsonToken.self, from: json)
        XCTAssertEqual(t.accessToken, "AT")
        XCTAssertEqual(t.refreshToken, "RT")
        XCTAssertEqual(t.authorizationHeader, "bearer AT")
        XCTAssertFalse(t.isExpired)
    }

    func testTokenRoundTripKeepsObtainedAt() throws {
        let old = EpsonToken(accessToken: "A", refreshToken: "R",
                             expiresIn: 3600, tokenType: "bearer",
                             obtainedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try JSONEncoder().encode(old)
        let back = try JSONDecoder().decode(EpsonToken.self, from: data)
        XCTAssertEqual(back.obtainedAt.timeIntervalSince1970, 1_700_000_000, accuracy: 1)
        XCTAssertTrue(back.isExpired, "2023 年的令牌现在必须判过期")
    }

    func testExpiredTokenDetected() {
        let t = EpsonToken(accessToken: "A", refreshToken: "R",
                           expiresIn: 3600, tokenType: "bearer",
                           obtainedAt: Date().addingTimeInterval(-7200))
        XCTAssertTrue(t.isExpired)
    }

    // MARK: 打印机宽松解码

    func testPrinterDecodingPlainArray() throws {
        let json = """
        [{"id":"dev-1","name":"ET-2750 Series","status":"idle","connected":true}]
        """.data(using: .utf8)!
        let list = try JSONDecoder().decode([EpsonPrinter].self, from: json)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, "dev-1")
        XCTAssertEqual(list[0].name, "ET-2750 Series")
        XCTAssertEqual(list[0].status, "idle")
        XCTAssertEqual(list[0].connected, true)
    }

    func testPrinterDecodingAlternateIDKey() throws {
        let json = """
        [{"printer_id":"dev-2","name":"WF-100"}]
        """.data(using: .utf8)!
        let list = try JSONDecoder().decode([EpsonPrinter].self, from: json)
        XCTAssertEqual(list[0].id, "dev-2")
    }

    // MARK: 任务状态

    func testJobStatusDecoding() throws {
        func parse(_ s: String) throws -> EpsonJobStatus {
            try JSONDecoder().decode(EpsonJobStatus.self, from: Data("\"\(s)\"".utf8))
        }
        XCTAssertEqual(try parse("pending"), .pending)
        XCTAssertEqual(try parse("COMPLETED"), .completed, "大小写要能吃")
        XCTAssertEqual(try parse("weird"), .unknown)
        XCTAssertTrue(EpsonJobStatus.completed.isTerminal)
        XCTAssertFalse(EpsonJobStatus.processing.isTerminal)
    }

    // MARK: multipart

    func testMultipartFileLayout() throws {
        let src = FileManager.default.temporaryDirectory
            .appendingPathComponent("mp-src-\(UUID().uuidString).pdf")
        let payload = Data("HELLO-PDF".utf8)
        try payload.write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }

        let builder = MultipartFileBuilder(boundary: "BOUND123", chunkSize: 4) // 故意小于文件，验证分块
        let out = try builder.build(fieldName: "file",
                                    fileURL: src,
                                    mimeType: "application/pdf",
                                    filename: "a.pdf")
        defer { try? FileManager.default.removeItem(at: out) }

        let data = try Data(contentsOf: out)
        let text = String(decoding: data, as: UTF8.self)

        XCTAssertTrue(text.hasPrefix("--BOUND123\r\n"), "开头必须是 boundary")
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"a.pdf\"\r\n"))
        XCTAssertTrue(text.contains("Content-Type: application/pdf\r\n"))
        XCTAssertTrue(text.contains("\r\n\r\nHELLO-PDF\r\n"))
        XCTAssertTrue(text.hasSuffix("--BOUND123--\r\n"), "结尾必须是结束 boundary")

        // 关键：二进制内容必须原样搬运，分块边界不能吃掉字节
        let range = try XCTUnwrap(text.range(of: "HELLO-PDF"))
        XCTAssertEqual(String(text[range]), "HELLO-PDF")
    }

    func testMultipartHandlesBinaryBytes() throws {
        let src = FileManager.default.temporaryDirectory
            .appendingPathComponent("mp-bin-\(UUID().uuidString).jpg")
        // 含 \r\n 和 0x00 的字节序列，验证不会做文本处理
        let payload = Data([0xFF, 0xD8, 0x0D, 0x0A, 0x00, 0xFF, 0xD9])
        try payload.write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }

        let out = try MultipartFileBuilder(boundary: "B", chunkSize: 2)
            .build(fieldName: "file", fileURL: src, mimeType: "image/jpeg", filename: "b.jpg")
        defer { try? FileManager.default.removeItem(at: out) }

        let data = try Data(contentsOf: out)
        XCTAssertNotNil(data.range(of: payload), "原始字节必须完整出现在输出里")
    }
}
