import 'dart:async';
import 'dart:io' show SocketException;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/youtube_subscription_playback.dart';
import 'package:fushi/src/media/video/youtube_subscriptions.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';

// 按偏好仓库实例分：切换数据根时壳传进新仓库，旧实例随 autoDispose 释放；普通偏好通知
// 不会重建计时器。
@visibleForTesting
final youtubeSubscriptionsProvider = ChangeNotifierProvider.autoDispose
    .family<YoutubeSubscriptions, PreferencesRepository>(
      (ref, PreferencesRepository prefs) => YoutubeSubscriptions(prefs),
    );

/// 把 YouTube 订阅操作中的异常映射成用户可见的本地化提示。
///
/// 按结构化错误类型分流：
/// - 服务端 5xx / 429 暂不可用 → 展示具体 HTTP 状态码；
/// - 输入链接格式不合法 / 找不到目标频道或播放列表 → 分别给出明确的链接提示；
/// - 请求超时 / HTTP 408 / 底层连接超时 → 提示网络超时；
/// - 其余网络或非预期响应失败 → 兜底通用提示。
String youtubeSubscriptionErrorMessage(Object error) {
  if (error is YoutubeSubscriptionFeedException) {
    return switch (error.kind) {
      YoutubeSubscriptionFeedErrorKind.serviceUnavailable =>
        error.statusCode != null
            ? t.video_youtube_service_unavailable(code: error.statusCode!)
            : t.video_youtube_action_failed,
      YoutubeSubscriptionFeedErrorKind.invalidLink =>
        t.video_youtube_subscription_not_found,
      YoutubeSubscriptionFeedErrorKind.timeout => t.video_youtube_timeout,
      YoutubeSubscriptionFeedErrorKind.invalidResponse =>
        t.video_youtube_action_failed,
    };
  }
  if (error is FormatException) {
    return t.video_youtube_invalid_subscription;
  }
  if (_isTimeoutError(error)) {
    return t.video_youtube_timeout;
  }
  return t.video_youtube_action_failed;
}

bool _isTimeoutError(Object error) {
  if (error is TimeoutException) return true;
  if (error is SocketException) {
    return _hasTimeoutMessage(error.message) ||
        _hasTimeoutMessage(error.osError?.message ?? '');
  }
  if (error is http.ClientException) {
    return _hasTimeoutMessage(error.message);
  }
  return false;
}

bool _hasTimeoutMessage(String message) {
  final String lower = message.toLowerCase();
  return lower.contains('timed out') || lower.contains('timeout');
}

/// 视频库在线组中的 RSS 时间线。壳在首次进入后保活，刷新不依赖当前选中的频道。
class YoutubeSubscriptionsPage extends ConsumerStatefulWidget {
  const YoutubeSubscriptionsPage({
    required this.repository,
    required this.prefs,
    required this.openVideoBook,
    required this.navigation,
    super.key,
  });
  final VideoBookRepository repository;

  /// 订阅表存在偏好里；由壳传入（本页不经 AppModel 取服务）。
  final PreferencesRepository prefs;

  /// 点播时打开播放页，见 [LocalVideoBookOpener]。
  final LocalVideoBookOpener openVideoBook;
  final Widget navigation;

  @override
  ConsumerState<YoutubeSubscriptionsPage> createState() =>
      _YoutubeSubscriptionsPageState();
}

