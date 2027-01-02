# Reach — Privacy Policy

_Last updated: July 14, 2026_

Reach is a private messenger. This policy explains what we collect, what we
don't, and the permissions the app uses.

## What we DON'T collect
- **No phone number, no email, no name required.** Your identity is a
  cryptographic key generated on your device.
- **No message content.** Messages are end-to-end encrypted (NIP-44).
  Our server relays and temporarily stores only ciphertext it cannot read.
  Photos and voice notes are encrypted on your phone before they are uploaded.
- **No location tracking.** The app never reads GPS position. The location
  permission exists only because Android requires it for Bluetooth scanning;
  no location data is ever collected or transmitted.
- No ads, no trackers, no analytics SDKs, no sale of data.

## What the server stores
- Your public key and 8-digit short ID, and a display name **if you choose
  to set one**.
- Encrypted (unreadable) messages awaiting delivery — deleted after delivery
  or 7 days.
- A push-notification token (Firebase Cloud Messaging) so your phone rings.
  Notifications pass through Google's and Apple's push services. They name
  the sender or group, never what was written.
- If you upload a profile photo, it is stored with our media provider
  (Cloudinary or an S3-compatible storage service) and is visible to people
  you talk to.
- Photos and voice notes you send, encrypted, with our media provider
  (Cloudinary or an S3-compatible storage service). Only the people you sent
  them to have the key. They stay until you delete your account.
- Encrypted backups, which we cannot read. Your contacts and recent messages
  are backed up automatically, encrypted on your device with your own key. That
  key is backed up only if you choose to, encrypted with your password.

## Permissions the app requests
- **Bluetooth / Nearby devices** — finding people around you and offline
  messaging. Radio only; works with zero internet.
- **Location** — required by Android for Bluetooth scanning; never used
  for location.
- **Camera / Photos** — profile pictures and photo messages you choose to send.
- **Microphone** — voice and video calls.
- **Notifications** — incoming messages and calls.

## Calls
Voice/video calls are peer-to-peer (WebRTC) and encrypted. When a direct
connection isn't possible, encrypted call traffic is relayed through a TURN
server (Metered) that cannot decrypt it. To connect directly, your phone asks
a STUN server (Metered or Cloudflare) for its own internet address.

## Visibility
The "Visible to others" switch controls whether people can find you by
search or see you on their radar. Turn it off and only your existing
contacts can reach you.

## Data deletion
In the app: **Profile → Settings → Delete Account**. This permanently deletes
your ID, profile, photo, backups, undelivered messages, push token, and the
photos and voice notes you sent, from our server and our media provider, and
erases Reach from your phone. It happens immediately and cannot be undone.

What remains: messages other people already received stay on their phones.
Abuse reports about an account are kept for safety; reports you sent are kept
without your identity. Some older media, uploaded before this feature existed,
cannot be linked to an account and is not removed automatically.

Uninstalling the app removes data from your phone but does not delete your
account. If you can't open the app, email us to request deletion and include
your 8-digit ID.

## Contact
reach.support9533@gmail.com
