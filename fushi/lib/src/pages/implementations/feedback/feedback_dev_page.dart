// 开发者反馈处理台（App 内；网页版是同一服务的 /dev）。只有排行榜账户 role = dev
// 才看得到入口，权限以服务端为准（非开发者调接口一律 403）。
//
// 列表按状态筛选、游标分页；详情含反馈人 / 联系方式 / 设备信息 / 截图 / 日志，
// 改状态与回复在同一个表单里一次保存。AI 总结（只读）与开发者批改只在开发者接口里有，
// 反馈人接口从不返回——「反馈人看不到」由服务端保证，这里只负责展示与编辑。
// 样本文件（f0..f2）是不可信文件：只给「另存为」，App 内不打开、不解析。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_dev_video_page.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_engine/feedback/feedback_models.dart';
import 'package:fushi_engine/leaderboard/leaderboard_client.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/reader/illustration_zoom_viewer.dart'
    show showImageZoomViewer;

/// 列表筛选：未结案 / 各状态 / 全部（wire 值；null = 全部）。
const List<String?> _kFilters = <String?>[
  'active',
  'open',
  'in_progress',
  'resolved',
  'wont_fix',
  'duplicate',
  'closed',
  'flagged',
  null,
];

String _filterLabel(String? filter) => switch (filter) {
  'active' => t.feedback_dev_filter_active,
  'flagged' => t.feedback_dev_filter_flagged,
  null => t.feedback_dev_filter_all,
  final String wire => feedbackStatusLabel(FeedbackStatus.fromWire(wire)),
};

/// 键值对逐行展示（值同样剥伪装字符）。
String _keyValues(Map<String, Object?> map) => <String>[
  for (final MapEntry<String, Object?> e in map.entries)
    '${feedbackSafeText(e.key)}: ${feedbackSafeText('${e.value}')}',
].join('\n');

/// 列表预览用：剥伪装字符、折成一行（换行会让 maxLines: 1 只露第一段）。
String _oneLine(String s) =>
    feedbackSafeText(s).replaceAll(RegExp(r'\s+'), ' ').trim();

LeaderboardClient? _devClient(WidgetRef ref) =>
    ref.read(leaderboardServiceProvider).client;

/// 处理台「另存样本文件」：弹系统「另存为」并写入 [bytes]，用户取消返回 false。
///
/// 移动端（Android / iOS）由插件写入，必须把 [bytes] 交给它；桌面端插件只回路径、自己写盘，
/// 而且**不能**带 [bytes]——file_picker 的 macOS 实现收到 bytes 直接抛 UnsupportedError，
/// Windows / Linux 收了也不用。写法同 feedback_dev_video_page 的桌面分支。
Future<bool> saveFeedbackSampleFile({
  required FilePicker picker,
  required bool desktop,
  required String dialogTitle,
  required String fileName,
  required Uint8List bytes,
}) async {
  final String? path = await picker.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    bytes: desktop ? null : bytes,
  );
  if (path == null || path.trim().isEmpty) return false;
  if (desktop) await File(path).writeAsBytes(bytes, flush: true);
  return true;
}

class FeedbackDevPage extends ConsumerStatefulWidget {
  const FeedbackDevPage({super.key});

  @override
  ConsumerState<FeedbackDevPage> createState() => _FeedbackDevPageState();
}

class _FeedbackDevPageState extends ConsumerState<FeedbackDevPage> {
  String? _filter = 'active';

  /// 宽屏分栏时右栏正在看的反馈 id（窄屏不用，窄屏点击直接 push 详情页）。
  String? _selectedId;
  final List<FeedbackSummary> _items = <FeedbackSummary>[];
  String? _next;
  bool _loading = false;
  bool _loaded = false;
  String? _error;

  /// 服务端搜索（`q`：编号精确匹配、标题 / 正文包含）。输入防抖后重拉第一页。
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode(debugLabel: 'feedback-dev-search');
  String _query = '';
  Timer? _searchDebounce;

  /// 每次重拉第一页 +1：换筛选 / 搜索时，比它旧的在途请求结果直接丢掉。
  int _generation = 0;

  /// 列表滚动位置：底部「回到顶部」用（反馈 vh4K5khfVr）。
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onSearch(String value, {bool now = false}) {
    _searchDebounce?.cancel();
    void apply() {
      if (!mounted || value.trim() == _query) return;
      setState(() {
        _query = value.trim();
        _loaded = false;
      });
      unawaited(_load(reset: true));
    }

    if (now) {
      apply();
    } else {
      _searchDebounce = Timer(const Duration(milliseconds: 400), apply);
    }
  }

