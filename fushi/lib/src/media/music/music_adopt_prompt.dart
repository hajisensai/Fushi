/// 视频来源里发现音乐时问用户的界面（拍板台 GOQq6K6NOE；状态在 `music_adopt_offers.dart`）。
///
/// - 用户自己点的扫描：[runScanAskingMusicAdopt] 收尾时弹一次对话框，合并问完。
/// - 后台扫描 / 下载入库：[MusicAdoptNotices] 发通知，不弹窗；点「查看」才开对话框。
///   没点也不会丢：音乐页「导入」里有一行（[MusicAdoptPendingRow]）。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_adopt_offers.dart';
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/updates/update_notifier.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog, FushiSnackBar;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart'
    show FushiCheckbox;
import 'package:fushi/src/utils/components/fushi_list_item.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 这一类通知的固定 id：新的替换旧的，不叠加。
const int kMusicAdoptNotificationId = 0x4d41;

/// 用户的答复：收不收、记不记成以后的做法。
typedef MusicAdoptAnswer = ({bool join, bool remember});

/// 跑一次用户自己点的扫描；期间发现的音乐在扫完后合并问一次。
Future<T> runScanAskingMusicAdopt<T>(
  BuildContext context,
  FushiDatabase db,
  Future<T> Function() scan,
) => MusicAdoptOffers.of(db).scanAsking(
  scan,
  ask: () {
    if (!context.mounted) return false;
    final PreferencesRepository prefs = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(preferencesRepositoryProvider);
    unawaited(askMusicAdoptOffers(context, db, MusicPreferences(prefs)));
    return true;
  },
);

/// 把 [db] 里还没答的询问合并问一次并照答复办。关掉对话框 = 先不决定，下次扫描再问。
Future<void> askMusicAdoptOffers(
  BuildContext context,
  FushiDatabase db,
  MusicPreferences prefs,
) async {
  final List<MusicAdoptOffer> offers = MusicAdoptOffers.of(db).pending;
  if (offers.isEmpty) return;
  final MusicAdoptAnswer? answer = await showAppDialog<MusicAdoptAnswer>(
    context: context,
    builder: (_) => MusicAdoptDialog(offers: offers),
  );
  if (answer == null) return;
  if (answer.remember) {
    await prefs.setMusicAdoptMode(
      answer.join ? MusicAdoptMode.always : MusicAdoptMode.never,
    );
  }
  await _settle(db, offers, join: answer.join, remember: answer.remember);
}

/// 设置里改了做法：还没答的询问照新做法了结（改回「先问」时不动）。
Future<void> settlePendingMusicAdoptOffers(
  FushiDatabase db,
  MusicAdoptMode mode,
) async {
  final List<MusicAdoptOffer> offers = MusicAdoptOffers.of(db).pending;
  if (offers.isEmpty || mode == MusicAdoptMode.ask) return;
  await _settle(
    db,
    offers,
    join: mode == MusicAdoptMode.always,
    remember: true,
  );
}

Future<void> _settle(
  FushiDatabase db,
  List<MusicAdoptOffer> offers, {
  required bool join,
  required bool remember,
}) async {
  final MusicAudioIntake intake = MusicAudioIntake(db);
  if (!join) {
    await intake.declineOffers(offers, remember: remember);
    return;
  }
  FushiToast.show(msg: t.music_adopt_adding);
  final List<String> errors = await intake.acceptOffers(offers);
  FushiToast.show(
    msg: errors.isEmpty
        ? t.music_adopt_added(count: offers.length)
        : t.video_drop_audio_music_failed(error: errors.first),
    severity: errors.isEmpty ? ToastSeverity.success : ToastSeverity.warning,
  );
}

/// 目录的显示名：最后一段；根目录就用整条路径。
String _folderName(MusicAdoptOffer offer) {
  final String name = (offer.remote ? p.url : p.context).basename(
    offer.rootPath,
  );
  return name.isEmpty ? offer.rootPath : name;
}

/// 「发现了音乐，要加入音乐库吗」：列出目录，一次答完。外观由 [FushiAlertDialog] 按
/// 设计系统给，这里只放内容。
class MusicAdoptDialog extends StatefulWidget {
  const MusicAdoptDialog({required this.offers, super.key});

  final List<MusicAdoptOffer> offers;

  @override
  State<MusicAdoptDialog> createState() => _MusicAdoptDialogState();
}

class _MusicAdoptDialogState extends State<MusicAdoptDialog> {
  bool _remember = false;

  void _answer(bool join) =>
      Navigator.of(context).pop((join: join, remember: _remember));

