// One mailbox, one machine cap and one scheduler. Only the API routine
// that starts a worker belongs to an account. A seat is not an account:
// any worker of this pool can claim any outstanding offer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'sched_cloud_standing.dart' show SchedCloudMiss;
import 'sched_machine_record.dart';
import 'sched_worker_config.dart' show DistConfigError;

/// A subscription renewal can clear 403 without changing the token. An
/// invalid credential (401) or a missing file needs the longer owner rest.
bool schedCloudOwnersToFix(int code) => code == HttpStatus.unauthorized;

class SchedClaudeAccount {
  SchedClaudeAccount._(this.url, this.tokenFile);

  final Uri url;
  final File tokenFile;

  /// Stable across reordering. Never put an endpoint, path or credential
  /// in the scheduler's status, logs, cache key text or failure records.
  late final String id = sha256
      .convert(
        utf8.encode(
          '$url\n${Platform.isWindows ? tokenFile.path.toLowerCase() : tokenFile.path}',
        ),
      )
      .toString();

  int get modified => tokenFile.statSync().modified.microsecondsSinceEpoch;

  static SchedClaudeAccount parse(Object? entry) {
    if (entry is! Map) throw DistConfigError('expected an account object');
    final Object? url = entry['fireUrl'];
    final Object? file = entry['tokenFile'];
    if (url is! String ||
        !RegExp(
          r'^https://api\.anthropic\.com/[a-zA-Z0-9_/-]+/fire$',
        ).hasMatch(url.trim())) {
      throw DistConfigError(
        '"fireUrl" must be the routine\'s https://api.anthropic.com/.../fire',
      );
    }
    if (file is! String ||
        file.contains(RegExp(r'[\r\n\x00]')) ||
        !File(file.trim()).isAbsolute) {
      throw DistConfigError('"tokenFile" must be an absolute path');
    }
    return SchedClaudeAccount._(
      Uri.parse(url.trim()),
      File.fromUri(File(file.trim()).uri.normalizePath()),
    );
  }

  /// Old clients keep reading the top-level pair. The accounts array
  /// supplies only the additional triggers, sharing the rest of the config.
  static List<SchedClaudeAccount> read(
    Map<Object?, Object?> json, {
    void Function(String)? bad,
  }) {
    final Object? extra = json['accounts'];
    if (extra != null && extra is! List) {
      if (bad == null) throw DistConfigError('"accounts" must be an array');
      bad('Ignoring invalid "accounts": expected an array');
    }
    final List<Object?> all = <Object?>[
      if (json.containsKey('fireUrl') || json.containsKey('tokenFile')) json,
      if (extra is List) ...extra,
    ];
    final List<SchedClaudeAccount> accounts = <SchedClaudeAccount>[];
    for (int i = 0; i < all.length; i++) {
      try {
        final SchedClaudeAccount a = parse(all[i]);
        if (accounts.any(
          (SchedClaudeAccount b) =>
              a.url == b.url ||
              (Platform.isWindows
                  ? a.tokenFile.path.toLowerCase() ==
                        b.tokenFile.path.toLowerCase()
                  : a.tokenFile.path == b.tokenFile.path),
        )) {
          throw DistConfigError('duplicate routine or token file');
        }
        accounts.add(a);
      } on DistConfigError catch (e) {
        if (bad == null) rethrow;
        bad('Claude account #${i + 1} skipped: ${e.message}');
      }
    }
    if (accounts.isEmpty) throw DistConfigError('no Claude trigger configured');
    return List<SchedClaudeAccount>.unmodifiable(accounts);
  }
}

/// HTTP status once the server has answered. Null means delivery is
/// uncertain. It must not result in a second paid request for that offer.
typedef SchedClaudePost =
    Future<({int? code, String? body})> Function(Uri url, String token);

/// What an answer that names no session looks like, without what it says: of a
/// field that is an id or a link its kind and length, and for a link its host.
String schedClaudeShape(String? body) {
  if (body == null) return 'no body';
  String shape(Object? v) {
    if (v is! String) return '${v.runtimeType}';
    final Uri? link = v.contains('://') ? Uri.tryParse(v) : null;
    if (link != null) {
      return 'link to ${link.host}, ${link.pathSegments.length} parts, '
          '${v.length} long${link.hasQuery ? ', with a query' : ''}';
    }
    final String? kind = RegExp(r'^[a-z]{1,16}(?=[_-])').firstMatch(v)?[0];
    return '${kind == null ? 'text' : '$kind...'}, ${v.length} long';
  }

  try {
    final Object? m = jsonDecode(body);
    if (m is! Map) return 'JSON, no object';
    final String fields = <String>[
      for (final MapEntry<Object?, Object?> e in m.entries.take(12))
        '${e.key}: ${shape(e.value)}',
    ].join('; ').replaceAll(RegExp(r'[^ -~]'), '?');
    return '{${fields.length > 300 ? fields.substring(0, 300) : fields}}';
  } on FormatException {
    return '${body.length} characters, not JSON';
  }
}

