# Project status

Snapshot of 2026-11-30, main at `fd9fca0`. Plane holds the live
state of each story. The contract (`docs/PROJECT_CONTRACT.md`) holds scope and
decisions. Update this file when a milestone or an epic changes state.

## Summary

| Track | State |
|---|---|
| M0 Foundation | Done (MATRIX-1 to 15) |
| M1 Read path | Built and merged. The manual exit day is open (MATRIX-125). The gate bars are not re-derived (MATRIX-66) |
| M2 Send path and Mac integration | All 14 stories merged (#72 to #93). Exit checks open (MATRIX-124, 125) |
| M3 Search and archive | Not started |
| M4 Refinement | Not started. Room creation (MATRIX-75) and the Beeper parity set came forward: archive, snooze, bookmarks, Send Later, edit history |
| E-APP-05 iOS port | P1 to P4, the MATRIX-238 parity audit, and stories 240 to 257 landed, many in Review. The app is named Round (MATRIX-236, 240). No device build has run. Every device check waits on MATRIX-92 (the Team ID) |
| E-HS-01 Homeserver | davlin.io runs on Synapse on exe.dev. The failover rehearsal is open (MATRIX-23) |
| E-HS-03 Bridges | Slack runs on davlin.io (5 workspaces). Google Chat, GroupMe, and the Beeper cutover are open |

## Mac app: what works

Accounts and security

- Password and SSO sign-in, session restore from the keychain. A saved
  session that does not open (the keychain or the store) shows "Could Not
  Open Chats" with Retry and Sign In in the main window, and Retry and Show
  Main Window in each room window. A closed sign-in sheet goes back to it,
  and the app does not quit. A restore and a sign-in never run at the same
  time. If a sign-in ends after a Retry, the new session keeps the
  notifications, the music link titles, and thread follow, and the main
  window drops the chat of the old session (MATRIX-309).
- No view uses the SDK client after a sign-out: the client is a normal
  optional, and the search field and the account settings stop when the
  session ends (MATRIX-309).
- The sync start loads the session verification controller before sync
  runs. Just after a sign-in, or offline with a session that never synced,
  the SDK does not have the own identity yet: the start goes on, and the
  controller loads after the SDK's encryption setup, with a new try after a
  failure. A verification request before that is lost (MATRIX-309).
- Emoji device verification, recovery setup and use, identity reset.
- Sign-out closes open rooms and stops the client.
- A soft logout (the server rejects an expired token and keeps the device)
  stops sync at the first rejected request and shows the sign-in, on the Mac
  and on iOS, as a rejected token does. The store with the device's keys and
  the saved session stay, and the app does not log out. A token rejected
  before a window or the iPhone scene shows (a background launch, or only
  room windows open) ends the session when one appears (MATRIX-323).
- After a soft logout, "Sign In Again" shows the user ID and asks for the
  password, on the Mac (main window) and on iOS. The sign-in uses the same
  device with its store and keys, so no new device appears. The saved
  session has a marker: a launch does not restore the rejected token, sends
  no request, and registers no pusher, and the Notification Service
  Extension does not use it. A user name of another account is refused
  before any request. A wrong password keeps the marker and the store for
  another try. Sign Out removes the store and the saved session, and the
  sign-in shows (MATRIX-324).

Chat list (sidebar)

- Dense rows: 36 pt avatars, one preview line, small secondary time.
- Pinned favourites as tiles, SDK filters, labels with a space-bar filter.
- The pinned grid uses the layout of the chat list: the tile avatars start
  at the row avatar edge, with 12 pt between tile contents (MATRIX-150).
- The row timestamps change bucket when the day changes (MATRIX-157).
- The sidebar shows each chat of an account with more than 100 rooms
  (MATRIX-310). The SDK list has 100 rooms for each page. The list loads
  pages until the pinned grid holds each favourite, the rule of the iOS list,
  and it loads one page more when its last chat shows.
- Group avatars: a bubble cluster from the room heroes, else from the local
  member list. Colored initials when no picture exists.
- Network badge for bridged rooms. Unread and send-failure dots.
- Joined spaces on the sidebar rail, under the Inbox (MATRIX-167). A
  top-level space with at least one chat is a rail item: its icon, an unread
  mark, and its name as help text. A click filters the chat list to the
  chats of the space, also the chats of its sub-spaces. The rail has one
  selection: the Inbox, one space, or one label. "Browse Rooms…" in the
  item's menu shows the rooms of the space. The Spaces section at the bottom
  of the list is gone.
- The rail's spaces, the workspace icons, the merged-chat member labels and a restored space filter are there in the first frame after a relaunch, from a launch cache of the space data (`SpaceLaunchCache.json` in the session cache folder, MATRIX-170).
- Broadcast to the chats of the rail filter (MATRIX-168). With a label or a
  space selected, "Broadcast…" shows in the chat list's header, and File >
  "Broadcast to <name>…" is enabled. The sheet takes one text message and
  lists every chat of the filter that the account has, each with a checkbox
  (MATRIX-172: from the account's unfiltered room list, so the sidebar's
  page of 100 and the Unread or People filter do not narrow them). One line
  states the source ("All 132 chats of DevObsessed"). If chats are missing,
  the compose and the review steps say how many and why. "Review…" opens
  an explicit second step: "Send to N Chats", and above 20 chats the count
  must be typed. The sends go one chat at a time with a 400 ms pause, through
  the composer's text path (Markdown, and custom emoji per target room). Each
  chat shows waiting, sending, sent, or failed. Stop ends the run after the
  send in flight, and Retry Failed sends again to the failed chats only. A
  merged chat is one target: its default room if the filter shows it, else
  the first member the filter shows. Text only. Nothing is stored. Never for
  the Inbox.
- New chat: start a DM or a group, or join a room.
- Archive (MATRIX-206), Snooze and Remind me later (MATRIX-207). After
  Archive, Snooze, or Mark Read the next chat opens, and Archive All Read
  clears the read chats (MATRIX-222). ⌘E acts on the selected chat
  (MATRIX-235). An archived or snoozed chat also comes back when a reaction,
  a name change, or a topic change follows the new message while the Mac
  app is closed (MATRIX-312, MATRIX-316).
- The unread number of a chat also counts the messages that came while the
  app was closed (MATRIX-316). After a start it can stop at about 20 until
  you open the chat and scroll up. It is then too low, and the unread marker
  can be in the wrong row. The Mac gives one notification for each chat with
  new messages, for the newest one, and none for read messages. The first
  start after an update or a sign-in gives none for the messages from
  before it. A message also gives none when more than about 20 reactions
  follow it while the app is closed; its number still shows (MATRIX-317).
  The memory of these notifications keeps its account. After another
  account signs in, the memory begins again, so the unread chats of the new
  account give no notification. Only if the first launch after this update
  also changes the account can it occur one time (MATRIX-309).
- At the first start after the update of MATRIX-316, a chat that is open
  before the first answer can lose its unread marker and show only the
  newest 20 rows. A scroll up loads the others.
- Rows show a Draft prefix and a typing state. Unanswered and Drafts
  filters (MATRIX-224). The active filter is a tinted chip in the header
  (MATRIX-226).
- A low priority chat adds nothing to the rail badges or the Dock badge
  (MATRIX-180, 184).
- The window restores its selected chat and rail filter at launch
  (MATRIX-175). The sidebar shows the state of the sync that runs
  (MATRIX-237).

Timeline

- AppKit `NSTableView` container with pre-measured rows and stable prepend.
- Day separators, sender grouping, sender colors, read receipts, reactions.
- Day dividers compare calendar days ("Today", "Yesterday", then the long
  date) and update when the day changes (MATRIX-157).
- Slack custom emoji draw in message bodies at the line height. The alt text
  shows until the image loads (MATRIX-153). A message of only custom emoji,
  or of custom and Unicode emoji, 1 to 9 in total, draws them at the jumbo
  size (MATRIX-162).
- An `<img>` tag that is not an emoticon shows its alt text only. No `<img>`
  starts a remote request (MATRIX-153).
- A reaction with an `mxc://` key draws as its image in the chip and in the
  hover bar (MATRIX-154).
- Back-pagination. Unable-to-decrypt and error rows.
- Inline images and video, Quick Look, save to Downloads.
- Threads and pins in the inspector (inherited from Mactrix). The Threads
  pane lists the threads of the open room (MATRIX-200). The thread panel
  has a replies divider and loads the whole thread (MATRIX-183, 229).
- Matrix links in message bodies open in the app (MATRIX-203). X and
  Bluesky post links open a peek popover (MATRIX-201).
- Music links show Artist and Song, a gradient bar, and open song.link
  (MATRIX-178, 187, 191).
- Edit history of a message (MATRIX-209). Code text uses Berkeley Mono when
  it is installed (MATRIX-202).
- The timeline scrolls under the glass composer and keeps its scroll anchor
  during a window live resize (MATRIX-197, 198). Rolling unread and
  reaction counts, a morphing glass composer, and the bridge network badge
  (MATRIX-193, 194, 195).
- Jumbo emoji: 1 to 9 emoji alone render at 40 pt (MATRIX-137). A custom
  emoji counts as an emoji (MATRIX-162). Mac only.
- A jumped-to message flashes. An accent "New" divider glows, then dims.
  Capsule day dividers with a sticky copy at the top while you scroll
  (MATRIX-136).
- Capsule reaction chips with an own-reaction ring and a press scale. The
  hover action bar fades and slides in. One motion token set with Reduce
  Motion support (MATRIX-135). A chip's tooltip lists who reacted, and
  tooltips show after 400 ms (`NSInitialToolTipDelay`, MATRIX-166). The
  tooltip names every person, with no "and N others" (MATRIX-259).

Composer and message actions

- Enter or Shift-Enter behavior is a setting. Drafts survive relaunch.
- Replies, edits (Up arrow edits the last own message), redaction.
- In a Slack room every reply goes into a thread (MATRIX-232). The first
  reply in a new thread, and a reply to an image, go into the thread
  (MATRIX-216).
- The composer's emoji button opens the app's emoji picker (MATRIX-234). A
  chat opened by any path focuses its composer (MATRIX-188).
- Send Later (MATRIX-212): "Send Later…" in the send button's right-click
  menu, or ⌥⌘↩. The sheet has "In 1 Hour", "This Evening", "Tomorrow",
  "Next Week", a typed time, and a date picker, in the local time zone. The
  server holds the message (MSC4140, `Room.sendDelayedEvent`) and sends it
  while the Mac sleeps. Plain text only: a mention does not notify, and
  formatting is removed (the sheet says so). Off in the thread panel, and
  while a reply, an edit, or an attachment is set. A "2 scheduled" strip
  above the composer opens the list: Send Now, Edit, Cancel. A chat with a
  scheduled message has a clock on its chat-list row. The list is in account
  data (`io.davlin.matrixclient.scheduled`: delay ID, room, time). The text
  stays in a file on the Mac that scheduled it; other devices show
  "Scheduled message". Mac only.
- Reaction picker with SDK recent emoji.
- The three quick reactions of the hover row and the React submenus are per
  room: the room's most used reactions, then the ones used last in its
  spaces and labels, then the account's recent emoji, then the defaults.
  The record is in account data (`io.davlin.matrixclient.reaction_usage`),
  so the Mac and the phone share it (MATRIX-262).
- The reaction picker shows the Slack workspace's custom emoji as a section,
  and the search finds their shortcodes. This needs the bridge's
  `import-image-pack`. An `mxc://` key does not go into the recent list
  (MATRIX-155).
- The custom emoji are read again while the app runs (at most each 5
  minutes per workspace), and "Refresh Custom Emoji" (the pack section's
  header, and the View menu) reads them now. An emoji seen in a message body
  is learned for its workspace and shows in the picker and the composer
  without a new import (MATRIX-161).
- Mentions with atomic chips.
- Media send: file picker, paste, drag and drop, upload progress.
- Forward text and media to another room.
- Whole-message selection in the timestamp column, and transcript copy.
- One action model drives the context menu, the hover row, and the Edit menu.
- Bookmarks (MATRIX-208): "Bookmark" and "Remove Bookmark" in the context
  menu and the Edit menu. A bookmarked row shows a small bookmark before its
  time. Go > Bookmarks (⇧⌘B) lists every bookmark, the newest saved first,
  and a click opens the message and flashes it. The list stores IDs and times
  only, in account data (`io.davlin.matrixclient.bookmarks`).

Mac platform

- File, Edit, View, and Go menus. ⌘K quick switcher.
- Go > Next Unread Chat on ⌘U (MATRIX-223).
- Go-menu keys (MATRIX-217):
  - ⌘1 to ⌘9 select the sidebar rail items in rail order: ⌘1 is the Inbox,
    then the spaces, then the labels.
  - ⌘] and ⌘[ open the next and previous chat of the visible chat list, and
    the composer takes the focus. The walk stops at each end.
  - ⇧⌘] and ⇧⌘[ select the next and previous rail item. This walk wraps.
  - No ⌥-digit or ⌥⌘-digit key: AeroSpace takes ⌥1 to ⌥9.
- A room in its own window, with window and sidebar-width restoration.
- Settings: Composer and Notifications tabs.
- Local notifications show while the app is active, and Settings shows a
  blocked row (MATRIX-215). A Dock badge counts chats. A message
  notification has Reply, Mark as Read, and Remind in 1 Hour (MATRIX-221).
- Mute and Unmute for one chat, in the row menu and File > Mute Chat
  (MATRIX-272). A Low Priority chat never notifies: the Mac gate drops it,
  and the room also gets the server mute, which syncs to every device. It
  gets its earlier mode back when it leaves Low Priority. Unmute is off for
  a Low Priority chat. The Mac reconciles tag changes from other clients
  (MATRIX-273).
- Follow Thread and Unfollow Thread in the thread panel header and on the
  iOS thread screen, synced on the server (MSC4306). No banner for a reply
  in a thread the account does not follow, unless it mentions him. The
  first reply to his own message follows its thread. All of it waits on the
  server flag (MATRIX-264) (MATRIX-261).
- matrix: URLs, user and public-room search (inherited).

Merged chats (M2.5, MATRIX-139)

- Several one-to-one chats with one person show as one chat-list row and
  one timeline. The merges live in account data
  (`io.davlin.matrixclient.merged_chats`).
- Merge, edit, and unmerge from the row menu, the room inspector, and ⌘K.
- One merged timeline with a source note per member room. Each row acts on
  its own room.
- The composer sends to the room with the newest message, with a target
  picker. Notifications and the Dock badge count a merged chat once.
- Mac notifications are communication notifications (MATRIX-146): the
  sender's avatar, and for a group or a merged chat the chat's name and
  image. The app has the Communication Notifications entitlement. The
  message text shows in the body, with the same text as an iOS push
  banner; an invite shows "Room <name>" (MATRIX-294).
- Member labels show the network and the account, for example
  "Slack • DevObsessed". The account is the name of the room's parent space
  (MATRIX-147).
- The account's icon (the Slack workspace's icon) is the avatar badge in place
  of the network letter: on chat rows, pinned tiles, merged rows (one per
  account, up to three), the composer target chip, source notes, and the quick
  switcher. The letter shows while the icon loads and when there is none
  (MATRIX-148).
