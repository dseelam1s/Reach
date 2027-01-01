from unittest.mock import patch

from django.test import SimpleTestCase

from apps.push import firebase_utils
from .helpers import ALICE


class PushTests(SimpleTestCase):
    def push(self, **kw):
        with patch.object(firebase_utils, '_init'), \
                patch.object(firebase_utils.firebase_admin, '_apps', {'x': 1}), \
                patch.object(firebase_utils.messaging, 'send') as send:
            self.assertTrue(firebase_utils.send_push('phone', 't', 'b', **kw))
        return send.call_args.args[0]

    def test_messages_from_one_person_share_a_notification(self):
        """The app (message_notifier.dart) relies on this exact tag."""
        sent = self.push(data={'type': 'message', 'senderPubkey': ALICE})
        self.assertEqual(sent.android.notification.tag, f'chat_{ALICE}')
        self.assertEqual(sent.android.priority, 'high')

    def test_calls_stay_data_only(self):
        sent = self.push(data={'type': 'call', 'senderPubkey': ALICE},
                         data_only=True)
        self.assertIsNone(sent.notification)
        self.assertIsNone(sent.android.notification)
