import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/browser_feed.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/web_browser/pages/web_browser_page_common.dart';
import 'package:fushi/src/utils/components/fushi_form_dialog.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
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
class WebBrowserFeedsPage extends StatefulWidget {
  const WebBrowserFeedsPage.news({required this.prefs, this.onOpen, super.key})
    : subscription = null;
  const WebBrowserFeedsPage.filters({
    required FilterSubscriptionCommand this.subscription,
    super.key,
  }) : prefs = null,
       onOpen = null;
  final PrefStore? prefs;
  final WebBrowserPageOpenCallback? onOpen;
  final FilterSubscriptionCommand? subscription;

  @override
  State<WebBrowserFeedsPage> createState() => _FeedsState();
}

class _FeedsState extends State<WebBrowserFeedsPage> {
  bool get filters => widget.subscription != null;
  bool _busy = false;
  List<_Source> _sources = const <_Source>[];
  Uri? _active;
  BrowserFeed? _feed;
  @override
  void initState() {
    super.initState();
    unawaited(_run(_read));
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
    return FushiPageScaffold(
      title: filters ? t.web_adblock_custom : t.web_browser_feeds,
      masthead: true,
      actions: <Widget>[
        _action(
          FushiIcons.add,
          filters ? t.web_adblock_custom_add : t.web_browser_feeds_add,
          _add,
        ),
      ],
      body: webBrowserPageListView(
        replayKey: _active,
        children: <Widget>[
          if (filters || _sources.isEmpty)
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
                  onTap: widget.onOpen == null
                      ? null
                      : () {
                          widget.onOpen!(item.link, newTab: false);
                          unawaited(Navigator.of(context).maybePop());
                        },
                ),
              ),
          ],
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
