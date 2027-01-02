import logging
from datetime import timedelta
from pathlib import Path
from decouple import Csv, config

BASE_DIR = Path(__file__).resolve().parent.parent

SECRET_KEY = config('SECRET_KEY')
DEBUG = config('DEBUG', default=False, cast=bool)
ALLOWED_HOSTS = config('ALLOWED_HOSTS', default='localhost,127.0.0.1', cast=Csv())

INSTALLED_APPS = [
    'django.contrib.admin',
    'django.contrib.auth',
    'django.contrib.contenttypes',
    'django.contrib.sessions',
    'django.contrib.messages',
    'django.contrib.staticfiles',

    # Third-party
    'rest_framework',
    'rest_framework_simplejwt',
    'rest_framework_simplejwt.token_blacklist',
    'corsheaders',
    'channels',

    # BitChat
    'bitchat',
]

# Django Channels — in-memory layer for single-server deployment.
# Replace with RedisChannelLayer for multi-server / production scale.
CHANNEL_LAYERS = {
    'default': {
        'BACKEND': 'channels.layers.InMemoryChannelLayer',
    },
}

MIDDLEWARE = [
    'django.middleware.security.SecurityMiddleware',
    'whitenoise.middleware.WhiteNoiseMiddleware',
    'corsheaders.middleware.CorsMiddleware',
    'django.contrib.sessions.middleware.SessionMiddleware',
    'django.middleware.common.CommonMiddleware',
    'django.middleware.csrf.CsrfViewMiddleware',
    'django.contrib.auth.middleware.AuthenticationMiddleware',
    'django.contrib.messages.middleware.MessageMiddleware',
    'django.middleware.clickjacking.XFrameOptionsMiddleware',
]

ROOT_URLCONF = 'bitchat_api.urls'

TEMPLATES = [
    {
        'BACKEND': 'django.template.backends.django.DjangoTemplates',
        'DIRS': [],
        'APP_DIRS': True,
        'OPTIONS': {
            'context_processors': [
                'django.template.context_processors.request',
                'django.contrib.auth.context_processors.auth',
                'django.contrib.messages.context_processors.messages',
            ],
        },
    },
]

WSGI_APPLICATION = 'bitchat_api.wsgi.application'
ASGI_APPLICATION = 'bitchat_api.asgi.application'

_database_url = config('DATABASE_URL', default='')

if _database_url:
    # Render / cloud: single DATABASE_URL env var (auto-injected by Render when you
    # attach a PostgreSQL database). CONN_MAX_AGE reuses connections across requests
    # instead of opening a new one per request — critical on Render's connection limits.
    import dj_database_url
    DATABASES = {
        'default': dj_database_url.parse(
            _database_url,
            conn_max_age=600,
            conn_health_checks=True,
        )
    }
elif config('DB_ENGINE', default='sqlite') == 'postgresql':
    # Manual PostgreSQL config via individual env vars (self-hosted / local Docker)
    DATABASES = {
        'default': {
            'ENGINE': 'django.db.backends.postgresql',
            'NAME': config('DB_NAME'),
            'USER': config('DB_USER'),
            'PASSWORD': config('DB_PASSWORD'),
            'HOST': config('DB_HOST', default='localhost'),
            'PORT': config('DB_PORT', default='5432'),
            'CONN_MAX_AGE': 600,
            'CONN_HEALTH_CHECKS': True,
        }
    }
else:
    # Default: SQLite — zero setup, perfect for local development only
    DATABASES = {
        'default': {
            'ENGINE': 'django.db.backends.sqlite3',
            'NAME': BASE_DIR / 'db.sqlite3',
        }
    }

LANGUAGE_CODE = 'en-us'
TIME_ZONE = 'UTC'
USE_I18N = True
USE_TZ = True

STATIC_URL = 'static/'
STATIC_ROOT = BASE_DIR / 'staticfiles'
STATICFILES_STORAGE = 'whitenoise.storage.CompressedManifestStaticFilesStorage'
MEDIA_URL = '/media/'
MEDIA_ROOT = BASE_DIR / 'media'

FILE_UPLOAD_MAX_MEMORY_SIZE = 10485760   # 10 MB (profile pictures only)
DATA_UPLOAD_MAX_MEMORY_SIZE = 10485760

# CORS
CORS_ALLOWED_ORIGINS = config('CORS_ALLOWED_ORIGINS', default='', cast=Csv())
if DEBUG:
    CORS_ALLOW_ALL_ORIGINS = True

CORS_ALLOW_HEADERS = [
    'accept',
    'accept-encoding',
    'authorization',
    'content-type',
    'origin',
    'user-agent',
    'x-requested-with',
]