- The menu-bar Edit menu acts on the hovered or selected message, in the
  member room that holds it (MATRIX-149).
- The inspector shows the merged chat details: the name, the member chats,
  and "Edit Merged Chat…" (MATRIX-149).
- In a chat of a Slack workspace, an own message shows the user's Slack
  profile image of that workspace, and each row of a merged chat shows the
  image of its own member room's workspace. The app learns the own bridge
  ghost from the bridge info of one direct chat of the workspace, with no
  setup step. Order: the service image, the room member image, the account
  image, initials. Mac only (MATRIX-165).
- By design: Pin, Unpin, and Reply in Thread are off in a merged chat
  (MATRIX-149).
- Drafts are in memory for the session.

Stability fixes of note

- SQLite pools capped and the open-file limit raised (MATRIX-122).
- Objective-C exceptions kept out of the SwiftUI timeline update (MATRIX-130).

Tooling

- `scripts/build.sh` and `scripts/test.sh` keep the build data in
  `build/DerivedData` in the checkout. `DERIVED_DATA_PATH` overrides the
  folder (MATRIX-128).
- CI pins SwiftFormat 0.64.6, the local version, so `scripts/lint.sh` runs
  locally (MATRIX-134).
- The SDK is at matrix-rust-components-swift 26.11.11 (MATRIX-211) with the
  MATRIX-328 patch, from `Vendor/matrix-rust-components-swift` (MATRIX-335). The
  test host has its own identity (MATRIX-213). Snapshot and CI tests do not
  depend on the display or on timing (MATRIX-218).
