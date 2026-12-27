import AppKit
import Contacts
import dnssd
import MailCore
import SwiftUI
import UniformTypeIdentifiers

/// Pictures of senders. The first of these that exists is used: one the user chose, a photo from Contacts,
/// the organisation's logo, and else initials.
@MainActor @Observable
final class Avatars {
    private var chosen: [String: NSImage] = [:] { didSet { changed() } }     // by address
    private var people: [String: NSImage] = [:] { didSet { changed() } }     // by address
    private var logos: [String: NSImage] = [:] { didSet { changed() } }      // by domain
    /// For the Dock, which SwiftUI doesn't keep up to date.
    @ObservationIgnored var changed: () -> Void = {}
    var fetchesLogos = UserDefaults.standard.object(forKey: "logos") as? Bool ?? true {
        didSet { UserDefaults.standard.set(fetchesLogos, forKey: "logos"); asked = [:]; if !fetchesLogos { logos = [:] } }
    }

    /// When each domain was last asked for.
    @ObservationIgnored private var asked: [String: Date] = [:]
    @ObservationIgnored let isDemo: Bool
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let loader: LogoLoader
    @ObservationIgnored private var contactsObserver: NSObjectProtocol?

    init(directory: URL, isDemo: Bool) {
        self.isDemo = isDemo
        folder = directory.appendingPathComponent("Pictures", isDirectory: true)
        loader = LogoLoader(folder: directory.appendingPathComponent("Round Logos", isDirectory: true))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            if let email = f.deletingPathExtension().lastPathComponent.removingPercentEncoding { chosen[email] = NSImage(contentsOf: f) }
        }
    }

    func picture(of email: String, allowsLogo: Bool) -> NSImage? {
        let email = email.lowercased()
        if let i = chosen[email] ?? people[email] { return i }
        guard allowsLogo, let d = SenderIdentity.organisation(email) else { return nil }
        return logos[d]
    }

    func hasChosen(_ email: String) -> Bool { chosen[email.lowercased()] != nil }

    /// Called when a sender comes on screen, in the list or in the Dock, so nothing is fetched for mail that nobody looks at.
    func load(_ email: String, own: Set<String>) async {
        guard !isDemo, fetchesLogos, let domain = SenderIdentity.organisation(email), logos[domain] == nil,
              // Colleagues would all look the same.
              !own.contains(where: { SenderIdentity.organisation($0) == domain }),
              // Again after a while, as the Mac may have been offline. The loader remembers sites that have none.
              asked[domain].map({ $0.timeIntervalSinceNow < -600 }) ?? true else { return }
        asked[domain] = Date()
        // Not the row's own task: that ends when the row scrolls away, and the answer is still wanted.
        Task {
            if let data = await loader.logo(of: domain), fetchesLogos { logos[domain] = NSImage(data: data) }
        }
    }

    // MARK: Contacts

    /// Asks for access the first time. The system remembers the answer.
    func loadContacts() async {
        guard !isDemo else { return }
        if contactsObserver == nil {
            contactsObserver = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.loadContacts() }
            }
        }
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized || status == .notDetermined else { return }
        let photos = await Task.detached(priority: .utility) { () -> [String: Data] in
            let store = CNContactStore()
            guard (try? await store.requestAccess(for: .contacts)) == true else { return [:] }
            let request = CNContactFetchRequest(keysToFetch: [CNContactEmailAddressesKey, CNContactThumbnailImageDataKey] as [CNKeyDescriptor])
            var found: [String: Data] = [:]
            try? store.enumerateContacts(with: request) { c, _ in
                guard let data = c.thumbnailImageData else { return }
                for e in c.emailAddresses { found[(e.value as String).lowercased()] = data }
            }
            return found
        }.value
        people = photos.compactMapValues(NSImage.init(data:))
    }

    // MARK: The user's own choice

    func choose(for sender: Address) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture for \(sender.display)."
        // A window of its own, which mail can still be used behind.
        panel.begin { [self] response in
            guard response == .OK, let url = panel.url else { return }
            guard let data = try? Data(contentsOf: url), let png = LogoLoader.png(data, isPhoto: true) else { NSSound.beep(); return }
            let email = sender.email.lowercased()
            try? png.write(to: file(email), options: .atomic)
            chosen[email] = NSImage(data: png)
        }
    }

    func removeChosen(_ email: String) {
        let email = email.lowercased()
        try? FileManager.default.removeItem(at: file(email))
        chosen[email] = nil
    }

    private func file(_ email: String) -> URL {
        // "/" and the like can be in an address, but not in a file name.
        let name = email.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "@._-+"))) ?? "sender"
        return folder.appendingPathComponent(name).appendingPathExtension("png")
    }

    /// Made-up pictures for `--demo`, which never goes online.
    func fillDemo() {
        func symbol(_ name: String, _ color: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in
                color.setFill(); r.fill()
                let c = NSImage.SymbolConfiguration(pointSize: 34, weight: .semibold).applying(.init(paletteColors: [.white]))
                if let s = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(c) {
                    s.draw(in: NSRect(x: (64 - s.size.width) / 2, y: (64 - s.size.height) / 2, width: s.size.width, height: s.size.height))
                }
                return true
            }
        }
        chosen["noreply@parcels.example"] = symbol("shippingbox.fill", .systemBrown)
        chosen["hello@fold.example"] = symbol("paperplane.fill", .systemTeal)
    }
}

