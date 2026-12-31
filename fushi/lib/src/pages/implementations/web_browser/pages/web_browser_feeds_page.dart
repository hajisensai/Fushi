import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/browser_feed.dart';
import 'package:fushi_engine/media/greader/greader_service.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/web_browser/pages/web_browser_page_common.dart';
import 'package:fushi/src/utils/components/fushi_form_dialog.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/web_browser/web_browser_prefs.dart';

/// RSS does not need the application model or a running filter engine.
typedef FilterSubscriptionCommand =
    Future<Map<String, Object?>> Function(
      String action, {
      String? url,
      String? text,
    });

/// Two explicit subscription surfaces share their add, update and remove flows.
/// News loads only on request. A remote rule change always requires a preview.
///
/// The news surface lists two kinds of source side by side: feeds added here by
/// address, and the subscriptions of a self-hosted RSS service the user signed
/// in to ([GReaderService]: FreshRSS, Miniflux...). Articles of the service also
/// carry read / star marks, kept in step with it.
class WebBrowserFeedsPage extends StatefulWidget {
  const WebBrowserFeedsPage.news({
    required this.prefs,
    required GReaderService this.account,
    this.onOpen,
    super.key,
  }) : subscription = null;
  const WebBrowserFeedsPage.filters({
    required FilterSubscriptionCommand this.subscription,
    super.key,
  }) : prefs = null,
       account = null,
       onOpen = null;
  final PrefStore? prefs;
  final GReaderService? account;
  final WebBrowserPageOpenCallback? onOpen;
  final FilterSubscriptionCommand? subscription;

  @override
  State<WebBrowserFeedsPage> createState() => _FeedsState();
}

