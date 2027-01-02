# Reach work report

Newest task last. Branch `fix/p0-completion`. Nothing here has been tried on a
real phone unless it says so.

## Live file storage: checked, not working yet

- Tried the test server with a throwaway account: both uploads failed (500) and
  deleting the account failed (503).
- Cause: Backblaze answers "Malformed Access Key Id". `S3_ACCESS_KEY` on Render
  holds the account's own 12-character ID. Backblaze only accepts an
  **application key** for this.
- Fix (needs the Backblaze and Render logins): create an application key for the
  bucket, put its keyID (25 characters) in `S3_ACCESS_KEY` and its
  applicationKey in `S3_SECRET_KEY`.
- Left behind: one account called "storage test" on the test server, because
  deleting it failed and its key wasn't kept. It holds no data.

## Call relay login comes from the server

- Signed-in phones get the relay (TURN) addresses and login from
  `calls/ice/`, refreshed at most once an hour. Changing the login no longer
  needs a new app.
- The old login stays in the app until the server has its own. Removing it now
  would break calls between different networks. It is public in the code, so a
  new one still has to be made: see `TASKS.md`.
- Tests: 195 app, 59 backend, all pass; analyze 0 errors.

## Photos survive an iPhone app update

- An update moves the app's folder, so unsent photos, recordings, Bluetooth
  photos, embers and contact pictures saved with a full path went missing. Only
  the name is saved now. Files saved the old way are found too.
- Tests: `app_files_test.dart` moves the folder and opens everything again.

## The account key is never thrown away by a read error

- Android can fail to read the protected storage once. The library then deleted
  the key, and with it an account without a backup. Now nothing is deleted:
  "Can't open your account right now", with "Try again". It also retries by
  itself when the app is opened again.
- Restoring a backup or making a new account is still possible from there, after
  a warning.
- Tests: 203 app tests pass, together with the change above; analyze 0 errors.

## iPhone start-up (scene lifecycle): waiting, with a safety net

- Apple wants a new start-up structure from Xcode 27 on. It can't be compiled or
  tried from this computer, and a mistake would mean the app doesn't open or
  calls don't ring. So the start-up code is unchanged.
- The test build now picks Xcode 26 when the build machine has moved on, and
  warns if there is none. This step hasn't been run yet: it runs with the next
  "iOS unsigned IPA" build. The plan for the real change is in `TASKS.md`.

## New look: how it is checked

- Every screen is drawn to a picture with pretend people and compared with
  `design/wireframes.html`, in light and dark. That shows layout and colours,
  not how it feels on a phone.
- Test and analyze numbers are for the whole app at that commit.

## New look 1: Chats list

- Title "Reach", search box, people and groups in one list, ticks and a waiting
  clock in front of my own last message, green unread numbers, blue "Bluetooth"
  label for people in range, round button for a new chat.
- Blue ticks mean read. They need a real receipt, and there is a new switch for
  them: Settings, "Read receipts". Off works both ways, like WhatsApp.
- Search also offers "Find … on Reach" for people you don't have yet.
- Moved into the menu: new group, calls, my status. The status row shows once
  you or a contact has a status. The "in range now" row is gone: that is Radar.
- Not shown: a green "online" dot. Reach doesn't know who is online.

## New look 2: one-to-one chat, online and offline

- Dotted ground, light-blue and white bubbles, time and ticks on every message,
  day labels, "End-to-end encrypted", replies that name who they answer, counted
  reactions, one round button that records or sends.
- Offline: amber banner saying what happens, dashed bubbles "Waiting to send",
  "Queued messages send automatically", "via Bluetooth" on messages that really
  went that way. A voice note says "Waiting for internet": it can't go by
  Bluetooth.
- The phone and camera buttons now start the call directly; before, both opened
  the same menu.
- Fixed on the way: "Copy" on a photo copied its secret link and key.
- Not shown: "online" in the title. Reach doesn't know it. No call button while
  offline, because calls need internet.

## New look 3: group chat

- Same bubbles, names in each person's own colour, day labels, one tick once the
  server has it.
- Not shown: "Delivered to 4 of 6", "4 online" and a call button. The server
  counts neither, and there are no group calls. Replies in groups don't exist
  yet either.

