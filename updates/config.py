"""Validated, opt-in configuration for the StatusDesk update channel."""
import re
from urllib.parse import urlsplit


def validate(raw, version='1.5.0', platform='windows'):
    import json
    if raw in (None, ''):
        return None
    value = json.loads(raw) if isinstance(raw, str) else raw
    fields = {'base_url', 'product', 'channel', 'revision'}
    if not isinstance(value, dict) or set(value) != fields:
        raise ValueError('Update configuration requires base_url, product, channel and revision')
    if version not in ('1.5.0', '1.5.1', '1.5.3') or platform not in ('windows', 'windows-x86'):
        raise ValueError('Updates currently support RustDesk 1.5.0/1.5.1/1.5.3 / Windows x64 and x86 only')
    if any(not isinstance(value[field], str) for field in fields - {'revision'}):
        raise ValueError('Update configuration text fields must be strings')
    url = urlsplit(value['base_url'])
    if (url.scheme != 'https' or not url.hostname or url.username or url.password
            or url.query or url.fragment or url.port not in (None, 443)
            or not re.fullmatch(r'https://[A-Za-z0-9.-]+(?:/[A-Za-z0-9_-]+)*', value['base_url'])):
        raise ValueError('Update base_url must be an HTTPS URL without trailing slash, credentials or query')
    for field in ('product', 'channel'):
        if not isinstance(value[field], str) or not re.fullmatch('[a-z][a-z0-9-]{0,47}', value[field]):
            raise ValueError(f'Update {field} must contain lowercase letters, digits or hyphens')
    if type(value['revision']) is not int or not 1 <= value['revision'] <= 9223372036854775807:
        raise ValueError('Update revision must be an integer between 1 and 9223372036854775807')
    return value
