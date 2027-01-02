"""Photos and voice notes in any S3-compatible storage (AWS, R2, B2, MinIO...).

The bucket stays private. Messages and profiles hold a permanent address on
this server, which forwards to a signed address that soon expires.
"""
import logging
import uuid
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache

from django.conf import settings
from django.core.files.base import ContentFile
from django.http import HttpResponse, HttpResponseRedirect
from django.urls import reverse
from django.views.decorators.http import require_safe

logger = logging.getLogger(__name__)

_ROOT = 'bitchat'
_LINK_SECONDS = 3600


def enabled() -> bool:
    return bool(settings.S3_BUCKET and settings.S3_ACCESS_KEY and settings.S3_SECRET_KEY)


def _storage():
    return _make_storage(settings.S3_ENDPOINT_URL, settings.S3_BUCKET, settings.S3_ACCESS_KEY,
                         settings.S3_SECRET_KEY, settings.S3_REGION)


@lru_cache(maxsize=1)
def _make_storage(endpoint, bucket, access_key, secret_key, region):
    from botocore.config import Config
    from storages.backends.s3 import S3Storage
    # Shows a key that was cut off or mixed up, without showing the key.
    logger.warning('File storage: key ID has %d characters, secret key has %d',
                   len(access_key), len(secret_key))
    return S3Storage(
        endpoint_url=endpoint or None,
        bucket_name=bucket,
        access_key=access_key,
        secret_key=secret_key,
        region_name=region,
        default_acl=None,
        querystring_auth=True,
        querystring_expire=_LINK_SECONDS,
        client_config=Config(
            signature_version='s3v4',
            s3={'addressing_style': 'path'},
            # Not every provider knows the newer checksum headers.
            request_checksum_calculation='when_required',
            response_checksum_validation='when_required',
            connect_timeout=5,
            read_timeout=15,
            retries={'total_max_attempts': 2},
        ),
    )


def upload(data: bytes, content_type: str, folder: str, owner_tag: str, request) -> str:
    """Store a file and return its permanent address. Raises if that fails."""
    content = ContentFile(data)
    content.content_type = content_type
    name = uuid.uuid4().hex
    # The owner comes first, so an account's files can be found and deleted.
    _storage().save(f'{_ROOT}/{owner_tag}/{folder}/{name}', content)
    path = reverse('stored_file', args=[owner_tag, folder, name])
    # Render ends HTTPS before the request gets here, so it looks like http.
    scheme = request.scheme if settings.DEBUG else 'https'
    return f'{scheme}://{request.get_host()}{path}'


def delete_all(owner_tag: str) -> None:
    """Delete everything stored for an owner. Raises if any file is refused."""
    bucket = _storage().bucket
    client = bucket.meta.client
    # One by one: not every provider supports the bulk call's checksums.
    with ThreadPoolExecutor(8) as pool:
        list(pool.map(
            lambda f: client.delete_object(Bucket=bucket.name, Key=f.key),
            bucket.objects.filter(Prefix=f'{_ROOT}/{owner_tag}/')))


@require_safe
def stored_file(request, owner_tag, folder, name):
    """Open to anyone with the address, which can't be guessed. Photos and
    voice notes are encrypted; profile pictures are public anyway."""
    if not enabled():
        return HttpResponse(status=404)
    response = HttpResponseRedirect(_storage().url(f'{_ROOT}/{owner_tag}/{folder}/{name}'))
    # Less than the signed address lasts.
    response['Cache-Control'] = f'private, max-age={_LINK_SECONDS // 2}'
    return response