/// The session that an accepted trigger says it began, as a link the owner can
/// open; null: [body] names none. "Accepted" is not "running": at the account's
/// limit of tasks at the same time the session never starts, which only its
/// page says (BUG-7014).
///
/// The service's own link as it is, where it leads to Claude and has nothing
/// that does not belong into one line: how its ids are made is not documented
/// for good (2026-12-31 four were accepted whose id was not of the documented
/// form). Else the id, on the page of sessions.
String? schedClaudeSession(String? body) {
  try {
    final Object? m = jsonDecode(body ?? '');
    if (m is! Map) return null;
    final Object? url = m['claude_code_session_url'];
    if (url is String &&
        RegExp(
          r'^https://(?:claude\.ai|(?:[a-z]+\.)?claude\.com)/[!-~]{1,200}$',
        ).hasMatch(url)) {
      return url;
    }
    final Object? id = m['claude_code_session_id'];
    return id is String && RegExp(r'^[0-9A-Za-z_-]{8,100}$').hasMatch(id)
        ? 'https://claude.ai/code/$id'
        : null;
  } on FormatException {
    return null;
  }
}

Future<({int? code, String? body})> _post(Uri url, String token) async {
  final HttpClient http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..findProxy = HttpClient.findProxyFromEnvironment;
  try {
    final HttpClientRequest q = await http.postUrl(url);
    q
      ..followRedirects = false
      ..headers.set(HttpHeaders.authorizationHeader, 'Bearer $token')
      ..headers.set('anthropic-version', '2023-06-01')
      ..headers.set('anthropic-beta', 'experimental-cc-routine-2026-04-01')
      ..headers.contentType = ContentType.json
      ..write('{}');
    final HttpClientResponse r = await q.close().timeout(
      const Duration(seconds: 60),
    );
    String? body;
    try {
      body = await utf8.decodeStream(r).timeout(const Duration(seconds: 10));
    } on Exception {
      // The status alone says whether it was accepted.
    }
    return (code: r.statusCode, body: body);
  } on Exception {
    return (code: null, body: null);
  } finally {
    http.close(force: true);
  }
}

class _AccountState {
  _AccountState(this.account, this.record) {
    final Object? saved = record.read()?.data;
    if (saved is Map &&
        saved['at'] is int &&
        saved['stamp'] is int &&
        saved['code'] is int) {
      failure = (
        at: saved['at'] as int,
        stamp: saved['stamp'] as int,
        code: saved['code'] as int,
      );
    }
  }
  final SchedClaudeAccount account;
  final SchedMachineRecord record;
  ({int at, int stamp, int code})? failure;
  bool confirmed = false;
  // Several independent offers may be in flight after a successful probe.
  // A late reply must not clear a newer refusal or replace a new credential.
  int issued = 0;
  int settled = 0;
  Completer<void>? probing;

  int get until {
    final f = failure;
    if (f == null || account.modified != f.stamp) return 0;
    final SchedCloudMiss kind = f.code == 0 || schedCloudOwnersToFix(f.code)
        ? SchedCloudMiss.owner
        : SchedCloudMiss.passes;
    return f.at + kind.rest.inMilliseconds;
  }

  String get why {
    final int? code = failure?.code;
    return switch (code) {
      0 => 'token unavailable',
      -1 => 'no acknowledgement',
      _ => 'HTTP $code',
    };
  }

  void remember(int? code, int now, int stamp, void Function(String) log) {
    if (code == null && failure == null) return;
    failure = code == null ? null : (at: now, stamp: stamp, code: code);
    try {
      record.write(
        code == null
            ? <String, Object?>{}
            : <String, Object?>{'at': now, 'stamp': stamp, 'code': code},
      );
    } on FileSystemException {
      log(
        'could not persist the Claude account cooldown; it remains in memory',
      );
    }
  }
}

/// Shared across slots and config refreshes of one daemon, so an expired
/// account is probed once, even if sixteen workers are wanted simultaneously.
class SchedClaudeAccounts {
  SchedClaudeAccounts(
    this.dir, {
    DateTime Function()? clock,
    SchedClaudePost? post,
  }) : _clock = clock ?? DateTime.now,
       _postTrigger = post ?? _post;
  final Directory dir;
  final DateTime Function() _clock;
  final SchedClaudePost _postTrigger;
  List<_AccountState> _all = <_AccountState>[];

