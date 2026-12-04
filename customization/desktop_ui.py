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
    from winter_mode import apply as apply_winter_mode
    apply_winter_mode(root)
    from device_menu import apply as apply_device_menu
    apply_device_menu(root)
    if (root/'src/platform/mod.rs').exists():
        from daily_password import apply as apply_daily_password
        apply_daily_password(root)
        from headless_cursor import apply as apply_headless_cursor
        apply_headless_cursor(root)
