from asgiref.sync import async_to_sync
from django.test import TransactionTestCase

from apps.common import make_tokens
from bitchat.models import Group, GroupMember, PendingMessage
from .helpers import ALICE, BOB, CAROL, connect, make_user


class GroupMessageTests(TransactionTestCase):
    """Alice runs a group with Bob. Carol isn't in it."""

    def setUp(self):
        self.alice = make_user(ALICE, '00000001')
        self.bob = make_user(BOB, '00000002')
        self.carol = make_user(CAROL, '00000003')
        self.group = Group.objects.create(
            group_id='g1', name='G', admin_pubkey=ALICE)
        for n, pk in enumerate((ALICE, BOB)):
            GroupMember.objects.create(group=self.group, pubkey=pk, alias_n=n)

    def send(self, user, group='g1'):
        token = make_tokens(user)['access']

        async def run():
            ws = await connect(token)
            await ws.send_json_to({
                'type': 'group_dm', 'groupId': group, 'messageId': 'm1',
                'encryptedContent': 'x', 'timestamp': 1})
            answer = await ws.receive_json_from(timeout=3)
            await ws.disconnect()
            return answer
        return async_to_sync(run)()

    def test_confirmed_once_stored_for_the_members(self):
        self.assertEqual(self.send(self.alice), {
            'type': 'message_ack', 'messageId': 'm1', 'status': 'sent'})
        self.assertEqual(PendingMessage.objects.get().receiver_pubkey, BOB)

    def test_sending_again_stores_it_once(self):
        self.send(self.alice)
        self.assertEqual(self.send(self.alice)['status'], 'sent')
        self.assertEqual(PendingMessage.objects.count(), 1)

    def test_refusals_are_reported(self):
        self.assertEqual(self.send(self.carol)['status'], 'failed')
        self.assertEqual(self.send(self.alice, 'gone')['status'], 'failed')
        Group.objects.update(members_can_message=False)
        self.assertEqual(self.send(self.bob)['status'], 'failed')
        self.assertFalse(PendingMessage.objects.exists())