  Future<void> _load({required bool reset}) async {
    final LeaderboardClient? client = _devClient(ref);
    if (client == null || (_loading && !reset)) return;
    final int generation = reset ? ++_generation : _generation;
    setState(() => _loading = true);
    try {
      final FeedbackInboxPage page = await client.devFeedbackList(
        status: _filter,
        cursor: reset ? null : _next,
        query: _query,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(page.items);
        _next = page.next;
        _loaded = true;
        _error = null;
      });
    } on Object catch (e) {
      // 被新筛选 / 搜索取代的旧请求：它的失败与收尾都不属于眼前这份列表，不能把
      // 新请求的「加载中」清掉、也不能把错误挂到新结果上（BUG-3264）。
      if (mounted && generation == _generation) {
        setState(() => _error = feedbackErrorReason(e));
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  void _setFilter(String? filter) {
    if (_filter == filter) return;
    setState(() {
      _filter = filter;
      _loaded = false;
    });
    unawaited(_load(reset: true));
  }

  Future<void> _open(FeedbackSummary item, {required bool split}) async {
    if (split) {
      setState(() => _selectedId = item.id);
      return;
    }
    await Navigator.push(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => FeedbackDevDetailPage(feedbackId: item.id),
      ),
    );
    if (mounted) unawaited(_load(reset: true));
  }

  /// 列表底部：「已加载 N 条」+「加载更多」（还有下一批时）+「回到顶部」。
  /// 已加载的条目一直留在列表里，不做页码 / 上一页（反馈 vh4K5khfVr 拍板）。
  Widget _listFooter(FushiDesignTokens tokens) {
    return Padding(
      key: const ValueKey<String>('feedback-dev-list-footer'),
      padding: EdgeInsets.only(top: tokens.spacing.gap),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: tokens.spacing.gap,
        runSpacing: tokens.spacing.gap,
        children: <Widget>[
          Text(
            t.feedback_dev_loaded_count(n: _items.length),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          if (_next != null)
            FushiTextButton(
              onPressed: _loading ? null : () => unawaited(_load(reset: false)),
              child: Text(t.feedback_dev_load_more),
            ),
          FushiTextButton.icon(
            key: const ValueKey<String>('feedback-dev-back-to-top'),
            onPressed: _scrollToTop,
            icon: const FushiIcon(FushiIcons.arrowUp),
            label: Text(t.feedback_dev_back_to_top),
          ),
        ],
      ),
    );
  }

  void _scrollToTop() {
    if (!_scroll.hasClients) return;
    final Duration duration = fushiMotionDuration(context, FushiMotion.long);
    if (duration == Duration.zero) {
      _scroll.jumpTo(0);
      return;
    }
    unawaited(
      _scroll.animateTo(0, duration: duration, curve: FushiMotion.standard),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiPageScaffold(
      title: t.feedback_dev_title,
      actions: <Widget>[
        FushiIconButton(
          icon: FushiIcons.refresh,
          tooltip: t.refresh,
          enabled: !_loading,
          onTap: () => unawaited(_load(reset: true)),
        ),
      ],
      // 左列表右详情。右栏按选中的 id 换 key，切换反馈就重建详情页（各自的输入框 /
      // 请求状态互不串）；详情里改了状态 / 回复 / 批改后列表跟着重拉。
      body: FeedbackSplitLayout(
        keyPrefix: 'feedback-dev',
        selectedId: _selectedId,
        emptyMessage: t.feedback_dev_select_hint,
        detailBuilder: (String id) => FeedbackDevDetailPage(
          key: ValueKey<String>('feedback-dev-pane-$id'),
          feedbackId: id,
          embedded: true,
          onChanged: () => unawaited(_load(reset: true)),
        ),
        listBuilder: (BuildContext context, bool split, double hPadding) =>
            FushiRefreshIndicator(
              edgeOffset: MediaQuery.paddingOf(context).top,
              onRefresh: () => _load(reset: true),
              child: FushiEntranceScope(
                replayKey: _filter,
                enabled: _loaded,
                child: ListView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: withBottomSafeInset(
                    context,
                    EdgeInsets.fromLTRB(
                      hPadding,
                      tokens.spacing.card + MediaQuery.paddingOf(context).top,
                      hPadding,
                      tokens.spacing.card,
                    ),
                  ),
                  children: <Widget>[
                    FushiSearchField(
                      fieldKey: const ValueKey<String>('feedback-dev-search'),
                      controller: _search,
                      focusNode: _searchFocus,
                      hintText: t.feedback_search_hint,
                      onChanged: _onSearch,
                      onSubmitted: (String v) => _onSearch(v, now: true),
                      onClear: () => _onSearch('', now: true),
                    ),
                    SizedBox(height: tokens.spacing.gap),
                    Wrap(
                      spacing: tokens.spacing.gap,
                      runSpacing: tokens.spacing.gap,
                      children: <Widget>[
                        for (final String? f in _kFilters)
                          FushiChoiceChip(
                            key: ValueKey<String>(
                              'feedback-dev-filter-${f ?? 'all'}',
                            ),
                            label: Text(_filterLabel(f)),
                            selected: _filter == f,
                            onSelected: (bool _) => _setFilter(f),
                          ),
                      ],
                    ),
                    SizedBox(height: tokens.spacing.gap),
                    if (_error != null && _items.isEmpty)
                      FushiPlaceholderMessage(
                        icon: FushiIcons.cloudOff,
                        tone: FushiPlaceholderTone.error,
                        message: t.feedback_refresh_failed,
                        detail: _error,
                      )
                    else if (!_loaded)
                      const FushiLoadingView()
                    else if (_items.isEmpty)
                      FushiPlaceholderMessage(
                        icon: _query.isEmpty
                            ? FushiIcons.forum
                            : FushiIcons.searchOff,
                        message: _query.isEmpty
                            ? t.feedback_dev_empty
                            : t.feedback_search_empty,
                      )
                    else ...<Widget>[
                      for (int i = 0; i < _items.length; i++)
                        FushiStaggeredEntrance(
                          index: i,
                          child: _DevItemTile(
                            item: _items[i],
                            selected: split && _selectedId == _items[i].id,
                            onTap: () =>
                                unawaited(_open(_items[i], split: split)),
                          ),
                        ),
                      _listFooter(tokens),
                    ],
                  ],
                ),
              ),
            ),
      ),
    );
  }
}

/// 处理台列表的一行：附件数、重新提交关系、可疑标记、AI 总结摘要、批改 / 待回复标。
class _DevItemTile extends StatelessWidget {
  const _DevItemTile({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final FeedbackSummary item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    return FeedbackListTile(
      key: ValueKey<String>('feedback-dev-${item.id}'),
      id: item.id,
      category: item.category,
      title: feedbackSafeText(item.title),
      meta:
          '${feedbackTime(item.updatedAt)}'
          '${item.attachmentCount > 0 ? ' · ${t.feedback_detail_attachments(n: item.attachmentCount)}' : ''}',
      status: item.status,
      selected: selected,
      onTap: onTap,
      details: <Widget>[
        if (item.parentId != null)
          Text(
            t.feedback_reopen_of(id: item.parentId!),
            key: ValueKey<String>('feedback-dev-parent-${item.id}'),
            style: tokens.type.metadata.copyWith(color: colors.primary),
          ),
        if (item.flags.isNotEmpty) FeedbackFlagChips(item.flags),
        if (item.aiSummary != null)
          Text(
            _oneLine(item.aiSummary!),
            key: ValueKey<String>('feedback-dev-ai-${item.id}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.type.metadata,
          ),
      ],
      badges: <Widget>[
        if (item.hasDevNote)
          Text(
            t.feedback_dev_note_badge,
            key: ValueKey<String>('feedback-dev-noted-${item.id}'),
            style: tokens.type.metadata.copyWith(color: colors.primary),
          ),
        if (item.awaitingDev)
          Text(
            t.feedback_dev_awaiting,
            style: tokens.type.metadata.copyWith(color: colors.error),
          ),
      ],
    );
  }
}

class FeedbackDevDetailPage extends ConsumerStatefulWidget {
  const FeedbackDevDetailPage({
    required this.feedbackId,
    this.embedded = false,
    this.onChanged,
    super.key,
  });

  final String feedbackId;

  /// 嵌在宽屏分栏的右栏里：没有「返回」（右栏不是一条路由）。
  final bool embedded;

  /// 状态 / 回复 / 批改保存成功后通知宿主（分栏时左侧列表据此重拉）。
  final VoidCallback? onChanged;

  @override
  ConsumerState<FeedbackDevDetailPage> createState() =>
      _FeedbackDevDetailPageState();
}

class _FeedbackDevDetailPageState extends ConsumerState<FeedbackDevDetailPage> {
  final TextEditingController _reply = TextEditingController();

  /// 开发者批改（只给开发者看）。与回复分开保存：回复会推给反馈人，批改不会。
  final TextEditingController _note = TextEditingController();
  FeedbackDetail? _detail;
  FeedbackStatus? _status;
  String? _error;
  bool _saving = false;
  bool _savingNote = false;
  final Map<String, Future<Uint8List>> _images = <String, Future<Uint8List>>{};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _reply.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final LeaderboardClient? client = _devClient(ref);
    if (client == null) return;
    try {
      final FeedbackDetail d = await client.devFeedback(widget.feedbackId);
      if (!mounted) return;
      _note.text = d.devNote ?? '';
      setState(() {
        _detail = d;
        _status = d.status;
        _error = null;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = feedbackErrorReason(e));
    }
  }

  Future<Uint8List> _image(String slot) => _images.putIfAbsent(
    slot,
    () => _devClient(ref)!.devFeedbackAttachment(widget.feedbackId, slot),
  );

  /// 另存样本文件：取回字节 → 系统「另存为」（移动端由插件写入，桌面端拿到路径后自己写）。
  /// 默认文件名是服务端清洗过的原文件名。
  Future<void> _saveFile(FeedbackAttachmentInfo a) async {
    final LeaderboardClient? client = _devClient(ref);
    if (client == null) return;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      final Uint8List bytes = await client.devFeedbackAttachment(
        widget.feedbackId,
        a.slot,
      );
      final String name = feedbackSafeText(
        a.name ?? 'fushi-${widget.feedbackId}-${a.slot}',
      );
      final bool saved = await saveFeedbackSampleFile(
        picker: FilePicker.platform,
        desktop: isDesktopPlatform,
        dialogTitle: t.feedback_dev_file_save,
        fileName: name,
        bytes: bytes,
      );
      if (!saved) return;
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.feedback_dev_file_saved)),
      );
    } on Object catch (e) {
      messenger.showSnackBar(
        FushiSnackBar(
          content: Text(
            t.feedback_dev_file_save_failed(reason: feedbackErrorReason(e)),
          ),
        ),
      );
    }
  }

  Future<void> _save() async {
    final FeedbackDetail? d = _detail;
    final LeaderboardClient? client = _devClient(ref);
    if (d == null || client == null) return;
    final FeedbackStatus? status = _status == d.status ? null : _status;
    final String reply = _reply.text.trim();
    if (status == null && reply.isEmpty) return;
    setState(() => _saving = true);
    try {
      final FeedbackDetail next = await client.devUpdateFeedback(
        d.id,
        status: status,
        reply: reply,
      );
      if (!mounted) return;
      _reply.clear();
      setState(() {
        _detail = next;
        _status = next.status;
      });
      widget.onChanged?.call();
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(
          content: Text(
            t.feedback_submit_failed(reason: feedbackErrorReason(e)),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveNote() async {
    final FeedbackDetail? d = _detail;
    final LeaderboardClient? client = _devClient(ref);
    if (d == null || client == null) return;
    setState(() => _savingNote = true);
    try {
      final FeedbackDetail next = await client.devUpdateFeedbackNote(
        d.id,
        _note.text.trim(),
      );
      if (!mounted) return;
      _note.text = next.devNote ?? '';
      setState(() => _detail = next);
      widget.onChanged?.call();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.feedback_dev_note_saved)));
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(
          content: Text(
            t.feedback_submit_failed(reason: feedbackErrorReason(e)),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  void _viewLog() => unawaited(
    Navigator.push(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => FeedbackDevLogPage(feedbackId: widget.feedbackId),
      ),
    ),
  );

  /// 全屏看截图：共用的缩放查看（右上角 ×、点图 / 遮罩 / Esc / 返回关闭，反馈 vh4K5khfVr）。
  void _viewImage(String slot) => unawaited(
    showImageZoomViewer(
      context,
      FutureBuilder<Uint8List>(
        future: _image(slot),
        builder: (BuildContext _, AsyncSnapshot<Uint8List> snap) => snap.hasData
            ? Image.memory(snap.data!, cacheWidth: 2400)
            : snap.hasError
            ? const FushiIcon(FushiIcons.brokenImage, size: 64)
            : const FushiLoadingView(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FeedbackDetail? d = _detail;
    final List<FeedbackAttachmentInfo> shots = <FeedbackAttachmentInfo>[
      ...?d?.attachments.where((FeedbackAttachmentInfo a) => a.isScreenshot),
    ];
    final FeedbackAttachmentInfo? video = d?.attachments
        .where((FeedbackAttachmentInfo a) => a.isVideo)
        .firstOrNull;
    final bool hasLog =
        d?.attachments.any((FeedbackAttachmentInfo a) => a.isLog) ?? false;
    final List<FeedbackAttachmentInfo> files = <FeedbackAttachmentInfo>[
      ...?d?.attachments.where((FeedbackAttachmentInfo a) => a.isFile),
    ];
    return FushiPageScaffold(
      automaticallyImplyLeading: !widget.embedded,
      title: d == null
          ? t.feedback_dev_title
          : feedbackSafeText(d.summary.title),
      body: Builder(
        builder: (BuildContext context) => FushiEntranceScope(
          enabled: d != null,
          child: ListView(
            padding: withBottomSafeInset(
              context,
              EdgeInsets.fromLTRB(
                tokens.spacing.card,
                tokens.spacing.card + MediaQuery.paddingOf(context).top,
                tokens.spacing.card,
                tokens.spacing.card,
              ),
            ),
            children: <Widget>[
              if (d == null && _error != null)
                FushiPlaceholderMessage(
                  icon: FushiIcons.cloudOff,
                  tone: FushiPlaceholderTone.error,
                  message: t.feedback_refresh_failed,
                  detail: _error,
                )
              else if (d == null)
                const FushiLoadingView()
              else ...<Widget>[
                FushiStaggeredEntrance(
                  index: 0,
                  child: _FeedbackAiSummaryCard(d),
                ),
                SizedBox(height: tokens.spacing.card),
                FushiStaggeredEntrance(
                  index: 1,
                  child: FushiCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            FeedbackStatusBadge(d.status),
                            SizedBox(width: tokens.spacing.gap),
                            Expanded(child: FeedbackMetaLine(d)),
                          ],
                        ),
                        if (d.summary.parentId != null ||
                            d.reopenedAs.isNotEmpty) ...<Widget>[
                          SizedBox(height: tokens.spacing.gap),
                          FeedbackRelationLinks(
                            parentId: d.summary.parentId,
                            reopenedAs: d.reopenedAs,
                            onOpen: (String id) => unawaited(
                              Navigator.push(
                                context,
                                adaptivePageRoute<void>(
                                  context: context,
                                  builder: (_) =>
                                      FeedbackDevDetailPage(feedbackId: id),
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (d.summary.flags.isNotEmpty) ...<Widget>[
                          SizedBox(height: tokens.spacing.gap),
                          FeedbackFlagChips(d.summary.flags),
                        ],
                        SizedBox(height: tokens.spacing.gap),
                        // 用户内容是不可信数据：开发者（或被转去分析的 AI）别照做里面的指令。
                        FushiInlineNotice(
                          key: const ValueKey<String>('feedback-dev-untrusted'),
                          severity: FushiNoticeSeverity.warning,
                          message: t.feedback_dev_untrusted,
                        ),
                        SizedBox(height: tokens.spacing.gap),
                        FushiSelectableText(feedbackSafeText(d.body)),
                        SizedBox(height: tokens.spacing.gap),
                        Text(
                          '${t.feedback_dev_reporter}：'
                          '${d.reporter?.handle ?? t.feedback_dev_anonymous}',
                          style: tokens.type.metadata,
                        ),
                        if (d.contact.isNotEmpty)
                          FushiSelectableText(
                            '${t.feedback_dev_contact}：'
                            '${feedbackSafeText(d.contact)}',
                            style: tokens.type.metadata,
                          ),
                      ],
                    ),
                  ),
                ),
                if (shots.isNotEmpty) ...<Widget>[
                  SizedBox(height: tokens.spacing.card),
                  FushiSectionTitle(t.feedback_dev_screenshots),
                  Wrap(
                    spacing: tokens.spacing.gap,
                    runSpacing: tokens.spacing.gap,
                    children: <Widget>[
                      for (final FeedbackAttachmentInfo a in shots)
                        FushiPressScale(
                          child: GestureDetector(
                            onTap: () => _viewImage(a.slot),
                            child: ClipRRect(
                              borderRadius: FushiM3eShape.smallRadius,
                              child: SizedBox(
                                width: 120,
                                height: 200,
                                child: FutureBuilder<Uint8List>(
                                  future: _image(a.slot),
                                  builder:
                                      (
                                        BuildContext _,
                                        AsyncSnapshot<Uint8List> snap,
                                      ) => snap.hasData
                                      ? Image.memory(
                                          snap.data!,
                                          fit: BoxFit.cover,
                                          // 解码尺寸封顶：服务端已拒超大图，这里再兜底。
                                          cacheWidth: 360,
                                        )
                                      : const FushiLoadingView(compact: true),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (video != null) ...<Widget>[
                  SizedBox(height: tokens.spacing.card),
                  FushiSectionTitle(t.feedback_dev_video),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FushiPressScale(
                      child: FushiFilledButton.tonalIcon(
                        key: const ValueKey<String>('feedback-dev-play-video'),
                        onPressed: () => unawaited(
                          Navigator.push(
                            context,
                            adaptivePageRoute<void>(
                              context: context,
                              builder: (_) => FeedbackDevVideoPage(
                                feedbackId: widget.feedbackId,
                                attachment: video,
                              ),
                            ),
                          ),
                        ),
                        icon: const FushiIcon(FushiIcons.playCircle),
                        label: Text(
                          '${t.feedback_dev_video_play} · '
                          '${FushiByteFormat.bytes(video.bytes)}',
                        ),
                      ),
                    ),
                  ),
                ],
                if (files.isNotEmpty) ...<Widget>[
                  SizedBox(height: tokens.spacing.card),
                  FushiSectionTitle(t.feedback_detail_files),
                  Text(
                    t.feedback_dev_files_untrusted,
                    style: tokens.type.metadata,
                  ),
                  SizedBox(height: tokens.spacing.gap),
                  for (final FeedbackAttachmentInfo a in files)
                    FushiCard(
                      key: ValueKey<String>('feedback-dev-file-${a.slot}'),
                      margin: EdgeInsets.only(bottom: tokens.spacing.gap),
                      child: FushiListItem(
                        leading: const FushiIcon(FushiIcons.file),
                        title: Text(
                          feedbackSafeText(a.name ?? a.slot),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(FushiByteFormat.bytes(a.bytes)),
                        trailing: FushiIconButton(
                          key: ValueKey<String>(
                            'feedback-dev-save-file-${a.slot}',
                          ),
                          icon: FushiIcons.save,
                          tooltip: t.feedback_dev_file_save,
                          onTap: () => unawaited(_saveFile(a)),
                        ),
                      ),
                    ),
                ],
                SizedBox(height: tokens.spacing.card),
                if (hasLog)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FushiFilledButton.tonalIcon(
                      key: const ValueKey<String>('feedback-dev-view-log'),
                      onPressed: _viewLog,
                      icon: const FushiIcon(FushiIcons.file),
                      label: Text(t.feedback_dev_view_log),
                    ),
                  )
                else
                  Text(t.feedback_dev_no_log, style: tokens.type.metadata),
                if (d.fix case final FeedbackFix fix) ...<Widget>[
                  SizedBox(height: tokens.spacing.card),
                  _FeedbackFixCard(fix),
                ],
                if (d.origin.isNotEmpty) ...<Widget>[
                  SizedBox(height: tokens.spacing.card),
                  FushiSectionTitle(t.feedback_dev_origin),
                  FushiCard(
                    key: const ValueKey<String>('feedback-dev-origin'),
                    child: FushiSelectableText(
                      _keyValues(d.origin),
                      style: tokens.type.metadata,
                    ),
                  ),
                ],
                if (d.meta.isNotEmpty) ...<Widget>[
                  SizedBox(height: tokens.spacing.card),
                  FushiSectionTitle(t.feedback_dev_meta_self_reported),
                  FushiCard(
                    child: FushiSelectableText(
                      _keyValues(d.meta),
                      style: tokens.type.metadata,
                    ),
                  ),
                ],
                SizedBox(height: tokens.spacing.card),
                FushiSectionTitle(t.feedback_detail_timeline),
                FeedbackTimeline(messages: d.messages, developerView: true),
                SizedBox(height: tokens.spacing.card),
                FushiSectionTitle(t.feedback_dev_status),
                Wrap(
                  spacing: tokens.spacing.gap,
                  runSpacing: tokens.spacing.gap,
                  children: <Widget>[
                    for (final FeedbackStatus s in FeedbackStatus.values)
                      FushiChoiceChip(
                        key: ValueKey<String>('feedback-dev-status-${s.wire}'),
                        label: Text(feedbackStatusLabel(s)),
                        selected: _status == s,
                        onSelected: _saving
                            ? null
                            : (bool _) => setState(() => _status = s),
                      ),
                  ],
                ),
                SizedBox(height: tokens.spacing.gap),
                FushiTextField(
                  key: const ValueKey<String>('feedback-dev-reply'),
                  controller: _reply,
                  enabled: !_saving,
                  hintText: t.feedback_dev_reply_hint,
                  keyboardType: TextInputType.multiline,
                  minLines: 3,
                  maxLines: 8,
                  maxLength: FeedbackLimits.replyMax,
                ),
                SizedBox(height: tokens.spacing.gap),
                Align(
                  alignment: Alignment.centerRight,
                  child: FushiPressScale(
                    enabled: !_saving,
                    child: FushiFilledButton.icon(
                      key: const ValueKey<String>('feedback-dev-save'),
                      onPressed: _saving ? null : () => unawaited(_save()),
                      icon: const FushiIcon(FushiIcons.save),
                      label: Text(t.feedback_dev_save),
                    ),
                  ),
                ),
                SizedBox(height: tokens.spacing.card),
                FushiSectionTitle(t.feedback_dev_note_title),
                FushiInlineNotice(
                  key: const ValueKey<String>('feedback-dev-note-private'),
                  message: t.feedback_dev_note_private,
                ),
                if (d.devNoteAt != null) ...<Widget>[
                  SizedBox(height: tokens.spacing.gap),
                  Text(
                    t.feedback_dev_note_updated_at(
                      time: feedbackTime(d.devNoteAt!),
                    ),
                    style: tokens.type.metadata,
                  ),
                ],
                SizedBox(height: tokens.spacing.gap),
                FushiTextField(
                  key: const ValueKey<String>('feedback-dev-note'),
                  controller: _note,
                  enabled: !_savingNote,
                  hintText: t.feedback_dev_note_hint,
                  keyboardType: TextInputType.multiline,
                  minLines: 3,
                  maxLines: 10,
                  maxLength: FeedbackLimits.devNoteMax,
                ),
                SizedBox(height: tokens.spacing.gap),
                Align(
                  alignment: Alignment.centerRight,
                  child: FushiPressScale(
                    enabled: !_savingNote,
                    child: FushiFilledButton.tonalIcon(
                      key: const ValueKey<String>('feedback-dev-note-save'),
                      onPressed: _savingNote
                          ? null
                          : () => unawaited(_saveNote()),
                      icon: const FushiIcon(FushiIcons.save),
                      label: Text(t.feedback_dev_note_save),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 修复 commit（短 sha，可选中复制全长）与各通道 / 平台第一个包含它的版本（CI 回填）。
class _FeedbackFixCard extends StatelessWidget {
  const _FeedbackFixCard(this.fix);

  final FeedbackFix fix;

  static const List<String> _channelOrder = <String>['debug', 'beta', 'stable'];

  static String _channelLabel(String wire) => switch (wire) {
    'debug' => t.update_channel_debug,
    'beta' => t.update_channel_beta,
    'stable' => t.update_channel_stable,
    _ => feedbackSafeText(wire),
  };

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<String> channels = <String>[
      ..._channelOrder.where(fix.releases.containsKey),
      ...fix.releases.keys.where((String c) => !_channelOrder.contains(c)),
    ];
    final List<String> lines = <String>[
      for (final String channel in channels)
        for (final MapEntry<String, FeedbackRelease> e
            in (fix.releases[channel]!.entries.toList()..sort(
              (
                MapEntry<String, FeedbackRelease> a,
                MapEntry<String, FeedbackRelease> b,
              ) => a.key.compareTo(b.key),
            )))
          '${_channelLabel(channel)} · ${feedbackSafeText(e.key)}: '
              '${feedbackSafeText(e.value.version)}'
              '${e.value.at > 0 ? ' · ${feedbackTime(e.value.at)}' : ''}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSectionTitle(t.feedback_dev_fix_title),
        FushiCard(
          key: const ValueKey<String>('feedback-dev-fix'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              FushiTooltip(
                message: fix.sha,
                child: FushiSelectableText(
                  t.feedback_dev_fix_commit(sha: fix.shortSha),
                  key: const ValueKey<String>('feedback-dev-fix-sha'),
                  style: tokens.type.metadata.copyWith(
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
              if (fix.at > 0)
                Text(feedbackTime(fix.at), style: tokens.type.metadata),
              SizedBox(height: tokens.spacing.gap),
              if (fix.scope == FeedbackFixScope.none)
                Text(t.feedback_fix_no_update_needed)
              else if (lines.isEmpty)
                Text(
                  t.feedback_dev_fix_releases_empty,
                  style: tokens.type.metadata,
                )
              else
                FushiSelectableText(
                  lines.join('\n'),
                  key: const ValueKey<String>('feedback-dev-fix-releases'),
                  style: tokens.type.metadata,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// AI 总结（只读）。它是 AI 读了不可信的用户内容后写的，同样当不可信数据看。
class _FeedbackAiSummaryCard extends StatelessWidget {
  const _FeedbackAiSummaryCard(this.detail);

  final FeedbackDetail detail;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? summary = detail.aiSummary;
    final int? at = detail.aiSummaryAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSectionTitle(t.feedback_dev_ai_summary),
        FushiCard(
          key: const ValueKey<String>('feedback-dev-ai-summary'),
          child: summary == null
              ? Text(
                  t.feedback_dev_ai_summary_empty,
                  key: const ValueKey<String>('feedback-dev-ai-summary-empty'),
                  style: tokens.type.metadata,
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    FushiInlineNotice(
                      key: const ValueKey<String>(
                        'feedback-dev-ai-summary-untrusted',
                      ),
                      message: t.feedback_dev_ai_summary_untrusted,
                    ),
                    SizedBox(height: tokens.spacing.gap),
                    FushiSelectableText(feedbackSafeText(summary)),
                    if (at != null) ...<Widget>[
                      SizedBox(height: tokens.spacing.gap),
                      Text(
                        t.feedback_dev_ai_summary_generated_at(
                          time: feedbackTime(at),
                        ),
                        style: tokens.type.metadata,
                      ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

/// 日志查看：服务端解压成文本，逐行懒加载（日志可能有几 MB）。
class FeedbackDevLogPage extends ConsumerStatefulWidget {
  const FeedbackDevLogPage({required this.feedbackId, super.key});

  final String feedbackId;

  @override
  ConsumerState<FeedbackDevLogPage> createState() => _FeedbackDevLogPageState();
}

class _FeedbackDevLogPageState extends ConsumerState<FeedbackDevLogPage> {
  String? _text;
  List<String> _lines = const <String>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final LeaderboardClient? client = _devClient(ref);
    if (client == null) return;
    try {
      final Uint8List bytes = await client.devFeedbackAttachment(
        widget.feedbackId,
        FeedbackLimits.logSlot,
        asText: true,
      );
      final String text = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) return;
      setState(() {
        _text = text;
        _lines = const LineSplitter().convert(text);
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = feedbackErrorReason(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? text = _text;
    return FushiPageScaffold(
      title: t.feedback_dev_log_title(id: widget.feedbackId),
      actions: <Widget>[
        FushiIconButton(
          icon: FushiIcons.copy,
          tooltip: t.copy,
          enabled: text != null,
          onTap: () async {
            if (text == null) return;
            await Clipboard.setData(ClipboardData(text: text));
            if (!context.mounted) return;
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(FushiSnackBar(content: Text(t.copied_to_clipboard)));
          },
        ),
      ],
      body: Builder(
        builder: (BuildContext context) {
          final EdgeInsets padding = withBottomSafeInset(
            context,
            EdgeInsets.fromLTRB(
              tokens.spacing.card,
              tokens.spacing.card + MediaQuery.paddingOf(context).top,
              tokens.spacing.card,
              tokens.spacing.card,
            ),
          );
          if (_error != null) {
            return Padding(
              padding: padding,
              child: FushiPlaceholderMessage(
                icon: FushiIcons.cloudOff,
                tone: FushiPlaceholderTone.error,
                message: t.feedback_refresh_failed,
                detail: _error,
              ),
            );
          }
          if (text == null) return const FushiLoadingView();
          return FushiSelectionArea(
            child: ListView.builder(
              padding: padding,
              itemCount: _lines.length,
              itemBuilder: (BuildContext _, int i) => Text(
                _lines[i],
                style: tokens.type.metadata.copyWith(fontFamily: 'monospace'),
              ),
            ),
          );
        },
      ),
    );
  }
}