## New look 4: Radar

- Dark-blue radar with rings and a turning sweep, me in the middle, a card per
  person with "Say hi" or "Open" (already chatting), and a green "● Visible"
  button in the top bar that hides or shows me.
- Two rings, "In range" and "Seen earlier", instead of metres: Bluetooth can't
  measure distance honestly.
- The fire button is gone from the top bar (Campfire has its own tab). Fires
  nearby still show on the radar.

## New look 5: Clink and the campfire

- Clink: two leaning phones with a star, "Clink to connect", a card with the
  person's name when exactly one is near (with more, only the tap can tell),
  "Not now". The code to compare isn't there: it needs new logic and a
  decision, see TASKS.md.
- Campfire: brown top bar with the number of people, a banner saying who can
  read it, chat bubbles with coloured names and times, brown send button.
  Not shown: a countdown (a fire has no end time, it burns when everyone
  leaves) and ticks (nobody confirms a message at a fire).
- The old coral colour is gone from the whole app. Nearby is blue, fires are
  brown and amber.

## New look 6: calls

- Incoming, voice and video calls on dark blue: person in the middle, time and
  "Internet" below, big round buttons. Switched-on buttons are white.
- A video call shows who it is until their picture arrives, instead of a black
  screen.
- Fixed: after an hour the call time started again at 00:00, and a camera
  switched off in one call was still marked as off in the next.
