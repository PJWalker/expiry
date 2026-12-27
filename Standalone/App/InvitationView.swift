import MailCore
import SwiftUI

/// The event in a message, with the buttons to answer it.
struct InvitationView: View {
    @Environment(AppModel.self) private var model
    let invitation: Invitation
    let message: MessageRecord
    @State private var sending: Invitation.Response?
    @State private var problem: String?

    var body: some View {
        let i = invitation
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: i.method == .cancel ? "calendar.badge.minus" : "calendar").font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(i.summary.isEmpty ? "Event" : i.summary).font(.system(size: 13, weight: .semibold)).strikethrough(i.method == .cancel)
                Text(when)
                if !i.location.isEmpty { Text(i.location).foregroundStyle(.secondary).lineLimit(2) }
                if let status { Text(status).foregroundStyle(.secondary) }
                HStack(spacing: 6) {
                    if i.canReply(from: model.ownAddresses) {
                        ForEach(Invitation.Response.allCases, id: \.self) { r in
                            // The answer stays marked. Choosing another one sends that.
                            Button { answer(r) } label: { Label(r.title, systemImage: "checkmark").labelStyle(CheckedLabel(isOn: message.inviteResponse == r)) }
                                .disabled(sending != nil || message.inviteResponse == r)
                                .help("Tells \(i.organizer?.display ?? "the organizer")")
                        }
                    }
                    if i.method == .request || i.method == .publish { Button("Open in Calendar") { open() }.buttonStyle(.link) }
                    if sending != nil { ProgressView().controlSize(.small) }
                }
                .padding(.top, 3)
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
        }
        .textSelection(.enabled)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Style.hover, in: .rect(cornerRadius: Style.radius))
    }

    private var when: String {
        let i = invitation
        let text: String
        if i.isAllDay {
            let start = i.start.formatted(date: .complete, time: .omitted)
            text = i.end > i.start ? "\(start) – \(i.end.formatted(date: .complete, time: .omitted))" : start
        } else if i.end > i.start {
            text = (i.start..<i.end).formatted(date: .complete, time: .shortened)
        } else {
            text = i.start.formatted(date: .complete, time: .shortened)
        }
        return i.repeats ? text + ", repeats" : text
    }

    private var status: String? {
        switch invitation.method {
        case .cancel: return "This event was cancelled."
        case .reply:
            guard let a = invitation.attendees.first, let r = a.response else { return nil }
            return "\(a.address.display) answered: \(r.answered)"
        default:
            guard let o = invitation.organizer else { return nil }
            return model.ownAddresses.contains(o.email.lowercased()) ? "Organized by you" : "Organized by \(o.display)"
        }
    }

    private func answer(_ r: Invitation.Response) {
        sending = r
        problem = nil
        Task {
            do { try await model.respond(to: invitation, r, in: message) } catch { problem = "Your answer wasn't sent: \(error.localizedDescription)" }
            sending = nil
        }
    }

    private func open() {
        problem = nil
        do {
            NSWorkspace.shared.open(try AttachmentFiles.url(invitation.source, named: "Event.ics", "event", of: message.id))
        } catch { problem = error.localizedDescription }
    }
}

private struct CheckedLabel: LabelStyle {
    let isOn: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            if isOn { configuration.icon }
            configuration.title
        }
    }
}

private extension Invitation.Response {
    var title: String { switch self { case .accepted: "Accept"; case .tentative: "Maybe"; case .declined: "Decline" } }
    var answered: String { switch self { case .accepted: "yes"; case .tentative: "maybe"; case .declined: "no" } }
}
