from unittest.mock import patch

from asgiref.sync import async_to_sync
from django.test import TestCase, TransactionTestCase, override_settings

from apps.common import make_tokens
from .helpers import ALICE, BOB, client_for, connect, make_user

URL = '/api/v1/bitchat/calls/ice/'
RELAY = dict(TURN_URLS=['stun:s.test:80', 'turn:t.test:443', 'turns:t.test:443?transport=tcp'],
             TURN_USERNAME='user', TURN_CREDENTIAL='pass')


class IceServersTests(TestCase):
    def setUp(self):
        self.alice = client_for(make_user(ALICE, '00000001'))

    @override_settings(**RELAY)
    def test_signed_in_phones_get_the_relay(self):
        response = self.alice.get(URL)
        login = {'username': 'user', 'credential': 'pass'}
        self.assertEqual(response.json(), {'ice_servers': [
            {'urls': 'stun:s.test:80'},
            {'urls': 'turn:t.test:443', **login},
            {'urls': 'turns:t.test:443?transport=tcp', **login},
        ]})
        self.assertEqual(response['Cache-Control'], 'no-store')

    @override_settings(**RELAY)
    def test_nobody_else_does(self):
        self.assertEqual(self.client.get(URL).status_code, 401)

    def test_half_filled_settings_count_as_none(self):
        for missing in RELAY:
            with override_settings(**{**RELAY, missing: ''}):
                self.assertEqual(self.alice.get(URL).json(), {'ice_servers': []})


class CallRoutingTests(TransactionTestCase):
    def test_a_restart_reaches_the_other_phone_and_rings_nobody(self):
        """After a change of network the phones swap addresses again."""
        tokens = [make_tokens(make_user(key, f'0000000{n}'))['access']
                  for n, key in enumerate([ALICE, BOB], 1)]

        async def scenario():
            alice, bob = [await connect(t) for t in tokens]
            await alice.send_json_to({
                '__type': 'call_restart', 'recipientPubkey': BOB,
                'callId': 'c1', 'attempt': 1, 'sdp': 'x', 'sdpType': 'offer',
                'senderPubkey': 'someone else'})
            got = await bob.receive_json_from()
            await alice.disconnect()
            await bob.disconnect()
            return got

        with patch('apps.calls.consumers.send_pushes') as pushes, \
                patch('apps.calls.consumers.send_push') as push:
            got = async_to_sync(scenario)()
        self.assertEqual((got['__type'], got['senderPubkey'], got['sdp']),
                         ('call_restart', ALICE, 'x'))
        push.assert_not_called()
        pushes.assert_not_called()