class _YoutubeSubscriptionsPageState
    extends ConsumerState<YoutubeSubscriptionsPage> {
  String? _selected;
  String _draftLink = '';
  bool _adding = false;
  bool _opening = false;

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(FushiSnackBar(content: Text(message)));
  }

  Future<bool> _run(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on Object catch (error) {
      if (error is YoutubeSubscriptionFeedException) {
        debugPrint(
          '[youtube subscriptions] ${error.kind.name}'
          '${error.statusCode == null ? '' : ' HTTP ${error.statusCode}'}',
        );
      } else if (error is! FormatException && !_isTimeoutError(error)) {
        debugPrint('[youtube subscriptions] ${error.runtimeType}');
      }
      _message(youtubeSubscriptionErrorMessage(error));
      return false;
    }
  }

  Future<void> _add(YoutubeSubscriptions model) async {
    if (_adding) return;
    final String? link = await showFushiTextInputDialog(
      context: context,
      title: t.video_youtube_subscribe,
      message: t.video_youtube_subscribe_hint,
      initialValue: _draftLink,
      icon: FushiIcons.subscriptions,
      keyboardType: TextInputType.url,
      hintText: 'https://www.youtube.com/@…',
    );
    if (link == null || !mounted || _adding) return;
    _draftLink = link;
    setState(() => _adding = true);
    try {
      final bool ok = await _run(() async {
        final YoutubeSubscriptionFeed feed = await model.subscribe(link);
        if (mounted) setState(() => _selected = feed.url);
      });
      if (ok && mounted) _draftLink = '';
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _remove(
    YoutubeSubscriptions model,
    YoutubeSubscriptionFeed feed,
  ) async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.video_youtube_unsubscribe,
      message: feed.title,
      confirmLabel: t.video_youtube_unsubscribe,
      destructive: true,
    );
    if (!mounted || !ok) return;
    await _run(() async {
      await model.unsubscribe(feed.url);
      if (mounted && _selected == feed.url) setState(() => _selected = null);
    });
  }

  Future<void> _reset(YoutubeSubscriptions model) async {
    if (await showFushiConfirmDialog(
          context: context,
          title: t.video_youtube_reset,
          destructive: true,
        ) &&
        mounted) {
      await _run(model.resetInvalidCache);
    }
  }

  Future<void> _play(
    YoutubeSubscriptions model,
    YoutubeSubscriptionVideo video,
  ) async {
    if (_opening) return;
    _opening = true;
    try {
      await _run(() async {
        if (await playYoutubeSubscription(
              context,
              widget.repository,
              video,
              openVideoBook: widget.openVideoBook,
            ) &&
            mounted) {
          await model.markWatched(video.id);
        }
      });
    } finally {
      _opening = false;
    }
  }

  Widget _video(
    YoutubeSubscriptions model,
    YoutubeSubscriptionVideo video,
    int index,
  ) {
    final bool watched = model.isWatched(video.id);
    final String date = MaterialLocalizations.of(
      context,
    ).formatMediumDate(video.published.toLocal());
    return FushiStaggeredEntrance(
      key: ValueKey<String>(video.id),
      index: index,
      child: FushiHoverLift(
        builder: (BuildContext context, bool hovering) => FushiPressScale(
          child: FushiListTileControl(
            onTap: () => _play(model, video),
            leading: ClipRRect(
              borderRadius: FushiM3eShape.smallRadius,
              child: Image(
                image: AppHttpImage(
                  'https://i.ytimg.com/vi/${video.id}/mqdefault.jpg',
                ),
                width: 80,
                height: 45,
                fit: BoxFit.cover,
                errorBuilder:
                    (BuildContext context, Object error, StackTrace? stack) =>
                        const SizedBox(
                          width: 80,
                          height: 45,
                          child: FushiIcon(FushiIcons.playCircle),
                        ),
              ),
            ),
            title: Text(
              video.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: watched ? FontWeight.normal : FontWeight.w600,
              ),
            ),
            subtitle: Text(
              '${video.author} · $date',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: FushiIconButton(
              icon: watched ? FushiIcons.check : FushiIcons.visibility,
              tooltip: watched ? t.video_mark_unwatched : t.video_mark_watched,
              onTap: () => _run(() => model.setWatched(video.id, !watched)),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!StoreRestrictedCapability.onlineVideoSource.isAvailable) {
      return const SizedBox.shrink();
    }
    final YoutubeSubscriptions model = ref.watch(
      youtubeSubscriptionsProvider(widget.prefs),
    );
    final List<YoutubeSubscriptionFeed> feeds = model.feeds;
    final YoutubeSubscriptionFeed? selected = feeds
        .where((YoutubeSubscriptionFeed f) => f.url == _selected)
        .firstOrNull;
    final List<YoutubeSubscriptionVideo> videos = model.videos(
      url: selected?.url,
    );
    return FushiEntranceScope(
      replayKey: selected?.url,
      child: ListView.builder(
        key: PageStorageKey<String>('yt-sub-${selected?.url ?? 'all'}'),
        padding: EdgeInsets.only(
          top: FushiFloatingChromeInset.of(context),
          bottom: 72,
        ),
        itemCount: videos.length + 1,
        itemBuilder: (BuildContext context, int index) {
          if (index > 0) return _video(model, videos[index - 1], index - 1);
          return Column(
            children: <Widget>[
              FushiPageHeader.customTitle(
                title: widget.navigation,
                actions: <Widget>[
                  if (!model.cacheInvalid)
                    FushiIconButton(
                      icon: FushiIcons.add,
                      tooltip: t.video_youtube_subscribe,
                      busy: _adding,
                      onTap: () => _add(model),
                    ),
                  if (feeds.isNotEmpty)
                    FushiIconButton(
                      icon: FushiIcons.refresh,
                      tooltip: t.refresh,
                      busy: model.refreshing,
                      onTap: () => _run(model.refresh),
                    ),
                  if (selected != null)
                    FushiIconButton(
                      icon: FushiIcons.notificationsOff,
                      tooltip: t.video_youtube_unsubscribe,
                      onTap: () => _remove(model, selected),
                    ),
                ],
              ),
              if (feeds.isNotEmpty)
                HorizontalDragScrollable(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      spacing: 8,
                      children: <Widget>[
                        FushiChoiceChip(
                          label: Text(t.online_sources_filter_all),
                          selected: selected == null,
                          onSelected: (_) => setState(() => _selected = null),
                        ),
                        for (final YoutubeSubscriptionFeed feed in feeds)
                          FushiChoiceChip(
                            key: ValueKey<String>(feed.url),
                            label: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 180),
                              child: Text(
                                feed.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            avatar: model.failedUrls.contains(feed.url)
                                ? const FushiIcon(FushiIcons.refresh)
                                : feed.url.contains('playlist_id=')
                                ? const FushiIcon(FushiIcons.playlist)
                                : DecoratedBox(
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.secondaryContainer,
                                    ),
                                    child: SizedBox.square(
                                      dimension: 24,
                                      child: Center(
                                        child: Text(
                                          feed.title.characters.firstOrNull ??
                                              '•',
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall
                                              ?.copyWith(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSecondaryContainer,
                                              ),
                                        ),
                                      ),
                                    ),
                                  ),
                            selected: feed == selected,
                            onSelected: (_) =>
                                setState(() => _selected = feed.url),
                          ),
                      ],
                    ),
                  ),
                ),
              if (model.failedUrls.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(t.video_youtube_feed_error),
                ),
              if (videos.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    spacing: 16,
                    children: <Widget>[
                      const FushiIcon(FushiIcons.subscriptions, size: 48),
                      Text(
                        model.cacheInvalid
                            ? t.video_youtube_cache_invalid
                            : feeds.isEmpty
                            ? t.video_youtube_subscribe_hint
                            : t.video_youtube_no_updates,
                        textAlign: TextAlign.center,
                      ),
                      if (model.cacheInvalid)
                        FushiFilledButton(
                          onPressed: () => _reset(model),
                          child: Text(t.video_youtube_reset),
                        )
                      else if (feeds.isEmpty)
                        FushiFilledButton(
                          onPressed: _adding ? null : () => _add(model),
                          child: Text(t.video_youtube_subscribe),
                        ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
