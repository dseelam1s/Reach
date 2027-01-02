import logging

from django.utils import timezone
from rest_framework import status
from rest_framework.decorators import api_view, permission_classes
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response

from bitchat.models import BitChatIdentity, Message
from apps.common import tell, upload_file
from apps.push.firebase_utils import send_push  # used in message_send
from apps.safety.rules import is_blocked, wants_push
from .serializers import ReceiptSerializer, SendMessageSerializer

logger = logging.getLogger(__name__)


# ── Send ──────────────────────────────────────────────────────────────────────

@api_view(['POST'])
@permission_classes([IsAuthenticated])
def message_send(request):
    """Send a message via server. Idempotent on message_id."""
    serializer = SendMessageSerializer(data=request.data)
    if not serializer.is_valid():
        return Response(serializer.errors, status=status.HTTP_400_BAD_REQUEST)

    data       = serializer.validated_data
    sender_pub = request.user.username

    if is_blocked(data['receiver_pubkey'], sender_pub):
        # Looks like a normal send; it just never gets delivered.
        return Response({'ok': True, 'status': Message.STATUS_SENT},
                        status=status.HTTP_201_CREATED)

    msg, created = Message.objects.get_or_create(
        message_id=data['message_id'],
        defaults={
            'sender_pubkey':     sender_pub,
            'receiver_pubkey':   data['receiver_pubkey'],
            'encrypted_content': data['encrypted_content'],
            'message_type':      data.get('message_type', 'dm'),
            'timestamp':         data['timestamp'],
            'sender_name':       data.get('sender_name', ''),
            'duration':          data.get('duration', 0),
            'status':            Message.STATUS_SENT,
        },
    )

    # Their phone may be connected right now; it only fetches after a reconnect.
    # Sent again for a repeat too, until they have it. Phones drop duplicates.
    if msg.sender_pubkey == sender_pub and msg.status == Message.STATUS_SENT:
        tell(msg.receiver_pubkey, {
            'type':             'dm',
            'senderPubkey':     sender_pub,
            'messageId':        msg.message_id,
            'encryptedContent': msg.encrypted_content,
            'timestamp':        msg.timestamp,
            'senderName':       msg.sender_name,
            'messageType':      msg.message_type,
            'duration':         msg.duration,
        })

    if created and wants_push(data['receiver_pubkey'], sender_pub, msg.message_type):
        try:
            identity    = BitChatIdentity.objects.get(pubkey=data['receiver_pubkey'])
            sender_name = data.get('sender_name') or 'Someone'
            if identity.push_token_fcm:
                send_push(
                    token=identity.push_token_fcm,
                    title='New Message',
                    body=f'{sender_name} sent you a message',
                    data={'type': 'message', 'senderPubkey': sender_pub},
                )
        except BitChatIdentity.DoesNotExist:
            pass

    return Response(
        {'ok': True, 'status': msg.status},
        status=status.HTTP_201_CREATED if created else status.HTTP_200_OK,
    )


# ── Fetch ─────────────────────────────────────────────────────────────────────

@api_view(['GET'])
@permission_classes([IsAuthenticated])
def message_fetch(request):
    """Fetch undelivered messages for the authenticated user."""
    pubkey = request.user.username

    cutoff = timezone.now() - timezone.timedelta(days=30)
    Message.objects.filter(created_at__lt=cutoff).delete()

    msgs = Message.objects.filter(
        receiver_pubkey=pubkey,
        status=Message.STATUS_SENT,
    ).order_by('timestamp')

    result = [
        {
            'message_id':        m.message_id,
            'sender_pubkey':     m.sender_pubkey,
            'receiver_pubkey':   m.receiver_pubkey,
            'encrypted_content': m.encrypted_content,
            'message_type':      m.message_type,
            'timestamp':         m.timestamp,
            'sender_name':       m.sender_name,
            'duration':          m.duration,
            'status':            m.status,
        }
        for m in msgs
    ]

    # Deliberately NOT marked delivered here. Marking on fetch loses messages
    # when the client crashes between fetch and DB insert — rows are marked
    # delivered only when the client acks via messages/receipt/ after a
    # successful local insert. Un-acked rows are simply re-sent next fetch
    # (client dedupes by message_id).
    return Response({'messages': result})


# ── Receipt ───────────────────────────────────────────────────────────────────

@api_view(['POST'])
@permission_classes([IsAuthenticated])
def message_receipt(request):
    """Mark a message as delivered or read, and tell the sender if connected."""
    serializer = ReceiptSerializer(data=request.data)
    if not serializer.is_valid():
        return Response(serializer.errors, status=status.HTTP_400_BAD_REQUEST)

    pubkey     = request.user.username
    message_id = serializer.validated_data['message_id']
    new_status = serializer.validated_data['status']

    try:
        msg = Message.objects.get(message_id=message_id, receiver_pubkey=pubkey)
    except Message.DoesNotExist:
        return Response({'ok': True})

    if new_status == 'read' and msg.status != Message.STATUS_READ:
        msg.status  = Message.STATUS_READ
        msg.read_at = timezone.now()
        msg.save(update_fields=['status', 'read_at'])
    elif new_status == 'delivered' and msg.status == Message.STATUS_SENT:
        # The client's post-insert ack — this (not the fetch) marks delivery.
        msg.status       = Message.STATUS_DELIVERED
        msg.delivered_at = timezone.now()
        msg.save(update_fields=['status', 'delivered_at'])

    else:
        return Response({'ok': True})

    # Ticks for a sender who is connected. Not for groups: in a blind group it
    # would tell who a member is.
    if msg.message_type != 'group_dm' and not is_blocked(msg.sender_pubkey, pubkey):
        tell(msg.sender_pubkey, {
            'type':         'read_receipt' if new_status == 'read' else 'delivery_receipt',
            'senderPubkey': pubkey,
            'messageId':    message_id,
        })
    return Response({'ok': True})


# ── Status ────────────────────────────────────────────────────────────────────

@api_view(['GET'])
@permission_classes([IsAuthenticated])
def message_status(request):
    """Poll delivery/read status of sent messages (for tick marks)."""
    pubkey = request.user.username
    since  = timezone.now() - timezone.timedelta(days=7)

    msgs = Message.objects.filter(
        sender_pubkey=pubkey,
        created_at__gte=since,
    ).values('message_id', 'status')

    return Response({'statuses': list(msgs)})


# ── Photos and voice notes ────────────────────────────────────────────────────

@api_view(['POST'])
@permission_classes([IsAuthenticated])
def message_media_upload(request):
    """Store a photo or voice note. The app encrypts it first and sends the key
    inside the encrypted message, so nobody here or at the storage provider can open it."""
    media = request.FILES.get('media')
    if not media:
        return Response({'detail': 'No file provided.'}, status=status.HTTP_400_BAD_REQUEST)
    if media.size > 5 * 1024 * 1024:
        return Response({'detail': 'File too large (max 5MB).'},
                        status=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE)
    try:
        url = upload_file(media, folder='media', owner=request.user.username,
                          request=request, resource_type='raw')
        return Response({'url': url})
    except Exception:
        logger.exception('Media upload failed')
        return Response({'detail': 'Upload failed. Please try again.'}, status=status.HTTP_500_INTERNAL_SERVER_ERROR)
