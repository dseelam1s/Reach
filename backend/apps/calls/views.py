"""What phones need to reach each other for a call."""
from django.conf import settings
from rest_framework.decorators import api_view, permission_classes
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response


@api_view(['GET'])
@permission_classes([IsAuthenticated])
def ice_servers(request):
    """The call relay (TURN) and its login, in the form WebRTC expects.

    Empty while the TURN_* settings aren't filled in. Kept on the server so the
    login can be changed without a new version of the app.
    """
    if not (settings.TURN_URLS and settings.TURN_USERNAME and settings.TURN_CREDENTIAL):
        return Response({'ice_servers': []})
    relays = [u for u in settings.TURN_URLS if u.startswith(('turn:', 'turns:'))]
    servers = [{'urls': u} for u in settings.TURN_URLS if u not in relays]
    servers += [{
        'urls': u,
        'username': settings.TURN_USERNAME,
        'credential': settings.TURN_CREDENTIAL,
    } for u in relays]
    response = Response({'ice_servers': servers})
    response['Cache-Control'] = 'no-store'
    return response
