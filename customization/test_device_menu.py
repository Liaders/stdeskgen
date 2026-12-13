"""Keep the shared 1.5.3 connection menu and its approval actions intact."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from device_menu import apply


class DeviceMenuTests(unittest.TestCase):
    def test_device_actions_preserve_upstream_connection_options(self):
        source = Path(__file__).resolve().parents[2]/'rustdesk'
        ref = os.environ.get('RUSTDESK_TEST_REF', 'HEAD')
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ('common.dart', 'common/widgets/peer_card.dart',
                         'desktop/pages/connection_page.dart'):
                path = root/'flutter/lib'/name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(subprocess.check_output([
                    'git', '-c', f'safe.directory={source.as_posix()}', '-C', str(source),
                    'show', ref+':flutter/lib/'+name]))
            cards = root/'flutter/lib/common/widgets/peer_card.dart'
            (root/'flutter/lib/models').mkdir()
            original = cards.read_text(encoding='utf-8')
            apply(root)
            result = cards.read_text(encoding='utf-8')
            self.assertIn('_showPeerMenu(peer.id, at: details.globalPosition)', result)
            self.assertIn('if (e.buttons != kPrimaryButton) return;', result)
            self.assertIn('if (_morePointer != e.pointer) return;', result)
            self.assertEqual(result.count('await widget.popupMenuEntryBuilder(context)'), 1)
            self.assertIn("translate(tab == PeerTabIndex.ab ? 'Rename in my address book' : 'Change device name')", result)
            shared = '_buildConnectionMenuItems(' in original
            self.assertEqual(result.count("translate('Add organization')"), 1 if shared else 5)
            self.assertEqual(result.count("translate('Copy ID')"), 1 if shared else 5)
            self.assertNotIn("'${translate('Connect')} ${peer.id}'", result)
            self.assertIn('_renameAction(BuildContext context, String id)', result)
            book = result.split('class AddressBookPeerCard extends BasePeerCard {')[1].split('class MyGroupPeerCard')[0]
            self.assertEqual(book.count('_renameAction(context, peer.id)'), 1)
            self.assertIn('if (gFFI.abModel.current.canWrite())', book.split('_renameAction(context, peer.id)')[0])
            self.assertIn("gFFI.abModel.find(id)?.alias ?? ''", book)
            self.assertIn('tab != PeerTabIndex.ab', result)
            self.assertIn('if (tab == PeerTabIndex.ab) {\n                  await gFFI.abModel.changeAlias(id: id, alias: newName);\n                }', result)
            if shared:
                start = original.index('  MenuEntryBase<String> _requestApprovalAction(')
                end = original.index('  @protected\n  MenuEntryBase<String> _connectAction(', start)
                self.assertIn(original[start:end], result)
                self.assertEqual(original.count('await _buildConnectionMenuItems(context)'),
                                 result.count('await _buildConnectionMenuItems(context)'))
            before = cards.read_bytes()
            with self.assertRaises(ValueError):
                apply(root)
            self.assertEqual(cards.read_bytes(), before)
