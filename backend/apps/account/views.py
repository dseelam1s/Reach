import logging

from asgiref.sync import async_to_sync
from channels.layers import get_channel_layer
from django.db import transaction
from django.db.models import Q
from rest_framework import status
from rest_framework.decorators import api_view, permission_classes
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework_simplejwt.token_blacklist.models import OutstandingToken

from apps.common import delete_uploads
from bitchat.models import (
    BitChatIdentity, ConnectionRequest, Group, GroupMember, Message,
    PeerSetting, PendingCallOffer, PendingMessage, RestoreAttempt, UserReport,
    UserStatus,
)

logger = logging.getLogger(__name__)


@api_view(['DELETE'])
@permission_classes([IsAuthenticated])
def account_delete(request):
    """Permanently delete the caller's account and everything stored for it.

    Kept: abuse reports about them, and other people's own block/mute choices.
    """
    user = request.user
    me = user.username
    identity = BitChatIdentity.objects.filter(pubkey=me).first()

    # Files first: if that fails the account still exists and can be retried.
    # The picture URL is client-supplied, so never delete one someone else uses.
    picture = identity.profile_picture_url if identity else ''
    if picture and BitChatIdentity.objects.filter(
            profile_picture_url=picture).exclude(pubkey=me).exists():
        picture = ''
    try:
        delete_uploads(me, old_picture_url=picture)
    except Exception:
        logger.exception('Account deletion: could not delete uploads')
        return Response({'detail': 'Could not delete your files. Try again.'},
                        status=status.HTTP_503_SERVICE_UNAVAILABLE)

    with transaction.atomic():
        mine = Q(sender_pubkey=me) | Q(receiver_pubkey=me)
        Message.objects.filter(mine).delete()
        PendingMessage.objects.filter(mine).delete()
        PendingCallOffer.objects.filter(
            Q(caller_pubkey=me) | Q(receiver_pubkey=me)).delete()
        ConnectionRequest.objects.filter(
            Q(from_pubkey=me) | Q(to_pubkey=me)).delete()

        # Groups carry on for the others. Nobody inherits the admin role: in a
        # blind group that would reveal who the members are.
        GroupMember.objects.filter(pubkey=me).delete()
        Group.objects.filter(admin_pubkey=me).update(admin_pubkey='')
        Group.objects.filter(members__isnull=True).delete()

        UserStatus.objects.filter(pubkey=me).delete()
        PeerSetting.objects.filter(owner_pubkey=me).delete()
        UserReport.objects.filter(reporter_pubkey=me).update(reporter_pubkey='')
        if identity:
            RestoreAttempt.objects.filter(short_id=identity.short_id).delete()
        OutstandingToken.objects.filter(user=user).delete()
        user.delete()  # takes the identity, its backups and push tokens along

    # Hang up any open socket, or it could keep sending as a deleted user.
    async_to_sync(get_channel_layer().group_send)(
        f'user_{me}', {'type': 'account.deleted'})
    return Response({'ok': True})
