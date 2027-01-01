import 'package:fushi/src/sync/backup_service.dart'
    show RestoreRecoveryPendingException, SrsRestoreBlockedException;
import 'package:fushi_engine/srs/srs_backup_bundle.dart'
    show SrsBackupTooNewException;
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart'
    show InterconnectProfileDenial, InterconnectProfileRejected;
import 'package:fushi/src/sync/cloud_error_text.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_transient_error.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        DatabaseSwapBusyException,
        kLegacySchemaBridgeAppVersion,
        kLegacySchemaBridgeReleaseUrl,
        NotEnoughSpaceException,
        UnsupportedLegacySchemaException;

/// Localized friendly clause for a known error class, or null if the error is
/// not one we recognize (caller decides the fallback).
String? _friendlyClause(Object error) {
  // 最低 schema 门槛：备份 / 迁移包里的库比本版本能升级的下限还老。恢复在任何
  // 破坏性动作之前就拒绝了，当前数据没动；告诉用户先装桥接版本导入一次。
  if (error is UnsupportedLegacySchemaException) {
    return t.backup_legacy_schema(
      version: kLegacySchemaBridgeAppVersion,
      url: kLegacySchemaBridgeReleaseUrl,
    );
  }
  // 复习（G11-4）：本机复习库还没升级完 / 备份的复习数据来自更新版本，还原在动任何文件之前拒绝了。
  // 换库时别的进程（查词弹窗等）还开着库、没能让它交出：换库整体拒绝，数据没动。
  if (error is NotEnoughSpaceException) {
    return t.auto_backup_error_not_enough_space;
  }
  if (error is DatabaseSwapBusyException) {
    return t.backup_db_swap_busy;
  }
  if (error is RestoreRecoveryPendingException) {
    return t.backup_restore_recovery_pending;
  }
  if (error is SrsRestoreBlockedException) {
    return t.backup_srs_restore_blocked;
  }
  if (error is SrsBackupTooNewException) {
    return t.backup_srs_restore_too_new;
  }
  // BUG-1323 / BUG-1348：凡是**有类型可依**的鉴权失败都在这里一次分派掉，绝不落到
  // 下面的字符串猜测区。下面那条 `error is SyncAuthError && l.contains('auth')` 会把
  // 任何带 'auth' 字样的鉴权错误都说成「登录已过期」——403 的凭据是好的，而
  // 「Timed out waiting for **authorization**」压根不是凭据问题（浏览器回调没回来），
  // 两者都会被它误捕。
  if (error is SyncAuthError && error.kind != SyncAuthFailureKind.credentials) {
    return friendlySyncAuthFailure(error.kind, error.serverReason);
  }
  // 反馈 G-ebgSnoK8：互联配置搬运被 host 明确拒绝，按结构化码给可操作的本地化原因
  // （以前是 host 的英文原文拼进「服务端拒绝了这次请求：……」）。
  if (error is InterconnectProfileRejected) {
    return interconnectProfileDenialText(error.denial);
  }
  // BUG-1693：互联对端一台都探不到——最常见成因是对端没运行 Fushi / 设备离线，
  // 不是本机网络故障。按类型分派（此前它落到兜底、裸英文
  // 'No reachable Fushi server address' 直接上屏）。
  if (error is SyncPeerUnreachableError) {
    return t.sync_err_peer_unreachable;
  }
  if (error is SshHostKeyChangedException) {
    return t.sync_err_host_key_changed;
  }
  final String msg = error is SyncBackendError
      ? error.message
      : _rawMessage(error);
  final String l = msg.toLowerCase();

  // 限流和空间满先认：响应正文里什么字都可能有，下面的字样判断会误捕。有状态码就信状态码，
  // 限流的正文常带 quota（请求配额），不能说成空间满。
  if (error is SyncTransientHttpError && error.statusCode == 429) {
    return t.sync_err_rate_limited;
  }
  switch (classifyCloudErrorText(msg)) {
    case CloudErrorTextKind.rateLimited:
      return t.sync_err_rate_limited;
    case CloudErrorTextKind.storageFull:
      return t.sync_err_quota;
    case null:
      break;
  }

  // This build has no real OAuth credentials baked in (the placeholder secret
  // shipped instead of a real one) — caught fail-fast before the browser flow.
  // Tell the user to get a properly configured build, not "sign in again".
  // Checked first because the marker is unambiguous (TODO-045).
  if (l.contains('sync_credentials_not_configured')) {
    return t.sync_err_not_configured;
  }

  // Configuration / validation problems are not "expired auth" — show the
  // (usually readable) raw reason instead of mislabeling them. This gate stays
  // NARROW: a bare 'credentials' substring used to live here, but it also
  // swallowed googleapis_auth's "Failed to obtain access credentials. Error:
  // invalid_client ... 401" (a real auth-config rejection handled below), so it
  // was dropped — invalid_client now reaches its own branch (TODO-045).
  if (l.contains('not configured') ||
      l.contains('requires') ||
      l.contains('missing')) {
    return null;
  }

  // invalid_client = the OAuth client_id/secret baked into this build is wrong
  // (e.g. CI shipped the placeholder secret). It surfaces as a 401 from the
  // token endpoint, but "sign-in expired" is the wrong fix — the user must
  // update to a build with valid credentials. Check it BEFORE the generic 401
  // branch so the more actionable message wins (TODO-045).
  if (l.contains('invalid_client')) {
    return t.sync_err_invalid_client;
  }
  // TODO-836: a 403 insufficient_scope means the sync scope changed
  // (drive.file → drive.appdata) and the old grant is now insufficient — the
  // user must re-consent. Matched BEFORE the 401 branch: the www-authenticate
  // string can carry 'unauthorized' too, and mislabeling this as "sign-in
  // expired" hides that it's a permission upgrade. The literal substrings here
  // match the marker GoogleDriveHandler throws ('insufficient_scope').
  if (l.contains('insufficient_scope') ||
      l.contains('insufficientpermissions') ||
      (l.contains('403') && l.contains('insufficient'))) {
    return t.sync_err_scope_upgrade;
  }
  // Treat as expired/unauthorized only when the message actually says so;
  // a bare SyncAuthError can also mean "not configured" (handled above).
  if (l.contains('401') ||
      l.contains('unauthorized') ||
      l.contains('authentication expired') ||
      l.contains('expired') ||
      l.contains('invalid_grant') ||
      l.contains('refresh token') ||
      (error is SyncAuthError &&
          (l.contains('auth') || l.contains('sign') || l.contains('token')))) {
    return t.sync_err_auth_expired;
  }
  if (l.contains('timed out') ||
      l.contains('timeout') ||
      l.contains('信号灯超时') || // Windows ERROR_SEM_TIMEOUT
      l.contains('errno = 121') ||
      l.contains('errno = 110')) {
    return t.sync_err_timeout;
  }
  if (l.contains('socketexception') ||
      l.contains('clientexception') ||
      l.contains('handshakeexception') ||
      l.contains('failed host lookup') ||
      l.contains('connection refused') ||
      l.contains('connection closed') ||
      l.contains('connection reset') ||
      l.contains('network is unreachable')) {
    return t.sync_err_network;
  }
  return null;
}