- `MatrixClient.swift` is split into topic files: Session, Sync,
  Verification, ImageCache, Actions (MATRIX-127).
- The local snapshot suite is stable: new scrollChip references, a retry for
  text-field snapshots (MATRIX-126), and no search spinner in the quick
  switcher snapshot (MATRIX-152).

## iOS app: what works (simulator and code)

- Sign-in, restore, verification, recovery.
- Room list, iPhone stack and iPad split navigation, settings, invites.
- `UICollectionView` timeline, composer, text send, replies, media view.
- App Group store, shared keychain group, Notification Service Extension,
  pusher registration, cross-process lock. Debug builds register the
  sandbox pusher app id `io.davlin.matrixclient.ios.dev` (MATRIX-276).
- Push works end to end: Sygnal 0.17.0 on davlin-matrix behind an nginx
  front (MATRIX-90, 2026-12-10). With the app closed, DMs show banners.
  Operations: `docs/epics/E-APP-05-ios-port.md` section 6b. Reboot
  durability and backups: MATRIX-282.
- Push banners are communication notifications (MATRIX-284): the sender's
  picture, and for a group the group's name and picture. A Low Priority or
  label-muted chat's push goes to the Notification Center list only, with
  no banner and no sound. APNs and the extension post every banner; the
  sync listener posts none on iOS.
