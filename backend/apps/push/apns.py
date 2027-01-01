"""
Incoming-call pushes to iPhones, straight to Apple (VoIP pushes can't go
through Firebase). They wake the app, which shows the system's call screen.

Off until these are set in Render's environment (see mobile/ios/PUSH_SETUP.md):
  APNS_KEY        contents of the AuthKey_XXXX.p8 file
  APNS_KEY_ID     the key's 10-character ID
  APNS_TEAM_ID    the Apple developer team ID
"""
import logging
import time

import jwt
from decouple import config

logger = logging.getLogger(__name__)

# App Store and TestFlight builds use the first, builds from Xcode the second.
_HOSTS = ('https://api.push.apple.com', 'https://api.sandbox.push.apple.com')

_token = None  # (jwt, created at, key id)


class UnknownDevice(Exception):
    """Apple doesn't know this token (any more)."""


def _auth_token():
    """Apple wants the same token reused for 20 to 60 minutes."""
    global _token
    key = config('APNS_KEY', default='').replace('\\n', '\n')
    key_id = config('APNS_KEY_ID', default='')
    team_id = config('APNS_TEAM_ID', default='')
    if not (key and key_id and team_id):
        return None
    now = int(time.time())
    if _token is None or now - _token[1] > 45 * 60 or _token[2] != key_id:
        _token = (jwt.encode({'iss': team_id, 'iat': now}, key,
                             algorithm='ES256', headers={'kid': key_id}),
                  now, key_id)
    return _token[0]


def _client():
    import httpx
    return httpx.Client(http2=True, timeout=10)


def send_call_push(device_token, *, call_id, caller_name, sender_pubkey, is_video):
    """True if Apple accepted it. Raises UnknownDevice for a dead token."""
    try:
        auth = _auth_token()
        if not auth:
            return False
        topic = config('APNS_BUNDLE_ID', default='com.reachapp.reach')
        headers = {
            'authorization': f'bearer {auth}',
            'apns-topic': f'{topic}.voip',
            'apns-push-type': 'voip',
            'apns-priority': '10',
            # Ringing for a call that is already over helps nobody.
            'apns-expiration': str(int(time.time()) + 30),
        }
        payload = {
            'aps': {},
            'callId': call_id,
            'callerName': caller_name,
            'senderPubkey': sender_pubkey,
            'isVideo': is_video,
        }
        with _client() as client:
            for host in _HOSTS:
                res = client.post(f'{host}/3/device/{device_token}',
                                  json=payload, headers=headers)
                if res.status_code == 200:
                    return True
                reason = res.json().get('reason', '') if res.content else ''
                # A token works on one of the two servers only.
                if reason != 'BadDeviceToken':
                    break
    except Exception:
        logger.exception('Call push failed')
        return False
    if reason in ('BadDeviceToken', 'Unregistered', 'ExpiredToken'):
        raise UnknownDevice(reason)
    logger.error('Call push refused: %s %s', res.status_code, reason)
    return False
