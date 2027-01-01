from unittest.mock import patch

from asgiref.sync import async_to_sync, sync_to_async
from django.contrib.auth import get_user_model
from django.test import TransactionTestCase, override_settings

from apps.common import make_tokens, upload_file
from bitchat.models import (
    BitChatIdentity, ConnectionRequest, Group, GroupMember, Message,
    PeerSetting, PendingCallOffer, PendingMessage, RestoreAttempt, UserReport,
    UserStatus)
from django.utils import timezone
from .helpers import ALICE, BOB, CAROL, client_for, connect, make_user

URL = '/api/v1/bitchat/account/'
PHOTO = 'https://res.cloudinary.com/x/image/upload/v1/bitchat/profiles/abc123.jpg'


class AccountDeleteTests(TransactionTestCase):
    def setUp(self):
        self.alice = make_user(ALICE, '00000001', push_token='t')
        self.bob = make_user(BOB, '00000002')
        make_user(CAROL, '00000003')

    def delete(self):
        return client_for(self.alice).delete(URL)

    def test_removes_everything_of_mine_and_nothing_else(self):
        for mid, a, b in (('1', ALICE, BOB), ('2', BOB, ALICE), ('3', BOB, CAROL)):
            Message.objects.create(message_id=mid, sender_pubkey=a, receiver_pubkey=b,
                                   encrypted_content='x', timestamp=1)
            PendingMessage.objects.create(message_id=mid, sender_pubkey=a, receiver_pubkey=b,
                                          encrypted_content='x', timestamp=1)
            PendingCallOffer.objects.create(call_id=mid, caller_pubkey=a, receiver_pubkey=b,
                                            expires_at=timezone.now())
            ConnectionRequest.objects.create(from_pubkey=a, to_pubkey=b)
        for pk in (ALICE, BOB):
            UserStatus.objects.create(pubkey=pk, text='hi')
        PeerSetting.objects.create(owner_pubkey=ALICE, peer_pubkey=BOB, blocked=True)
        PeerSetting.objects.create(owner_pubkey=BOB, peer_pubkey=ALICE, blocked=True)
        UserReport.objects.create(reporter_pubkey=ALICE, reported_pubkey=BOB, reason='spam')
        UserReport.objects.create(reporter_pubkey=BOB, reported_pubkey=ALICE, reason='spam')
        RestoreAttempt.objects.create(short_id='00000001')

        res = self.delete()
        self.assertEqual((res.status_code, res.json()), (200, {'ok': True}))

        self.assertFalse(get_user_model().objects.filter(username=ALICE).exists())
        self.assertEqual(BitChatIdentity.objects.count(), 2)
        for model in (Message, PendingMessage, PendingCallOffer, ConnectionRequest):
            self.assertEqual(model.objects.count(), 1, model.__name__)
        self.assertEqual(UserStatus.objects.get().pubkey, BOB)
        self.assertEqual(PeerSetting.objects.get().owner_pubkey, BOB)
        self.assertFalse(RestoreAttempt.objects.exists())
        self.assertEqual(
            set(UserReport.objects.values_list('reporter_pubkey', 'reported_pubkey')),
            {('', BOB), (BOB, ALICE)})

    def test_groups_survive_without_revealing_members(self):
        shared = Group.objects.create(
            group_id='g1', name='g', admin_pubkey=ALICE, members_visible=False)
        alone = Group.objects.create(group_id='g2', name='g', admin_pubkey=ALICE)
        for g, pk, n in ((shared, ALICE, 0), (shared, BOB, 1), (alone, ALICE, 0)):
            GroupMember.objects.create(group=g, pubkey=pk, alias_n=n)
        self.delete()
        self.assertEqual(Group.objects.get().group_id, 'g1')
        info = client_for(self.bob).get('/api/v1/bitchat/groups/g1/').json()
        self.assertFalse(info['is_admin'])
        self.assertNotIn('members', info)

    def test_old_tokens_stop_working_and_sockets_close(self):
        client = client_for(self.alice)
        access = make_tokens(self.alice)['access']

        async def run():
            ws = await connect(access)
            res = await sync_to_async(client.delete)(URL)
            return res.status_code, await ws.receive_output(timeout=2)
        code, closed = async_to_sync(run)()
        self.assertEqual((code, closed['type']), (200, 'websocket.close'))
        self.assertEqual(client.delete(URL).status_code, 401)

    def test_needs_login(self):
        self.assertEqual(self.client.delete(URL).status_code, 401)

    @override_settings(CLOUDINARY_CLOUD_NAME='x')
    def test_uploads_are_tagged_and_deleted(self):
        with patch('cloudinary.uploader.upload', return_value={'secure_url': 'u'}) as up:
            upload_file(None, folder='media', owner=ALICE, request=None)
        tag = up.call_args.kwargs['tags'][0]
        self.assertNotIn(ALICE, tag)
        BitChatIdentity.objects.filter(pubkey=ALICE).update(profile_picture_url=PHOTO)
        pages = [{'next_cursor': 'n'}, {}, {}, {}]
        with patch('cloudinary.api.delete_resources_by_tag', side_effect=pages) as by_tag, \
                patch('cloudinary.uploader.destroy') as destroy:
            self.assertEqual(self.delete().status_code, 200)
        self.assertEqual([c.args[0] for c in by_tag.call_args_list], [tag] * 4)
        self.assertEqual({c.kwargs['resource_type'] for c in by_tag.call_args_list},
                         {'raw', 'image', 'video'})
        self.assertEqual(by_tag.call_args_list[1].kwargs['next_cursor'], 'n')
        self.assertEqual(destroy.call_args.args, ('bitchat/profiles/abc123',))

    @override_settings(CLOUDINARY_CLOUD_NAME='x')
    def test_cannot_delete_someone_elses_photo(self):
        BitChatIdentity.objects.filter(pubkey__in=[ALICE, BOB]).update(
            profile_picture_url=PHOTO)
        with patch('cloudinary.api.delete_resources_by_tag', return_value={}), \
                patch('cloudinary.uploader.destroy') as destroy:
            self.assertEqual(self.delete().status_code, 200)
        destroy.assert_not_called()

    @override_settings(CLOUDINARY_CLOUD_NAME='x')
    def test_account_stays_if_files_cannot_be_deleted(self):
        with patch('cloudinary.api.delete_resources_by_tag', side_effect=OSError), \
                self.assertLogs('apps.account.views', 'ERROR'):
            self.assertEqual(self.delete().status_code, 503)
        self.assertTrue(BitChatIdentity.objects.filter(pubkey=ALICE).exists())
