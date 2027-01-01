from channels.testing import WebsocketCommunicator
from django.contrib.auth import get_user_model
from rest_framework.test import APIClient

from apps.common import make_tokens
from bitchat.models import BitChatIdentity
from bitchat_api.asgi import application

ALICE, BOB, CAROL = 'a' * 64, 'b' * 64, 'c' * 64


def make_user(pubkey, short_id, push_token=''):
    user = get_user_model().objects.create(username=pubkey)
    BitChatIdentity.objects.create(
        user=user, pubkey=pubkey, short_id=short_id,
        display_name=short_id, push_token_fcm=push_token,
    )
    return user


def client_for(user):
    client = APIClient()
    client.credentials(HTTP_AUTHORIZATION=f"Bearer {make_tokens(user)['access']}")
    return client


async def connect(token):
    ws = WebsocketCommunicator(application, f'/ws/signal/?token={token}')
    connected, _ = await ws.connect()
    assert connected
    return ws