/// 一条鉴权失败的**可操作**句子。抛出的 [SyncAuthError] 与报告里沉淀下来的
/// `SyncAuthFailure` 共用同一套措辞，免得同一件事在两条路径上说两种话。
///
/// 参数只取 [SyncAuthFailureKind] 与服务端原因两个基元，故本文件不需要反向
/// 依赖 sync_orchestrator（错误文案层不该知道同步编排层的存在）。
String friendlySyncAuthFailure(SyncAuthFailureKind kind, String? serverReason) {
  switch (kind) {
    case SyncAuthFailureKind.credentials:
      return t.sync_err_auth_expired;
    case SyncAuthFailureKind.browserTimeout:
      // BUG-1348：浏览器授权页没能把回调送回 app。凭据没坏，叫用户「重新登录」只会让他
      // 把同一条死路再走一遍——要说的是「回调没回来，让代理放行本机回环」。
      return t.sync_err_browser_timeout;
    case SyncAuthFailureKind.cancelled:
      // BUG-2120：用户自己取消的。设置页对它静默；这里只为把 switch 补全（同步报告
      // 等其它出口若沉淀了这条失败，也该说「已取消」而不是「登录过期」）。
      return t.sync_err_sign_in_cancelled;
    case SyncAuthFailureKind.forbidden:
      final String? reason = serverReason;
      if (reason == null || reason.isEmpty) return t.sync_err_forbidden;
      return t.sync_err_forbidden_detail(reason: reason);
    case SyncAuthFailureKind.pairingRejected:
      // BUG-2377：互联没有「登录」。对端 401 = 它不再认本机的配对 token（多半是
      // 对方把本机从已配对列表里删了，或对端重装/重置后换了 token）。唯一可操作
      // 的是重新配对——叫用户「重新登录」是把他指向应用里根本不存在的入口。
      return t.sync_err_pairing_rejected;
    case SyncAuthFailureKind.pairingNotConfigured:
      // 一台对端都没配对：以前落到字符串层的 `contains('not configured')` → 返回
      // null → 裸英文 'Fushi server credentials not configured' 直接上屏。
      return t.sync_err_not_paired;
    case SyncAuthFailureKind.htmlPage:
      // BUG-2631：服务端回的是网页（Cloudflare 挑战 / 反代错误页 / URL 是个网站）。
      // 凭据没被评估过，「你的登录没问题」是错的；可操作项是核对地址。
      // serverReason 在这条上只会是网页标题，整页标记在读体那层就已被丢掉。
      final String? title = serverReason;
      if (title == null || title.isEmpty) return t.sync_err_html_page;
      return t.sync_err_html_page_detail(title: title);
    case SyncAuthFailureKind.hostKeyChanged:
      return t.sync_err_host_key_changed;
  }
}

