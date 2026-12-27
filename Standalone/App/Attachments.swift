import MailCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Attachments as files, which Quick Look and other apps need. They last until the app is opened again.
enum AttachmentFiles {
    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("Attachments", isDirectory: true)

    static func removeAll() { try? FileManager.default.removeItem(at: root) }

    static func name(_ part: MIMEPart) -> String {
        if let n = part.filename, !n.isEmpty { return n }
        let ending = UTType(mimeType: part.type)?.preferredFilenameExtension ?? (part.type == "message/rfc822" ? "eml" : nil)
        return "Attachment" + (ending.map { ".\($0)" } ?? "")
    }

    /// Each gets a folder of its own, so that two with the same name don't meet.
    static func url(_ part: MIMEPart, _ index: Int, of message: String) throws -> URL {
        try url(part.decoded, named: name(part), "\(index)", of: message)
    }

    static func url(_ data: Data, named name: String, _ place: String, of message: String) throws -> URL {
        let folder = root.appendingPathComponent(message).appendingPathComponent(place, isDirectory: true)
        // Longer names than this can't be saved.
        var file = name
        if file.utf8.count > 200 {
            let ending = (file as NSString).pathExtension
            file = String(file.prefix(60)) + (ending.isEmpty || ending.count > 10 ? "" : ".\(ending)")
        }
        let url = folder.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(data, to: url)
        }
        return url
    }

    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        // Mark it as downloaded, so macOS checks it before opening.
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment]
        var target = url
        try? target.setResourceValues(values)
    }
}

/// A message's attachments. A click shows one in Quick Look, where the arrow keys go through the rest.
struct AttachmentsView: View {
    @Environment(AppModel.self) private var model
    let messageID: String
    let parts: [MIMEPart]
    @State private var previewed: URL?
    @State private var files: [URL] = []

    var body: some View {
        FlowRow {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                Button { preview(i) } label: {
                    Label("\(AttachmentFiles.name(part)) (\(part.decoded.count.formatted(.byteCount(style: .file))))", systemImage: "paperclip").lineLimit(1)
                }
                .help("Quick Look")
                .contextMenu {
                    Button("Quick Look") { preview(i) }
                    Button("Open") { attempt { NSWorkspace.shared.open(try AttachmentFiles.url(part, i, of: messageID)) } }
                    Divider()
                    Button("Save…") { save(part) }
                    if parts.count > 1 { Button("Save All…") { saveAll() } }
                }
            }
        }
        .quickLookPreview($previewed, in: files)
    }

    private func attempt(_ action: () throws -> Void) { do { try action() } catch { model.alert = error.localizedDescription } }

    private func preview(_ i: Int) {
        attempt {
            files = try parts.enumerated().map { try AttachmentFiles.url($1, $0, of: messageID) }
            previewed = files[i]
        }
    }

    private func save(_ part: MIMEPart) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AttachmentFiles.name(part)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try AttachmentFiles.write(part.decoded, to: url) }
    }

    private func saveAll() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        attempt {
            for part in parts {
                // Never over a file that is there already.
                let name = AttachmentFiles.name(part) as NSString
                var url = folder.appendingPathComponent(name as String), n = 2
                while FileManager.default.fileExists(atPath: url.path) {
                    url = folder.appendingPathComponent("\(name.deletingPathExtension) \(n)" + (name.pathExtension.isEmpty ? "" : ".\(name.pathExtension)"))
                    n += 1
                }
                try AttachmentFiles.write(part.decoded, to: url)
            }
        }
    }
}