- While the app is open, a message push shows no iOS banner, makes no
  sound, and does not go to Notification Center (MATRIX-298). Over another
  chat, a thread, Settings, or the media viewer, the app shows its own
  banner at the top for 4 seconds: the avatar, the chat, the sender in a
  group, and up to two lines. A tap opens the chat, a swipe up removes it.
  On the chat list only the row changes, or the banner shows when the
  visible list does not have the chat (a filter, a space, a label, search,
  the drawer). Under a sheet, a picker, or a menu, the newest message waits
  until it closes. A snooze end or a reminder shows as a notification.
- The app builds as Round.app (MATRIX-240). iOS stops sync in the
  background and shows the sync line (MATRIX-242).
- The app icon badge counts unread chats (MATRIX-244).
- Each kind of device has its own inbox and mute events, and every device
  merges them (MATRIX-306). With the Mac off, a new message from another
  person brings an archived or snoozed chat back on the phone. This is also
  true when a reaction, a name change, or a topic change follows the message
  while the app is closed (MATRIX-314), for up to 20 events. All chats come
  back with the first load (MATRIX-316). When more than 20 reactions or
  thread replies follow the last message, the phone can show no unread
  number or an old one until you open the chat. The end of a snooze and a due
  reminder also show the chat on the phone. Only the Mac notifies for them
  (MATRIX-256). After a wake, the Mac reads the changes of the phone before it
  handles a due time from the sleep, so that notification can come up to about
  2 minutes after the wake. A wake in the first 5 seconds after the due time
  can still use the old states (MATRIX-313).
