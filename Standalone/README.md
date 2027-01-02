# Expiry, a standalone mail app

A native Mac mail app in which mail expires. It works like Mail, is organised like Gmail, and needs neither Mail.app nor the extension in the rest of this repository.

## Expiry
New Inbox mail is judged on the Mac: by your own rules first, then by built-in rules, and by Apple's on-device model when no rule is sure:

| Judged | Example | Archived |
|---|---|---|
| Fleeting | codes, alerts, newsletters | 24 hours after it arrived |
| Until a date | tickets, bookings | at the end of the day after the date |
| Needs attention | someone waiting for a reply, a bill | never |

### Built-in rules
They only decide when there is clear evidence. The first that fits wins.

| Order | Evidence | Result |
|---|---|---|
| 1 | You've written in the conversation, or to this sender before (not automatic mail; for the sender, not a mailing list either) | never expires |
| 2 | A payment that will be taken automatically on a stated date | until that date |
| 3 | A bill with an amount due that isn't zero | never expires |
| 4 | An attached calendar event that doesn't repeat | until it ends |
| 5 | A booking, appointment or ticket with a date to come | until that date, or the last of several |
| 6 | "Action required", a failed payment or delivery, a change to an account's security | never expires |
| 7 | A one-time code, a link that lasts up to 24 hours, a parcel on its way today or delivered, a request for a review, something live now | 1 day |
| 8 | Mailing list, with a date to come in the subject | until that date |
| 9 | Mailing list, with a sales offer in the subject | 1 day |
| 10 | Anything else | the model decides |

- Being a newsletter is never enough to expire. Neither is being a receipt or a statement.
- A message with an attached document never gets 1 day from a built-in rule.
- Dates that don't add up go to the model, such as a wrong weekday, or 05/04/27 without one. So does a mailing list subject about a renewal, a deadline, terms or a vote.
- When the model decides, it is told what the rules found: whether the mail is automatic or from a list, and the dates in it.
- The rules read English only. Other mail goes to the model, except for calendar events and people you write to.
- A per-sender setting or a rule of yours always wins. Choose "Let the model decide" to skip the built-in rules.

### Details
- **Handled mail never expires**: archived, flagged, given a due date, or snoozed.
- Expired mail is archived, never deleted. **Expired** in the sidebar lists it, and moving a message back to the Inbox keeps it there.
- A newer message can replace older ones from the same sender, such as delivery updates.
- You can override any message (its header, Message menu or right-click), any sender, or anything a rule matches. Decisions are logged in Settings.
- Mail that was in the Inbox before you added the account is left alone until you choose Settings > Expiry > Assess Existing Inbox.
- A message stays at least 24 hours after the app first assesses it. The exception is mail replaced by a newer message, which goes at once, unless it was there before you added the account.
- It runs only while the app is open. Closing the window is fine; quitting isn't. Settings > General > Open at Login keeps it running after a restart.

