import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/sync/remote_book_source_host.dart'
    show remoteBookSourceHost;
import 'package:fushi/src/sync/hidden_remote_book.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart' show syncBackendLabel;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteBookInfo;
import 'package:fushi_engine/sync/sync_backend_type.dart';

/// 「已从本机移除的远端书」找回列表（反馈 nvlhtczbro，所有者 2026-10-10 拍板）。
///
/// 数据来自偏好 `hidden_remote_books`（[PreferencesRepository.hiddenRemoteBooks]），
/// 按来源分组。每行「恢复」= 从隐藏清单删掉这条，书架订阅了偏好变更，占位卡随即
/// 回来；「清除记录」= 同样删掉这条（远端那本书已经不存在时用它收拾）。页头「全部
/// 恢复」清空整张清单。
///
/// [remoteSourcesLoader] 非空时会问一次当前**每个**远端来源的书目（互联与云盘并存，
/// 拍板台 pr4581-remote-sources）：条目的来源是当前来源之一（互联还要对端身份对得上）、
/// 那个来源的书目里已没有这本的行标「远端已不存在」。拉取失败 / 来源不是当前来源 /
/// 旧条目没记对端身份时不下结论。
class HiddenRemoteBooksPage extends StatefulWidget {
  const HiddenRemoteBooksPage({
    required this.prefs,
    this.remoteSourcesLoader,
    this.sourceHostResolver,
    super.key,
  });

  final PreferencesRepository prefs;
  final Future<List<RemoteBookClient>> Function()? remoteSourcesLoader;

  /// 当前远端来源的对端身份（生产接 [remoteBookSourceHost]）。null = 不知道，互联
  /// 条目一律不判「远端已不存在」。
  final Future<String?> Function(RemoteBookClient client)? sourceHostResolver;

  @override
  State<HiddenRemoteBooksPage> createState() => _HiddenRemoteBooksPageState();
}

