from asgiref.sync import async_to_sync, sync_to_async
from django.test import TransactionTestCase

from apps.common import make_tokens
from bitchat.models import Message, PeerSetting
from .helpers import ALICE, BOB, client_for, connect, make_user

API = '/api/v1/bitchat/messages/'
BODY = {'message_id': 'm1', 'receiver_pubkey': BOB, 'encrypted_content': 'sealed',
        'timestamp': 5, 'message_type': 'text', 'sender_name': 'Alice'}


class LiveDeliveryTests(TransactionTestCase):
    """A phone that just came back online sends over the web first. Found on a
    real phone: the other one, connected all along, never heard of it."""

    def setUp(self):
        self.alice = make_user(ALICE, '00000001')
        self.bob = make_user(BOB, '00000002')

    def heard_by(self, listener, sender, path, body, times=1):
        """What [listener]'s open socket gets when [sender] posts."""
        token = make_tokens(listener)['access']
        client = client_for(sender)

        async def run():
            ws = await connect(token)
            for _ in range(times):
                res = await sync_to_async(client.post)(API + path, body, format='json')
                self.assertLess(res.status_code, 300)
            heard = []
            while not await ws.receive_nothing(timeout=0.3):
                heard.append(await ws.receive_json_from())
            await ws.disconnect()
            return heard
        return async_to_sync(run)()

    def message(self, **more):
        return Message.objects.create(**{
            'message_id': 'm1', 'sender_pubkey': ALICE, 'receiver_pubkey': BOB,
            'encrypted_content': 'x', 'timestamp': 1, **more})

    def test_a_connected_phone_gets_the_message_at_once(self):
        heard, = self.heard_by(self.bob, self.alice, 'send/', BODY)
        self.assertEqual(heard, {
            'type': 'dm', 'senderPubkey': ALICE, 'messageId': 'm1',
            'encryptedContent': 'sealed', 'timestamp': 5, 'senderName': 'Alice',
            'messageType': 'text', 'duration': 0})

    def test_a_repeat_stops_once_it_arrived(self):
        self.assertEqual(len(self.heard_by(self.bob, self.alice, 'send/', BODY, times=2)), 2)
        Message.objects.update(status=Message.STATUS_DELIVERED)
        self.assertEqual(self.heard_by(self.bob, self.alice, 'send/', BODY), [])

    def test_nobody_can_repeat_someone_elses_message(self):
        self.message()
        carol = make_user('c' * 64, '00000003')
        self.assertEqual(self.heard_by(self.bob, carol, 'send/', BODY), [])

    def test_a_blocked_sender_is_not_heard(self):
        PeerSetting.objects.create(owner_pubkey=BOB, peer_pubkey=ALICE, blocked=True)
        self.assertEqual(self.heard_by(self.bob, self.alice, 'send/', BODY), [])

    def test_the_sender_sees_the_ticks_at_once(self):
        self.message()
        for status, kind in (('delivered', 'delivery_receipt'), ('read', 'read_receipt')):
            heard, = self.heard_by(self.alice, self.bob, 'receipt/',
                                   {'message_id': 'm1', 'status': status})
            self.assertEqual(heard, {'type': kind, 'senderPubkey': BOB, 'messageId': 'm1'})

    def test_group_members_are_not_revealed_by_ticks(self):
        self.message(message_type='group_dm')
        self.assertEqual(self.heard_by(self.alice, self.bob, 'receipt/',
                                       {'message_id': 'm1', 'status': 'delivered'}), [])