/// Fetches an organisation's logo from its own domain, once, and keeps it on this Mac.
actor LogoLoader {
    private let folder: URL
    private let session: URLSession
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let c = URLSessionConfiguration.ephemeral   // no cookies, nothing kept between requests
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        // Says nothing about the user or their mail. Without a browser-like name many sites refuse to answer.
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 (KHTML, like Gecko)", "Accept-Language": "en"]
        session = URLSession(configuration: c)
    }

    func logo(of domain: String) async -> Data? {
        let file = folder.appendingPathComponent(domain).appendingPathExtension("png")
        if let data = try? Data(contentsOf: file) {
            if !data.isEmpty { return data }
            // An empty file means there was none. Look again after a month.
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date > Date().addingTimeInterval(-30 * 86_400) { return nil }
        }
        // A few at a time: opening a full Inbox asks for dozens.
        if running >= 4 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }

        var isOnline = false
        if let record = await DNSText.lookup("default._bimi." + domain), let url = SiteIcon.bimiLogo(record),
           let (data, _) = await get(url, limit: 200_000, &isOnline), let png = Self.png(data) { return save(png, file) }

        var html = "", page = URL(string: "https://\(domain)/")!
        for start in [page, URL(string: "https://www.\(domain)/")!] {
            guard let (data, url) = await get(start, limit: 2_000_000, &isOnline) else { continue }
            (html, page) = (String(decoding: data, as: UTF8.self), url)
            break
        }
        for url in SiteIcon.candidates(html: html, page: page).prefix(6) {
            if let (data, _) = await get(url, limit: 2_000_000, &isOnline), let png = Self.png(data) { return save(png, file) }
        }
        // Only remembered if the site answered: being offline says nothing about its logo.
        if isOnline { try? Data().write(to: file) }
        return nil
    }

    private func save(_ png: Data, _ file: URL) -> Data {
        try? png.write(to: file, options: .atomic)
        return png
    }

    private func get(_ url: URL, limit: Int, _ isOnline: inout Bool) async -> (Data, URL)? {
        guard let (bytes, response) = try? await session.bytes(from: url), let http = response as? HTTPURLResponse else { return nil }
        isOnline = true
        guard http.statusCode == 200, http.expectedContentLength <= Int64(limit) else { bytes.task.cancel(); return nil }
        var data = Data()
        do {
            for try await b in bytes {
                data.append(b)
                if data.count > limit { bytes.task.cancel(); break }
            }
        } catch { return nil }
        return (data, http.url ?? url)
    }

    /// The picture as a small square PNG, or nil if it isn't one, or is too small to look good.
    static func png(_ data: Data, isPhoto: Bool = false) -> Data? {
        guard let image = NSImage(data: data), image.isValid else { return nil }
        // An .ico holds several sizes; drawing picks the best.
        let pixels = image.representations.map { $0.pixelsWide }.max() ?? 0
        let isVector = image.representations.contains { !($0 is NSBitmapImageRep) }
        guard isVector || pixels >= 32, image.size.width > 0, image.size.height > 0 else { return nil }
        let side = 128
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        // Photos fill the square. Logos fit inside it, so nothing is cut off.
        let ratio = image.size.width / image.size.height, full = CGFloat(side)
        let wide = isPhoto ? ratio < 1 : ratio >= 1
        let size = wide ? NSSize(width: full, height: full / ratio) : NSSize(width: full * ratio, height: full)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        func draw(inset: CGFloat) {
            let scale = 1 - 2 * inset, w = size.width * scale, h = size.height * scale
            image.draw(in: NSRect(x: (full - w) / 2, y: (full - h) / 2, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
        }
        draw(inset: 0)
        if !isPhoto {
            // Shown in a circle, so a logo needs room around it, in the colour it already stands on.
            context.flushGraphics()
            let (plate, inset) = surroundings(of: rep)
            plate.setFill()
            NSRect(x: 0, y: 0, width: full, height: full).fill(using: .copy)
            draw(inset: inset)
        }
        context.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }
}

/// The colour to put around a logo, and how much room it needs so that a circle doesn't cut it off.
private func surroundings(of rep: NSBitmapImageRep) -> (NSColor, CGFloat) {
    let far = rep.pixelsWide - 3
    let corners = [(2, 2), (far, 2), (2, far), (far, far)].compactMap { rep.colorAt(x: $0.0, y: $0.1) }
    if let first = corners.first, corners.allSatisfy({ $0.alphaComponent > 0.95 }) {
        func differs(_ c: NSColor) -> Bool {
            max(abs(c.redComponent - first.redComponent), abs(c.greenComponent - first.greenComponent), abs(c.blueComponent - first.blueComponent)) > 0.08
        }
        // One colour to the edges can go on past them. Anything else, like a gradient, fills the circle as it is.
        return corners.contains(where: differs) ? (.white, 0) : (first.withAlphaComponent(1), 0.06)
    }
    var seen = 0, white = 0
    for x in stride(from: 2, to: rep.pixelsWide, by: 4) {
        for y in stride(from: 2, to: rep.pixelsHigh, by: 4) {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            seen += 1
            if min(c.redComponent, c.greenComponent, c.blueComponent) > 0.9 { white += 1 }
        }
    }
    // A white logo made for a dark page wouldn't show on white.
    return (white > seen * 9 / 10 ? NSColor(white: 0.2, alpha: 1) : .white, 0.15)
}

/// Looks up a TXT record with the system's resolver.
enum DNSText {
    private static let queue = DispatchQueue(label: "dns")

    private final class Query {
        var service: DNSServiceRef?
        var answer: CheckedContinuation<String?, Never>?

        func finish(_ text: String?) {
            guard let answer else { return }
            self.answer = nil
            if let service { DNSServiceRefDeallocate(service) }
            answer.resume(returning: text)
            Unmanaged.passUnretained(self).release()   // retained in `lookup`
        }
    }

    static func lookup(_ name: String) async -> String? {
        await withCheckedContinuation { answer in
            queue.async {
                let q = Query()
                q.answer = answer
                let context = Unmanaged.passRetained(q).toOpaque()
                let error = DNSServiceQueryRecord(
                    &q.service, DNSServiceFlags(kDNSServiceFlagsTimeout | kDNSServiceFlagsReturnIntermediates), 0, name,
                    UInt16(kDNSServiceType_TXT), UInt16(kDNSServiceClass_IN), { _, _, _, error, _, type, _, length, bytes, _, context in
                        guard let context else { return }
                        let q = Unmanaged<Query>.fromOpaque(context).takeUnretainedValue()
                        guard error == kDNSServiceErr_NoError else { return q.finish(nil) }
                        guard type == UInt16(kDNSServiceType_TXT), let bytes else { return }   // an alias on the way there
                        // Pieces of up to 255 bytes, each after its length.
                        let raw = Array(UnsafeRawBufferPointer(start: bytes, count: Int(length)))
                        var text: [UInt8] = [], i = 0
                        while i < raw.count {
                            let end = min(raw.count, i + 1 + Int(raw[i]))
                            text += raw[(i + 1)..<max(i + 1, end)]
                            i = end
                        }
                        q.finish(String(decoding: text, as: UTF8.self))
                    }, context)
                guard error == kDNSServiceErr_NoError, let service = q.service else { return q.finish(nil) }
                DNSServiceSetDispatchQueue(service, queue)
                queue.asyncAfter(deadline: .now() + 8) { [weak q] in q?.finish(nil) }
            }
        }
    }
}

/// A sender's picture or initials.
struct AvatarView: View {
    @Environment(AppModel.self) private var model
    let sender: Address
    var size: CGFloat = 32

    var body: some View {
        // A logo makes mail look genuine, which junk shouldn't get help with.
        let picture = model.avatars.picture(of: sender.email, allowsLogo: !model.selectionIsJunk)
        AvatarFace(sender: sender, picture: picture, size: size)
            .accessibilityHidden(true)   // the name is always next to it
            .task(id: sender.email + "\(model.avatars.fetchesLogos)") { if !model.selectionIsJunk { await model.avatars.load(sender.email, own: model.ownAddresses) } }
    }
}

struct AvatarFace: View {
    let sender: Address
    let picture: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let picture {
                Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
            } else {
                Self.colors[SenderIdentity.colorIndex(sender.email, of: Self.colors.count)]
                    .overlay { Text(SenderIdentity.initials(sender)).font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay { Circle().strokeBorder(Style.line, lineWidth: picture == nil ? 0 : 0.5) }
    }

    /// Muted, so a list full of them stays calm, and dark enough for white letters.
    private static let colors: [Color] = [
        (0.36, 0.50, 0.70), (0.30, 0.56, 0.55), (0.40, 0.56, 0.38), (0.62, 0.52, 0.28), (0.72, 0.45, 0.30),
        (0.70, 0.40, 0.42), (0.66, 0.42, 0.58), (0.52, 0.44, 0.68), (0.42, 0.46, 0.62), (0.50, 0.50, 0.50),
    ].map { Color(red: $0.0, green: $0.1, blue: $0.2) }
}

/// The app's Dock tile. For a few unread messages it shows who they are from, for more than that how many there are.
@MainActor
enum DockBadge {
    static let most = 3

    /// - faces: the senders of the unread messages, newest first. Only used up to `most`.
    static func show(count: Int, faces: [(sender: Address, picture: NSImage?)]) {
        let tile = NSApplication.shared.dockTile
        guard (1...most).contains(count), !faces.isEmpty else {
            if tile.contentView != nil { tile.contentView = nil; tile.display() }
            tile.badgeLabel = count == 0 ? nil : "\(count)"
            return
        }
        tile.badgeLabel = nil
        let renderer = ImageRenderer(content: Tile(faces: faces))
        renderer.scale = 2
        guard let image = renderer.nsImage else { tile.contentView = nil; tile.badgeLabel = "\(count)"; return tile.display() }
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        tile.contentView = view
        tile.display()
    }

    private struct Tile: View {
        let faces: [(sender: Address, picture: NSImage?)]

        var body: some View {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable()
                // The newest is on top, in the corner where the number would be. Older ones look out from behind it.
                ForEach(Array(faces.enumerated().reversed()), id: \.offset) { i, face in
                    AvatarFace(sender: face.sender, picture: face.picture, size: 50)
                        .padding(2.5).background(.white, in: .circle)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .offset(x: -2 - CGFloat(i) * 27, y: 2)   // room for the shadow
                }
            }
            .frame(width: 128, height: 128)
        }
    }
}

/// Choosing a sender's picture, in the right-click menu.
struct PictureMenu: View {
    @Environment(AppModel.self) private var model
    let sender: Address

    var body: some View {
        Button("Choose Picture for \(sender.display)…") { model.avatars.choose(for: sender) }
        if model.avatars.hasChosen(sender.email) {
            Button("Remove Chosen Picture") { model.avatars.removeChosen(sender.email) }
        }
    }
}