- Every chat is reachable (MATRIX-247). Thread chip, thread screen, and the
  Slack reply rule (MATRIX-245, 246).
- Reactions work (MATRIX-249). Edit and delete own messages (MATRIX-252).
- Jumbo emoji, Spotify titles, the own Slack image, and the bookmark mark
  (MATRIX-254). Matrix links open in the iOS navigation (MATRIX-257).
- The space and label picker: on iPhone a swipe from the left edge or the
  toolbar button opens a drawer with the Inbox, the spaces, and the labels;
  on iPad a sidebar menu has the same choices (MATRIX-277). A long press on
  a choice in the drawer has "Mark 12 Chats as Read" for the unread chats
  that the choice shows. The Mac's rail has it in the menu of each item
  (MATRIX-321).
- On iPhone the drawer button and the filter button are at the bottom
  left, in the system bottom toolbar beside the search field. Settings is
  at the top right. The iPad toolbar does not change (MATRIX-296).
- A launch with a saved session shows the chat list's bars and gray
  placeholder rows from the first frame, then the rows, with no loader
  text and no spinner. With no saved session, the sign-in screen shows at
  once. After 5 seconds without a loaded list, the sync line shows
  "Connecting…" (MATRIX-297) with Retry (MATRIX-304).
- A launch with no network shows the stored chats and "Offline" on both
  platforms. Sync starts again when the network returns. On iOS, a saved
  session that does not open shows "Could not open chats" with Retry and
  Sign In, and the sign-in screen then has Back (MATRIX-304).
- The chat list is the pinned grid (MATRIX-305): the invites, then the
  favourites as tiles, four in a row, then every other chat in one list by
  recency. A row has the avatar, name, time, two preview lines, the unread
  count, and the marks for a mention, a mute, and a failed send. It shows
  who types. At the accessibility text sizes the favourites are rows with
  a star. The iPad sidebar has the same list with a visible selection.