  void configure(List<SchedClaudeAccount> accounts) {
    final Map<String, _AccountState> old = <String, _AccountState>{
      for (final _AccountState a in _all) a.account.id: a,
    };
    _all = <_AccountState>[
      for (final SchedClaudeAccount a in accounts)
        old[a.id] ??
            _AccountState(a, SchedMachineRecord('${dir.path}/account-${a.id}')),
    ];
  }

  int get _now => _clock().millisecondsSinceEpoch;

  /// Since when no account may be asked, and why. The reason is part of what
  /// tells one outage from the next (SchedCloudStandings.see), so it is the
  /// refusals alone; how long they last yet is in [summary].
  ({int atMs, String why})? get blocked {
    final int now = _now;
    int latest = 0;
    for (final _AccountState a in _all) {
      if (a.until <= now) return null;
      if (a.failure!.at > latest) latest = a.failure!.at;
    }
    final String refusals = <String>[
      for (final (int i, _AccountState a) in _all.indexed) '#${i + 1} ${a.why}',
    ].join(', ');
    return (atMs: latest, why: 'no Claude account ready ($refusals)');
  }

  /// How each account stands now, for the status and the log.
  String get summary {
    final int now = _now;
    final List<String> lines = <String>[];
    for (final (int i, _AccountState a) in _all.indexed) {
      final int remaining = a.until - now;
      final String status = remaining > 0
          ? '${a.why}, retry on demand in ${(remaining / Duration.millisecondsPerMinute).ceil()} min'
          : a.probing != null
          ? 'checking'
          : a.confirmed
          ? 'accepted'
          : 'eligible';
      lines.add('#${i + 1} $status');
    }
    return lines.join(', ');
  }

  /// Primary first. Only an explicit rejection or unusable credential permits
  /// the same published offer to try the next routine. No receipt or a 5xx
  /// may follow an accepted POST, so wait for the normal mailbox heartbeat.
  Future<bool> fire({
    required bool Function() current,
    required void Function(String) log,
    void Function(String session)? began,
  }) async {
    final Set<String> tried = <String>{};
    while (current()) {
      final int now = _now;
      final _AccountState? a = _all
          .where(
            (_AccountState s) =>
                !tried.contains(s.account.id) && s.until <= now,
          )
          .firstOrNull;
      if (a == null) return false;
      if (a.probing case final Completer<void> pending) {
        await pending.future;
        continue;
      }
      final String name = 'Claude #${_all.indexOf(a) + 1}';
      tried.add(a.account.id);
      // Share the decision of a first attempt, not the accepted worker:
      // once confirmed, each independent slot still needs its own POST.
      final Completer<void>? gate = a.confirmed ? null : Completer<void>();
      a.probing = gate;
      final int serial = ++a.issued;
      try {
        final int stamp = a.account.modified;
        String token = '';
        try {
          token = a.account.tokenFile.readAsStringSync().trim();
        } on FileSystemException {
          token = '';
        } on FormatException {
          token = '';
        }
        int? code;
        String? session;
        String? body;
        if (token.isEmpty ||
            token.contains(RegExp(r'[\x00-\x20\x7f-\uffff]'))) {
          code = 0;
        } else {
          try {
            final ({int? code, String? body}) reply = await _postTrigger(
              a.account.url,
              token,
            );
            code = reply.code;
            body = reply.body;
            session = schedClaudeSession(body);
          } on Exception {
            code = null;
          }
        }
        final bool unknown =
            code == null || code == HttpStatus.requestTimeout || code >= 500;
        final bool accepted = code != null && code >= 200 && code < 300;
        if (_all.contains(a) &&
            serial > a.settled &&
            a.account.modified == stamp) {
          a.settled = serial;
          a.confirmed = accepted;
          // Other outstanding slots may use a different account. This one
          // keeps its offer until a heartbeat or the normal arrival timeout.
          a.remember(
            accepted
                ? null
                : unknown
                ? -1
                : code,
            _now,
            stamp,
            log,
          );
        }
        if (unknown) {
          log('$name: no definite acknowledgement; awaiting heartbeat');
          return true;
        }
        if (accepted) {
          log(
            '$name: trigger accepted '
            '(${session ?? 'names no session: ${schedClaudeShape(body)}'})',
          );
          if (session != null) began?.call(session);
          return true;
        }
        log('$name: ${code == 0 ? 'token unavailable' : 'HTTP $code'}');
      } finally {
        gate?.complete();
        if (identical(a.probing, gate)) a.probing = null;
      }
    }
    return false;
  }
}