REST_FRAMEWORK = {
    'DEFAULT_AUTHENTICATION_CLASSES': [
        'rest_framework_simplejwt.authentication.JWTAuthentication',
    ],
    'DEFAULT_PERMISSION_CLASSES': [
        'rest_framework.permissions.IsAuthenticated',
    ],
    'DEFAULT_THROTTLE_CLASSES': [
        'rest_framework.throttling.AnonRateThrottle',
        'rest_framework.throttling.UserRateThrottle',
    ],
    'DEFAULT_THROTTLE_RATES': {
        'anon': '60/minute',
        'user': '300/minute',
    },
}

SIMPLE_JWT = {
    'ACCESS_TOKEN_LIFETIME': timedelta(hours=1),
    'REFRESH_TOKEN_LIFETIME': timedelta(days=30),
    'ROTATE_REFRESH_TOKENS': True,
    'BLACKLIST_AFTER_ROTATION': True,
    'ALGORITHM': 'HS256',
    'SIGNING_KEY': SECRET_KEY,
    'USER_ID_FIELD': 'id',
    'USER_ID_CLAIM': 'user_id',
    'AUTH_TOKEN_CLASSES': ('rest_framework_simplejwt.tokens.AccessToken',),
}

DEFAULT_AUTO_FIELD = 'django.db.models.BigAutoField'

# ── S3-compatible file storage (AWS S3, Cloudflare R2, Backblaze B2, MinIO) ───
# Used when the bucket and both keys are set. Keep the bucket private.
# S3_ENDPOINT_URL stays empty for AWS itself.
def _pasted(name):
    """Without the spaces, line breaks or quotes that copying can bring along."""
    return config(name, default='').strip().strip('"\'').strip()


S3_ENDPOINT_URL = _pasted('S3_ENDPOINT_URL')
S3_BUCKET       = _pasted('S3_BUCKET')
S3_ACCESS_KEY   = _pasted('S3_ACCESS_KEY')
S3_SECRET_KEY   = _pasted('S3_SECRET_KEY')
S3_REGION       = _pasted('S3_REGION') or 'us-east-1'

# ── Cloudinary (file storage for images, audio, profile pictures) ─────────────
# Set these three env vars in Render dashboard (or .env for local dev).
# With S3 set too, new files go there and here only if that fails.
# With neither the app falls back to local disk (dev only — not safe for production).
CLOUDINARY_CLOUD_NAME = config('CLOUDINARY_CLOUD_NAME', default='')
CLOUDINARY_API_KEY    = config('CLOUDINARY_API_KEY',    default='')
CLOUDINARY_API_SECRET = config('CLOUDINARY_API_SECRET', default='')
# Half filled in, or still the values from .env.example: nothing can have been
# stored there. Left on, it would also make deleting an account impossible.
if not all(v and not v.startswith('your-') for v in (
        CLOUDINARY_CLOUD_NAME, CLOUDINARY_API_KEY, CLOUDINARY_API_SECRET)):
    CLOUDINARY_CLOUD_NAME = ''

if CLOUDINARY_CLOUD_NAME:
    import cloudinary
    cloudinary.config(
        cloud_name=CLOUDINARY_CLOUD_NAME,
        api_key=CLOUDINARY_API_KEY,
        api_secret=CLOUDINARY_API_SECRET,
        secure=True,          # always return https:// URLs
    )

# ── Call relay (TURN) ─────────────────────────────────────────────────────────
# Carries calls between phones that can't reach each other directly. Signed-in
# phones get a login that expires, see apps/calls/relay.py.
TURN_DOMAIN = _pasted('TURN_DOMAIN')
TURN_API_KEY = _pasted('TURN_API_KEY')
# The only relay in Metered's free plan.
TURN_URLS = config('TURN_URLS', cast=Csv(), default=(
    'turn:standard.relay.metered.ca:80,'
    'turn:standard.relay.metered.ca:80?transport=tcp,'
    'turn:standard.relay.metered.ca:443,'
    'turns:standard.relay.metered.ca:443?transport=tcp'))
# Tell a phone its own address. Two companies, in case one is down.
STUN_URLS = config('STUN_URLS', cast=Csv(), default=(
    'stun:stun.relay.metered.ca:80,stun:stun.cloudflare.com:3478'))
# It logs every address it calls, and the key is part of Metered's.
logging.getLogger('httpx').setLevel(logging.WARNING)

# ── Error tracking (Sentry) ───────────────────────────────────────────────────
# Set SENTRY_DSN in Render environment variables.
# Leave unset locally — Sentry is silent when DSN is absent.
SENTRY_DSN = config('SENTRY_DSN', default='')

if SENTRY_DSN:
    import sentry_sdk
    from sentry_sdk.integrations.django import DjangoIntegration
    from sentry_sdk.integrations.httpx import HttpxIntegration

    sentry_sdk.init(
        dsn=SENTRY_DSN,
        integrations=[DjangoIntegration()],
        # Would report the addresses we call, with the call relay's key.
        disabled_integrations=[HttpxIntegration()],
        traces_sample_rate=0.1,   # capture 10% of requests for performance data
        send_default_pii=False,   # never send user PII — privacy-first app
        environment='production' if not DEBUG else 'development',
    )
