"""
Firebase Admin SDK utilities for push notifications.

Setup required:
1. Go to Firebase Console → Project Settings → Service Accounts
2. Click "Generate new private key" → download JSON
3. Set FIREBASE_CREDENTIALS_PATH=/path/to/key.json in your .env

If not configured, push notifications are silently disabled.
"""
import logging
import os

import firebase_admin
from firebase_admin import credentials, messaging
from decouple import config

logger = logging.getLogger(__name__)

_initialized = False


def _init():
    global _initialized
    if _initialized or firebase_admin._apps:
        _initialized = True
        return
    cred_path = config('FIREBASE_CREDENTIALS_PATH', default='')
    if not cred_path or not os.path.exists(cred_path):
        return
    try:
        cred = credentials.Certificate(cred_path)
        firebase_admin.initialize_app(cred)
        _initialized = True
    except Exception:
        pass


def _ios_headers(chat_id: str) -> dict | None:
    """Gives the notification the id the app uses for this chat (see _id in
    message_notifier.dart), so the two replace each other."""
    try:
        return {'apns-collapse-id': str(int(chat_id.removeprefix('g_')[:7], 16))}
    except ValueError:
        return None


def send_push(token: str, title: str, body: str, data: dict = None,
              data_only: bool = False) -> bool:
    """Send an FCM push notification. Returns True on success."""
    return send_pushes([dict(token=token, title=title, body=body, data=data,
                             data_only=data_only)]) == 1


def send_pushes(pushes: list[dict]) -> int:
    """Send several at once (arguments as for _message). Returns how many
    Firebase accepted."""
    _init()
    if not firebase_admin._apps:
        return 0
    accepted = 0
    # Firebase's library opens one connection per message in a batch.
    for i in range(0, len(pushes), 20):
        try:
            batch = [_message(**p) for p in pushes[i:i + 20]]
            accepted += messaging.send_each(batch).success_count
        except Exception:
            logger.exception('Push failed')
    return accepted


def _message(token: str, title: str, body: str, data: dict = None,
             data_only: bool = False) -> messaging.Message:
    """
    data: optional key/value strings included as FCM data payload.
          Flutter reads this via message.data to navigate to the right screen.
    data_only: omit the notification block so Android does NOT auto-display a
          banner — instead the app's background handler runs and can draw its
          own UI (used for incoming calls → full-screen ringing screen).
    """
    # FCM data values must be strings
    str_data = {k: str(v) for k, v in (data or {}).items()}
    # One notification per chat. The app uses the same tag for messages
    # that arrive over Bluetooth, so the same message isn't listed twice.
    chat_id = str_data.get('groupId') or str_data.get('senderPubkey')
    chat = None
    if chat_id and not data_only:
        chat = messaging.AndroidNotification(tag=f'chat_{chat_id}')
    return messaging.Message(
        notification=None if data_only else messaging.Notification(title=title, body=body),
        data=str_data if str_data else None,
        android=messaging.AndroidConfig(priority='high', notification=chat),
        apns=messaging.APNSConfig(
            headers=_ios_headers(chat_id) if chat else None,
            payload=messaging.APNSPayload(
                aps=messaging.Aps(
                    sound='default',
                    # iPhones ignore data-only calls, so show a banner.
                    alert=messaging.ApsAlert(title=title, body=body)
                    if data_only else None,
                )
            )
        ),
        token=token,
    )
