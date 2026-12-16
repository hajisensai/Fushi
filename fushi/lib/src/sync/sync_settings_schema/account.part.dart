// GENERATED-NOTE: extracted from sync_settings_schema.dart (TODO-585).
part of '../sync_settings_schema.dart';

// OAuth account sign-in row + OAuth-backend predicate.
// Shares the parent library's imports + private scope (_syncSettings / _showSnackBar / _SyncSettingsState); moved verbatim.

// ── Sync account widget ──────────────────────────────────────────────

class _SyncAccountWidget extends StatefulWidget {
  const _SyncAccountWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_SyncAccountWidget> createState() => _SyncAccountWidgetState();
}

class _SyncAccountWidgetState extends State<_SyncAccountWidget>
    with StateResourceScope<_SyncAccountWidget> {
  bool _isAuthenticated = false;
  bool _isLoading = false;
  bool _initialCheckDone = false;
  String? _email;
  SyncRemote? _backend;

  /// 登录状态查询的代数：并发的几次查询里只认最后发起的那次，先发后到的旧结果不覆盖。
  int _checkGeneration = 0;

  @override
  void initState() {
    super.initState();
    // 别处登出（`config run sync.account_status op=sign_out`、鉴权失效自动登出）或
    // 换了云备份后端时重查，不停在 initState 那一刻的状态。
    listenTo(SyncRepository.syncAccountRevision, _onAccountChanged);
    _checkAuth();
  }

  void _onAccountChanged() => unawaited(_checkAuth());

  Future<SyncRemote> _resolveBackend() async {
    final repo = SyncRepository(widget.settingsContext.appModel.database);
    final currentType = await repo.getBackendType();
    final expected = resolveSyncBackend(currentType);
    if (_backend != null && _backend == expected) return _backend!;
    _backend = expected;
    return _backend!;
  }

  Future<void> _checkAuth() async {
    final int generation = ++_checkGeneration;
    try {
      final ({bool signedIn, String? email}) status = await _syncAccountStatus(
        widget.settingsContext.appModel,
        await _resolveBackend(),
      );
      if (generation != _checkGeneration) return;
      if (mounted && !resourcesReleased) {
        setState(() {
          _isAuthenticated = status.signedIn;
          _email = status.email;
        });
      }
    } catch (e, stack) {
      // Don't silently show "not signed in" on a transient check failure —
      // record it so the cause is diagnosable (HBK-AUDIT-163).
      ErrorLogService.instance.log('SyncAccount.checkAuth', e, stack);
    } finally {
      if (mounted) setState(() => _initialCheckDone = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 三态（检查中 / 已登录 / 未登录）之间走 effects 弹簧交叉淡入，不再硬切；
    // 墨水屏与「减弱动态效果」下时长归零、瞬间到位。
    final FushiSpringSpec fade = context.fushiMotion.effectsDefault;
    return AnimatedSwitcher(
      duration: fade.duration,
      switchInCurve: fade.curve,
      switchOutCurve: fade.curve,
      child: KeyedSubtree(
        key: ValueKey<int>(!_initialCheckDone ? 0 : (_isAuthenticated ? 1 : 2)),
        child: _buildRow(context),
      ),
    );
  }

  Widget _buildRow(BuildContext context) {
    if (!_initialCheckDone) {
      return AdaptiveSettingsRow(
        title: t.sync_account,
        subtitle: t.sync_checking_account,
        icon: FushiIcons.account,
        controlBelow: true,
        trailing: SizedBox(
          width: 24,
          height: 24,
          child: adaptiveIndicator(context: context, strokeWidth: 2),
        ),
      );
    }

    final String subtitle = _isAuthenticated
        ? t.sync_signed_in
        : t.sync_not_signed_in;

    if (_isAuthenticated) {
      return AdaptiveSettingsRow(
        title: _email ?? t.sync_signed_in,
        subtitle: subtitle,
        icon: FushiIcons.verified,
        controlBelow: true,
        trailing: _signOutButton(context),
      );
    }

    return AdaptiveSettingsRow(
      title: t.sync_account,
      subtitle: subtitle,
      icon: FushiIcons.account,
      controlBelow: true,
      trailing: _signInButton(context),
    );
  }

  Widget _signInButton(BuildContext context) {
    final Widget progress = adaptiveIndicator(context: context, strokeWidth: 2);
    return FushiFilledButton.icon(
      style: FilledButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: _isLoading ? null : _signIn,
      icon: _isLoading
          ? SizedBox(width: 16, height: 16, child: progress)
          : const FushiIcon(FushiIcons.login),
      label: Text(t.sync_sign_in),
    );
  }

  Widget _signOutButton(BuildContext context) {
    // M3E：退出登录是次要操作，用描边按钮 + 图标（与登录的实心按钮成对）。
    return FushiOutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: _isLoading ? null : _signOut,
      icon: const FushiIcon(FushiIcons.logout),
      label: Text(t.sync_sign_out),
    );
  }

  Future<void> _signIn() async {
    setState(() => _isLoading = true);
    // BUG-2120：桌面 loopback 授权一旦拉起浏览器，就把链接句柄交给等待对话框（复制 /
    // 重开 / 取消）。对话框的生命周期钉在这一次登录上：流程怎么收场它都随之关闭。
    final Completer<void> flowDone = Completer<void>();
    try {
      final backend = await _resolveBackend();
      final repo = SyncRepository(widget.settingsContext.appModel.database);
      await DesktopOAuthLaunchObserver.observe((DesktopOAuthLaunch launch) {
        if (!mounted) return;
        showDesktopOAuthWaitDialog(
          context: context,
          launch: launch,
          done: flowDone.future,
        );
      }, () => backend.authenticate(repo: repo));
      await _checkAuth();
    } on SyncAuthError catch (e, st) {
      // 用户自己点的取消：不是错误，不提示、不记日志。
      if (e.kind == SyncAuthFailureKind.cancelled) return;
      // Persist the full diagnostic (e.g. invalid_client 401 from a CI build
      // shipping the placeholder secret) to the error log so the real cause is
      // recoverable later — the snackbar only shows the friendly summary
      // (TODO-045).
      ErrorLogService.instance.log('SyncSettings.signIn', e, st);
      if (mounted) {
        _showSnackBar(
          context,
          t.sync_auth_error(message: friendlySyncErrorDetail(e)),
        );
      }
    } catch (e, st) {
      ErrorLogService.instance.log('SyncSettings.signIn', e, st);
      if (mounted) {
        _showSnackBar(context, friendlySyncError(e));
      }
    } finally {
      flowDone.complete();
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _isLoading = true);
    try {
      await _signOutSyncAccount(
        widget.settingsContext.appModel,
        await _resolveBackend(),
      );
      _backend = null;
      await _checkAuth();
    } catch (e) {
      if (mounted) {
        _showSnackBar(context, friendlySyncError(e));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}

/// 云盘账号的登录状态：账号行与 `config run sync.account_status` 共用。
Future<({bool signedIn, String? email})> _syncAccountStatus(
  AppModel appModel,
  SyncRemote backend,
) async {
  await backend.restoreAuth(SyncRepository(appModel.database));
  final bool authed = await backend.isAuthenticated;
  return (signedIn: authed, email: authed ? await backend.currentEmail : null);
}

/// 登出云盘账号：账号行的「退出登录」与 `config run sync.account_status
/// --arg op=sign_out` 共用。
Future<void> _signOutSyncAccount(AppModel appModel, SyncRemote backend) =>
    // BUG-1576：共用入口只清**这个账号所属通道**那格的目录缓存（登出云盘不该
    // 顺手抹掉互联通道刚建好的目录映射），并忘掉这种云后端记下的账号。
    signOutSyncBackend(appModel.database, backend);

/// `config run sync.account_status [--arg op=status|sign_out]`：看当前云盘账号 /
/// 登出。登录要在浏览器里完成 OAuth 授权，CLI 代替不了，`op=sign_in` 报错指路。
final SettingsCliAction _syncAccountCliAction = SettingsCliAction(
  params: const <SettingsCliParam>[
    SettingsCliParam(
      'op',
      help: 'status（缺省）= 看登录状态；sign_out = 退出登录',
      required: false,
    ),
  ],
  run: (SettingsContext c, Map<String, String> args) async {
    final String op = (args['op'] ?? '').trim().toLowerCase();
    final SyncBackendType type = await SyncRepository(
      c.appModel.database,
    ).getBackendType();
    final SyncRemote backend = resolveSyncBackend(type);
    switch (op) {
      case '' || 'status':
        break;
      case 'sign_out' || 'signout' || 'logout':
        // 开着的账号行经 SyncRepository.syncAccountRevision 自己重查。
        await _signOutSyncAccount(c.appModel, backend);
      case 'sign_in' || 'signin' || 'login':
        throw StateError(
          '云盘登录要在浏览器里完成 OAuth 授权，CLI 代替不了：'
          '请在 app 的 设置 › 同步与备份 › 账号 里点「登录」',
        );
      default:
        throw ArgumentError('op 只能是 status / sign_out，收到「${args['op']}」');
    }
    final ({bool signedIn, String? email}) status = await _syncAccountStatus(
      c.appModel,
      backend,
    );
    return <String, Object?>{
      'backend': type.name,
      'signedIn': status.signedIn,
      'email': ?status.email,
    };
  },
);

/// OAuth cloud backends authenticate via a browser sign-in (handled by the
/// account row) rather than an inline credential box. Drives whether the
/// account/sign-in row appears in the sync-method group.
@visibleForTesting
bool isOAuthSyncBackend(SyncBackendType type) =>
    type == SyncBackendType.googleDrive ||
    type == SyncBackendType.oneDrive ||
    type == SyncBackendType.dropbox;
