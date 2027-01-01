# iPhone notifications and calls: setup

For Venkateswara Reddy, once the paid Apple developer account exists. The code
is ready; these steps switch it on. Until then iPhone calls ring only while
Reach is open.

**Never commit the `.p8` key or `GoogleService-Info.plist`.**

1. **App ID** (developer.apple.com → Identifiers): register
   `com.reachapp.reach` and tick *Push Notifications*.
2. **Key** (→ Keys → +): tick *Apple Push Notifications service (APNs)*,
   environment *Sandbox & Production*. Download the `.p8` file (possible only
   once) and note the **Key ID** and **Team ID**.
3. **Firebase** (Project settings → Cloud Messaging → Apple app): upload the
   same `.p8` with both IDs. This is for message notifications.
4. **Render** (Environment): set `APNS_KEY` (the whole contents of the `.p8`
   file), `APNS_KEY_ID` and `APNS_TEAM_ID`. This is for calls.
5. **Project**: copy `Flutter/Push.xcconfig.example` to
   `Flutter/Push.xcconfig`, then choose your team in Xcode → Runner →
   Signing & Capabilities.
6. Build to a real iPhone (pushes don't reach every simulator) and check:
   - a message arrives while Reach is closed;
   - a call rings on the lock screen while Reach is closed, and has sound
     both ways after answering there;
   - declining stops the ringing on the caller's phone;
   - if the caller hangs up first, the iPhone stops ringing.
