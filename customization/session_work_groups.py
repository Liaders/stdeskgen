"""Thin Flutter hooks for the Console whole-session work-group API (no Sciter)."""
import json
from pathlib import Path


def apply(root, desktop=True):
    if not desktop:
        from session_work_groups_legacy import apply as apply_legacy
        return apply_legacy(root, desktop=False)
    edits = {}
    path = root/'flutter/lib/models/model.dart'
    source = path.read_text(encoding='utf-8')

    def replace(old, new):
        nonlocal source
        if source.count(old) != 1:
            raise ValueError('Incompatible session work-group hook: '+old[:100])
        source = source.replace(old, new, 1)

    replace("import 'dart:async';", "import 'dart:async';\nimport 'rdgen_session_work_groups.dart';\nimport 'rdgen_session_work_groups_ui.dart';\nimport 'rdgen_session_organization.dart';")
    replace('  void _queryAuditGuid(String peerId) async {', '''  String? _rdgenWorkGroupConnectionId;
  int? rdgenPreferredWorkGroupId;
  bool rdgenPreflightDone = false;
  final rdgenOrganization = RdgenSessionOrganization();

  WorkGroupSession? _rdgenCaptureWorkGroup(String peerId) {
    if (bind.isDisableAccount()) { rdgenOrganization.markUnavailable(); return null; }
    final token = bind.mainGetLocalOption(key: 'access_token');
    final url = bind.sessionGetAuditServerSync(sessionId: sessionId, typ: 'conn/active');
    final connectionId = bind.sessionGetConnSessionId(sessionId: sessionId);
    final uri = Uri.tryParse(url);
    if (token.isEmpty || uri == null || url.isEmpty || connectionId.isEmpty ||
        connectionId == '0') { rdgenOrganization.markUnavailable(); return null; }
    if (_rdgenWorkGroupConnectionId == connectionId) return null;
    _rdgenWorkGroupConnectionId = connectionId;
    final connectionType = switch (parent.target?.connType) {
      ConnType.fileTransfer => 1,
      ConnType.portForward => 2,
      ConnType.rdp => 2,
      ConnType.viewCamera => 3,
      ConnType.terminal => 4,
      _ => 0,
    };
    return WorkGroupSession(uri, peerId, connectionId, connectionType, token,
      (method, uri, capturedToken, body) async {
        final headers = {'Authorization': 'Bearer $capturedToken', 'Content-Type': 'application/json', 'Accept': 'application/json'};
        final response = method == 'PUT'
            ? await http.put(uri, headers: headers, body: body)
            : method == 'POST' ? await http.post(uri, headers: headers, body: body)
            : await http.get(uri, headers: headers);
        return WorkGroupReply(response.statusCode, response.body,
            retryAfter: response.headers['retry-after']);
      }, () => !bind.isDisableAccount() &&
          bind.mainGetLocalOption(key: 'access_token') == token,
      preferredGroupId: rdgenPreferredWorkGroupId);
  }

  void _queryAuditGuid(String peerId) async {''')
    replace('  handlePeerInfo(Map<String, dynamic> evt, String peerId, bool isCache) async {', '''  handlePeerInfo(Map<String, dynamic> evt, String peerId, bool isCache) async {
    // Capture before this handler awaits anything; reconnects have different IDs.
    final workGroup = _rdgenCaptureWorkGroup(peerId);''')
    replace('''    if (!isCache) {
      tryUseAllMyDisplaysForTheRemoteSession(peerId);
    }''', '''    if (!isCache) {
      tryUseAllMyDisplaysForTheRemoteSession(peerId);
    }
      final manager = parent.target?.dialogManager;
      if (workGroup != null && manager != null) {
        unawaited(rdgenOrganization.attach(workGroup, manager, () =>
            parent.target != null &&
            bind.sessionGetConnSessionId(sessionId: sessionId) == workGroup.connectionId,
            preflightDone: isCache || rdgenPreflightDone));
      }''')
    edits[path] = source
    common = root/'flutter/lib/common.dart'
    common_source = common.read_text(encoding='utf-8')
    anchor = '  void dismissAll() {'
    if common_source.count(anchor) != 1: raise ValueError('Incompatible dialog manager')
    edits[common] = common_source.replace(anchor, '''  bool get rdgenHasOpenDialogs => _dialogs.isNotEmpty;

  void dismissAllExceptTag(String tag) {
    for (final key in _dialogs.keys.toList()) {
      if (key != tag) dismissByTag(key);
    }
  }

  void dismissAll() {''', 1)
    anchor = '      dialogManager.dismissAll();\n      try {\n        await canvasModel.updateViewStyle();'
    if source.count(anchor) != 1: raise ValueError('Incompatible first-image overlay cleanup')
    edits[path] = source.replace(anchor, '''      dialogManager.dismissAllExceptTag(
          'statusdesk-work-group-${bind.sessionGetConnSessionId(sessionId: sessionId)}');
      try {
        await canvasModel.updateViewStyle();''', 1)
    for name in ['session_work_groups', 'session_work_groups_ui', 'session_organization', 'organization_choices', 'organization_api', 'organization_store', 'device_refresh', 'organization_editor']:
        edits[root/f'flutter/lib/models/rdgen_{name}.dart'] = Path(__file__).with_name(name+'.dart').read_text(encoding='utf-8')
    dialog = root/'flutter/lib/common/widgets/dialog.dart'
    dialog_source = dialog.read_text(encoding='utf-8')
    anchor = '''    {required FFI ffi, String? type, String? title, String? text}) async {
  final res = await _showConnEndAuditDialogCloseCanceled('''
    if dialog_source.count(anchor) != 1: raise ValueError('Incompatible intentional disconnect hook')
    edits[dialog] = dialog_source.replace(anchor, '''    {required FFI ffi, String? type, String? title, String? text}) async {
  if (type == null && bind.willSessionCloseCloseSession(sessionId: ffi.sessionId) &&
      await ffi.ffiModel.rdgenOrganization.beforeClose(ffi.dialogManager)) return true;
  final res = await _showConnEndAuditDialogCloseCanceled(''', 1)
    translations = {
        'Previous session is still closing. Please retry.': 'Предыдущий сеанс ещё закрывается. Повторите подключение.',
        'Save device alias': 'Сохранить псевдоним устройства',
        'The organization will be assigned to the device. The current session will end and a new session will begin.': 'Организация будет назначена устройству. Текущий сеанс завершится и начнётся новый.',
        'Choose organization': 'Выберите организацию',
        'Attach to device': 'Привязать к устройству',
        'Select for session': 'Выбрать для сеанса',
        'Device did not confirm password authentication. Password was not saved.':
            'Устройство не подтвердило вход по введённому паролю. Пароль не сохранён.',
        'Change device name': 'Изменить имя устройства',
        'Rename in my address book': 'Переименовать в моей адресной книге',
        'Edit device alias': 'Изменить псевдоним устройства',
        'You are ending a session with a device without an organization. Select one to attribute this entire session to it.': 'Вы завершаете сеанс с устройством без организации. Выберите организацию для учёта всего сеанса.',
        'Loading organizations…': 'Загрузка организаций…',
        'Organizations unavailable': 'Организации недоступны',
        'Sign in to select an organization': 'Войдите, чтобы выбрать организацию',
        'Assign device alias': 'Назначить псевдоним устройства',
        'Device alias (optional)': 'Псевдоним устройства (необязательно)',
        'For easier navigation. The computer name stays unchanged.': 'Для удобства поиска и навигации. Имя компьютера не меняется.',
        'Create and assign': 'Создать и назначить',
        'INN *': 'ИНН *',
        'Organization *': 'Организация *',
        'Invalid INN': 'Проверьте цифры ИНН',
        'Looking up organization…': 'Ищем организацию…',
        'Enter the INN to look up the name automatically': 'Введите ИНН — название найдётся автоматически',
        'Select existing organization': 'Выбрать существующую организацию',
        'No match. Enter the organization name manually.': 'Ничего не найдено. Введите название организации вручную.',
        'Lookup unavailable. Enter the organization name manually.': 'Поиск недоступен. Введите название организации вручную.',
        'Reconnect to this device for another organization?': 'Переподключиться к этому устройству по другой организации?',
        'Switch organization': 'Сменить организацию',
        'Reconnect for another organization': 'Переподключиться по другой организации',
        'The server recorded a different organization.': 'Сервер зарегистрировал сеанс по другой организации.',
        'Further session time will count towards this organization. The connection stays open.': 'С этого момента время будет учитываться за выбранной организацией. Подключение продолжится.',
        'The organization will be assigned to the device. Further session time will count towards it.': 'Организация будет назначена устройству. С этого момента время будет учитываться за ней.',
        'Could not confirm the session organization. Check the current organization before retrying.': 'Не удалось подтвердить смену. Проверьте текущую организацию перед повторной попыткой.',
        'Assign this organization to the device?': 'Назначить эту организацию устройству?',
        'Selected organization': 'Выбранная организация',
        'The current session will end. A new session will be attributed to this organization.': 'Текущий сеанс будет завершён. Новый сеанс будет учитываться за этой организацией.',
        'The current session will be attributed to this organization.': 'Текущий сеанс будет учитываться за этой организацией.',
        'Close other display windows before changing the session organization': 'Для смены организации сначала закройте другие окна дисплеев этого сеанса',

        'Session organization': 'Организация сеанса',
        'Choose an organization for this session.': 'Выберите организацию для этого сеанса.',
        'Organization not selected': 'Организация не выбрана',
        'Available organizations changed. Please choose again.': 'Список организаций изменился. Выберите заново.',
        'Could not save the organization. Please try again.': 'Не удалось сохранить организацию. Повторите попытку.',
        'Selected from the current tab': 'Выбрана по текущей вкладке',
        'Do not select': 'Не выбирать',
        'Disconnect session': 'Отключиться',
        'Confirm': 'Подтвердить',
        'Assign organization': 'Назначить организацию',
        'Expand toolbar': 'Раскрыть панель',
        'Show hidden toolbar on hover': 'Показывать скрытую панель при наведении',
        'Create': 'Создать',
        'Search organizations': 'Поиск организаций',
        'No organizations available': 'Нет доступных организаций',
        'Create organization…': 'Создать организацию…',
        'Organization creation requires a server API update': 'Для создания организации требуется обновление API сервера',
        'Assigning this device requires a server API update': 'Для назначения этому устройству организации требуется обновление API сервера',
        'Could not load the session organization': 'Не удалось получить организацию сеанса',
        'Session recording': 'Запись сеанса',
        'Add organization': 'Добавить организацию',
        'Copy ID': 'Копировать ID',
        "Save password on server": "Сохранить пароль на сервере",
        "Save password locally": "Сохранить пароль локально",
        "Connect with server password": "Подключиться с серверным паролем",
        "Connect using password from server": "Подключиться с паролем с сервера",
        "Password saved on server": "Пароль сохранён на сервере",
        "This device has a password saved on the server.": "У этого устройства есть сохранённый пароль на сервере.",
        "When connecting, choose the following option in the device password window:": "При подключении в окне ввода пароля выберите",
        "You may be asked to confirm your identity with your account password.": "При необходимости потребуется подтвердить личность паролем вашей учётной записи.",
        "Got it": "Понятно",
        "Automatically use password from server": "Автоматически использовать пароль с сервера",
        "For this device while your account confirmation is valid.": "Для этого устройства, пока действует подтверждение личности.",
        "Use for this device on this computer while your account confirmation is valid.": "Для этого устройства на этом компьютере, пока действует подтверждение вашей учётной записи.",
        "The server password did not work. Enter the device password.": "Серверный пароль не подошёл. Введите пароль устройства.",
        "Could not save automatic connection preference": "Не удалось сохранить настройку автоматического подключения",
        "Replace saved password on server": "Заменить сохранённый пароль на сервере",
        "The entered password will replace the saved password after a successful connection.": "Введённый пароль заменит сохранённый после успешного подключения.",
        "You will not need to enter your account password again until the end of the day.": "До конца дня повторно вводить пароль аккаунта не потребуется.",
        "Shredder": "Шреддер",
        "Delete saved device passwords": "Удаление сохранённых паролей устройств",
        "All device passwords saved on the server will be permanently deleted. You will need to enter device passwords again.": "Все сохранённые на сервере пароли устройств будут безвозвратно удалены. Для последующих подключений потребуется заново ввести пароль устройства.",
        "Deletion requires confirmation and fresh identity verification.": "Перед удалением потребуется подтверждение действия и личности.",
        "Delete all device passwords?": "Удалить все пароли устройств?",
        "Delete all passwords": "Удалить все пароли",
        "Delete all passwords from server": "Удалить все пароли с сервера",
        "Saved device passwords deleted": "Сохранённые пароли устройств удалены",
        "Could not delete saved passwords": "Не удалось удалить сохранённые пароли",
        "Sign in to manage saved passwords": "Войдите для управления сохранёнными паролями",
        "Deleting all passwords requires a server API update": "Для удаления всех паролей требуется обновление API сервера",
        "You do not have permission to delete all saved passwords": "У вас нет права на удаление всех сохранённых паролей",
        "Enter your account password": "Введите пароль от аккаунта",
        "Enter device password": "Введите пароль устройства",
        "Remember until end of day": "Запомнить до конца дня",
        "Reconnect via WebSocket": "Переподключиться через WebSocket",
        "Could not enable WebSocket": "Не удалось включить WebSocket",
        "secure_tcp_vpn_tip": "Эта ошибка может возникать при включённом VPN. Попробуйте выключить VPN или добавить StatusDesk в исключения VPN. Чтобы пользоваться StatusDesk при включённом VPN, включите WebSocket: Настройки → Сеть → Использовать WebSocket.",
        "Device password saved. Other windows may ask for your account password again.": "Пароль устройства сохранён. В других окнах может снова потребоваться пароль аккаунта.",
        "Other windows may ask for your account password again.": "В других окнах может снова потребоваться пароль аккаунта.",
        "Device password saved on server": "Пароль устройства сохранён на сервере",
        "Next time, your account password will be enough to access this device.": "Для последующего доступа к устройству не понадобится вводить пароль устройства — достаточно пароля вашей учётной записи.",
        "Connect using saved device password": "Подключиться с сохранённым паролем",
        "Password saved · Permission required": "Пароль сохранён · Требуется разрешение",
        "The current user cannot access saved device passwords": "У текущего пользователя нет доступа к сохранённым паролям",
        "Open device in web panel": "Открыть устройство в веб-панели",
        "Confirm your identity": "Подтвердите личность",
        "Account password": "Пароль вашей учётной записи",
        "Confirm in browser": "Подтвердить в браузере",
        "Device password copied": "Пароль скопирован",
        "Could not copy the device password": "Не удалось скопировать пароль",
        "Incorrect Account password": "Неверный пароль учётной записи",
        "Device is unavailable": "Устройство недоступно",
        "No saved password for this device": "У устройства нет сохранённого пароля",
        "Identity confirmation is required again": "Требуется повторное подтверждение личности",
        "Identity confirmation failed": "Не удалось подтвердить личность",
        "Identity confirmation expired": "Срок подтверждения личности истёк",
        "Sign in to use the device password": "Войдите для подключения к устройству",
        "Please wait before using the password again": "Подождите перед повторным подключением",
        "Secure password clipboard is unavailable on this platform": "Защищённое копирование пароля недоступно на этой платформе",
        "Could not retrieve the device password": "Не удалось получить пароль устройства",

        'Headless cursor correction': 'Курсор на компьютере без мыши',
        'Automatically correct the cursor on computers without a mouse': 'Автоматически исправлять курсор на компьютерах без мыши',
        'Organization operation is not permitted': 'Недостаточно прав для этой операции с организацией',
        'Please wait before retrying this organization operation': 'Подождите перед повторной попыткой',
        'Members of the selected user groups get access to the organization’s primary devices': 'Участники отмеченных групп пользователей получают доступ к основным устройствам организации',
        'Retry the pending creation to recover its result without duplicates': 'Повторите незавершённое создание, чтобы получить результат без дубликатов',
        'Organization creation requires permission from the server': 'Создание организации доступно только с разрешения сервера',
        'End without organization': 'Завершить без организации',
        'Return to session': 'Вернуться в сеанс',
        'Save and end session': 'Сохранить и завершить',
        'You are ending a session with a device without an organization. Select or create one to attribute this entire session to it.': 'Вы завершаете сеанс с устройством, которому не назначена организация. Рекомендуем выбрать организацию из списка или создать новую. После сохранения весь этот сеанс будет учитываться в отчётах по выбранной организации',
        'The server recorded a different organization. Confirmed session assignments cannot be changed.': 'Сервер записал другую организацию. Подтверждённую организацию сеанса изменить нельзя',
    }
    for path in (root/'src/lang').glob('*.rs'):
        if path.name == 'en.rs':
            continue
        text = path.read_text(encoding='utf-8')
        if path.name == 'ru.rs':
            text = text.replace('(\"Confirm\", \"\")', '(\"Confirm\", \"Подтвердить\")')
        anchor = '    ].iter().cloned().collect();'
        if text.count(anchor) != 1:
            raise ValueError('Incompatible work-group translations: '+path.name)
        prefix, suffix = text.split(anchor)
        entries = ''.join('\n        ('+json.dumps(k, ensure_ascii=False)+', '+json.dumps(v if path.name == 'ru.rs' else '', ensure_ascii=False)+'),' for k, v in translations.items() if '"'+k+'"' not in text)
        edits[path] = prefix.rstrip().removesuffix(',')+','+entries+'\n'+anchor+suffix
    for path, text in edits.items():
        path.write_text(text, encoding='utf-8')
    if desktop:
        from work_group_origin import apply as apply_origin
        apply_origin(root)
        from remote_toolbar import apply as apply_toolbar
        apply_toolbar(root)