- Chat actions on iOS (MATRIX-305): swipe right for Mark as Read or Unread
  (also a full swipe), swipe left for Archive (also a full swipe), Snooze,
  and Mute, and a long press on a row or a tile for the same actions and
  Favorite. The Archived list has Unarchive, and the Snoozed list has Wake.
  A note with Undo shows after Archive and Snooze (MATRIX-306). An action
  that fails shows a short message at the bottom of the list, with the
  reason when another device has a newer version of Round.
- The messages under the chat list (the Undo note, a failure, and the sync
  line) are plain text in one bar over the bottom toolbar, with no glass of
  their own. The rows are faint behind them, and the last chat stays over
  them (MATRIX-299).
- When TestFlight has a newer build, a small glass pill over these messages
  says so, with Update, which opens Round in TestFlight, and a close button
  that hides it for 4 hours. The app asks GitHub at most one time each hour.
  Settings > Build shows the installed and the newer build (MATRIX-320).
- Settings > Notifications says whether notifications are on, off, allowed
  but shown nowhere, in setup, or not checked, and opens iOS Settings.
  Settings and the media viewer close with an X at the top left (MATRIX-299).
- A merged chat opens as one merged timeline of every member room, with
  the source notes, day dividers, read marker, and back-pagination of the
  Mac. Each message acts on its own member room. The composer shows the
  Mac's target chip and sends to the member that the shared rule picks
  (MATRIX-280).
- Media send (MATRIX-285): paste, the attach menu (Photo Library, Files),
  and drag and drop on iPad, with the Mac's chips, caption, and gallery.
  HEIC photos go as JPEG. The media row shows the upload badge.
- The composer floats as Liquid Glass over the timeline, and the messages
  scroll under it and fade out there (MATRIX-301). The reply or edit
  bar, the attachments, and the target chip are in the same glass field. A
  taller field, the keyboard, and a rotation keep the reading position. With
  Reduce Transparency it is opaque.
- No device test has run. Every device check waits on MATRIX-92.

## Incomplete work

### Needs Patrick

