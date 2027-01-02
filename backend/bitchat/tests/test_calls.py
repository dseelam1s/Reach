import logging
from datetime import timedelta
from unittest.mock import patch

import httpx
from asgiref.sync import async_to_sync
from django.test import TestCase, TransactionTestCase, override_settings
from django.utils import timezone

from apps.calls import relay
from apps.common import make_tokens
from bitchat.models import CallRelayLogin
from .helpers import ALICE, BOB, client_for, connect, make_user

URL = '/api/v1/bitchat/calls/ice/'
KEY = 'the-secret-key'
STUN = [{'urls': 'stun:s.test:80'}]


def metered(status=200, **changes):
    made = {'username': 'u1', 'password': 'p1', 'expiryInSeconds': 86400,
            'label': 'reach', 'apiKey': 'k1', **changes}
    return httpx.Response(status, json=made)


@override_settings(TURN_DOMAIN='reach.metered.live', TURN_API_KEY=KEY,
                   TURN_URLS=['turn:t.test:443', 'turns:t.test:443?transport=tcp'],
                   STUN_URLS=['stun:s.test:80'])
class IceServersTests(TestCase):
    def setUp(self):
        relay._failed_at = None
        self.alice = client_for(make_user(ALICE, '00000001'))
        self.bob = client_for(make_user(BOB, '00000002'))
        p = patch('apps.calls.relay.httpx.post', return_value=metered())
        self.post = p.start()
        self.addCleanup(p.stop)

    def assertDirectOnly(self, response):
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {
            'ice_servers': STUN, 'expires_at': None, 'expires_in': None})

    def test_signed_in_phones_get_a_login_that_expires(self):
        response = self.alice.get(URL)
        got = response.json()
        login = {'username': 'u1', 'credential': 'p1'}
        self.assertEqual(set(got), {'ice_servers', 'expires_at', 'expires_in'})
        self.assertEqual(got['ice_servers'], STUN + [
            {'urls': 'turn:t.test:443', **login},
            {'urls': 'turns:t.test:443?transport=tcp', **login}])
        self.assertAlmostEqual(got['expires_in'], 86400, delta=60)
        self.assertGreater(got['expires_at'], timezone.now().isoformat())
        self.assertEqual(response['Cache-Control'], 'no-store')
        self.assertNotIn(KEY, response.content.decode())
        self.assertNotIn('k1', response.content.decode())
        (address,), sent = self.post.call_args
        self.assertEqual(address, 'https://reach.metered.live/api/v1/turn/credential')
        self.assertEqual(sent['params'], {'secretKey': KEY})
        self.assertEqual(sent['json']['expiryInSeconds'], 86400)

    def test_nobody_else_does(self):
        self.assertEqual(self.client.get(URL).status_code, 401)
        self.client.defaults['HTTP_AUTHORIZATION'] = 'Bearer made-up'
        self.assertEqual(self.client.get(URL).status_code, 401)
        self.post.assert_not_called()

    def test_everyone_shares_one_login(self):
        self.assertEqual(self.alice.get(URL).json()['ice_servers'],
                         self.bob.get(URL).json()['ice_servers'])
        self.post.assert_called_once()

    def test_when_metered_is_down_calls_still_get_stun(self):
        for problem in (httpx.ConnectError('x'), httpx.ReadTimeout('x'),
                        [httpx.Response(200, text='<html>')],
                        [metered(401)], [metered(500)],
                        [metered(username='')],
                        [metered(expiryInSeconds=None)],  # would never expire
                        [metered(expiryInSeconds=0)]):
            with self.subTest(problem=problem):
                relay._failed_at = None
                self.post.side_effect = problem
                with self.assertLogs('apps.calls.relay', 'WARNING') as logs:
                    self.assertDirectOnly(self.alice.get(URL))
                self.assertNotIn(KEY, ''.join(logs.output))
        self.assertFalse(CallRelayLogin.objects.exists())

    def test_it_is_not_asked_again_for_a_minute(self):
        self.post.side_effect = httpx.ConnectError('x')
        with self.assertLogs('apps.calls.relay', 'WARNING'):
            self.alice.get(URL)
        self.assertDirectOnly(self.alice.get(URL))
        self.post.assert_called_once()
        relay._failed_at -= relay.RETRY_AFTER
        self.post.side_effect = None
        self.assertEqual(len(self.alice.get(URL).json()['ice_servers']), 3)

    def test_without_its_settings_metered_is_not_asked(self):
        for missing in ('TURN_DOMAIN', 'TURN_API_KEY'):
            with override_settings(**{missing: ''}):
                self.assertDirectOnly(self.alice.get(URL))
        self.post.assert_not_called()

    def _login(self, name, hours, age=timedelta(hours=1)):
        login = CallRelayLogin.objects.create(
            username=name, credential='p',
            expires_at=timezone.now() + timedelta(hours=hours))
        CallRelayLogin.objects.filter(pk=login.pk).update(
            created_at=timezone.now() - age)

    def _name(self):
        return self.alice.get(URL).json()['ice_servers'][1]['username']

    def test_a_new_login_is_used_once_it_had_time_to_start_working(self):
        self._login('gone', -1)
        self._login('old', 11)
        self.assertEqual(self._name(), 'old')
        self.assertEqual(
            set(CallRelayLogin.objects.values_list('username', flat=True)),
            {'old', 'u1'})
        CallRelayLogin.objects.filter(username='u1').update(
            created_at=timezone.now() - timedelta(minutes=3))
        self.assertEqual(self._name(), 'u1')
        self.post.assert_called_once()

    def test_the_old_login_stays_in_use_while_metered_is_down(self):
        self._login('old', 5)
        self.post.side_effect = httpx.ConnectError('x')
        with self.assertLogs('apps.calls.relay', 'WARNING'):
            self.assertEqual(self._name(), 'old')

    def test_the_domain_can_be_pasted_in_any_form(self):
        for text, domain in (('reach', 'reach.metered.live'),
                             ('https://Reach.metered.live/', 'reach.metered.live'),
                             ('a b', ''), ('evil.test/x?', '')):
            with override_settings(TURN_DOMAIN=text):
                self.assertEqual(relay._domain(), domain)

    def test_the_library_does_not_log_addresses_with_the_key(self):
        self.assertFalse(logging.getLogger('httpx').isEnabledFor(logging.INFO))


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