### Snoozing
Snooze (the message's header, Message menu or right-click) hides a conversation from the Inbox until a time you choose. It then comes back at the top, unread, with a notification, and won't expire for at least another day. A new answer brings it back early. **Snoozed** in the sidebar lists what's hidden. Only this app hides it: other mail apps still show it in the Inbox.

### Unsubscribing
Mail from a mailing list has an Unsubscribe link above its text, and says so once three or more of the sender's messages have expired. The app uses the first of these that the sender offers and confirms:
1. A one-click request ([RFC 8058](https://www.rfc-editor.org/rfc/rfc8058)), without cookies or a web page.
2. An email from your address.
3. The sender's web page, opened in your browser.

It isn't offered in Junk, where answering only confirms that someone reads the mail.

### Notifications
Fleeting mail arrives without an alert, except sign-in codes and links. Both can be changed in Settings > General. Alerts wait until a message has been judged, for a minute at most. They have Reply and Archive buttons, and a click opens the message.

## Accounts
Gmail, iCloud, Fastmail, Yahoo and any IMAP server with password sign-in. Add several and they share one Inbox.

- **Gmail** uses real Gmail labels and conversations. It needs an [app password](https://myaccount.google.com/apppasswords), which requires 2-Step Verification. A Google Workspace admin can turn these off.
- **Other servers** have folders, so a message has one label: its folder. Archive moves it to Archive, which is created if it's missing.
- Outlook.com and Microsoft 365 don't work: they need Microsoft's own sign-in.

Passwords are kept in the Keychain. Mail is stored in the app's sandbox container.

## Mail's habits
⌘N new, ⌘R reply, ⇧⌘R reply all, ⇧⌘F forward, ⇧⌘D send, ⌘K link, ⌃⌘A archive, ⌫ delete (in the list), ⇧⌘U read/unread, ⇧⌘L flag, ⇧⌘J junk, ⇧⌘N get mail, ⌘1–8 mailboxes, ⌘Z undo, ⌥⌘F search, ⌘F find in messages, ⌘G and ⇧⌘G next and previous match, ⌘P print. Swipe right to mark as read, left to archive, flag or delete. Drag conversations onto labels.

The list is grouped by sender, with the sender of the newest message first. The View menu and the drop-down beside the search field also group by date, label, account or expiry, and sort by newest, oldest, sender, subject, unread or expiring soonest.

Each message takes five lines: sender and time, subject, and three lines of text. Groups start folded, showing their three newest subjects and how many more there are. Select a group to read all its mail in the message pane, in the order of the list; each message is marked as read after a second on screen. Click the arrow, double-click, or press → or ← to unfold and fold it. Archive, delete and the other actions work on a whole selected group, and so does a right-click. A sender with only one message is shown as that message.

Next to each message and sender is a picture, the first of these that exists:
1. One you chose: right-click a message or a sender's group, then Choose Picture.
2. Their photo in Contacts, if you allow access.
3. Their organisation's logo: the one it publishes for mail apps ([BIMI](https://bimigroup.org)), else its website's icon. Personal addresses, such as gmail.com, your own domain and junk mail get none.
4. Their initials, on a colour that stays the same.

Logos are fetched from the organisation's own site, once, when its mail first comes on screen or its picture is needed in the Dock, and kept on this Mac. No logo service is involved. A site may keep its icon on another host. The request doesn't say which message or address it is for, but it does tell the site that someone at your internet address looked. Turn it off in Settings > Senders. A logo is no proof that mail is genuine.

Each message has a header with its subject, sender and actions, which stays in view while you scroll through it. The actions show for the message at the top, or for the one under the pointer. They concern that message only; those in the Message menu and in the list's right-click menu concern the whole selection. Right-click a message, or choose View > Customize Message Actions…, to rearrange them, with spaces and separators. The sidebar and the list scroll on under the toolbar, and are blurred only behind its items. To check for mail, pull the message list down, or choose Mailbox > Get All New Mail. While mail is checked or assessed, the bottom of the sidebar says so. Problems show there too.

The Dock icon shows the unread messages in the Inboxes of all accounts: up to three as a stack of their senders' pictures, the newest on top, and more than that as a number. The icon is `App/AppIcon.icon`, which opens in Icon Composer.

Remote images are blocked until you ask for them, and scripts in messages never run. Printing leaves them out too, unless you've loaded them.

## Search
Type words, or filters as in Gmail. The magnifying glass lists the common ones. Everything must match, `-` in front means "not", and quotes keep words together.

| Filter | Finds |
|---|---|
| `from:maya` `to:sam` `subject:dinner` | that person (`to:` includes Cc) or subject |
| `has:attachment` `is:unread` `is:read` `is:flagged` | what it says |
| `in:sent` `label:travel` | a mailbox, label or folder |
| `after:2026-12-01` `before:2026-12-24` | from that day on, or before it |
| `newer_than:7d` `older_than:1y` | an age in days, weeks (`w`), months (`m`) or years |

Results on this Mac show as you type. They look at subjects, people and the start of the text; press Return to have the server search whole messages. On Gmail, `filename:`, `larger:`, `smaller:`, `list:` and `category:` work too, after Return. Other servers can't search for attachments exactly, so `has:attachment` may include a few messages without one there.

## Reading
- **Attachments**: click one for Quick Look. Right-click to open it, or to save it or all of them to Downloads.
- **Invitations** show the event, with Accept, Maybe and Decline. Your answer is mailed to the organizer. It isn't added to a calendar: use Open in Calendar for that.
- **Find in messages** covers every message in the pane, and opens the closed ones.
- **Summarize**, above a conversation with several messages, uses Apple's on-device model. Nothing is sent anywhere. For a very long conversation it reads mostly the newest messages.

## Writing
- **Undo send**: a message is held back for 10 seconds. Choose Undo at the bottom of the sidebar, press ⌘Z in the main window, or use the Message menu. Settings > Writing changes the time or turns it off.
- **Send later**: the clock in the message's toolbar. Scheduled messages are listed under Scheduled in the sidebar, where you can edit them or send them at once. They go out only while the app is open; overdue ones go when you next open it, and a notification reminds you.
- **Quitting** never asks: a message you're still writing opens again at the next start.
- Without a connection, a message waits and is tried again. If the connection breaks at the very moment of sending, the app can't know whether it went out, so it asks you instead of risking a duplicate.
- **Address suggestions** come from people you've written to, people who wrote to you, and Contacts if you allow access. Press Return for the first one.
- **Formatting**: bold, italic, underline, strikethrough, lists and links in the message's toolbar; fonts, colours and alignment in the Format menu. Pasted text keeps its formatting but not its fonts and colours. A message without formatting is sent as plain text only.
- **Signatures**, one for each account, and **templates**: Settings > Writing. Choosing another account in From changes the signature. The page icon in a message's toolbar inserts a template, or saves the message as one.

## Not there yet
- Pictures can't be placed inside the text: pasted or dropped ones become attachments. Quoted and forwarded messages lose their formatting.
- Scheduled messages, signatures and templates are only on this Mac.
- Due dates, snoozing and expiry decisions stay on this Mac. They don't sync.
- The first download covers 90 days, plus everything flagged or still in the Inbox (up to 2,000). "Load Older Mail" goes back further, and pressing Return in the search field searches the server.

## Build
```
brew install xcodegen
cd Standalone && xcodegen && open Expiry.xcodeproj
```
Local builds of the Expiry scheme install the app at `/Applications/Expiry.app`. For a build that should stay in Derived Data, set `EXPIRY_SKIP_INSTALL=1` in the environment when running `xcodebuild`. CI skips installation.

Run with `--demo` to see it with made-up mail and no account, and `--compose` as well to start with a reply. Needs macOS 26, and Apple Intelligence for the on-device model. Without it, only your rules and the built-in ones make mail expire.

Tests: `swift test --package-path Standalone/MailCore`. The workflow also runs them against a real IMAP server (Dovecot).

**Turn off the Mail extension's app first if both use the same account**, or each will archive on its own schedule.
