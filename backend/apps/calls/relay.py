"""A temporary login for the call relay (TURN), from Metered.

https://www.metered.ca/docs/turn-rest-api/post-create-credential/
"""
import logging
import re
import threading
import time
from datetime import timedelta

import httpx
from django.conf import settings
from django.utils import timezone

from bitchat.models import CallRelayLogin

logger = logging.getLogger(__name__)

# A plan allows only so many logins at a time, and a new one needs up to two
# minutes to work. So all phones share one, and the next is made long before
# it expires: a login that expires cuts off the calls using it.
LIFETIME = timedelta(hours=24)
RENEW_BEFORE = timedelta(hours=12)
SETTLES_IN = timedelta(minutes=2)
STILL_USEFUL = timedelta(hours=1)
RETRY_AFTER = 60  # seconds; calls shouldn't each wait for a relay that is down

_lock = threading.Lock()
_failed_at = None


def current_login():
    """The login to hand out, or None: calls then connect directly or not."""
    now = timezone.now()
    with _lock:
        logins = _usable(now)
        if not logins or logins[0].expires_at - now < RENEW_BEFORE:
            if _renew(now):
                logins = _usable(now)
    settled = [l for l in logins if now - l.created_at >= SETTLES_IN]
    return (settled or logins or [None])[0]


def _usable(now):
    return list(CallRelayLogin.objects
                .filter(expires_at__gt=now + STILL_USEFUL).order_by('-expires_at'))


def _renew(now):
    global _failed_at
    domain, key = _domain(), settings.TURN_API_KEY
    if not (domain and key):
        return False
    if _failed_at is not None and time.monotonic() - _failed_at < RETRY_AFTER:
        return False
    try:
        # Never log the address or the exception's text: the key is in there.
        response = httpx.post(
            f'https://{domain}/api/v1/turn/credential',
            params={'secretKey': key},
            json={'expiryInSeconds': int(LIFETIME.total_seconds()), 'label': 'reach'},
            timeout=3)
        if response.status_code != 200:
            logger.warning(
                'Call relay: Metered answered %s. TURN_API_KEY must be the '
                'Secret key of the account TURN_DOMAIN belongs to.',
                response.status_code)
            _failed_at = time.monotonic()
            return False
        made = response.json()
        username, password = made['username'], made['password']
        # Without this it might be a login that never expires.
        seconds = int(made['expiryInSeconds'])
        if not (username and password and 0 < seconds <= LIFETIME.total_seconds()):
            raise ValueError
    except (httpx.HTTPError, ValueError, KeyError, TypeError) as e:
        logger.warning('Call relay: no login from Metered (%s)', type(e).__name__)
        _failed_at = time.monotonic()
        return False
    _failed_at = None
    CallRelayLogin.objects.filter(expires_at__lte=now).delete()
    CallRelayLogin.objects.create(
        username=username, credential=password,
        expires_at=now + timedelta(seconds=seconds))
    return True


def _domain():
    """"reach", "reach.metered.live" and "https://reach.metered.live/" all work."""
    name = re.sub(r'^https?://', '', settings.TURN_DOMAIN).strip('/').lower()
    if name and '.' not in name:
        name += '.metered.live'
    return name if re.fullmatch(r'[a-z0-9-]+(\.[a-z0-9-]+)+', name) else ''
