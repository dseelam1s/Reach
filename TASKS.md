# Reach task queue

How this works: when Durgareddy says **"continue"**, do the next unchecked
task below, fully, then mark it `[x]` here, commit + push to
`fix/p0-completion`, and report short. One task at a time. Stop and ask
if a decision is needed.

## Rules for every task

- Branch: `fix/p0-completion` only. Merge to `main` only after real-phone
  test + Durgareddy's approval. No separate branches, no PRs.
- Reach is owned by Durgareddy's brother Venkateswara Reddy in India;
  Durgareddy only helps. Never create store/production accounts in
  Durgareddy's name. Never commit secrets (Firebase configs, keystore,
  passwords, tokens).
- Quality bar: WhatsApp-level user experience and working reliability.
  Honest states — never show "Sent"/"Online" when it is not true.
- Add/adjust tests for each fix. Run `flutter analyze` (0 errors) and
  `flutter test`; backend tests too when backend changes.
- Short report after each task: what changed, test counts, commit hash,
  anything found-not-fixed. No long reports.
- Backend (free, testing): https://reach-backend-1b66.onrender.com
  (Singapore, this branch, free DB expires Jan 31, 2027; Durgareddy's card
  is verification only — replace with brother's before any paid upgrade).
  Support email: reach.support9533@gmail.com.

## Done

- [x] Message queue bugs (unread re-sent to self, offline voice retry
  sending local file path, dead manual retry) + lost texts marked "Sent"
- [x] Reactions dropped over live connection; retried read receipts wrong
  message ID; messages to unresolved contact not moving over
- [x] Offline receipts not saved on server; offline reactions not retried
- [x] Block / report / mute
- [x] Account deletion (78 app + 17 backend tests passing at that point)
- [x] Delete-for-everyone offline retry
- [x] Backup password strength + unauthenticated backup blob fetch fix
- [x] Sync main's iOS pbxproj MultipeerService.swift target fix into
  this branch
- [x] Onboarding backup prompt (skippable step + reminder in chat list)
- [x] Permission-denial recovery (Bluetooth, location, notifications,
  microphone, camera, photos)
- [x] Mesh message notifications while the app is in the background
- [x] Honest Sent / Online / visibility states
- [x] App uses the new Render server (REST + wss signaling)
- [x] iOS push + call code prep; brother's steps are in
  `mobile/ios/PUSH_SETUP.md`
- [x] Group messages: waiting / sent / failed, confirmed by the server, kept
  across restarts
- [x] Group message notifications, and muting a group
- [x] Bluetooth messages: "Delivered" from an encrypted receipt, resent and
  sent through the server without one; faked senders are rejected
- [x] Bluetooth photos are encrypted, and fakes are rejected
- [x] Photos and voice notes are encrypted before upload, one-to-one and
  groups
- [x] Chat history backup works at any size, and a new phone can't replace it
  before it has been restored
- [x] S3-compatible storage for photos, voice notes and profile pictures
  (`S3_*` settings, see `backend/.env.example`); Cloudinary stays as fallback
- [x] iPhone test build closed at launch: placeholder Firebase settings are
  detected and push stays off; Reach name and icon on iPhone
- [x] Campfire photos are encrypted with the fire's key, along with who sent
  them and "burns with the fire"
- [x] A captured text can't be sent again under another id, or back to its
  sender; campfire texts can't be passed on under another name
- [x] A new phone can't replace the contacts backup before it has been
  restored; editing and removing contacts is backed up too
- [x] Found on a real Android phone: keyboard hid the newest messages, old
  messages jumped or couldn't be opened, a new name never reached the server,
  replies to voice notes showed their link, mixed 12/24 hour times, "BitChat"
  in the permanent notification, chats included in Google's phone backup
- [x] The server hands the call relay (TURN) login to signed-in phones; the one
  in the app's source is only used until the server has its own
- [x] Saved photos, recordings and contact pictures are found again after an
  iPhone app update moves the app's folder
- [x] An account key the phone can't read for a moment is no longer deleted:
  the app says so and lets the person try again
- [x] Calls survive a short connection drop: "Reconnecting…" for up to 30
  seconds, also after changing from Wi-Fi to mobile data, and the app says why
  a call ended
- [x] The call setup is sealed between the two phones, so the server can't
  listen in; the call screen now says "End-to-end encrypted"
- [x] Every build uses the same package versions (`mobile/pubspec.lock` is in
  git now)
- [x] New look: all 11 screens follow `design/wireframes.html`, in light and
  dark (differences and why: REPORT.md)
- [x] Clink: the tap finds the person, then both phones show the same six-digit
  code and each person confirms before the contact is saved (Durgareddy's
  decision)
- [x] Live server: photo, voice note and profile picture storage works, and
  deleting an account removes its files (tested live Jan 1, 2027)
- [x] A phone that is connected hears at once about a message or tick sent over
  the web route, as happens just after the other phone comes back online
- [x] Profile: the clock and battery are readable; Radar's subtitle fits
- [x] A dropped call gets a fair chance to come back: up to 45 seconds, each try
  has time to finish, and the phone that was away asks for a new one at once
- [x] Long Bluetooth messages are split into packets: between iPhone and Android
  every chat message was too long for one and never arrived
- [x] No call relay (TURN) login in the app any more: the server hands signed-in
  phones one that expires. Without it calls use STUN only. An answered call
  says "Connecting…" until the phones reach each other, and says so if not
- [x] Nearby phones show the person's name, not only the number, also without
  internet; a failed nearby connection is no longer an unhandled error
- [x] New chat also finds people who aren't a contact yet, by name or ID

## Next, in order

- [ ] **Waiting for a real call** — call relay (TURN): the live server hands out
  a temporary login and the relay accepts it (checked Jan 2). Still to do: a call
  between Wi-Fi and mobile data, and switching the old login off at the provider
- [ ] **Waiting for a phone test** — Bluetooth between iPhone and Android, side by
  side, both with Reach open: found on Radar, messages both ways, campfire
- [ ] **Waiting for a Mac or a test build** — iPhone: move AppDelegate to
  Apple's scene lifecycle; apps built with Xcode 27 may not launch without it.
  It changes how the app starts, so it can't be done blind. Plan: create and
  run one `FlutterEngine` in AppDelegate, register the plugins on it, and let a
  SceneDelegate show it; a call push that wakes the app in the background must
  still reach the call plugin. Until then the test build stays on Xcode 26
- [ ] **Waiting for phones** — send a photo and a voice note between two phones
  (the live server side is tested)
- [ ] A message carried to the server by someone else's phone should also reach a
  connected receiver at once (`apps/relay`); now it waits for a reconnect
- [ ] Real-phone test fixes: whatever the two-iPhone mesh test finds
  (Durgareddy will paste results)
