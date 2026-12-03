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
