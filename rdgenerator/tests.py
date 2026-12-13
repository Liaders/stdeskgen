import base64
import json
from unittest.mock import patch

from django.test import SimpleTestCase, override_settings

from .views import generate_custom_client


@override_settings(LOCAL_GITHUB_BUILD=True, SH_SECRET='unused-test-secret')
class WebSocketApiSettingsTests(SimpleTestCase):
    def test_old_full_build_is_rejected_before_dispatch(self):
        for platform in ('windows', 'linux', 'macos', 'android'):
            with self.subTest(platform=platform), patch('rdgenerator.views.dispatch_local') as dispatch:
                result = generate_custom_client({'platform': platform, 'version': '1.5.1'}, 'http://localhost')
                self.assertEqual(result['status_code'], 400)
                dispatch.assert_not_called()

    @patch('rdgenerator.views.dispatch_local', return_value={'success': True})
    def test_api_option_in_generated_client_profile(self, dispatch):
        api = 'https://desk.example.test'
        other = 'https://other.example.test'
        cases = [
            ({}, None, None),
            ({'apiServer': api}, api, None),
            ({'apiServer': api, 'defaultManual': f'api-server={other}'}, other, None),
            ({'apiServer': api, 'overrideManual': f'api-server={other}'}, api, other),
            ({'apiServer': api, 'direction': 'incoming', 'permissionsDorO': 'override'}, api, api),
        ]
        for extra, default, forced in cases:
            with self.subTest(extra=extra):
                result = generate_custom_client(
                    {'version': '1.5.3', 'exename': 'Test', **extra},
                    'http://127.0.0.1:8765',
                )
                self.assertTrue(result['success'])
                profile = json.loads(base64.b64decode(dispatch.call_args.args[0]['custom']))
                self.assertEqual(profile['default-settings'].get('api-server'), default)
                self.assertEqual(profile['override-settings'].get('api-server'), forced)
