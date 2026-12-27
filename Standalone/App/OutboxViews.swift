import MailCore
import SwiftUI

/// At the bottom of the sidebar: messages on their way out, with Undo, and those that couldn't be sent.
struct OutboxActivity: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(model.outbox.pending) { m in
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).frame(width: 14)
                Text(m.delay == nil ? "Sending “\(m.title)”…" : "Waiting to send “\(m.title)”").lineLimit(1).help(m.delay ?? m.title)
                Spacer(minLength: 0)
                if m.state == .waiting { Button("Undo") { open(m) }.buttonStyle(.link).accessibilityLabel("Undo sending \(m.title)") }
            }
        }
        ForEach(model.outbox.failed) { m in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").frame(width: 14)
                Text("“\(m.title)” wasn't sent. \(m.problem ?? "")").lineLimit(3).help(m.problem ?? "")
                Spacer(minLength: 0)
                Button("Open") { open(m) }.buttonStyle(.link).accessibilityLabel("Open \(m.title)")
            }
        }
    }

    private func open(_ m: QueuedMessage) { if let id = model.takeBack(m.id) { openWindow(id: "compose", value: id) } }
}

/// In the sidebar while there are scheduled messages. Lists them beside it.
struct ScheduledRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var isOpen = false

    var body: some View {
        let messages = model.outbox.scheduled
        if !messages.isEmpty {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock").font(.system(size: 13)).frame(width: 18)
                    Text("Scheduled").font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(messages.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: Style.sidebarRow)
                .background(isOpen ? Style.on : .clear, in: .rect(cornerRadius: Style.radius))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isOpen, arrowEdge: .trailing) { list(messages) }
        }
    }

    private func list(_ messages: [QueuedMessage]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(messages) { m in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(m.message.recipients.map(\.display).joined(separator: ", ")).font(.system(size: 13)).lineLimit(1)
                        Text(m.title).font(.system(size: 12)).lineLimit(1)
                        Text(m.delay ?? Dates.full(m.sendAt)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button("Edit") {
                        isOpen = false
                        if let id = model.takeBack(m.id) { openWindow(id: "compose", value: id) }
                    }
                    Button("Send Now") { model.outbox.sendNow(m.id) }
                }
                .buttonStyle(.link).font(.system(size: 11))
                .padding(.vertical, 7)
                HLine()
            }
            Text("Sent while Expiry is open.").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 7)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .frame(width: 340)
    }
}
