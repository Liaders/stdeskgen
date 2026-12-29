"""Exercise the desktop constructor entry point and the subsequent ARM64 source patch."""
import base64
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import tomllib
import unittest


class ProductionSourceTests(unittest.TestCase):
    def test_prepare_and_stamp_source_in_build_order(self):
        tools = Path(__file__).resolve().parent
        repo = tools.parents[1] / 'rustdesk'
        ref = os.environ.get('RUSTDESK_TEST_REF', 'HEAD')
        archive = subprocess.check_output([
            'git', '-c', f'safe.directory={repo.as_posix()}', '-C', str(repo),
            'archive', ref, 'src', 'flutter', 'libs/portable', 'Cargo.toml',
            'build.rs', 'build.py', '.github/patches',
        ])
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with tarfile.open(fileobj=io.BytesIO(archive)) as source:
                source.extractall(root, filter='data')
            base = tomllib.loads((root / 'Cargo.toml').read_text(encoding='utf-8'))['package']['version']
            profile = json.dumps({'schema_version': 1, 'accent': '#EF7F1A', 'slim_ui': True,
                                  'navigation': 'text', 'organizations': True, 'colleagues': True,
                                  'device_names': True, 'resizable_panels': True})
            env = dict(os.environ, RUNNER_TEMP=directory, ui_profile_b64=base64.b64encode(profile.encode()).decode())
            subprocess.run([sys.executable, str(tools / 'prepare_local_source.py'), '--version', base],
                           env=env, cwd=root, check=True)
            subprocess.run([sys.executable, str(tools / 'apply_version.py'), '--source', '.',
                            '--base-version', base, '--display-version', base + '.1'], cwd=root, check=True)
            ffi = (root/'src/flutter_ffi.rs').read_text(encoding='utf-8')
            self.assertEqual(ffi.count('static RDGEN_CONFIRMATION:'), 1)
            self.assertIn('RDGEN_CONFIRMATION.lock().unwrap().clear()', ffi)
            self.assertIn('rdgen-confirmation-cas:', ffi)
            self.check_confirmation_store(root, tools)
            self.assertNotIn('rdgen-password-grant', (root/'flutter/lib/utils/multi_window_manager.dart').read_text(encoding='utf-8'))
            connection = (root/'src/server/connection.rs').read_text(encoding='utf-8')
            self.assertEqual(connection.count('self.rdgen_password_verified = true;'), 1)
            accepted = connection.index('self.rdgen_password_verified = true;')
            self.assertIn('if !self.validate_password(', connection[accepted-650:accepted])
            self.assertIn('if self.rdgen_password_verified && matches!(self.conn_audit_primary_auth,', connection)
            self.assertIn('self.rdgen_password_verified = false;\n        self.lr = lr.clone();', connection)
            self.check_daily_password(root, tools)
            if base != '1.5.3':
                return
            # The upstream patch finishes with git diff; the fixture is an archive.
            subprocess.run(['git', 'init', '-q'], cwd=root, check=True)
            bash = (shutil.which('bash') if os.name != 'nt' else
                    str(Path(os.environ['ProgramFiles']) / 'Git/bin/bash.exe'))
            subprocess.run([bash, '.github/patches/apply_flutter_3.44_source_patches.sh'], cwd=root, check=True)
            common = (root / 'flutter/lib/common.dart').read_text(encoding='utf-8')
            self.assertIn('dialogTheme: DialogThemeData(', common)
            self.assertIn('return rdgenWithWorkGroupOrigin(context, () async {', common)

    def check_confirmation_store(self, root, tools):
        module = root / 'src/rdgen_confirmation_store.rs'
        self.assertEqual(module.read_text(encoding='utf-8'), (tools / 'password_confirmation_store.rs').read_text(encoding='utf-8'))
        if not shutil.which('cargo'):
            return
        crate = root / 'confirmation-check'
        crate.mkdir()
        shutil.copyfile(module, crate / 'lib.rs')
        (crate / 'Cargo.toml').write_text('''[package]
name = "confirmation-store-check"
version = "0.1.0"
edition = "2021"
[workspace]
[lib]
path = "lib.rs"
[dependencies]
serde_json = "1"
''', encoding='utf-8')
        subprocess.run(['cargo', 'test', '--quiet'], cwd=crate, check=True, timeout=180)

    def check_daily_password(self, root, tools):
        source = (root / 'src/server/connection.rs').read_text(encoding='utf-8')
        auth = source.index('        if crate::rdgen_daily_password::enabled()')
        counter = source.index('    fn check_update_temporary_password(')
        harness = (tools / 'daily_password_test.rs').read_text(encoding='utf-8')
        auth_end = source.index('        // Releases the budget', auth)
        counter_end = source.index('    fn validate_password(', counter)
        harness = harness.replace('// GENERATED_AUTHORIZATION', source[auth:auth_end])
        harness = harness.replace('// GENERATED_FAILURE_COUNTER', source[counter:counter_end])
        self.assertIn('self.check_update_temporary_password(true)', harness)
        self.assertIn('if state.failures < MAX_CONSECUTIVE_FAILURES', harness)
        if not shutil.which('cargo') and not os.environ.get('CI'):
            return
        crate = root / 'password-check'
        crate.mkdir()
        shutil.copyfile(root / 'src/rdgen_daily_password.rs', crate / 'policy.rs')
        (crate / 'lib.rs').write_text(harness, encoding='utf-8')
        (crate / 'Cargo.toml').write_text('''[package]
name = "daily-password-check"
version = "0.1.0"
edition = "2021"
[workspace]
[lib]
path = "lib.rs"
[dependencies]
chrono = "0.4"
tokio = { version = "1", features = ["time"] }
lazy_static = "1"
log = "0.4"
''', encoding='utf-8')
        subprocess.run(['cargo', 'test', '--quiet'], cwd=crate, check=True, timeout=180)