- Not shown: "Good quality" (not measured) and a Video button in voice calls
  (video can't be added to a running call yet).
- The label says "Encrypted call", not "End-to-end encrypted": see the open
  task about the call setup.

## Calls survive a short connection drop

- Before: the smallest drop ended the call at once, without a word.
- Now both phones show "Reconnecting…" for up to 30 seconds. Short drops heal by
  themselves; after a change of network the caller's phone sends its new
  addresses and the call goes on. If it doesn't come back, the app says "Call
  ended: the connection was lost". Also new: "No answer", "Call declined",
  "… is on another call".
- Fixed on the way: calling someone within half a second of hanging up was cut
  off by the previous call.
- Tested with two pretend phones in one test (drop, change of network, gone for
  good, hanging up meanwhile). Whether the sound really comes back needs two
  real phones. Both need the new build.

## Calls are end-to-end encrypted against the server too

- The sound was always encrypted, but the setup of a call went through the
  server readable. A dishonest server could have placed itself in between. The
  setup is now sealed for the other person like a message, and anything changed,
  unsealed or from someone else is ignored. The server still sees who calls
  whom, and when.
- So the call screen may now say "End-to-end encrypted", as in the wireframe.
- Both phones need the new build: a call between an old and a new build rings
  out without connecting.

## Same packages in every build

- The list of exact package versions is now in git, so the test build, the
  iPhone build and the store build can't differ by accident.

## New look 7: profile, settings, blocked people

- Profile: my picture, name and number, then one row per setting with how it is
  set now: Visible on Radar, Notifications (and a way to turn them on), Muted
  chats, Key backup with "✓ Done", Blocked people, Embers, More settings, and
  "Delete account" in red.
- New: a list of muted chats. Before, a muted chat could only be found by
  opening it.
- Blocked people: says what blocking does, Unblock asks first, "+ Block someone"
  picks from contacts.
- Different from the wireframe on purpose: a number instead of "@aarav" (Reach
  has no usernames); no "Blocked 12 Dec" (the date isn't stored); and not
  "can't see you on Radar", because a blocked person's phone still picks up
  mine by Bluetooth. It says "you don't see them on Radar", which is true.

## New look 8: onboarding

- One blue screen instead of five steps: "Message anyone. Even offline.", a name,
  "Create my account" or "I have a backup". Then the backup step as before.
- Fixed on the way: with a phone in dark mode, the old pages showed light text
  on a light page; the phone's back button on "Restore" closed the app; and if
  the phone couldn't save the account, the button kept spinning forever.
- No username field: Reach has none, people find each other by number.
- The app shows the same blue screen while it starts.

## Summary, January 1, 2027

**Everything in TASKS.md that can be done without a phone, a login or a decision
is done.** Checks: 250 app tests and 60 server tests pass, `flutter analyze`
shows 0 errors. None of this has been tried on a real phone.

Done in this run:
- Photos are found again after an iPhone update, and a key that can't be read
  for a moment no longer looks like "no account".
- All 11 wireframe screens, in light and dark. Each section above lists what
  was left out because the app can't honestly show it.
- Calls: reconnect after a dropped connection, say why they ended, and their
  setup is sealed so the server can't listen in.
- Every build uses the same package versions.

Waiting for someone:
1. **Account owner, most urgent: photos, voice notes, profile pictures and
   deleting an account don't work on the live server.** Checked again at the
   end of this run: Backblaze still answers "Malformed Access Key Id". On Render,
   `S3_ACCESS_KEY` holds the 12-character account ID. It needs the keyID (25
   characters) of an application key, and `S3_SECRET_KEY` its applicationKey.
2. **Account owner:** a new call relay (TURN) login, set on Render.
3. **Durgareddy:** test on two real phones, both with the new build. Calls
   between an old and a new build don't connect.
4. **Durgareddy, decision:** Clink with a code to compare, or only the tap?
5. **Mac or test build:** the iPhone start-up change for Xcode 27.

Not merged to `main`: that waits for the phone test and approval.

## Clink: tap, then compare a code

- Decided by Durgareddy: keep the tap and add the code. This settles point 4 of
  the summary above.
- The tap finds the person as before. Both phones then show the same six digits,
  and each phone saves the other once its owner taps "Codes match — connect".
  Before, the tap saved the contact at once. The 5-second undo is gone: nothing
  is saved until you confirm.
- Someone nearby posing as the other person can't make both phones show the same
  code, except by a one-in-a-million guess.
- Tested with pretend phones, including lost messages and someone in between.
  The real tap needs two phones, both with the new build: an old and a new build
  don't find each other in Clink.

## Live file storage, second check (Jan 1, 2027)

- After the key was changed on Render: both uploads still fail (500) and deleting
  the account still fails (503).
- Progress: Backblaze accepts the key ID now (25 characters). It answers
  "SignatureDoesNotMatch", so `S3_SECRET_KEY` doesn't belong to that key ID. The
  signing is done by Amazon's own library, with the right region.
- Left behind: a second empty "storage test" account on the test server.

## Live file storage, third check (Jan 1, 2027)

- With another new key (its ID ends in 000003) everything fails as before:
  Backblaze answers "SignatureDoesNotMatch", so the secret key isn't right.
- The server now ignores spaces, line breaks and quotes around the pasted storage
  settings, and logs how long both keys are (never the keys). If one of those was
  the cause, this fixes it; if not, the log shows whether a key was cut off.
- Left behind: a third empty "storage test" account on the test server.

## Android test build without the Firebase file

- A debug build no longer needs the private `google-services.json`; push is off
  in it. A release build without the file still fails on purpose.
- Built on this laptop: `mobile/build/app/outputs/flutter-apk/app-debug.apk`
  (64-bit phones). Not installed on a phone yet.

## Live file storage works (Jan 1, 2027)

- With the newest key (its ID ends in 000004) and `6957b69` deployed, tested live
  with a throwaway account: message file and profile picture upload, both download
  again unchanged, the account deletes, and both files are gone afterwards.
  This settles point 1 of the summary above.
- Tested against the server only, not yet from the app on a phone.
- Three empty "storage test" accounts from the failed checks are still there.

## First test on a real phone (Jan 1, 2027)

Realme (Android 12) against a second Android phone simulated on the laptop, both
with the new app, over the live server. Still going on.

- Works: updating over the old version keeps account and chats, all main screens,
  new account, key backup, finding someone by ID, messages and read ticks both
  ways, waiting messages while offline.
- **Found and fixed: a message written offline stayed away from the other phone.**
  Just after coming back online, Reach sends over the web route, and the server
  stored it without telling the connected receiver. It said "Sent" but showed up
  only after the other phone reconnected or Reach was restarted. Ticks had the
  same gap. Needs the server to be deployed.
- Fixed: unreadable clock and battery on Profile; cut-off subtitle on Radar.
- Works: photo (about 6 seconds), voice note recorded, sent and played, voice
  call connects, and the web-route message did arrive after a restart.
- **Found and fixed: a call didn't survive 23 seconds without internet.** One phone
  had it back just as the other gave up. The caller started a new try every 5
  seconds, which cancels the one before, so a slower phone could never answer in
  time. Now each try gets 10 seconds, the phone that was away asks for a new one
  as soon as it is back, and the limit is 45 seconds instead of 30. Repeated on the
  Realme: after 25 seconds without internet the same call came back.
- Works: restoring an account on a new phone with ID and password.
- Fixed: typing the ID of someone new in "New chat" led nowhere; it now offers to
  find them on Reach, as the Chats search does.

## Firebase Test Lab, first run (Jan 1, 2027)

Free plan, project `reach-7caf9`, robot test of about 5 minutes on two real phones:
realme C53 (Android 15) and Galaxy A16 5G (Android 16). **Both passed, no crash.**

- The two phones were near each other, so the robots also tested, on real hardware:
  each other on Radar, a message "via Bluetooth", a campfire seen by the other
  phone, voice notes, reactions, and calls that connected.
- Found and fixed: a nearby person showed as a number. Android uses two nearby
  methods and only one told the name; now both do.
- Found and fixed: an unhandled error when a nearby connection fails.
- The live server now has two test accounts called "Robo Test".
- Google shuts Test Lab down on September 30, 2027.

## Call relay (TURN): temporary logins (Jan 2, 2027)

**Code done. Not confirmed with a real call.**

- The login that was written in the app's source is gone; a test keeps it out.
- The server makes a login at Metered that expires after 24 hours and gives it to
  signed-in phones only (`calls/ice/`). All phones share it and it is replaced
  after 12 hours, because a plan allows few logins and a new one needs up to two
  minutes to work. The account key never leaves the server or reaches a log.
- Metered down: phones get STUN servers only (Metered and Cloudflare), so calls
  that can connect directly still do.
- The app asks before each call, waits at most 4 seconds, and keeps the login
  until it expires.
- An answered call shows "Connecting…" until the phones reach each other. After
  45 seconds it ends with "Couldn't connect the call".
- Still needed: `TURN_DOMAIN` on Render, `TURN_API_KEY` must be the Secret key,
  a deploy, and a real call between two different networks. The old login stays
  in the git history and in older builds: switch it off at the provider.

## Lab phones, every pair (Jan 2, 2027)

iPhone 16 Pro (iOS 18.3), iPhone SE 3 (iOS 18.4) and Galaxy A16 5G (Android 16) ran
`tool/lab_main.dart` at the same time. First run of Reach on real iPhones.

| Both directions | 16 Pro–SE 3 | 16 Pro–A16 | SE 3–A16 |
|---|---|---|---|
| Text, photo, voice note (internet) | pass | pass | pass |
| Call rings and sound arrives | pass | pass | pass |
| Bluetooth discovery, messages, campfire | not seen | not seen | not seen |

- No crash of Reach on any of them.
- Bluetooth was on and allowed, and the phones advertised and searched, but the
  iPhone SE received no signal at all. We can't see where the lab keeps its phones,
  so this doesn't show whether iPhone and Android find each other. That needs
  phones in one room.
- The calls ran before the relay change (`c48e065`) and don't confirm it.
- Limit: 5 real phones a day, iPhone and Android together.
- Also needed for push: a service account key for `reach-7caf9` on Render.

## Bluetooth between iPhone and Android (Jan 2, 2027)

- Found by reading the code after the lab run: an iPhone and an Android phone only
  share the plain Bluetooth link (two Androids also have Nearby Connections, two
  iPhones also have Multipeer). One packet there holds about 180 to 510 bytes, a
  chat message is about 700, and nothing split it. Messages could not arrive.
- Fixed: messages are split and joined again, and packets wait their turn instead
  of being dropped when the phone is busy. An iPhone announces itself only once
  its service is ready.
- Both sides look for the same signal, so the code doesn't explain why the lab
  phones didn't find each other. Only a test side by side can show that.
- Known limit: Android can't find an iPhone whose Reach is in the background.
- Call relay, checked on the live server: a login for signed-in users only, and
  all four relay addresses accept it. Not yet confirmed with a real call.
