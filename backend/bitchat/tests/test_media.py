from unittest.mock import patch

from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import TestCase
from django.urls import Resolver404, resolve

from .helpers import ALICE, client_for, make_user

URL = '/api/v1/bitchat/messages/media/upload/'


class MediaUploadTests(TestCase):
    def setUp(self):
        self.alice = client_for(make_user(ALICE, '00000001'))
        p = patch('apps.messaging.views.upload_file', return_value='https://x/1')
        self.upload = p.start()
        self.addCleanup(p.stop)

    def send(self, client, size=10):
        return client.post(URL, {'media': SimpleUploadedFile('m.bin', b'x' * size)})

    def test_upload(self):
        self.assertEqual(self.send(self.alice).json(), {'url': 'https://x/1'})
        # Cloudinary must not try to read it as a picture or a recording.
        self.assertEqual(self.upload.call_args.kwargs['resource_type'], 'raw')
        self.assertEqual(self.upload.call_args.kwargs['owner'], ALICE)

    def test_refusals(self):
        self.assertEqual(self.send(self.client).status_code, 401)
        self.assertEqual(self.alice.post(URL).status_code, 400)
        self.assertEqual(self.send(self.alice, 5 * 1024 * 1024 + 1).status_code, 413)
        self.upload.assert_not_called()

    def test_nothing_can_be_uploaded_the_old_unencrypted_way(self):
        for kind in ('image', 'audio'):
            with self.assertRaises(Resolver404):
                resolve(URL.replace('media', kind))
