// GENERATED-NOTE: extracted from sync_settings_schema.dart (TODO-585).
part of '../sync_settings_schema.dart';

// Backend picker + per-backend credential config widgets (WebDAV / FTP / SFTP) and their selection helpers.
// Shares the parent library's imports + private scope (_syncSettings / _showSnackBar / _SyncSettingsState).
// The three credential forms are thin configurations of one shared scaffold
// (_CredentialConfigWidget); per-backend trim/parse/persist semantics live in
// each form's static callbacks, moved verbatim from the former copies.

// ── Shared credential form scaffold ─────────────────────────────────

/// One text field of a [_CredentialConfigWidget] form. [initialText] is only
/// the pre-load controller seed (the form renders nothing until the async
/// load lands, mirroring the former per-backend widgets).
class _CredentialFieldSpec {
  const _CredentialFieldSpec({
    required this.label,
    this.hint,
    this.obscure = false,
    this.keyboardType = TextInputType.text,
    this.maxLines = 1,
    this.initialText = '',
  });

  final String label;
  final String? hint;
  final bool obscure;
  final TextInputType keyboardType;
  final int maxLines;
  final String initialText;
}

/// 「测试连接」的结果：[message] 是界面 snackbar 文案，CLI 另回 [ok]。
typedef _CredentialTestResult = ({bool ok, String message});

_CredentialTestResult _connectionFailed(Object error) => (
  ok: false,
  message: '${t.sync_connection_failed}: ${friendlySyncErrorDetail(error)}',
);

/// Shared scaffold for the WebDAV / FTP / SFTP credential forms: owns the
/// [TextEditingController] lifecycle, the load-once gate, the fire-and-forget
/// save with [ErrorLogService] logging (HBK-AUDIT-162), and the test-connection
/// spinner/button row. Persistence and probe semantics stay per-backend:
/// [load] returns one text per [fields] entry (plus the switch value), [save]
/// receives the RAW controller texts (each backend keeps its own trim/parse
/// rules verbatim), and [runTest] performs the probe and returns the snackbar
/// message (success or failure — it must not throw).
class _CredentialConfigWidget extends StatefulWidget {
  const _CredentialConfigWidget({
    required this.settingsContext,
    required this.fields,
    required this.load,
    required this.save,
    required this.runTest,
    required this.saveLogTag,
    required this.revision,
    this.switchTitle,
    this.testButtonChild,
  });

  final SettingsContext settingsContext;
  final List<_CredentialFieldSpec> fields;

  /// 这套凭据真值的变更广播（`SyncRepository.<webDav|ftp|sftp>CredentialsRevision`）。
  /// 表单监听它、在别处写过之后重读：CLI（`config run sync.*_config`）、后端登出清
  /// 凭据都不经表单；不跟的话表单停在旧值，下一次键入还会把整份旧值存回去。
  final Listenable revision;

  /// Reads the persisted values: one string per [fields] entry, plus the
  /// switch value (ignored when [switchTitle] is null).
  final Future<(List<String>, bool)> Function(SyncRepository repo) load;

  /// Persists the raw controller texts (+ switch value).
  final Future<void> Function(
    SyncRepository repo,
    List<String> texts,
    bool switchValue,
  )
  save;

  /// Probes the backend with the raw controller texts (+ switch value) and
  /// returns the outcome (the message is the snackbar text). Must handle its
  /// own errors, except [SshHostKeyChangedException]: only the caller knows
  /// whether there is a user to ask.
  final Future<_CredentialTestResult> Function(
    FushiDatabase db,
    List<String> texts,
    bool switchValue,
  )
  runTest;

  /// [ErrorLogService] tag for save failures (called fire-and-forget from
  /// onChanged, so failures must be logged, not silently dropped).
  final String saveLogTag;

  /// When non-null, renders an [AdaptiveSettingsSwitchRow] between the fields
  /// and the test button (FTP's TLS toggle).
  final String? switchTitle;

  /// Custom test-button content; defaults to `Text(t.sync_test_connection)`.
  final Widget? testButtonChild;

  @override
  State<_CredentialConfigWidget> createState() =>
      _CredentialConfigWidgetState();
}

