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

## Next, in order

- [ ] **Waiting for account owner** — live server: photos, voice notes and
  profile pictures fail, and accounts can't be deleted (checked Jan 1, 2027).
  Backblaze answers "Malformed Access Key Id": `S3_ACCESS_KEY` on Render is 12
  characters long, which is the account's own key ID, and that one doesn't work
  for S3. In Backblaze create an **application key** for the bucket (read and
  write), then on Render set `S3_ACCESS_KEY` to its keyID (25 characters) and
  `S3_SECRET_KEY` to its applicationKey. Then send a photo and a voice note
  between two phones, and delete a test account
- [ ] **Waiting for account owner** — call relay (TURN): create a new login at
  the relay provider, set `TURN_URLS`, `TURN_USERNAME` and `TURN_CREDENTIAL` on
  Render (see `backend/.env.example`), then delete `builtInIceServers` from
  `call_service.dart` and switch the old login off at the provider
- [ ] **Waiting for a Mac or a test build** — iPhone: move AppDelegate to
  Apple's scene lifecycle; apps built with Xcode 27 may not launch without it.
  It changes how the app starts, so it can't be done blind. Plan: create and
  run one `FlutterEngine` in AppDelegate, register the plugins on it, and let a
  SceneDelegate show it; a call push that wakes the app in the background must
  still reach the call plugin. Until then the test build stays on Xcode 26
- [ ] **New look: match `design/wireframes.html`** (open it in a browser; 11
  screens). Layout, colours and states only: all logic stays. Where a
  wireframe shows something the app can't honestly do, keep the honest
  version: "In range / Seen earlier" instead of metres on Radar, no group
  call button, no campfire countdown (it burns when everyone leaves), number
  ID instead of @username, "online" and "Good quality" only if really known.
  Each step: tests, analyze, push, then compare with phone screenshots.
  - [x] Colours, blue top bars, and the Chats / Radar / Campfire / Profile tabs
  - [x] Chats list
  - [x] One-to-one chat, online and offline (banner, waiting bubbles)
  - [x] Group chat ("Delivered to 4 of 6" only if the server really counts it)
  - [x] Radar
  - [x] Clink (the matching code needs new logic: ask first)
  - [x] Campfire room
  - [x] Calls: incoming, voice and video
  - [ ] Profile and settings, blocked people
  - [ ] Onboarding
- [ ] Calls: the call setup passes through the server unsealed, so the server
  could in theory listen in. Seal it with the other person's key, as messages
  are; only then may the call screen say "End-to-end encrypted".
- [ ] Builds can change by themselves: `mobile/pubspec.lock` is not in git, so
  each build may pick newer packages, and the iOS build cache can't tell when
  something changed.
- [ ] **Waiting for Durgareddy's decision** — Clink: the wireframe shows a
  six-digit code to compare on both phones before connecting. Today the tap
  itself connects, with 5 seconds to undo. Add the code (safer, one more
  step) or keep the tap (faster)?
- [ ] Real-phone test fixes: whatever the two-iPhone mesh test finds
  (Durgareddy will paste results)