class _FeedsState extends State<WebBrowserFeedsPage>
    with StateResourceScope<WebBrowserFeedsPage> {
  bool get filters => widget.subscription != null;
  bool _busy = false;
  List<_Source> _sources = const <_Source>[];
  Uri? _active;
  BrowserFeed? _feed;

  /// The open article list of the RSS service. Never set together with [_active]:
  /// one list is shown at a time.
  GReaderListing? _listing;

  @override
  void initState() {
    super.initState();
    if (widget.account case final GReaderService account) {
      ownSubscription(
        account.changes.listen((_) {
          if (mounted) setState(() {});
        }),
      );
    }
    unawaited(_run(_read));
    unawaited(_refreshAccount());
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
    } on Exception {
      if (mounted) showWebBrowserPageSnack(context, t.web_browser_feeds_error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<_Source> _news() {
    final Object? value = widget.prefs!.getPref(
      kWebBrowserRssSourcesPref,
      defaultValue: '[]',
    );
    if (value is! String) throw const FormatException('Invalid source storage');
    final Object? rows = jsonDecode(value);
    if (rows is! List<Object?>) throw const FormatException('Invalid sources');
    return rows.map((Object? row) {
      if (row is! Map<String, Object?> ||
          row['url'] is! String ||
          row['title'] is! String) {
        throw const FormatException('Invalid source');
      }
      return _Source(
        browserFeedSource(row['url']! as String),
        row['title']! as String,
      );
    }).toList();
  }

  Future<void> _read() async {
    if (!filters) {
      _sources = _news();
      return;
    }
    final Map<String, Object?> data = await widget.subscription!('list');
    _sources = <_Source>[
      for (final Object? row in (data['sources']! as List<Object?>))
        if (row case {
          'url': final String url,
          'count': final int count,
          'enabled': final bool enabled,
          'rollback': final bool rollback,
        })
          _Source(
            browserFeedSource(url),
            url,
            count: count,
            enabled: enabled,
            rollback: rollback,
          ),
    ];
  }

  Future<void> _change(
    Uri url,
    String action, {
    String? text,
    String? title,
  }) async {
    if (filters) {
      await widget.subscription!(action, url: url.toString(), text: text);
    } else {
      final List<_Source> next = _news()
        ..removeWhere((_Source s) => s.url == url);
      if (title != null) next.insert(0, _Source(url, title));
      await widget.prefs!.setPref(
        kWebBrowserRssSourcesPref,
        jsonEncode(<Object?>[
          for (final _Source s in next)
            <String, String>{'url': s.url.toString(), 'title': s.title},
        ]),
      );
    }
    await _read();
  }

  Future<void> _add() async {
    final List<String>? values = await showFushiFormDialog(
      context: context,
      title: filters ? t.web_adblock_custom_add : t.web_browser_feeds_add,
      icon: FushiIcons.add,
      fields: <FushiFormField>[
        FushiFormField(
          label: filters ? 'HTTPS URL' : t.web_browser_feeds_url,
          initialValue: '',
          hintText: 'https://example.org/',
          keyboardType: TextInputType.url,
        ),
      ],
    );
    if (values != null && mounted) {
      await _update(browserFeedSource(values.first));
    }
  }

  Future<void> _update(Uri url) async {
    if (!filters) {
      final BrowserFeed result = await loadBrowserFeed(url);
      if (!mounted) return;
      await _change(url, 'apply', title: result.title);
      _active = url;
      _feed = result;
      _listing = null;
      return;
    }
    final String text = await fetchBrowserSource(url);
    if (!mounted) return;
    final Map<String, Object?> data = await widget.subscription!(
      'preview',
      url: url.toString(),
      text: text,
    );
    if (!mounted) return;
    final bool accepted = await showFushiConfirmDialog(
      context: context,
      title: t.web_adblock_custom_apply,
      message:
          '$url\n\n'
          '${t.web_adblock_custom_count} · ${data['count']}\n${t.web_adblock_custom_ignored} · ${data['ignored']}',
    );
    if (accepted && mounted) await _change(url, 'apply', text: text);
  }

  Future<void> _delete(Uri url) async {
    if (await showFushiConfirmDialog(
          context: context,
          title: t.web_browser_feeds_remove,
          message: url.toString(),
          destructive: true,
          nearTrigger: true,
          confirmLabel: t.options_delete,
        ) &&
        mounted) {
      await _change(url, 'delete');
      if (_active == url) {
        _active = null;
        _feed = null;
      }
    }
  }

  // ── RSS service ──────────────────────────────────────────────────────

  /// Refreshes subscriptions and counts. A failure shows as the notice above the
  /// list ([GReaderService.problem]), not as a snack for something nobody asked for.
  Future<void> _refreshAccount() async {
    final GReaderService? account = widget.account;
    if (account?.account == null) return;
    try {
      await account!.refresh();
    } on GReaderException {
      // Shown by the notice.
    }
  }

  Future<void> _signIn() async {
    final GReaderService account = widget.account!;
    final GReaderAccountInfo? current = account.account;
    final List<String>? values = await showFushiFormDialog(
      context: context,
      title: t.web_browser_feeds_account_sign_in,
      message: t.web_browser_feeds_account_hint,
      icon: FushiIcons.account,
      confirmLabel: t.sync_sign_in,
      fields: <FushiFormField>[
        FushiFormField(
          label: t.server_address,
          initialValue: current?.server.toString() ?? '',
          hintText: 'https://rss.example.org',
          keyboardType: TextInputType.url,
        ),
        FushiFormField(
          label: t.sync_username,
          initialValue: current?.username ?? '',
        ),
        FushiFormField(
          label: t.web_browser_feeds_account_password,
          obscureText: true,
        ),
      ],
    );
    if (values == null || !mounted) return;
    try {
      await account.signIn(
        server: values[0],
        username: values[1],
        password: values[2],
      );
    } on GReaderException catch (e) {
      if (mounted) showWebBrowserPageSnack(context, _failureText(e.failure));
      return;
    } on FormatException {
      if (mounted) {
        showWebBrowserPageSnack(
          context,
          _failureText(GReaderFailure.notAService),
        );
      }
      return;
    }
    await _refreshAccount();
  }

  Future<void> _signOut() async {
    final GReaderService account = widget.account!;
    if (await showFushiConfirmDialog(
          context: context,
          title: t.web_browser_feeds_account_sign_out,
          message: <String>[
            t.web_browser_feeds_account_sign_out_hint,
            if (account.pendingCount > 0)
              t.web_browser_feeds_account_sign_out_pending(
                count: account.pendingCount,
              ),
          ].join('\n\n'),
          destructive: true,
          nearTrigger: true,
          confirmLabel: t.sync_sign_out,
        ) &&
        mounted) {
      await account.signOut();
      _listing = null;
    }
  }

  Future<void> _openStream(String stream) async {
    final GReaderListing listing = await widget.account!.open(stream);
    if (!mounted) return;
    _listing = listing;
    _active = null;
    _feed = null;
  }

  /// Marks do not wait for the page's other work: they are saved first and sent
  /// in the background.
  void _mark(GReaderEntry entry, GReaderFlag flag) => unawaited(
    widget.account!.mark(
      <String>[entry.id],
      flag: flag,
      value: !entry.flag(flag),
    ),
  );

  String _failureText(GReaderFailure failure) => switch (failure) {
    GReaderFailure.signInRejected => t.web_browser_feeds_account_rejected,
    GReaderFailure.notAService => t.web_browser_feeds_account_not_found,
    GReaderFailure.unavailable => t.web_browser_feeds_account_unavailable,
    GReaderFailure.refused ||
    GReaderFailure.badResponse => t.web_browser_feeds_account_refused,
    GReaderFailure.otherAccount => t.web_browser_feeds_account_other,
  };

  void _open(Uri link) {
    Navigator.of(context).pop();
    widget.onOpen!(link, newTab: false);
  }

  Widget _stream(
    GReaderService account,
    String stream,
    String title, {
    String? detail,
  }) {
    final int? unread = account.unreadCount(
      stream == GReaderStream.unread ? GReaderStream.all : stream,
    );
    final String subtitle = <String>[
      ?detail,
      if (unread != null && unread > 0)
        t.web_browser_feeds_unread_count(count: unread),
    ].join(' · ');
    return FushiListItem(
      key: ValueKey<String>('web_browser_feeds_stream_$stream'),
      selected: _listing?.stream == stream,
      title: Text(title),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      onTap: _busy ? null : () => unawaited(_run(() => _openStream(stream))),
    );
  }

  List<Widget> _accountSection(GReaderService account) {
    final GReaderAccountInfo? info = account.account;
    if (info == null) return const <Widget>[];
    final GReaderFailure? problem = account.problem;
    final int pending = account.pendingCount;
    return <Widget>[
      FushiSectionTitle.group(
        '${info.username} · ${info.server.host}',
        padding: const EdgeInsets.fromLTRB(32, 8, 16, 8),
        trailing: FushiOverflowMenu<String>(
          key: const ValueKey<String>('web_browser_feeds_account_menu'),
          tooltip: t.common_more_actions,
          onSelected: (String action) => unawaited(
            _run(
              () => switch (action) {
                'refresh' => _refreshAccount(),
                'sign_in' => _signIn(),
                _ => _signOut(),
              },
            ),
          ),
          items: <PopupMenuEntry<String>>[
            FushiPopupMenuItem<String>(
              value: 'refresh',
              label: t.refresh,
              icon: FushiIcons.refresh,
            ),
            FushiPopupMenuItem<String>(
              value: 'sign_in',
              label: t.web_browser_feeds_account_sign_in_again,
              icon: FushiIcons.login,
            ),
            FushiPopupMenuItem<String>(
              value: 'sign_out',
              label: t.sync_sign_out,
              icon: FushiIcons.logout,
            ),
          ],
        ),
      ),
      if (problem != null || pending > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: FushiInlineNotice(
            severity: problem == null
                ? FushiNoticeSeverity.info
                : FushiNoticeSeverity.warning,
            message: <String>[
              if (problem != null) _failureText(problem),
              if (pending > 0) t.web_browser_feeds_pending(count: pending),
            ].join('\n'),
            actions: <Widget>[
              if (problem == GReaderFailure.signInRejected)
                FushiTextButton(
                  onPressed: _busy ? null : () => unawaited(_run(_signIn)),
                  child: Text(t.web_browser_feeds_account_sign_in_again),
                )
              else if (problem != null)
                FushiTextButton(
                  onPressed: _busy
                      ? null
                      : () => unawaited(_run(_refreshAccount)),
                  child: Text(t.retry),
                ),
            ],
          ),
        ),
      FushiStaggeredEntrance(
        index: 0,
        child: FushiGroupedList(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: <Widget>[
            _stream(account, GReaderStream.unread, t.web_browser_feeds_unread),
            _stream(
              account,
              GReaderStream.starred,
              t.web_browser_feeds_starred,
            ),
            for (final GReaderSubscription s in account.subscriptions)
              _stream(account, s.id, s.title, detail: s.folder),
          ],
        ),
      ),
      const SizedBox(height: 16),
    ];
  }

  Widget _article(GReaderEntry e, Map<String, String> feedTitles) {
    final Uri? link = e.link;
    return FushiListItem(
      key: ValueKey<String>('web_browser_feeds_article_${e.id}'),
      titleMaxLines: 2,
      title: Text(
        e.title,
        style: e.read
            ? TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)
            : const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(feedTitles[e.streamId] ?? link?.host ?? ''),
      onTap: widget.onOpen == null || link == null
          ? null
          : () {
              if (!e.read) _mark(e, GReaderFlag.read);
              _open(link);
            },
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiIconButton(
            icon: e.starred
                ? FushiIcons.filled(FushiIcons.star)
                : FushiIcons.star,
            tooltip: e.starred
                ? t.web_browser_feeds_unstar
                : t.web_browser_feeds_star,
            onTap: () => _mark(e, GReaderFlag.starred),
          ),
          FushiIconButton(
            icon: e.read ? FushiIcons.check : FushiIcons.emailUnread,
            tooltip: e.read
                ? t.manga_series_mark_unread
                : t.manga_series_mark_read,
            onTap: () => _mark(e, GReaderFlag.read),
          ),
        ],
      ),
    );
  }

  List<Widget> _articles(GReaderService account, GReaderListing listing) {
    final Map<String, String> feedTitles = <String, String>{
      for (final GReaderSubscription s in account.subscriptions) s.id: s.title,
    };
    return <Widget>[
      FushiSectionTitle.group(switch (listing.stream) {
        GReaderStream.unread => t.web_browser_feeds_unread,
        GReaderStream.starred => t.web_browser_feeds_starred,
        _ => feedTitles[listing.stream] ?? listing.stream,
      }, padding: const EdgeInsets.fromLTRB(32, 16, 32, 8)),
      if (listing.ids.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
          child: Text(t.web_browser_feeds_no_articles),
        ),
      for (final (int index, String id) in listing.ids.indexed)
        if (account.entry(id) case final GReaderEntry e)
          FushiStaggeredEntrance(
            key: ValueKey<String>(id),
            index: index + 1,
            child: _article(e, feedTitles),
          ),
      if (listing.hasMore)
        Center(
          child: FushiTextButton(
            onPressed: _busy
                ? null
                : () => unawaited(_run(() => account.more(listing))),
            child: Text(t.discovery_load_more),
          ),
        ),
    ];
  }

  Widget _action(IconData icon, String label, Future<void> Function() action) =>
      FushiIconButton(
        icon: icon,
        tooltip: label,
        busy: _busy,
        onTap: _busy ? null : () => unawaited(_run(action)),
      );

  Widget _source(_Source s) => FushiListItem(
    selected: s.url == _active,
    title: Text(s.title),
    subtitle: Text(
      filters
          ? '${s.count} · ${s.enabled ? t.web_adblock_custom_enable : t.web_adblock_custom_disable}'
          : s.url.host,
    ),
    onTap: _busy ? null : () => unawaited(_run(() => _update(s.url))),
    trailing: _busy
        ? null
        : FushiOverflowMenu<String>(
            tooltip: t.common_more_actions,
            onSelected: (String action) => unawaited(
              _run(
                () => switch (action) {
                  'delete' => _delete(s.url),
                  'refresh' => _update(s.url),
                  _ => _change(s.url, action),
                },
              ),
            ),
            items: <PopupMenuEntry<String>>[
              FushiPopupMenuItem<String>(
                value: 'refresh',
                label: t.refresh,
                icon: FushiIcons.refresh,
              ),
              if (filters)
                FushiPopupMenuItem<String>(
                  value: s.enabled ? 'disable' : 'enable',
                  label: s.enabled
                      ? t.web_adblock_custom_disable
                      : t.web_adblock_custom_enable,
                  icon: s.enabled ? FushiIcons.block : FushiIcons.check,
                ),
              if (s.rollback)
                FushiPopupMenuItem<String>(
                  value: 'rollback',
                  label: t.web_adblock_custom_undo,
                  icon: FushiIcons.undo,
                ),
              FushiPopupMenuItem<String>(
                value: 'delete',
                label: t.options_delete,
                icon: FushiIcons.delete,
              ),
            ],
          ),
  );

  @override
  Widget build(BuildContext context) {
    final BrowserFeed? feed = _feed;
    final GReaderService? account = widget.account;
    final GReaderListing? listing = _listing;
    return FushiPageScaffold(
      title: filters ? t.web_adblock_custom : t.web_browser_feeds,
      masthead: true,
      actions: <Widget>[
        if (account != null && account.account == null)
          _action(
            FushiIcons.account,
            t.web_browser_feeds_account_sign_in,
            _signIn,
          ),
        _action(
          FushiIcons.add,
          filters ? t.web_adblock_custom_add : t.web_browser_feeds_add,
          _add,
        ),
      ],
      body: webBrowserPageListView(
        replayKey: listing ?? _active,
        children: <Widget>[
          if (account != null) ..._accountSection(account),
          if (filters || (_sources.isEmpty && account?.account == null))
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                filters ? t.web_adblock_custom_hint : t.web_browser_feeds_empty,
              ),
            ),
          if (_sources.isNotEmpty)
            FushiStaggeredEntrance(
              index: 0,
              child: FushiGroupedList(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: _sources.map(_source).toList(),
              ),
            ),
          if (feed != null) ...<Widget>[
            FushiSectionTitle.group(
              feed.title,
              padding: const EdgeInsets.fromLTRB(32, 16, 32, 8),
            ),
            for (final (int index, BrowserHeadline item)
                in feed.headlines.indexed)
              FushiStaggeredEntrance(
                index: index + 1,
                child: FushiListItem(
                  title: Text(item.title),
                  subtitle: Text(item.link.host),
                  onTap: widget.onOpen == null ? null : () => _open(item.link),
                ),
              ),
          ],
          if (account != null && listing != null)
            ..._articles(account, listing),
        ],
      ),
    );
  }
}

class _Source {
  const _Source(
    this.url,
    this.title, {
    this.enabled = true,
    this.rollback = false,
    this.count = 0,
  });
  final Uri url;
  final String title;
  final bool enabled;
  final bool rollback;
  final int count;
}
