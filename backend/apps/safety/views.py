from django.db.models import Q
from rest_framework import serializers, status
from rest_framework.decorators import api_view, permission_classes
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response

from bitchat.models import ConnectionRequest, PeerSetting, UserReport


class PeerSettingSerializer(serializers.Serializer):
    pubkey      = serializers.CharField(max_length=128)
    blocked     = serializers.BooleanField()
    muted_until = serializers.IntegerField(min_value=0, max_value=2**53)


class ReportSerializer(serializers.Serializer):
    pubkey  = serializers.CharField(max_length=128)
    reason  = serializers.ChoiceField(choices=UserReport.REASONS)
    details = serializers.CharField(
        max_length=1000, required=False, default='', allow_blank=True)


@api_view(['GET', 'POST'])
@permission_classes([IsAuthenticated])
def peer_settings(request):
    """GET: my blocked/muted people. POST: set both values for one person."""
    me = request.user.username
    if request.method == 'GET':
        return Response({'peers': [
            {'pubkey': p.peer_pubkey, 'blocked': p.blocked, 'muted_until': p.muted_until}
            for p in PeerSetting.objects.filter(owner_pubkey=me)
        ]})

    serializer = PeerSettingSerializer(data=request.data)
    serializer.is_valid(raise_exception=True)
    data = serializer.validated_data
    peer = data['pubkey']
    if peer == me:
        return Response({'detail': 'That is you.'}, status=status.HTTP_400_BAD_REQUEST)

    PeerSetting.objects.update_or_create(
        owner_pubkey=me, peer_pubkey=peer,
        defaults={'blocked': data['blocked'], 'muted_until': data['muted_until']},
    )
    if data['blocked']:
        ConnectionRequest.objects.filter(
            Q(from_pubkey=me, to_pubkey=peer) | Q(from_pubkey=peer, to_pubkey=me)
        ).delete()
    return Response({'ok': True})


@api_view(['POST'])
@permission_classes([IsAuthenticated])
def report_user(request):
    """Report someone for abuse. The reported person is not notified."""
    serializer = ReportSerializer(data=request.data)
    serializer.is_valid(raise_exception=True)
    data = serializer.validated_data
    if data['pubkey'] == request.user.username:
        return Response({'detail': 'That is you.'}, status=status.HTTP_400_BAD_REQUEST)
    UserReport.objects.create(
        reporter_pubkey=request.user.username,
        reported_pubkey=data['pubkey'],
        reason=data['reason'],
        details=data['details'],
    )
    return Response({'ok': True}, status=status.HTTP_201_CREATED)