  @override
  Widget build(BuildContext context) => FushiAlertDialog(
    icon: const FushiDialogHeroIcon(
      icon: FushiIcons.music,
      tone: FushiHeroTone.neutral,
    ),
    title: Text(t.music_adopt_title(count: widget.offers.length)),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(t.music_adopt_message),
          const SizedBox(height: 8),
          for (final MusicAdoptOffer o in widget.offers)
            FushiListItem(
              density: FushiListDensity.compact,
              padding: EdgeInsets.zero,
              titleMaxLines: 2,
              title: Text(_folderName(o)),
              subtitle: Text(
                t.music_adopt_item(source: o.ownerLabel, count: o.trackCount),
              ),
            ),
          FushiListItem(
            key: const ValueKey<String>('music-adopt-remember'),
            density: FushiListDensity.compact,
            padding: EdgeInsets.zero,
            titleMaxLines: 2,
            title: Text(t.music_adopt_remember),
            subtitle: Text(t.music_adopt_remember_hint),
            leading: ExcludeFocus(
              child: IgnorePointer(
                child: FushiCheckbox(value: _remember, onChanged: (_) {}),
              ),
            ),
            onTap: () => setState(() => _remember = !_remember),
          ),
        ],
      ),
    ),
    actions: <Widget>[
      FushiDialogAction(
        key: const ValueKey<String>('music-adopt-skip'),
        label: t.music_adopt_skip,
        onPressed: () => _answer(false),
      ),
      FushiDialogAction(
        key: const ValueKey<String>('music-adopt-join'),
        label: t.music_adopt_join,
        kind: FushiDialogActionKind.primary,
        autofocus: true,
        onPressed: () => _answer(true),
      ),
    ],
  );
}

/// 后台发现音乐时的提醒：应用在前台 = 应用内提示条（自己收起），不在前台 = 系统通知。
/// 两条路点了都开同一个对话框。
class MusicAdoptNotices {
  MusicAdoptNotices({
    required this.context,
    required this.notifier,
    AppLifecycleState? Function()? lifecycle,
  }) : _lifecycle = lifecycle ?? (() => WidgetsBinding.instance.lifecycleState);

  /// 导航之下的当前上下文；没有 = 界面还没起来，等用户自己到音乐页看。
  final BuildContext? Function() context;
  final UpdateNotifier Function() notifier;
  final AppLifecycleState? Function() _lifecycle;

  FushiDatabase? _db;
  MusicPreferences? _prefs;
  StreamSubscription<void>? _sub;

  /// 盯住 [db]；换过库就改盯新库。
  void watch(FushiDatabase db, MusicPreferences prefs) {
    if (identical(_db, db)) return;
    unawaited(_sub?.cancel());
    _db = db;
    _prefs = prefs;
    _sub = MusicAdoptOffers.of(db).background.listen((_) => unawaited(_show()));
  }

  void dispose() {
    unawaited(_sub?.cancel());
    _sub = null;
    _db = null;
  }

  /// 用户点了系统通知。
  Future<void> open(BuildContext context) async {
    final FushiDatabase? db = _db;
    final MusicPreferences? prefs = _prefs;
    if (db == null || prefs == null) return;
    await askMusicAdoptOffers(context, db, prefs);
  }

  Future<void> _show() async {
    final FushiDatabase? db = _db;
    if (db == null) return;
    final int count = MusicAdoptOffers.of(db).pending.length;
    if (count == 0) return;
    final AppLifecycleState? state = _lifecycle();
    if (state == null || state == AppLifecycleState.resumed) {
      _showInApp(db, count);
      return;
    }
    final UpdateNotifier notifier = this.notifier();
    // 权限不在这里申请：后台发现东西不是用户的动作，不该弹系统权限框。
    if (await notifier.ensureReady() && await notifier.hasPermission()) {
      await notifier.notify(
        UpdateNotification(
          id: kMusicAdoptNotificationId,
          title: t.music_adopt_title(count: count),
          body: t.music_adopt_notice_body,
          payload: kMusicAdoptNotificationPayload,
          grouped: false,
        ),
      );
    } else {
      _showInApp(db, count);
    }
  }

  void _showInApp(FushiDatabase db, int count) {
    final BuildContext? target = context();
    final MusicPreferences? prefs = _prefs;
    if (target == null || !target.mounted || prefs == null) return;
    ScaffoldMessenger.maybeOf(target)?.showSnackBar(
      FushiSnackBar(
        key: const ValueKey<String>('music-adopt-notice'),
        persist: false,
        duration: const Duration(seconds: 8),
        content: Text(t.music_adopt_title(count: count)),
        action: SnackBarAction(
          label: t.music_adopt_review,
          onPressed: () {
            if (!target.mounted) return;
            unawaited(askMusicAdoptOffers(target, db, prefs));
          },
        ),
      ),
    );
  }
}

/// 音乐「导入」视图里的一行：还有没答的询问时出现，错过通知也能在这里决定。
class MusicAdoptPendingRow extends StatelessWidget {
  const MusicAdoptPendingRow({
    required this.db,
    required this.prefs,
    super.key,
  });

  final FushiDatabase db;
  final MusicPreferences prefs;

  @override
  Widget build(BuildContext context) {
    final MusicAdoptOffers offers = MusicAdoptOffers.of(db);
    return ListenableBuilder(
      listenable: offers,
      builder: (BuildContext context, _) => offers.isEmpty
          ? const SizedBox.shrink()
          : FushiListItem(
              key: const ValueKey<String>('music-adopt-pending'),
              leading: const Icon(FushiIcons.music),
              title: Text(t.music_adopt_title(count: offers.pending.length)),
              titleMaxLines: 2,
              subtitle: Text(t.music_adopt_pending_hint),
              onTap: () => unawaited(askMusicAdoptOffers(context, db, prefs)),
            ),
    );
  }
}