class _HiddenRemoteBooksPageState extends State<HiddenRemoteBooksPage>
    with StateResourceScope<HiddenRemoteBooksPage> {
  /// 当前各远端来源（按来源身份）的对端身份与书目里的身份键；没有某个来源的条目 =
  /// 那个来源未知（不是当前来源 / 拉取失败）。
  Map<String, ({String? host, Set<String> remoteIds})> _liveSources =
      const <String, ({String? host, Set<String> remoteIds})>{};

  @override
  void initState() {
    super.initState();
    listenTo(widget.prefs, _onPrefs);
    _probeRemote();
  }

  void _onPrefs() {
    if (mounted) setState(() {});
  }

  Future<void> _probeRemote() async {
    final Future<List<RemoteBookClient>> Function()? loader =
        widget.remoteSourcesLoader;
    if (loader == null) return;
    final List<RemoteBookClient> clients;
    try {
      clients = await loader();
    } catch (e) {
      debugPrint('[hidden-remote-books] remote sources failed: $e');
      return;
    }
    // 各来源各自核对，一个来源拉取失败只让它的条目不下结论。
    final List<({String sourceId, String? host, Set<String> remoteIds})?>
    probed = await Future.wait(
      <Future<({String sourceId, String? host, Set<String> remoteIds})?>>[
        for (final RemoteBookClient client in clients) _probeSource(client),
      ],
    );
    if (!mounted) return;
    setState(() {
      _liveSources = <String, ({String? host, Set<String> remoteIds})>{
        for (final ({String sourceId, String? host, Set<String> remoteIds}) p
            in probed.nonNulls)
          p.sourceId: (host: p.host, remoteIds: p.remoteIds),
      };
    });
  }

  Future<({String sourceId, String? host, Set<String> remoteIds})?>
  _probeSource(RemoteBookClient client) async {
    try {
      final List<RemoteBookInfo> books = await client.listRemoteBooks();
      final Future<String?> Function(RemoteBookClient)? hostOf =
          widget.sourceHostResolver;
      final String? host = hostOf == null ? null : await hostOf(client);
      return (
        sourceId: client.remoteLibrarySourceId,
        host: host,
        remoteIds: <String>{for (final RemoteBookInfo b in books) b.downloadId},
      );
    } catch (e) {
      debugPrint(
        '[hidden-remote-books] remote probe failed '
        '(${client.remoteLibrarySourceId}): $e',
      );
      return null;
    }
  }

  /// 只在确定问的是同一个来源时下结论：互联的 sourceId 全局只有一个，必须再比对端
  /// 身份——拿 B 机的书目判 A 机的书「不存在」会诱导用户清掉还有效的记录。
  bool _isMissing(HiddenRemoteBook book) {
    final ({String? host, Set<String> remoteIds})? live =
        _liveSources[book.sourceId];
    if (live == null) return false;
    if (book.sourceId == kInterconnectRemoteLibrarySourceId &&
        (book.sourceHost == null || book.sourceHost != live.host)) {
      return false;
    }
    return !live.remoteIds.contains(book.remoteId);
  }

  /// 按条目删：页面打开期间配对写口可能已把条目的 host 键并走，
  /// [PreferencesRepository.removeHiddenRemoteBooks] 在库事务里规范化后再比对。
  Future<void> _drop(HiddenRemoteBook book) =>
      widget.prefs.removeHiddenRemoteBooks(<HiddenRemoteBook>[book]);

  String _sourceTitle(List<HiddenRemoteBook> group) {
    final HiddenRemoteBook first = group.first;
    if (first.sourceId == kInterconnectRemoteLibrarySourceId) {
      final String? host = first.sourceLabel;
      return t.remote_hidden_books_source_interconnect(
        name: host ?? t.sync_backend_fushi_server,
      );
    }
    const String cloudPrefix = 'cloud:';
    if (first.sourceId.startsWith(cloudPrefix)) {
      final String name = first.sourceId.substring(cloudPrefix.length);
      final SyncBackendType? type = SyncBackendType.values
          .where((SyncBackendType v) => v.name == name)
          .firstOrNull;
      return t.remote_hidden_books_source_cloud(
        name: type == null ? name : syncBackendLabel(type),
      );
    }
    return first.sourceLabel ?? first.sourceId;
  }

  @override
  Widget build(BuildContext context) {
    final List<HiddenRemoteBook> all = widget.prefs.hiddenRemoteBooks;
    final Map<String, List<HiddenRemoteBook>> groups =
        <String, List<HiddenRemoteBook>>{};
    for (final HiddenRemoteBook h in all) {
      // 互联按对端分组：不同 host 上隐藏的书不混在同一个标题下。
      (groups['${h.sourceId}\n${h.sourceHost ?? ''}'] ??= <HiddenRemoteBook>[])
          .add(h);
    }
    return SettingsKitScaffold(
      title: t.remote_hidden_books_title,
      leadingIcon: FushiIcons.visibilityOff,
      leadingTone: SettingsIconTone.gray,
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) {
            final double top = MediaQuery.paddingOf(context).top;
            if (all.isEmpty) {
              return ListView(
                controller: controller,
                padding: EdgeInsets.fromLTRB(12, top, 12, 12),
                children: <Widget>[
                  SettingsEmptyState(
                    key: const ValueKey<String>('hidden_remote_books_empty'),
                    icon: FushiIcons.books,
                    title: t.remote_hidden_books_empty_title,
                    message: t.remote_hidden_books_empty_message,
                  ),
                ],
              );
            }
            final List<Widget> children = <Widget>[];
            for (final List<HiddenRemoteBook> group in groups.values) {
              children.add(SettingsSectionHeader(_sourceTitle(group)));
              for (int i = 0; i < group.length; i++) {
                children.add(_row(group[i], i, group.length));
              }
            }
            children.add(
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Center(
                  child: FushiFilledButton.tonalIcon(
                    key: const ValueKey<String>(
                      'hidden_remote_books_restore_all_button',
                    ),
                    onPressed: widget.prefs.clearHiddenRemoteBooks,
                    icon: const FushiIcon(FushiIcons.undo),
                    label: Text(t.remote_hidden_books_restore_all),
                  ),
                ),
              ),
            );
            return FushiEntranceScope(
              child: ListView.builder(
                controller: controller,
                padding: EdgeInsets.fromLTRB(12, top, 12, 24),
                itemCount: children.length,
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int index) => children[index],
                ),
              ),
            );
          },
    );
  }

  Widget _row(HiddenRemoteBook book, int index, int count) {
    final bool missing = _isMissing(book);
    // 测试 / 焦点驱动用的稳定键：来源 + 远端身份（不带对端身份，各行在各自的条目
    // 包裹下，跨对端同名不冲突）。
    final String safe = hiddenRemoteBookKey(
      sourceId: book.sourceId,
      remoteId: book.remoteId,
    ).replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    return FushiGroupedListItem(
      key: ValueKey<String>('hidden_remote_book_$safe'),
      index: index,
      count: count,
      child: FushiListItem(
        leading: FushiListLeadingIcon(
          missing ? FushiIcons.cloudOff : FushiIcons.books,
          shape: FushiLeadingShape.square,
          tone: missing ? FushiCardTone.error : FushiCardTone.secondary,
        ),
        title: Text(book.title),
        subtitle: missing ? Text(t.remote_hidden_books_missing) : null,
        // 两个动作效果都是把这条移出隐藏清单，按语境只给一个：书还在（或不知道）
        // → 「恢复」，占位卡回到书架；远端已没有 → 「清除记录」，只是收拾清单。
        trailing: missing
            ? FushiTextButton(
                key: ValueKey<String>('hidden_remote_book_forget_$safe'),
                onPressed: () => _drop(book),
                child: Text(t.remote_hidden_books_forget),
              )
            : FushiTextButton(
                key: ValueKey<String>('hidden_remote_book_restore_$safe'),
                onPressed: () => _drop(book),
                child: Text(t.remote_hidden_books_restore),
              ),
      ),
    );
  }
}
