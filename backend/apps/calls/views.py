"""What phones need to reach each other for a call."""
from django.conf import settings
from django.utils import timezone
from rest_framework.decorators import api_view, permission_classes
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response

from .relay import current_login


@api_view(['GET'])
@permission_classes([IsAuthenticated])
def ice_servers(request):
    """Where a call finds its way, in the form WebRTC expects.

    Always the STUN servers, which are enough for a direct connection, and the
    relay (TURN) with a login that expires, if there is one.
    """
    servers = [{'urls': url} for url in settings.STUN_URLS]
    login = current_login()
    if login:
        servers += [{
            'urls': url,
            'username': login.username,
            'credential': login.credential,
        } for url in settings.TURN_URLS]
    response = Response({
        'ice_servers': servers,
        'expires_at': login and login.expires_at.isoformat(),
        # So that a phone with a wrong clock also knows.
        'expires_in': login and int((login.expires_at - timezone.now()).total_seconds()),
    })
    response['Cache-Control'] = 'no-store'
    return response
