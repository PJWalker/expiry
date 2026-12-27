# Expiry, a standalone mail app

A native Mac mail app in which mail expires. It works like Mail, is organised like Gmail, and needs neither Mail.app nor the extension in the rest of this repository.

## Expiry
New Inbox mail is judged on the Mac by Apple's on-device model:

| Judged | Example | Archived |
|---|---|---|
| Fleeting | codes, alerts, newsletters | 24 hours after it arrived |
| Until a date | tickets, bookings | at the end of the day after the date |
| Needs attention | someone waiting for a reply, a bill | never |

- **Handled mail never expires**: archived, flagged, or given a due date.
- Expired mail is archived, never deleted. **Expired** in the sidebar lists it, and moving a message back to the Inbox keeps it there.
- A newer message can replace older ones from the same sender, such as delivery updates.
- You can override any message (toolbar, Message menu or right-click), any sender, or anything a rule matches. Decisions are logged in Settings.
- Mail that was in the Inbox before you added the account is left alone until you choose Settings > Expiry > Assess Existing Inbox.
- A message stays at least 24 hours after the app first assesses it. The exception is mail replaced by a newer message, which goes at once, unless it was there before you added the account.
- It runs only while the app is open. Closing the window is fine; quitting isn't.

## Accounts
Gmail, iCloud, Fastmail, Yahoo and any IMAP server with password sign-in. Add several and they share one Inbox.

- **Gmail** uses real Gmail labels and conversations. It needs an [app password](https://myaccount.google.com/apppasswords), which requires 2-Step Verification. A Google Workspace admin can turn these off.
- **Other servers** have folders, so a message has one label: its folder. Archive moves it to Archive, which is created if it's missing.
- Outlook.com and Microsoft 365 don't work: they need Microsoft's own sign-in.

Passwords are kept in the Keychain. Mail is stored in the app's sandbox container.

## Mail's habits
⌘N new, ⌘R reply, ⇧⌘R reply all, ⇧⌘F forward, ⇧⌘D send, ⌃⌘A archive, ⌫ delete (in the list), ⇧⌘U read/unread, ⇧⌘L flag, ⇧⌘J junk, ⇧⌘N get mail, ⌘1–7 mailboxes, ⌘Z undo, ⌥⌘F search, ⌃⌘S sidebar. Swipe right to mark as read, left to archive, flag or delete. Drag conversations onto labels.

The list is grouped by sender, with the sender of the newest message first. The View menu and the toolbar's drop-down also group by date, label, account or expiry, and sort by newest, oldest, sender, subject, unread or expiring soonest.

Each message takes five lines: sender and time, subject, and three lines of text. Groups start folded, showing their three newest subjects and how many more there are. Select a group to read all its mail in the message pane, in the order of the list; each message is marked as read after a second on screen. Click the arrow, double-click, or press → or ← to unfold and fold it. Archive, delete and the other actions work on a whole selected group, and so does a right-click. A sender with only one message is shown as that message.

The Dock icon shows how many unread messages are in the Inboxes of all accounts. The icon is drawn in `Icon.svg`.

Remote images are blocked until you ask for them, and scripts in messages never run.

## Not there yet
- Writing is plain text only. No signatures, no undo send.
- Due dates and expiry decisions stay on this Mac. They don't sync.
- The first download covers 90 days, plus everything flagged or still in the Inbox (up to 2,000). "Load Older Mail" goes back further, and pressing Return in the search field searches the server.

## Build
```
brew install xcodegen
cd Standalone && xcodegen && open Expiry.xcodeproj
```
Run with `--demo` to see it with made-up mail and no account. Needs macOS 26, and Apple Intelligence for the on-device model. Without it, only rules make mail expire.

Tests: `swift test --package-path Standalone/MailCore`. The workflow also runs them against a real IMAP server (Dovecot).

**Turn off the Mail extension's app first if both use the same account**, or each will archive on its own schedule.
