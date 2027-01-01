from asgiref.sync import async_to_sync
from django.test import TransactionTestCase

from apps.common import make_tokens
from bitchat.models import Message
from .helpers import ALICE, BOB, CAROL, client_for, connect, make_user


class ReceiptTests(TransactionTestCase):
    """Alice sent Bob a message, then went offline."""

    def setUp(self):
        self.alice = make_user(ALICE, '00000001')
        self.bob = make_user(BOB, '00000002')
        self.carol = make_user(CAROL, '00000003')
        Message.objects.create(
            message_id='m1', sender_pubkey=ALICE, receiver_pubkey=BOB,
            encrypted_content='x', timestamp=1,
        )

    def send_receipt(self, user, kind):
        token = make_tokens(user)['access']

        async def run():
            ws = await connect(token)
            await ws.send_json_to(
                {'type': kind, 'recipientPubkey': ALICE, 'messageId': 'm1'})
            await ws.receive_nothing(timeout=0.3)
            await ws.disconnect()
        async_to_sync(run)()

    def status_seen_by_alice(self):
        rows = client_for(self.alice).get('/api/v1/bitchat/messages/status/').json()
        return rows['statuses'][0]['status']

    def test_offline_sender_sees_delivered_then_read(self):
        self.send_receipt(self.bob, 'delivery_receipt')
        self.assertEqual(self.status_seen_by_alice(), 'delivered')
        self.send_receipt(self.bob, 'read_receipt')
        self.assertEqual(self.status_seen_by_alice(), 'read')

    def test_only_the_receiver_can_mark_a_message(self):
        self.send_receipt(self.carol, 'read_receipt')
        self.send_receipt(self.alice, 'read_receipt')
        self.assertEqual(self.status_seen_by_alice(), 'sent')
