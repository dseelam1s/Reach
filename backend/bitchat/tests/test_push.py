import json
import os
import time
from unittest.mock import Mock, patch

import httpx
import jwt
from asgiref.sync import async_to_sync
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from django.test import SimpleTestCase, TransactionTestCase

from apps.common import make_tokens
from apps.push import apns, firebase_utils
from bitchat.models import BitChatIdentity
from .helpers import ALICE, BOB, connect, make_user


class PushTests(SimpleTestCase):
    def push(self, **kw):
        with patch.object(firebase_utils, '_init'), \
                patch.object(firebase_utils.firebase_admin, '_apps', {'x': 1}), \
                patch.object(firebase_utils.messaging, 'send_each') as send:
            send.return_value.success_count = 1
            self.assertTrue(firebase_utils.send_push('phone', 't', 'b', **kw))
        return send.call_args.args[0][0]

    def test_messages_from_one_person_share_a_notification(self):
        """The app (message_notifier.dart) relies on this exact tag."""
        sent = self.push(data={'type': 'message', 'senderPubkey': ALICE})
        self.assertEqual(sent.android.notification.tag, f'chat_{ALICE}')
        self.assertEqual(sent.android.priority, 'high')
        # The same on iPhone; message_notifier_test.dart checks this number.
        self.assertEqual(sent.apns.headers, {'apns-collapse-id': '178956970'})

    def test_group_messages_share_one_per_group(self):
        sent = self.push(data={'type': 'group', 'groupId': 'g_' + ALICE[:32]})
        self.assertEqual(sent.android.notification.tag, 'chat_g_' + ALICE[:32])
        self.assertEqual(sent.apns.headers, {'apns-collapse-id': '178956970'})

    def test_one_bad_batch_does_not_stop_the_rest(self):
        answers = [Exception('down'), Mock(success_count=5)]
        with patch.object(firebase_utils, '_init'), \
                patch.object(firebase_utils.firebase_admin, '_apps', {'x': 1}), \
                patch.object(firebase_utils.messaging, 'send_each',
                             side_effect=answers), \
                self.assertLogs('apps.push.firebase_utils', 'ERROR'):
            self.assertEqual(firebase_utils.send_pushes(
                [{'token': str(n), 'title': 't', 'body': 'b'}
                 for n in range(25)]), 5)

    def test_calls_stay_data_only(self):
        sent = self.push(data={'type': 'call', 'senderPubkey': ALICE},
                         data_only=True)
        self.assertIsNone(sent.notification)
        self.assertIsNone(sent.android.notification)
        # …except on iPhones, which would show nothing at all.
        self.assertEqual(sent.apns.payload.aps.alert.title, 't')


class ApplePushTests(SimpleTestCase):
    def setUp(self):
        key = ec.generate_private_key(ec.SECP256R1())
        self.public = key.public_key()
        pem = key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption()).decode()
        self.env(APNS_KEY=pem.replace('\n', '\\n'),  # as pasted on one line
                 APNS_KEY_ID='KEY1234567', APNS_TEAM_ID='TEAM123456')
        self.requests = []
        self.answers = {}
        client = patch.object(apns, '_client', lambda: httpx.Client(
            transport=httpx.MockTransport(self.apple)))
        client.start()
        self.addCleanup(client.stop)
        apns._token = None

    def env(self, **values):
        p = patch.dict(os.environ, values)
        p.start()
        self.addCleanup(p.stop)

    def apple(self, request):
        self.requests.append(request)
        status, reason = self.answers.get(request.url.host, (200, ''))
        return httpx.Response(status, json={'reason': reason} if reason else None)

    def push(self):
        return apns.send_call_push(
            'device', call_id='id', caller_name='Ravi', sender_pubkey=ALICE,
            is_video=True)

    def test_call_push(self):
        self.assertTrue(self.push())
        self.assertTrue(self.push())
        sent, again = self.requests
        self.assertEqual(str(sent.url),
                         'https://api.push.apple.com/3/device/device')
        self.assertEqual(sent.headers['apns-topic'], 'com.reachapp.reach.voip')
        self.assertEqual(sent.headers['apns-push-type'], 'voip')
        self.assertLess(int(sent.headers['apns-expiration']), time.time() + 60)
        self.assertEqual(json.loads(sent.content), {
            'aps': {}, 'callId': 'id', 'callerName': 'Ravi',
            'senderPubkey': ALICE, 'isVideo': True})
        auth = sent.headers['authorization']
        self.assertEqual(again.headers['authorization'], auth)
        claims = jwt.decode(auth.split()[1], self.public, algorithms=['ES256'])
        self.assertEqual(claims['iss'], 'TEAM123456')

    def test_builds_from_xcode_use_the_other_server(self):
        self.answers['api.push.apple.com'] = (400, 'BadDeviceToken')
        self.assertTrue(self.push())
        self.assertEqual(self.requests[-1].url.host,
                         'api.sandbox.push.apple.com')

    def test_dead_token(self):
        self.answers['api.push.apple.com'] = (410, 'Unregistered')
        with self.assertRaises(apns.UnknownDevice):
            self.push()

    def test_other_problems_keep_the_token(self):
        self.answers['api.push.apple.com'] = (403, 'InvalidProviderToken')
        with self.assertLogs('apps.push.apns', 'ERROR'):
            self.assertFalse(self.push())

    def test_off_without_a_key(self):
        self.env(APNS_KEY='')
        self.assertFalse(self.push())
        self.assertEqual(self.requests, [])


class CallPushTests(TransactionTestCase):
    """Which way a call reaches Bob's phone."""

    def call(self, apple, fcm='fcm', voip='voip'):
        alice = make_user(ALICE, '00000001')
        make_user(BOB, '00000002', push_token=fcm)
        BitChatIdentity.objects.filter(pubkey=BOB).update(push_token_apns=voip)

        token = make_tokens(alice)['access']

        async def run():
            ws = await connect(token)
            await ws.send_json_to({
                'type': 'call_offer', 'recipientPubkey': BOB, 'callId': 'c1',
                'callerName': 'Ravi', 'isVideo': True, 'sdp': 'x'})
            await ws.receive_nothing(timeout=0.5)
            await ws.disconnect()

        with patch('apps.calls.consumers.send_call_push', **apple) as voip_push, \
                patch('apps.calls.consumers.send_push') as fcm_push:
            async_to_sync(run)()
        return voip_push, fcm_push

    def test_iphone_rings_once(self):
        voip, fcm = self.call({'return_value': True})
        self.assertEqual(voip.call_args.kwargs['call_id'], 'c1')
        self.assertIs(voip.call_args.kwargs['is_video'], True)
        fcm.assert_not_called()

    def test_falls_back_to_a_notification(self):
        _, fcm = self.call({'return_value': False})
        data = fcm.call_args.kwargs['data']
        self.assertEqual((data['callId'], data['isVideo']), ('c1', 'true'))

    def test_dead_token_is_forgotten(self):
        _, fcm = self.call({'side_effect': apns.UnknownDevice})
        fcm.assert_called_once()
        self.assertEqual(
            BitChatIdentity.objects.get(pubkey=BOB).push_token_apns, '')

    def test_android(self):
        voip, fcm = self.call({'return_value': True}, voip='')
        voip.assert_not_called()
        fcm.assert_called_once()
