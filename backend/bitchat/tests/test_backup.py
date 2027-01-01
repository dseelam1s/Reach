from datetime import timedelta

from django.core.cache import cache
from django.test import TestCase
from django.utils import timezone

from bitchat.models import BitChatIdentity, RestoreAttempt
from .helpers import ALICE, client_for, make_user

API = '/api/v1/bitchat/'
GOOD, BAD = '1' * 64, '2' * 64


class BackupTests(TestCase):
    def setUp(self):
        cache.clear()  # request throttling
        self.me = client_for(make_user(ALICE, '00000001'))
        res = self.me.post(API + 'backup/', {'encrypted_backup': 'blob', 'proof': GOOD},
                           format='json')
        self.assertEqual(res.status_code, 200)

    def restore(self, proof=GOOD, short_id='00000001'):
        body = {'short_id': short_id}
        if proof:
            body['proof'] = proof
        return self.client.post(API + 'restore/', body, content_type='application/json')

    def test_password_holder_gets_the_backup(self):
        self.assertEqual(self.restore().json(), {'encrypted_backup': 'blob'})
        stored = BitChatIdentity.objects.get().backup_proof_hash
        self.assertNotIn(stored, ('', GOOD))  # only a hash is kept

    def test_nobody_else_does(self):
        self.assertEqual(self.restore(proof=None).status_code, 400)
        wrong = self.restore(BAD)
        self.assertEqual(wrong.status_code, 403)
        self.assertNotIn('encrypted_backup', wrong.json())
        # An unknown ID gives the very same answer.
        unknown = self.restore(short_id='99999999')
        self.assertEqual((unknown.status_code, unknown.json()), (403, wrong.json()))

    def test_five_wrong_guesses_lock_it_for_an_hour(self):
        for _ in range(5):
            self.assertEqual(self.restore(BAD).status_code, 403)
        self.assertEqual(self.restore().status_code, 429)
        RestoreAttempt.objects.update(locked_until=timezone.now() - timedelta(seconds=1))
        # One more typo doesn't lock it again straight away.
        self.assertEqual(self.restore(BAD).status_code, 403)
        self.assertEqual(self.restore().status_code, 200)
        self.assertFalse(RestoreAttempt.objects.exists())

    def test_old_backups_are_not_handed_out(self):
        BitChatIdentity.objects.update(backup_proof_hash='')
        res = self.restore()
        self.assertEqual((res.status_code, res.json()), (409, {'detail': 'backup_outdated'}))

    def test_backup_needs_a_proof(self):
        res = self.me.post(API + 'backup/', {'encrypted_backup': 'x'}, format='json')
        self.assertEqual(res.status_code, 400)
