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
- Tests: 202 app tests pass (53 queue, 149 other) together with the change above;
  analyze 0 errors.
