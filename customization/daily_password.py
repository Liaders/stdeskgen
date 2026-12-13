"""Install the receiving client's local-midnight password policy and setting."""
from pathlib import Path


KEY = 'rdgen-daily-temporary-password'
LABEL = 'Change the one-time password at midnight instead of after each connection'


def apply(root, *, android=False):
    edits = {}

    def replace(name, old, new):
        path = root / name
        text = edits[path] if path in edits else path.read_text(encoding='utf-8')
        if text.count(old) != 1:
            raise ValueError(f'Incompatible daily password hook in {name}: {old}')
        edits[path] = text.replace(old, new)

    replace('src/lib.rs', 'pub mod common;', 'pub mod common;\nmod rdgen_daily_password;')
    replace('src/rendezvous_mediator.rs', '        crate::hbbs_http::sync::start();',
            '        tokio::spawn(crate::rdgen_daily_password::watch_midnight());\n'
            '        crate::hbbs_http::sync::start();')
    conn = 'src/server/connection.rs'
    replace(conn, """        // One-time means gone once it has let a peer in, not once that peer
        // leaves. This session's later logins come in on the password the
        // session remembers, so they are not affected.
        password::update_temporary_password();""", """        if crate::rdgen_daily_password::enabled() {
            self.check_update_temporary_password(true);
        } else {
            crate::rdgen_daily_password::update_temporary_password();
        }""")
    for var in ['current_password', 'new_password', 'password']:
        replace(conn, f'let {var} = password::temporary_password();',
                f'let {var} = crate::rdgen_daily_password::temporary_password();')
    replace(conn, '        password::update_temporary_password();',
            '        crate::rdgen_daily_password::update_temporary_password();')
    replace('src/ui_interface.rs', 'use hbb_common::password_security;',
            'use crate::rdgen_daily_password as password_security;')
    replace('src/ipc.rs', 'password_security as password, ', '')
    replace('src/ipc.rs', 'Some(password::temporary_password())',
            'Some(crate::rdgen_daily_password::temporary_password())')
    replace('src/ipc.rs', 'password::update_temporary_password();',
            'crate::rdgen_daily_password::update_temporary_password();')

    home = ('flutter/lib/mobile/pages/server_page.dart' if android else
            'flutter/lib/desktop/pages/desktop_home_page.dart')
    label = "translate('One-time Password')" if android else 'translate("One-time Password")'
    replace(home, label, f"translate(bind.mainGetOptionSync(key: '{KEY}') == 'N' ? 'One-time Password' : 'Temporary device password')")
    if android:
        anchor = '    final List<AbstractSettingsTile> shareScreenTiles = ['
        replace('flutter/lib/mobile/pages/settings_page.dart', anchor, anchor + f"""
      SettingsTile.switchTile(
        title: Text(translate('{LABEL}')),
        initialValue: mainGetBoolOptionSync('{KEY}'),
        onToggle: isOptionFixed('{KEY}') ? null : (value) async {{
          await mainSetBoolOption('{KEY}', value);
          if (mounted) setState(() {{}});
        }},
      ),""")
    else:
        anchor = '            if (usePassword) numericOneTimePassword,'
        replace('flutter/lib/desktop/pages/desktop_setting_page.dart', anchor, anchor + f"""
            if (usePassword)
              _OptionCheckBox(context, '{LABEL}', '{KEY}',
                  enabled: tmpEnabled && !locked),""")
    anchor = '        ("One-time password length",'
    replace('src/lang/ru.rs', anchor,
            '        ("Temporary device password", "Временный пароль"),\n'
            f'        ("{LABEL}", "Менять одноразовый пароль в полночь вместо смены после каждого подключения"),\n' + anchor)
    edits[root / 'src/rdgen_daily_password.rs'] = Path(__file__).with_suffix('.rs').read_text(encoding='utf-8')
    for path, content in edits.items():
        path.write_text(content, encoding='utf-8')