/// 互联配置搬运的 host 拒绝原因 → 给用户的一句话（告诉用户去哪里改）。
String interconnectProfileDenialText(InterconnectProfileDenial denial) =>
    switch (denial) {
      InterconnectProfileDenial.disabled =>
        t.interconnect_profile_reason_disabled,
      InterconnectProfileDenial.httpsRequired =>
        t.interconnect_profile_reason_https,
      InterconnectProfileDenial.peerTokenRequired =>
        t.interconnect_profile_reason_pairing,
      InterconnectProfileDenial.unavailable =>
        t.interconnect_profile_reason_unavailable,
    };

String _rawMessage(Object error) => error is SyncBackendError
    ? error.message
    : error is SyncAuthError
    ? error.message
    : error.toString();

/// Complete, user-facing message for an error shown on its own (snackbar,
/// dialog body). Known errors become a friendly localized sentence; unknown
/// ones fall back to the raw message wrapped in [t.sync_error] so the original
/// text is never hidden.
String friendlySyncError(Object error) =>
    _friendlyClause(error) ?? t.sync_error(message: _rawMessage(error));

/// Friendly clause only, for embedding in another template's `message:` slot
/// (e.g. `t.sync_webdav_test_failed(message: ...)`). Falls back to the raw
/// message so nothing is hidden, without double-wrapping in [t.sync_error].
String friendlySyncErrorDetail(Object error) =>
    _friendlyClause(error) ?? _rawMessage(error);

/// 53NT7G_tSO：互联「测试连接」里一条地址失败的**原因**（显示在那一行下面）。
///
/// 以前失败一律只是一个 ✗：token 被对端作废、地址根本没记录证书、超时、连不上，
/// 在界面上一模一样，用户无从知道该重新配对还是该查网络。
///
/// [hasPinnedCertificate] = 这条地址是否记录了对端证书指纹。没记录却要走 https
/// （手动补的外网地址最常见）时，自签证书必然校验失败——要说的是「这条地址没配对
/// 过、点重新配对」，而不是笼统的「无法连接」。
String interconnectTestFailureReason(
  Object error, {
  required bool hasPinnedCertificate,
}) {
  if (error is SyncAuthError) return friendlySyncErrorDetail(error);
  final String l = _rawMessage(error).toLowerCase();
  final bool tls =
      l.contains('handshakeexception') ||
      l.contains('certificate_verify_failed') ||
      l.contains('certificate verify failed');
  if (tls) {
    return hasPinnedCertificate
        ? t.sync_pair_tls_failed
        : t.interconnect_peer_certificate_unpinned;
  }
  return friendlySyncErrorDetail(error);
}
