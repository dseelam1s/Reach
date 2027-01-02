from unittest.mock import patch
from urllib.parse import parse_qs, unquote, urlsplit
from xml.sax.saxutils import escape

from botocore.awsrequest import AWSResponse
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import SimpleTestCase, TestCase, override_settings

from apps import s3
from bitchat.models import BitChatIdentity
from bitchat_api.settings import _pasted

from .helpers import ALICE, BOB, client_for, make_user

API = '/api/v1/bitchat/'
S3 = dict(S3_ENDPOINT_URL='https://s3.test', S3_BUCKET='reach', S3_ACCESS_KEY='id',
          S3_SECRET_KEY='very-secret', S3_REGION='auto')


class _Raw:
    def __init__(self, body):
        self.body = body

    def stream(self, *args, **kwargs):
        yield self.body


class FakeS3:
    """Answers what boto3 really sends, two files to a page."""

    def __init__(self):
        self.files, self.types, self.down = {}, {}, False

    def send(self, request):
        url = urlsplit(request.url)
        assert url.netloc == 's3.test'
        bucket, _, key = unquote(url.path).lstrip('/').partition('/')
        assert bucket == 'reach'
        if self.down:
            return AWSResponse(request.url, 403, {}, _Raw(b''))
        body = b''
        if request.method == 'PUT':
            self.files[key] = request.body.read()
            kind = request.headers['Content-Type']
            self.types[key] = kind.decode() if isinstance(kind, bytes) else kind
        elif request.method == 'DELETE':
            self.files.pop(key)
        else:
            query = parse_qs(url.query)
            start = query.get('marker', [''])[0]
            keys = sorted(k for k in self.files
                          if k.startswith(query['prefix'][0]) and k > start)
            body = '<ListBucketResult><IsTruncated>{}</IsTruncated>{}</ListBucketResult>'.format(
                str(len(keys) > 2).lower(),
                ''.join(f'<Contents><Key>{escape(k)}</Key></Contents>' for k in keys[:2])).encode()
        return AWSResponse(request.url, 200, {}, _Raw(body))


class PastedKeyTests(SimpleTestCase):
    def test_spaces_and_quotes_around_a_pasted_key_are_dropped(self):
        for pasted in ('K005/a+b', ' K005/a+b\n', '"K005/a+b"', "'K005/a+b' "):
            with patch.dict('os.environ', S3_SECRET_KEY=pasted):
                self.assertEqual(_pasted('S3_SECRET_KEY'), 'K005/a+b')

    def test_the_log_shows_lengths_but_not_the_keys(self):
        s3._make_storage.cache_clear()
        self.addCleanup(s3._make_storage.cache_clear)
        with self.assertLogs('apps.s3', 'WARNING') as log:
            s3._make_storage('https://s3.test', 'reach', 'my-id', 'very-secret', 'auto')
        self.assertIn('key ID has 5 characters, secret key has 11', log.output[0])
        self.assertNotIn('very-secret', log.output[0])


@override_settings(**S3)
class S3Tests(TestCase):
    def setUp(self):
        self.s3 = FakeS3()
        p = patch('botocore.httpsession.URLLib3Session.send', side_effect=self.s3.send)
        p.start()
        self.addCleanup(p.stop)
        self.alice = client_for(make_user(ALICE, '00000001'))
        self.bob = client_for(make_user(BOB, '00000002'))

    def send(self, client, data=b'scrambled'):
        return client.post(API + 'messages/media/upload/',
                           {'media': SimpleUploadedFile('m.html', data, 'text/html')})

    def test_a_file_can_be_fetched_through_its_permanent_address(self):
        url = self.send(self.alice).json()['url']
        (key, data), = self.s3.files.items()
        self.assertEqual(data, b'scrambled')
        self.assertEqual(self.s3.types[key], 'application/octet-stream')
        self.assertNotIn(ALICE, url)
        self.assertTrue(url.startswith('https://testserver/files/'), url)

        # The other phone isn't signed in for this.
        res = self.client.get(urlsplit(url).path)
        self.assertEqual(res.status_code, 302)
        target = urlsplit(res['Location'])
        self.assertEqual((target.netloc, target.path), ('s3.test', f'/reach/{key}'))
        self.assertEqual(parse_qs(target.query)['X-Amz-Expires'], ['3600'])
        self.assertNotIn('very-secret', res['Location'])

    def test_profile_picture_keeps_its_type(self):
        res = self.alice.post(API + 'profile/upload-picture/', {
            'image': SimpleUploadedFile('p.png', b'png', 'image/png')})
        self.assertEqual(list(self.s3.types.values()), ['image/png'])
        self.assertEqual(BitChatIdentity.objects.get(pubkey=ALICE).profile_picture_url,
                         res.json()['url'])

    def test_deleting_an_account_deletes_only_its_files(self):
        for _ in range(5):
            self.send(self.alice)
        self.send(self.bob, b'bob')
        self.assertEqual(self.alice.delete(API + 'account/').status_code, 200)
        self.assertEqual(list(self.s3.files.values()), [b'bob'])

    def test_account_stays_if_files_cannot_be_deleted(self):
        self.send(self.alice)
        self.s3.down = True
        with self.assertLogs('apps.account.views', 'ERROR'):
            self.assertEqual(self.alice.delete(API + 'account/').status_code, 503)
        self.assertTrue(BitChatIdentity.objects.filter(pubkey=ALICE).exists())

    def test_failure_is_reported_without_cloudinary(self):
        self.s3.down = True
        self.assertEqual(self.send(self.alice).status_code, 500)

    @override_settings(CLOUDINARY_CLOUD_NAME='x')
    def test_cloudinary_steps_in_when_s3_fails(self):
        sent = []

        def cloudinary(file, **kwargs):
            sent.append(file.read())
            return {'secure_url': 'https://cloudinary.test/1'}

        with patch('cloudinary.uploader.upload', side_effect=cloudinary):
            self.send(self.alice)
            self.assertEqual(sent, [])  # S3 comes first
            self.s3.down = True
            with self.assertLogs('apps.common', 'ERROR'):
                res = self.send(self.alice)
        self.assertEqual(res.json(), {'url': 'https://cloudinary.test/1'})
        self.assertEqual(sent, [b'scrambled'])  # all of it

    @override_settings(CLOUDINARY_CLOUD_NAME='x')
    def test_deleting_an_account_clears_both_storages(self):
        self.send(self.alice)
        with patch('cloudinary.api.delete_resources_by_tag', return_value={}) as by_tag:
            self.assertEqual(self.alice.delete(API + 'account/').status_code, 200)
        self.assertEqual(self.s3.files, {})
        self.assertEqual(by_tag.call_count, 3)

    @override_settings(S3_SECRET_KEY='', CLOUDINARY_CLOUD_NAME='x')
    def test_cloudinary_alone_works_as_before(self):
        with patch('cloudinary.uploader.upload', return_value={'secure_url': 'https://c/1'}):
            self.assertEqual(self.send(self.alice).json(), {'url': 'https://c/1'})
        self.assertEqual(self.s3.files, {})
        self.assertEqual(self.client.get('/files/a/media/b').status_code, 404)
