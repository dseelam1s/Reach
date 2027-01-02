from django.test import TestCase, override_settings

from .helpers import ALICE, client_for, make_user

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
