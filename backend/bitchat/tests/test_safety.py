import time
from unittest.mock import patch

from asgiref.sync import async_to_sync
from django.test import TransactionTestCase

from apps.common import make_tokens
from bitchat.models import (
    ConnectionRequest, Message, PendingMessage, UserReport, UserStatus)
from .helpers import ALICE, BOB, client_for, connect, make_user

API = '/api/v1/bitchat/'


class SafetyTests(TransactionTestCase):
    """Bob blocks, mutes and reports Alice."""

    def setUp(self):
        self.alice = make_user(ALICE, '00000001')
        self.bob = make_user(BOB, '00000002', push_token='bob-phone')
        self.as_alice = client_for(self.alice)
        self.as_bob = client_for(self.bob)
        self.pushes = []
        for module in ('messaging.views', 'relay.views', 'push.views', 'calls.consumers'):
            p = patch(f'apps.{module}.send_push',
                      side_effect=lambda **kw: self.pushes.append(kw['title']))
            p.start()
            self.addCleanup(p.stop)

    def set_peer(self, blocked=False, muted_until=0):
        res = self.as_bob.post(API + 'peers/', {
            'pubkey': ALICE, 'blocked': blocked, 'muted_until': muted_until,
        }, format='json')
        self.assertEqual(res.status_code, 200)

    def send_rest(self, message_id='m1'):
        return self.as_alice.post(API + 'messages/send/', {
            'message_id': message_id, 'receiver_pubkey': BOB,
            'encrypted_content': 'x', 'timestamp': 1,
        }, format='json')

    def relay(self, message_id='r1'):
        return self.as_alice.post(API + 'relay/', {
            'message_id': message_id, 'sender_pubkey': ALICE,
            'receiver_pubkey': BOB, 'encrypted_content': 'x', 'timestamp': 1,
        }, format='json')

    def notify(self, kind):
        self.as_alice.post(API + 'notify/', {
            'recipient_pubkey': BOB, 'notification_type': kind,
        }, format='json')

    def over_socket(self, *payloads):
        """Alice sends; returns (what Alice got back, what Bob received)."""
        tokens = [make_tokens(u)['access'] for u in (self.alice, self.bob)]

        async def drain(ws):
            got = []
            while not await ws.receive_nothing(timeout=0.3):
                got.append((await ws.receive_json_from())['type'])
            return got

        async def run():
            a, b = [await connect(t) for t in tokens]
            for p in payloads:
                await a.send_json_to({'recipientPubkey': BOB, **p})
            result = (await drain(a), await drain(b))
            await a.disconnect()
            await b.disconnect()
            return result
        return async_to_sync(run)()

    DM = {'type': 'dm', 'messageId': 'w1', 'encryptedContent': 'x', 'timestamp': 1}
    CALL = {'type': 'call_offer', 'callId': 'c1', 'sdp': 'x'}

    def test_without_settings_everything_arrives(self):
        self.send_rest()
        self.relay()
        self.assertEqual(self.over_socket(self.DM, self.CALL),
                         (['message_ack'], ['dm', 'call_offer']))
        self.assertEqual(
            self.pushes, ['New Message', 'New Message', 'New Message', 'Incoming Call'])

    def test_block_stops_every_path_without_telling_the_sender(self):
        self.set_peer(blocked=True)
        res = self.send_rest()
        self.assertEqual((res.status_code, res.json()),
                         (201, {'ok': True, 'status': 'sent'}))
        self.assertEqual(self.relay().json(), {'ok': True})
        self.notify('message')
        self.notify('call')
        self.assertEqual(
            self.over_socket(self.DM, self.CALL, {'type': 'typing'}),
            (['message_ack'], []))
        self.assertEqual(self.pushes, [])
        self.assertFalse(Message.objects.exists())
        self.assertFalse(PendingMessage.objects.exists())

    def test_block_is_one_way_and_reversible(self):
        self.set_peer(blocked=True)
        self.as_bob.post(API + 'messages/send/', {
            'message_id': 'b1', 'receiver_pubkey': ALICE,
            'encrypted_content': 'x', 'timestamp': 1}, format='json')
        self.assertTrue(Message.objects.filter(message_id='b1').exists())
        self.set_peer(blocked=False)
        self.send_rest('m2')
        self.assertTrue(Message.objects.filter(message_id='m2').exists())

    def test_block_removes_connection_and_hides_status(self):
        ConnectionRequest.objects.create(
            from_pubkey=ALICE, to_pubkey=BOB, status='accepted')
        UserStatus.objects.create(pubkey=BOB, text='hi')
        ask = lambda: self.as_alice.post(
            API + 'status/batch/', {'pubkeys': [BOB]}, format='json').json()['statuses']
        self.assertEqual(len(ask()), 1)
        self.set_peer(blocked=True)
        self.assertEqual(ask(), [])
        self.assertFalse(ConnectionRequest.objects.exists())
        res = self.as_alice.post(
            API + 'connections/request/', {'to_pubkey': BOB}, format='json')
        self.assertEqual(res.status_code, 404)

    def test_mute_delivers_silently_but_calls_still_ring(self):
        self.set_peer(muted_until=int(time.time()) + 3600)
        self.send_rest()
        self.relay()
        self.notify('message')
        self.assertEqual(self.over_socket(self.DM), (['message_ack'], ['dm']))
        self.assertEqual(self.pushes, [])
        self.assertEqual(Message.objects.count(), 2)
        self.notify('call')
        self.assertEqual(self.pushes, ['Incoming Call'])

    def test_deleting_a_message_sends_no_notification(self):
        for path, ident in (('messages/send/', 'd1'), ('relay/', 'd2')):
            self.as_alice.post(API + path, {
                'message_id': ident, 'sender_pubkey': ALICE,
                'receiver_pubkey': BOB, 'encrypted_content': 'x',
                'timestamp': 1, 'message_type': 'delete',
            }, format='json')
        self.assertEqual(
            self.over_socket({**self.DM, 'messageType': 'delete'}),
            (['message_ack'], ['dm']))
        self.assertEqual(self.pushes, [])
        self.assertEqual(Message.objects.count(), 2)
        self.assertEqual(PendingMessage.objects.count(), 1)

    def test_bluetooth_receipts_are_carried_silently(self):
        self.as_alice.post(API + 'relay/', {
            'message_id': 'c1', 'sender_pubkey': ALICE, 'receiver_pubkey': BOB,
            'encrypted_content': 'x', 'timestamp': 1,
            'message_type': 'mesh_receipt'}, format='json')
        self.assertEqual(PendingMessage.objects.count(), 1)
        self.assertEqual(self.pushes, [])

    def test_mute_expires(self):
        self.set_peer(muted_until=int(time.time()) - 1)
        self.send_rest()
        self.assertEqual(self.pushes, ['New Message'])

    def test_settings_are_private_to_their_owner(self):
        self.set_peer(blocked=True, muted_until=5)
        self.assertEqual(self.as_bob.get(API + 'peers/').json(), {'peers': [
            {'pubkey': ALICE, 'blocked': True, 'muted_until': 5}]})
        self.assertEqual(self.as_alice.get(API + 'peers/').json(), {'peers': []})

    def test_report(self):
        post = lambda **body: self.as_bob.post(API + 'report/', body, format='json')
        self.assertEqual(
            post(pubkey=ALICE, reason='spam', details='ads').status_code, 201)
        self.assertEqual(post(pubkey=ALICE, reason='nonsense').status_code, 400)
        self.assertEqual(post(pubkey=BOB, reason='spam').status_code, 400)
        report = UserReport.objects.get()
        self.assertEqual((report.reporter_pubkey, report.reported_pubkey, report.details),
                         (BOB, ALICE, 'ads'))
