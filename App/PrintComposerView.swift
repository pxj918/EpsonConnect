import SwiftUI
import UniformTypeIdentifiers
import EpsonConnectKit

struct PrintComposerView: View {
    let printer: EpsonPrinter

    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var pickedURL: URL?
    @State private var showPicker = false
    @State private var settings = EpsonPrintSettings.document()
    @State private var didSubmit = false

    private var allowedTypes: [UTType] {
        var t: [UTType] = [.pdf]
        if let jpeg = UTType(filenameExtension: "jpg") { t.append(jpeg) }
        if let png = UTType(filenameExtension: "png") { t.append(png) }
        if let heic = UTType(filenameExtension: "heic") { t.append(heic) }
        if let tiff = UTType(filenameExtension: "tiff") { t.append(tiff) }
        return t
    }

    var body: some View {
        NavigationView {
            Form {
                Section("目标设备") {
                    HStack {
                        Image(systemName: "printer.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(printer.name ?? "未命名设备")
                            Text(printer.id)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Section("文件") {
                    Button {
                        showPicker = true
                    } label: {
                        HStack {
                            Image(systemName: "doc.badge.plus")
                            Text(pickedURL?.lastPathComponent ?? "选择 PDF / 图片")
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if pickedURL != nil {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    if let url = pickedURL {
                        HStack {
                            Text("类型")
                            Spacer()
                            Text(AppState.mimeType(for: url))
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                        HStack {
                            Text("大小")
                            Spacer()
                            Text(fileSizeText(url))
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                    }
                }

                Section("打印模式") {
                    Picker("模式", selection: $settings.mode) {
                        Text("文档").tag(EpsonPrintMode.document)
                        Text("照片").tag(EpsonPrintMode.photo)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: settings.mode) { mode in
                        settings = (mode == .document)
                            ? .document(for: settings.paperSize)
                            : .photo(for: settings.paperSize)
                    }
                }

                Section("纸张") {
                    Picker("尺寸", selection: $settings.paperSize) {
                        ForEach(EpsonPaperSize.allCases) { s in
                            Text(s.displayName).tag(s)
                        }
                    }
                    Picker("类型", selection: $settings.paperType) {
                        ForEach(EpsonPaperType.allCases) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    Picker("方向", selection: $settings.orientation) {
                        ForEach(EpsonOrientation.allCases) { o in
                            Text(o.displayName).tag(o)
                        }
                    }
                }

                Section("输出") {
                    Picker("颜色", selection: $settings.colorMode) {
                        ForEach(EpsonColorMode.allCases) { c in
                            Text(c.displayName).tag(c)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("质量", selection: $settings.quality) {
                        ForEach(EpsonPrintQuality.allCases) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    .pickerStyle(.segmented)

                    if settings.mode == .document {
                        Picker("双面", selection: $settings.duplex) {
                            ForEach(EpsonDuplex.allCases) { d in
                                Text(d.displayName).tag(d)
                            }
                        }
                        Stepper("份数 \(settings.copies)", value: $settings.copies, in: 1...99)
                        Toggle("缩放适应页面", isOn: $settings.fitPage)
                        Toggle("逆序打印", isOn: $settings.reverseOrder)

                        HStack {
                            Text("页码")
                            Spacer()
                            TextField("全部", text: Binding(
                                get: { settings.pages ?? "" },
                                set: { settings.pages = $0.isEmpty ? nil : $0 }
                            ))
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                            .frame(maxWidth: 140)
                        }
                    } else {
                        Stepper("份数 \(settings.copies)", value: $settings.copies, in: 1...99)
                    }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            Text(didSubmit ? "已提交" : "开始打印")
                            Spacer()
                            if state.isBusy { ProgressView() }
                        }
                    }
                    .disabled(pickedURL == nil || state.isBusy)

                    if !state.phaseText.isEmpty {
                        Text(state.phaseText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let err = state.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("打印设置")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showPicker,
                          allowedContentTypes: allowedTypes,
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    pickedURL = url
                    state.append("已选文件 \(url.lastPathComponent)")
                case .failure(let error):
                    state.append("选文件失败：\(error.localizedDescription)")
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func submit() async {
        guard let url = pickedURL else { return }
        await state.printFile(at: url, settings: settings)
        didSubmit = (state.lastError == nil)
    }

    private func fileSizeText(_ url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return "未知" }
        let bytes = n.intValue
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.2f MB", Double(bytes) / 1024 / 1024)
    }
}