class _CredentialConfigWidgetState extends State<_CredentialConfigWidget>
    with StateResourceScope<_CredentialConfigWidget> {
  late final List<TextEditingController> _controllers;
  bool _switchValue = false;
  bool _isTesting = false;
  bool _loaded = false;

  /// 本表单自己在飞的存盘数。存盘期间收到的变更广播就是这几次存盘自己发的
  /// （表单的写只经 [widget.save] → 仓库写方法），不重读——重读会把还没存完的
  /// 键入、以及存盘时规整掉的空白（用户正打到一半的尾随空格）从控件里抹掉。
  int _pendingSaves = 0;

  /// 用户编辑的代数：重读期间用户又改过，读回来的值就作废（以用户刚键入的为准）。
  int _editGeneration = 0;

  @override
  void initState() {
    super.initState();
    _controllers = <TextEditingController>[
      for (final _CredentialFieldSpec field in widget.fields)
        TextEditingController(text: field.initialText),
    ];
    listenTo(widget.revision, _onStoredCredentialsChanged);
    _loadCredentials();
  }

  void _onStoredCredentialsChanged() {
    if (_pendingSaves > 0) return;
    unawaited(_loadCredentials());
  }

  void _onEdited() {
    _editGeneration++;
    unawaited(_saveCredentials());
  }

  @override
  void dispose() {
    for (final TextEditingController controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  List<String> get _texts => _controllers
      .map((TextEditingController c) => c.text)
      .toList(growable: false);

  /// 读真值进控件：首载，以及别处写过之后（[widget.revision]）。只改与真值不同的
  /// 控件，光标不在被改的框里乱跳。
  Future<void> _loadCredentials() async {
    final int generation = _editGeneration;
    final repo = SyncRepository(widget.settingsContext.appModel.database);
    final (List<String> texts, bool switchValue) = await widget.load(repo);
    if (!mounted || resourcesReleased) return;
    if (generation != _editGeneration || _pendingSaves > 0) return;
    setState(() {
      for (int i = 0; i < _controllers.length; i++) {
        if (_controllers[i].text != texts[i]) _controllers[i].text = texts[i];
      }
      _switchValue = switchValue;
      _loaded = true;
    });
  }

  Future<void> _saveCredentials() async {
    // Called fire-and-forget from onChanged; log write failures so they are
    // not silently dropped (HBK-AUDIT-162).
    _pendingSaves++;
    try {
      final repo = SyncRepository(widget.settingsContext.appModel.database);
      await widget.save(repo, _texts, _switchValue);
    } catch (e, stack) {
      ErrorLogService.instance.log(widget.saveLogTag, e, stack);
    } finally {
      _pendingSaves--;
    }
  }

  Future<_CredentialTestResult> _runTest() async {
    final FushiDatabase db = widget.settingsContext.appModel.database;
    try {
      return await withSshHostKeyPrompt(
        context: context,
        db: db,
        run: () => widget.runTest(db, _texts, _switchValue),
      );
    } on SshHostKeyChangedException catch (e) {
      return _connectionFailed(e);
    }
  }

  Future<void> _testConnection() async {
    if (_isTesting || !mounted) return;
    setState(() => _isTesting = true);
    try {
      await _saveCredentials();
      if (!mounted) return;
      final _CredentialTestResult result = await _runTest();
      if (mounted) _showSnackBar(context, result.message);
    } finally {
      if (mounted) setState(() => _isTesting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SettingsCardBody(
        children: <Widget>[
          SettingsGroupRows.fields(
            fields: <Widget>[
              for (int i = 0; i < widget.fields.length; i++)
                FushiTextField(
                  controller: _controllers[i],
                  labelText: widget.fields[i].label,
                  hintText: widget.fields[i].hint,
                  obscureText: widget.fields[i].obscure,
                  keyboardType: widget.fields[i].keyboardType,
                  maxLines: widget.fields[i].maxLines,
                  onChanged: (_) => _onEdited(),
                ),
              if (widget.switchTitle != null)
                AdaptiveSettingsSwitchRow(
                  title: widget.switchTitle!,
                  value: _switchValue,
                  onChanged: (bool v) {
                    setState(() => _switchValue = v);
                    _onEdited();
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            // 测试中 ↔ 按钮之间走 effects 弹簧交叉淡入（减弱动态效果下瞬切）。
            child: AnimatedSwitcher(
              duration: context.fushiMotion.effectsFast.duration,
              switchInCurve: context.fushiMotion.effectsFast.curve,
              switchOutCurve: context.fushiMotion.effectsFast.curve,
              child: _isTesting
                  ? SizedBox(
                      key: const ValueKey<String>('testing'),
                      width: 24,
                      height: 24,
                      child: adaptiveIndicator(
                        context: context,
                        strokeWidth: 2,
                      ),
                    )
                  : widget.testButtonChild != null
                  ? FushiFilledButton.tonal(
                      key: const ValueKey<String>('test'),
                      onPressed: _testConnection,
                      child: widget.testButtonChild!,
                    )
                  : FushiFilledButton.tonalIcon(
                      key: const ValueKey<String>('test'),
                      onPressed: _testConnection,
                      icon: const FushiIcon(FushiIcons.wifi),
                      label: Text(t.sync_test_connection),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── CLI（`fushi_cli config run sync.<webdav|ftp|sftp>_config`）──────────

/// 本库各 CLI 入口的布尔写法：true/false/1/0/on/off/yes/no，其它抛 [ArgumentError]（→ 400）。
bool _parseSyncCliBool(String raw, String name) =>
    switch (raw.trim().toLowerCase()) {
      'true' || '1' || 'on' || 'yes' => true,
      'false' || '0' || 'off' || 'no' => false,
      _ => throw ArgumentError('$name 必须是 true / false，收到「$raw」'),
    };

/// 凭据表单的一个字段在控制通道上的参数名（与表单 [_CredentialFieldSpec] 同序）。
class _CredentialCliField {
  const _CredentialCliField(
    this.name, {
    required this.help,
    this.secret = false,
    this.port = false,
  });

  final String name;
  final String help;

  /// 凭据：只经 `--secret-stdin` / `--secret-from-env` 收，回显只说有没有存。
  final bool secret;

  /// 端口：界面里输错会静默回落默认端口，CLI 直接报错。
  final bool port;
}

/// 一套凭据表单的控制通道入口：给了哪些字段就改哪些（`--arg username=` 清空），
/// 存盘与测试连接调表单同一份 load / save / runTest，不另写一份口径；
/// 不带任何字段 = 只看当前配置。
///
/// 行只在选中对应后端时显示，但凭据按后端分键存、先配好再切过去同样有效，
/// 所以声明 [SettingsCliAction.offPageRunnable]。
SettingsCliAction _credentialCliAction({
  required List<_CredentialCliField> fields,
  required Future<(List<String>, bool)> Function(SyncRepository repo) load,
  required Future<void> Function(
    SyncRepository repo,
    List<String> texts,
    bool switchValue,
  )
  save,
  required Future<_CredentialTestResult> Function(
    FushiDatabase db,
    List<String> texts,
    bool switchValue,
  )
  runTest,
  String? switchName,
  String? switchHelp,
}) => SettingsCliAction(
  offPageRunnable: true,
  params: <SettingsCliParam>[
    for (final _CredentialCliField field in fields)
      SettingsCliParam(
        field.name,
        help: field.help,
        required: false,
        secret: field.secret,
      ),
    if (switchName != null)
      SettingsCliParam(switchName, help: switchHelp ?? '', required: false),
    const SettingsCliParam(
      'test',
      help: 'true = 保存后用这份配置测试连接（与设置页「测试连接」同一路径）',
      required: false,
    ),
  ],
  run: (SettingsContext c, Map<String, String> args) => _runCredentialConfigCli(
    c,
    args,
    fields: fields,
    load: load,
    save: save,
    runTest: runTest,
    switchName: switchName,
  ),
);

/// [_credentialCliAction] 的执行体（见其文档）。
Future<Map<String, Object?>> _runCredentialConfigCli(
  SettingsContext settings,
  Map<String, String> args, {
  required List<_CredentialCliField> fields,
  required Future<(List<String>, bool)> Function(SyncRepository repo) load,
  required Future<void> Function(
    SyncRepository repo,
    List<String> texts,
    bool switchValue,
  )
  save,
  required Future<_CredentialTestResult> Function(
    FushiDatabase db,
    List<String> texts,
    bool switchValue,
  )
  runTest,
  String? switchName,
}) async {
  final SyncRepository repo = SyncRepository(settings.appModel.database);
  final (List<String> stored, bool storedSwitch) = await load(repo);
  final List<String> texts = <String>[...stored];
  bool switchValue = storedSwitch;
  bool changed = false;
  for (int i = 0; i < fields.length; i++) {
    final String? raw = args[fields[i].name];
    if (raw == null) continue;
    if (fields[i].port && raw.trim().isNotEmpty) {
      final int? port = int.tryParse(raw.trim());
      if (port == null || port < 1 || port > 65535) {
        throw ArgumentError('${fields[i].name} 必须是 1–65535 的整数，收到「$raw」');
      }
    }
    texts[i] = raw;
    changed = true;
  }
  if (switchName != null && args[switchName] != null) {
    switchValue = _parseSyncCliBool(args[switchName]!, switchName);
    changed = true;
  }
  final String? testRaw = args['test'];
  final bool test = testRaw != null && _parseSyncCliBool(testRaw, 'test');
  if (changed) await save(repo, texts, switchValue);
  final (List<String> now, bool nowSwitch) = await load(repo);
  final Map<String, Object?> result = <String, Object?>{
    for (int i = 0; i < fields.length; i++)
      if (fields[i].secret)
        '${fields[i].name}_set': now[i].isNotEmpty
      else
        fields[i].name: fields[i].port
            ? int.tryParse(now[i]) ?? now[i]
            : now[i],
    if (switchName != null) switchName: nowSwitch,
    'saved': changed,
  };
  if (test) {
    _CredentialTestResult outcome;
    try {
      outcome = await runTest(repo.database, texts, switchValue);
    } on SshHostKeyChangedException catch (e) {
      outcome = _connectionFailed(e);
    }
    result['test'] = <String, Object?>{
      'ok': outcome.ok,
      'message': outcome.message,
    };
  }
  // 开着的表单经仓库的凭据广播（[_CredentialConfigWidget.revision]）自己重读，
  // 这里不用 refresh 碰运气。
  return result;
}

// ── WebDAV config widget ─────────────────────────────────────────────

class _WebDavConfigWidget extends StatelessWidget {
  const _WebDavConfigWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  /// `config run sync.webdav_config --arg url=… --arg username=…
  /// --secret-from-env password=VAR [--arg test=true]`。
  static final SettingsCliAction cli = _credentialCliAction(
    fields: const <_CredentialCliField>[
      _CredentialCliField('url', help: 'WebDAV 地址（如 https://nas.local/dav）'),
      _CredentialCliField('username', help: '用户名（留空 = 匿名）'),
      _CredentialCliField('password', help: '密码', secret: true),
    ],
    load: _load,
    save: _save,
    runTest: _runTest,
  );

  static Future<(List<String>, bool)> _load(SyncRepository repo) async {
    return (
      <String>[
        await repo.getWebDavUrl() ?? '',
        await repo.getWebDavUsername() ?? '',
        await repo.getWebDavPassword() ?? '',
      ],
      false,
    );
  }

  static Future<void> _save(
    SyncRepository repo,
    List<String> texts,
    bool _,
  ) async {
    // 折全角后再落库：url 键盘只管手输，粘贴进来的全角会被原样存下去，
    // 之后每次连接都用错的地址（BUG-1807）。
    final String url = normalizeUrlInput(texts[0]);
    final String username = texts[1].trim();
    final String password = texts[2];
    await repo.setWebDavUrl(url.isEmpty ? null : url);
    await repo.setWebDavUsername(username.isEmpty ? null : username);
    await repo.setWebDavPassword(password.isEmpty ? null : password);
  }

  static Future<_CredentialTestResult> _runTest(
    FushiDatabase db,
    List<String> texts,
    bool _,
  ) async {
    // 与 _save 同口径：测试连接用的地址必须和将要存库的是同一个，
    // 否则会出现「测试通过、保存后连不上」（或反过来）的错位。
    final String url = normalizeUrlInput(texts[0]);
    final String username = texts[1].trim();
    final String password = texts[2];
    // 仅 URL 必填；用户名/密码留空 = 匿名 / 无鉴权 WebDAV（局域网自建、本机服务
    // 等合法场景），不再当作「缺少字段」硬拦（BUG-1016）。
    if (url.isEmpty) {
      return (
        ok: false,
        message: t.sync_webdav_test_failed(
          message: t.sync_webdav_missing_fields,
        ),
      );
    }
    try {
      await WebDavSyncBackend.instance.testConnection(
        url: url,
        username: username,
        password: password,
      );
      return (ok: true, message: t.sync_connection_success);
    } catch (e) {
      // SyncAuthError / SyncBackendError / anything else all render the same
      // friendly detail (the former three catch arms were identical).
      return (
        ok: false,
        message: t.sync_webdav_test_failed(message: friendlySyncErrorDetail(e)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CredentialConfigWidget(
      settingsContext: settingsContext,
      saveLogTag: 'SyncConfig.saveWebDav',
      revision: SyncRepository.webDavCredentialsRevision,
      fields: <_CredentialFieldSpec>[
        _CredentialFieldSpec(
          label: t.sync_webdav_url,
          hint: 'https://cloud.example.com/remote.php/dav/files/user',
          keyboardType: TextInputType.url,
        ),
        _CredentialFieldSpec(label: t.sync_username),
        _CredentialFieldSpec(label: t.sync_password, obscure: true),
      ],
      load: _load,
      save: _save,
      runTest: _runTest,
      testButtonChild: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const FushiIcon(FushiIcons.wifi, size: 18),
          const SizedBox(width: 8),
          Text(t.sync_test_connection),
        ],
      ),
    );
  }
}

/// OAuth backends ship with placeholder client IDs until real credentials
/// are configured. Hide those from the picker so users never select a
/// backend that can only ever fail with "not configured". A backend
/// re-appears automatically once its client ID is filled in.
bool _isBackendSelectable(SyncBackendType type) {
  switch (type) {
    case SyncBackendType.oneDrive:
      return OneDriveSyncBackend.isConfigured;
    case SyncBackendType.dropbox:
      return DropboxSyncBackend.isConfigured;
    // BUG-1088：互联回到「同步方式」选择器。解耦（独立分类 + 独立开关，可与云备份
    // 并存）保留，但把备份后端指向互联必须能从这里直接选——曾经唯一的入口是互联页
    // 的「设为备份后端」按钮，而它又被 host 门控藏掉，host 设备上入口彻底消失。
    // 选中后连接配置仍在「Fushi 互联」分类（选择器下方有指引行）。
    case SyncBackendType.fushiServer:
      return true;
    case SyncBackendType.googleDrive:
    case SyncBackendType.webDav:
    case SyncBackendType.ftp:
    case SyncBackendType.sftp:
      return true;
  }
}

/// Backends shown in the picker: all selectable ones, plus [current] if a
/// previously-persisted value would otherwise be filtered out (DropdownButton
/// requires its value to be present in its items).
List<SyncBackendType> _selectableBackends(SyncBackendType current) {
  final list = SyncBackendType.values.where(_isBackendSelectable).toList();
  if (!list.contains(current)) list.insert(0, current);
  return list;
}

/// 同步后端的展示名（书架「已从本机移除的远端书」按来源分组时也用它）。
String syncBackendLabel(SyncBackendType type) => _backendLabel(type);

String _backendLabel(SyncBackendType type) {
  switch (type) {
    case SyncBackendType.googleDrive:
      return t.sync_backend_google_drive;
    case SyncBackendType.fushiServer:
      return t.sync_backend_fushi_server;
    case SyncBackendType.webDav:
      return t.sync_backend_webdav;
    case SyncBackendType.oneDrive:
      return t.sync_backend_onedrive;
    case SyncBackendType.dropbox:
      return t.sync_backend_dropbox;
    case SyncBackendType.ftp:
      return t.sync_backend_ftp;
    case SyncBackendType.sftp:
      return t.sync_backend_sftp;
  }
}

// ── Backend selector dropdown ───────────────────────────────────────

class _BackendSelectorWidget extends StatefulWidget {
  const _BackendSelectorWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_BackendSelectorWidget> createState() => _BackendSelectorWidgetState();
}

class _BackendSelectorWidgetState extends State<_BackendSelectorWidget> {
  @override
  void initState() {
    super.initState();
    // HBK-AUDIT-044: 仅触发按 AppModel 缓存的状态创建/加载；不再独占其生命周期，
    // 也不在 dispose 时置 null（避免 dispose→重建窗口里回退硬编码默认值）。
    _syncSettings(widget.settingsContext);
  }

  @override
  Widget build(BuildContext context) {
    final state = _syncSettings(widget.settingsContext);
    return AdaptiveSettingsPickerRow<SyncBackendType>(
      title: t.sync_backend,
      icon: FushiIcons.cloud,
      selected: state.backendType,
      options: _selectableBackends(state.backendType)
          .map(
            (SyncBackendType type) =>
                AdaptiveSettingsPickerOption<SyncBackendType>(
                  value: type,
                  label: _backendLabel(type),
                ),
          )
          .toList(growable: false),
      controlBelow: true,
      materialWidth: double.infinity,
      onChanged: (SyncBackendType value) =>
          _selectSyncBackend(widget.settingsContext, value),
    );
  }
}

/// 「同步方式」选一个云备份后端：选择器的回调与 `config set sync.mode` 共用。
Future<void> _selectSyncBackend(
  SettingsContext settingsContext,
  SyncBackendType value,
) async {
  final _SyncSettingsState state = _syncSettings(settingsContext);
  await state.ensureLoaded();
  final SyncBackendType previous = state.backendType;
  if (value == previous) return;
  state.backendType = value;
  await applyBackupBackendChange(
    SyncRepository(settingsContext.appModel.database),
    previous: previous,
    next: value,
  );
  // BUG-1088：选互联做同步方式时顺手打开互联总开关——不开互联，连接配置区不显示、
  // 通道认证也过不去，选完就是个死后端。反向（选回云盘）不动互联开关，二者可并存。
  if (value == SyncBackendType.fushiServer && !state.interconnectEnabled) {
    await state.setInterconnectEnabled(true);
  }
  settingsContext.refresh();
}

/// `config get|set sync.mode`：值是 [SyncBackendType] 的名字（大小写、`_` / `-`
/// 不计），可选值与选择器同一份 [_selectableBackends]（占位客户端 ID 的 OAuth
/// 后端不可选）。
final SettingsCliValue _syncModeCliValue = SettingsCliValue(
  help:
      '云备份后端：googleDrive / oneDrive / dropbox / webDav / ftp / sftp / fushiServer',
  options: (SettingsContext c) => <String>[
    for (final SyncBackendType type in _selectableBackends(
      _syncSettings(c).backendType,
    ))
      type.name,
  ],
  read: (SettingsContext c) => _syncSettings(c).backendType.name,
  write: (SettingsContext c, String raw) async {
    String norm(String v) => v.replaceAll(RegExp(r'[\s_\-]'), '').toLowerCase();
    final String wanted = norm(raw);
    final SyncBackendType? type = SyncBackendType.values
        .where(
          (SyncBackendType b) =>
              norm(b.name) == wanted || norm(_backendLabel(b)) == wanted,
        )
        .firstOrNull;
    if (type == null) {
      throw ArgumentError(
        '没有云备份后端「$raw」；可选：'
        '${SyncBackendType.values.where(_isBackendSelectable).map((SyncBackendType b) => b.name).join(' / ')}',
      );
    }
    if (!_isBackendSelectable(type)) {
      throw ArgumentError('「${type.name}」在这个版本里没有配置客户端 ID，不能选');
    }
    await _selectSyncBackend(c, type);
  },
);

/// 切换云备份后端时必须一起做的持久化副作用，集中一处：写 backendType、清目录缓存
/// （缓存的 folder id 只对旧后端有意义）、离开 FTP 时清掉 FTP 专属的 TLS 标记。
///
/// 后端选择器（[_BackendSelectorWidgetState._selectBackend]）与互联页的
/// 「用互联做备份后端」按钮（[_InterconnectBackupBackendWidget]）共用本函数，两个
/// 入口不会漂成两套切换语义。不碰内存态 `_SyncSettingsState.backendType`——那是调用方
/// 各自的 UI 状态。
Future<void> applyBackupBackendChange(
  SyncRepository repo, {
  required SyncBackendType previous,
  required SyncBackendType next,
}) async {
  await repo.setBackendType(next);
  // BUG-1576：清**这次切换涉及的两格**（切走的 + 切到的），不再一刀切清空全局
  // 单份键。旧行为下「切后端 = 目录缓存归零」这个保证逐字保留（切到的那格里可能
  // 躺着上一次配这个后端时的布局，服务器地址早改了也说不定）；变化只在于互联
  // 通道那格不再被无关的云后端切换连累、白白重解析一遍目录。
  await repo.clearFolderCache(SyncChannelScope.forBackendType(previous));
  await repo.clearFolderCache(SyncChannelScope.forBackendType(next));
  if (previous == SyncBackendType.ftp && next != SyncBackendType.ftp) {
    await repo.setFtpTlsEnabled(false);
  }
}

// ── FTP config widget ───────────────────────────────────────────────

class _FtpConfigWidget extends StatelessWidget {
  const _FtpConfigWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  /// `config run sync.ftp_config --arg host=… --arg port=21 --arg username=…
  /// --secret-from-env password=VAR --arg tls=true [--arg test=true]`。
  static final SettingsCliAction cli = _credentialCliAction(
    fields: const <_CredentialCliField>[
      _CredentialCliField('host', help: 'FTP 主机名（如 ftp.example.com）'),
      _CredentialCliField('port', help: '端口（缺省 21）', port: true),
      _CredentialCliField('username', help: '用户名'),
      _CredentialCliField('password', help: '密码', secret: true),
    ],
    switchName: 'tls',
    switchHelp: 'true / false：用 FTPS（显式 TLS）',
    load: _load,
    save: _save,
    runTest: _runTest,
  );

  static Future<(List<String>, bool)> _load(SyncRepository repo) async {
    return (
      <String>[
        await repo.getFtpHost() ?? '',
        (await repo.getFtpPort()).toString(),
        await repo.getFtpUsername() ?? '',
        await repo.getFtpPassword() ?? '',
      ],
      await repo.isFtpTlsEnabled(),
    );
  }

  static Future<void> _save(
    SyncRepository repo,
    List<String> texts,
    bool useTls,
  ) async {
    final String host = normalizeUrlInput(texts[0]);
    final String user = texts[2].trim();
    final String pass = texts[3];
    final int port = int.tryParse(texts[1].trim()) ?? 21;
    await repo.setFtpHost(host.isEmpty ? null : host);
    await repo.setFtpPort(port);
    await repo.setFtpUsername(user.isEmpty ? null : user);
    await repo.setFtpPassword(pass.isEmpty ? null : pass);
    await repo.setFtpTlsEnabled(useTls);
  }

  static Future<_CredentialTestResult> _runTest(
    FushiDatabase db,
    List<String> texts,
    bool useTls,
  ) async {
    try {
      await FtpSyncBackend.testConnection(
        // 与 _save 同口径，避免「测试通过、保存后连不上」的错位。
        host: normalizeUrlInput(texts[0]),
        port: int.tryParse(texts[1].trim()) ?? 21,
        username: texts[2].trim(),
        password: texts[3],
        useTls: useTls,
      );
      return (ok: true, message: t.sync_connection_success);
    } catch (e) {
      return _connectionFailed(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CredentialConfigWidget(
      settingsContext: settingsContext,
      saveLogTag: 'SyncConfig.saveFtp',
      revision: SyncRepository.ftpCredentialsRevision,
      fields: <_CredentialFieldSpec>[
        _CredentialFieldSpec(
          label: t.sync_host,
          hint: 'ftp.example.com',
          keyboardType: TextInputType.url,
        ),
        _CredentialFieldSpec(
          label: t.sync_port,
          keyboardType: TextInputType.number,
          initialText: '21',
        ),
        _CredentialFieldSpec(label: t.sync_username),
        _CredentialFieldSpec(label: t.sync_password, obscure: true),
      ],
      load: _load,
      save: _save,
      runTest: _runTest,
      switchTitle: t.sync_use_tls,
    );
  }
}

// ── SFTP config widget ──────────────────────────────────────────────

class _SftpConfigWidget extends StatelessWidget {
  const _SftpConfigWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  /// `config run sync.sftp_config --arg host=… --arg port=22 --arg username=…
  /// --secret-from-env password=VAR [--secret-stdin private_key] [--arg test=true]`。
  static final SettingsCliAction cli = _credentialCliAction(
    fields: const <_CredentialCliField>[
      _CredentialCliField('host', help: 'SFTP 主机名（如 ssh.example.com）'),
      _CredentialCliField('port', help: '端口（缺省 22）', port: true),
      _CredentialCliField('username', help: '用户名'),
      _CredentialCliField('password', help: '密码（与私钥二选一）', secret: true),
      _CredentialCliField(
        'private_key',
        help: 'OpenSSH 私钥全文（与密码二选一）',
        secret: true,
      ),
    ],
    load: _load,
    save: _save,
    runTest: _runTest,
  );

  static Future<(List<String>, bool)> _load(SyncRepository repo) async {
    return (
      <String>[
        await repo.getSftpHost() ?? '',
        (await repo.getSftpPort()).toString(),
        await repo.getSftpUsername() ?? '',
        await repo.getSftpPassword() ?? '',
        await repo.getSftpPrivateKey() ?? '',
      ],
      false,
    );
  }

  static Future<void> _save(
    SyncRepository repo,
    List<String> texts,
    bool _,
  ) async {
    final String host = normalizeUrlInput(texts[0]);
    final String user = texts[2].trim();
    final String pass = texts[3];
    final int port = int.tryParse(texts[1].trim()) ?? 22;
    final String key = texts[4].trim();
    await repo.setSftpHost(host.isEmpty ? null : host);
    await repo.setSftpPort(port);
    await repo.setSftpUsername(user.isEmpty ? null : user);
    await repo.setSftpPassword(pass.isEmpty ? null : pass);
    await repo.setSftpPrivateKey(key.isEmpty ? null : key);
  }

  static Future<_CredentialTestResult> _runTest(
    FushiDatabase db,
    List<String> texts,
    bool _,
  ) async {
    try {
      final String pass = texts[3];
      final String key = texts[4].trim();
      final String hostKey = await SftpSyncBackend.instance.testConnection(
        db: db,
        // 与 _save 同口径，避免「测试通过、保存后连不上」的错位。
        host: normalizeUrlInput(texts[0]),
        port: int.tryParse(texts[1].trim()) ?? 22,
        username: texts[2].trim(),
        password: pass.isEmpty ? null : pass,
        privateKey: key.isEmpty ? null : key,
      );
      return (ok: true, message: '${t.sync_connection_success}\n$hostKey');
    } on SshHostKeyChangedException {
      rethrow;
    } catch (e) {
      return _connectionFailed(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CredentialConfigWidget(
      settingsContext: settingsContext,
      saveLogTag: 'SyncConfig.saveSftp',
      revision: SyncRepository.sftpCredentialsRevision,
      fields: <_CredentialFieldSpec>[
        _CredentialFieldSpec(
          label: t.sync_host,
          hint: 'ssh.example.com',
          keyboardType: TextInputType.url,
        ),
        _CredentialFieldSpec(
          label: t.sync_port,
          keyboardType: TextInputType.number,
          initialText: '22',
        ),
        _CredentialFieldSpec(label: t.sync_username),
        _CredentialFieldSpec(label: t.sync_password, obscure: true),
        _CredentialFieldSpec(
          label: t.sync_private_key,
          hint: '-----BEGIN OPENSSH PRIVATE KEY-----',
          maxLines: 4,
        ),
      ],
      load: _load,
      save: _save,
      runTest: _runTest,
    );
  }
}