| Issue | What is needed |
|---|---|
| MATRIX-130 | One day of use with no SIGBUS in `SidebarRoom.updateRoom` |
| MATRIX-146 | Smoke: a DM, a group, and a merged chat notification show the avatars; allow the Communication Notifications prompt if macOS shows it |
| MATRIX-294 | Smoke on the Mac: a DM text, a group text, a merged chat text, and an image each show the message text in the banner; Reply from the banner still works |
| MATRIX-284 | Smoke on the phone (TestFlight): a DM push shows the sender's picture and a group push the group's name and picture; with Round closed, a label-muted chat's push shows no banner. With Round open, no push shows an iOS banner (MATRIX-298) |
| MATRIX-298 | Smoke on the phone (TestFlight): with a chat open, another person writes in a different chat: the in-app banner shows, with no iOS banner and no sound; a tap opens the chat; a swipe up removes the banner. On the chat list only the row changes; with a filter that leaves the chat out, the banner shows. With the photo picker open, the banner comes after the picker closes. With Round closed, pushes come as before |
| MATRIX-320 | Smoke on the phone (TestFlight): with an older build installed and a newer one out, the pill shows over the bottom toolbar of the chat list, and a tap opens Round in TestFlight. The close button hides it for 4 hours, and Settings > Build still has the newer build |
| MATRIX-310 | Smoke on the Mac with the account of more than 100 rooms: each favourite is in the pinned grid soon after the start, and a scroll to the end of the Inbox shows the older chats |
| MATRIX-266 | Smoke on the running app: the main window columns stop at a maximum width and the window does not grow |
| MATRIX-237 | Smoke on the running app: the sidebar sync line shows the state of the sync that runs |
| MATRIX-171 | Smoke on the running app: space data survives an offline launch, and the own service image follows a new Slack login |
| MATRIX-173 | Smoke the thread reply notice in a scratch chat: turn the network off, reply to a thread root from the main composer with the thread panel closed, and see "Reply to thread not sent" above the composer; Open Thread shows the thread and the line goes away; close the panel, turn the network on, click Retry, and see the line go away and the reply in the thread; do it again and click Discard, and see no reply in the thread |
| MATRIX-261, 262 | Smoke on the running app: thread Follow and Unfollow on the dev account (steps in the MATRIX-261 resolution comment), and quick reactions that follow the room, its spaces, and its labels |
| MATRIX-240, 242, 244, 245, 246, 247, 248, 249, 252, 254, 257, 277, 280, 285 | Smoke on the running app: the iOS stories in Review (product name, sync line, icon badge, thread screen, Slack reply rule, all chats, Mac inbox state, reactions, edit and delete, display parity, matrix links, space and label picker, merged timeline, media send). The simulator is the only target until MATRIX-92 |
| MATRIX-258 | Answer the iOS decisions from the MATRIX-238 audit |
| MATRIX-160 | Decide: report the SwiftUI text-field line-height fault to Apple, and decide about the app |
| MATRIX-124, 66 | Run `spike/run-gate.sh` on the 120 Hz display (now also covers #99, #103, #112, and the merged timeline #115) |
| MATRIX-125, 99 | Daily-action keyboard checklist and a full day with Beeper closed. This closes the M2 epic |
| MATRIX-92 | Apple Developer enrollment, Team ID, keys. Then MATRIX-90, 91 |
| MATRIX-71 | Confirm Slack backfill depth and a send from Mactrix |
| MATRIX-23 | Pick a window for the failover rehearsal |
| MATRIX-25 | E-APP-04 MCP epic, not yet shaped |

### Ready for agents

| Issue | Work |
|---|---|
| MATRIX-269, 265, 268, 72 | In progress with agents (2026-11-30): SDK parser for matrix: URIs, thread panel read receipts, the iOS Snoozed note, the Google Chat bridge |
| MATRIX-73, 74 | GroupMe bridge, then the Beeper cutover. Both follow MATRIX-72 |
| MATRIX-177 | Broadcast an image to the chats of the filter |
| MATRIX-179 | Music links phase 2 |
| MATRIX-181 | Timeline gate quiet-machine baseline |
| MATRIX-231 | iOS reply rows re-measure when a quote loads |

- Blocked: MATRIX-260 (threads stay out of previews and unread counts) waits
  on the SDK. Patrick said no to upstream work.
- Waits on a device (MATRIX-92): MATRIX-239, 241, 243, 250, 251, 253, 255, 256.

### Watch list

- MATRIX-266: urgent crash, the main window grew to 14,774 pt wide. The fix
  is in Review.
- MATRIX-62: NSException during window layout (last seen 2026-09-15).
- MATRIX-76: NSHostingView use-after-free in row dealloc (last seen 2026-10-23).
- MATRIX-228: reentrant NSTableView delegate operation in the timeline.

### Known limits

- The member-list fallback reads the local store first, so "+N" can be low
  until the full member list loads.
- The pinned "+N" text can touch the third bubble. Tiny bubbles show
  initials that are hard to read. Both are polish items noted on MATRIX-129,
  not filed.
- The SwiftUI text-field fault in snapshot tests (MATRIX-120) is cured in
  the tests (MATRIX-158). MATRIX-160 covers the report to Apple.
- Animated custom emoji draw as a still image. A long emoticon alt text is
  cut to fit the square while the image loads.
- iOS: if a message comes while a finger holds the chat list at its end, the
  bar covers 24 pt of the last row until the next scroll (MATRIX-299).
- After a soft logout, "Sign In Again" has a password field only: a
  session from an OAuth sign-in cannot sign in again on its device, and
  must use Sign Out. Sign Out sends no logout (the token is rejected), so
  the old device stays in the account's device list. If a view or a model
  still holds the Swift `Client` of the old session, the sign-in again
  waits 2 s and then asks the user to quit and open Round again. This check
  does not see the Rust client: an SDK room or timeline that a Mac room
  window or an iPhone screen keeps can still hold it. Not run on a server:
  the sign-in again on the same device (MATRIX-324).
- Mac (MATRIX-310): only the Inbox filter loads pages for a favourite. With
  People, Groups, or Unanswered, a favourite after the first page of 100
  rooms shows after a scroll to the end of the list.
- Mac (MATRIX-310): the SDK keeps its page limit for every filter until
  the app quits or signs out. Restart Sync keeps it. After a scroll to the
  end of a long list, each filter holds up to that many rooms, each with its
  room info listener.

### Not started

- M3: local FTS5 index, in-room and global search, media browser.
- M4: share extension, App Intents. Custom emoji moved into scope on
  2026-11-13 (contract §11), and pack management stays deferred.
- Deferred flair (contract §11, 2026-11-09): bubble setting, single-hue
  theme, sounds, send animation, typing bubble, send-state styling.
- Epics MATRIX-36 (design system), 37 (broadcast composer), 38 (native
  integration and on-device models).
