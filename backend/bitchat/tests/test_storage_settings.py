import os
import subprocess
import sys

from django.conf import settings
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import SimpleTestCase, override_settings

from apps.common import upload_file


class StorageSettingsTests(SimpleTestCase):
    def _cloud_name(self, name, key, secret):
        env = dict(os.environ, SECRET_KEY='x', DATABASE_URL='', SENTRY_DSN='',
                   CLOUDINARY_CLOUD_NAME=name, CLOUDINARY_API_KEY=key,
                   CLOUDINARY_API_SECRET=secret)
        return subprocess.run(
            [sys.executable, '-c',
             'from bitchat_api import settings; print(settings.CLOUDINARY_CLOUD_NAME)'],
            cwd=settings.BASE_DIR, env=env, capture_output=True, text=True,
            check=True).stdout.strip()

    def test_cloudinary_needs_real_values(self):
        self.assertEqual(self._cloud_name('reach', '123', 'abc'), 'reach')
        self.assertEqual(self._cloud_name('reach', '123', ''), '')
        self.assertEqual(
            self._cloud_name('your-cloud-name', 'your-api-key', 'your-api-secret'), '')

    @override_settings(CLOUDINARY_CLOUD_NAME='', S3_BUCKET='', DEBUG=False)
    def test_no_storage_is_a_failure_not_a_lost_file(self):
        with self.assertRaises(RuntimeError):
            upload_file(SimpleUploadedFile('m.bin', b'x'), 'media', 'me', None)
