"""Stage the shared account header and only explicitly requested Slim UI."""
from desktop_account import apply as apply_account


def apply(root, profile=None):
    profile = profile or {}
    if 'slim_ui' in profile and type(profile['slim_ui']) is not bool:
        raise ValueError('slim_ui must be boolean')
    from peer_password_menu import apply as apply_password_menu
    apply_password_menu(root)
    if profile.get('slim_ui', False):
        from slim_ui import apply as apply_slim_ui
        apply_slim_ui(root)
    apply_account(root)
    home = root/'flutter/lib/desktop/pages/desktop_home_page.dart'
    text = home.read_text(encoding='utf-8')
    tip = '''          SizedBox(
            height: 10.0,
          ),
          if (!isOutgoingOnly)
            Text(
              translate("desk_tip"),
              overflow: TextOverflow.clip,
              style: Theme.of(context).textTheme.bodySmall,
            ),'''
    if text.count(tip) != 1:
        raise ValueError('Incompatible desktop description')
    text = text.replace(tip, '')
    anchor = '    super.initState();'
    if text.count(anchor) != 1:
        raise ValueError('Incompatible desktop startup')
    text = text.replace(anchor, anchor + '''
    if (bind.mainGetLocalOption(key: 'rdgen-window-default-v1') != 'Y') {
      () async {
        await bind.mainSetLocalOption(key: kOptionOpenNewConnInTabs, value: 'N');
        await bind.mainSetLocalOption(key: 'rdgen-window-default-v1', value: 'Y');
      }();
    }''')
    home.write_text(text, encoding='utf-8')
    from winter_mode import apply as apply_winter_mode
    apply_winter_mode(root)
    from device_menu import apply as apply_device_menu
    apply_device_menu(root)
    from device_password import apply as apply_passwords
    apply_passwords(root)
    from remote_session_lifecycle import apply as apply_session_lifecycle
    apply_session_lifecycle(root)
    if (root/'src/platform/mod.rs').exists():
        from daily_password import apply as apply_daily_password
        apply_daily_password(root)
        from headless_cursor import apply as apply_headless_cursor
        apply_headless_cursor(root)
