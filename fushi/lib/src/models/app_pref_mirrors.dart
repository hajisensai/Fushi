/// app 进程里由 `AppModel` 承载的 [PrefMirror] 登记表（架构重构 F4）。
///
/// 「从偏好派生、必须持有副本的进程状态」每一份在这里占一个枚举值：名字、哪个进程登记、
/// 哪些来源的快照替换要重放。`AppModel` 只提供每个值的推导函数（穷尽 `switch`，少写一个
/// 编不过），登记动作本身在 [registerAppPrefMirrors]。所以：
///
/// * 删掉一份镜像 = 删枚举值，守卫 `prefs_single_cache_guard_test` 里钉着的期望名单会红；
/// * 新增一份镜像 = 加枚举值，`AppModel` 的 `switch` 不补推导函数就编不过。
///
/// 偏好仓库（统计日界、弹幕配置）与主题各自在自己的类里登记，不在这张表里。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart';

/// 一份镜像的推导函数（参数见 [PrefMirror.apply]）。
typedef AppPrefMirrorApply = FutureOr<void> Function(PrefsSnapshotCause? cause);

/// 哪个进程登记这份镜像。
enum AppPrefMirrorHost {
  /// 主进程与 Android `:popup` / 悬浮查词进程都登记。
  everyProcess,

  /// 只有主进程承载这份状态。
  mainProcessOnly,

  /// 只有弹窗进程需要（主进程是这份状态的源头）。
  popupProcessOnly,
}

/// 见库文档。声明顺序 = 登记顺序 = 重放顺序。
enum AppPrefMirror {
  /// 导航栏展开 / 收起（`navRailExpandedNotifier`）。
  navRailExpanded('shell.navRailExpanded'),

  /// Anki 后端选择（AnkiConnect / 同步客户端）是从 Anki 设置行派生的进程状态：别的进程
  /// （主 app ↔ :popup / 悬浮查词）或切 Profile 改了之后在本进程也要生效（fiwDIpFep7）。
  ankiBackendSelection('anki.backendSelection'),

  /// 快捷键绑定随配置走：切 Profile 后重载 live 注册表，不用重启（BUG-207 同族）。
  shortcutsRegistry('shortcuts.registry'),

  /// TODO-1077：切 Profile 会换掉 `dictionary_metadata` 表，词典缓存与原生引擎跟着重载
  /// （启用列表 / 顺序 / 语言可见性）。别的进程的改动走
  /// `DictionaryRepository.reloadMetadataIfChangedInDb`。
  dictionaryMetadataFollowsProfile(
    'dictionary.metadataFollowsProfile',
    causes: <PrefsSnapshotCause>{PrefsSnapshotCause.profileSwitch},
  ),

  /// 主进程发布的作品会话随 `prefs_version` 一起变：别的进程改过才可能要换镜像。
  workSessionMirrorMainProcess(
    'workSession.mirrorMainProcess',
    host: AppPrefMirrorHost.popupProcessOnly,
    causes: <PrefsSnapshotCause>{PrefsSnapshotCause.crossProcess},
  ),

  /// 主进程与弹窗进程各按启用顺序持有库槽位。基础偏好整表替换后，
  /// 即使槽位数不变也要重绑，空配置则清掉上一份句柄。登记表随作品会话走
  /// （`WorkProfileScope.wordAudioPrefKeys`），打开 / 离开作品同样重绑。
  localAudioNativeLibraryHandle(
    'localAudio.nativeLibraryHandle',
    causes: PrefsSnapshotCause.all,
  ),

  /// 字体随配置走：界面 / 视频字幕 / 游戏文本 / 复习卡面的字体链按新的生效值重新解析
  /// （解析结果没变时是 no-op）；有声书悬浮字幕样式同理。弹窗进程不承载这两样。
  appFontChains(
    'fonts.appFontChains',
    host: AppPrefMirrorHost.mainProcessOnly,
    causes: PrefsSnapshotCause.all,
  ),

  /// 查词视图换了一份：引擎装载集合（激活配置 ∪ 作品会话视图）跟着重排，否则作品配置
  /// 开着、激活配置关着的词典不在引擎里，作品里一个词都查不到（反馈 r9SgiayKxa）。
  /// 弹窗进程也有自己的引擎，同样要重排。
  dictionaryLookupViewLoadSet(
    'dictionary.lookupViewLoadSet',
    causes: <PrefsSnapshotCause>{PrefsSnapshotCause.workOverlay},
  );

  const AppPrefMirror(
    this.mirrorName, {
    this.host = AppPrefMirrorHost.everyProcess,
    this.causes = PrefsSnapshotCause.baseReplacing,
  });

  /// [PrefMirror.name]。
  final String mirrorName;

  /// 哪个进程登记。
  final AppPrefMirrorHost host;

  /// 哪些来源的快照替换要重放。
  final Set<PrefsSnapshotCause> causes;

  /// 这个进程要不要登记这份镜像。
  bool registeredIn({required bool dictionaryPopupProcess}) => switch (host) {
    AppPrefMirrorHost.everyProcess => true,
    AppPrefMirrorHost.mainProcessOnly => !dictionaryPopupProcess,
    AppPrefMirrorHost.popupProcessOnly => dictionaryPopupProcess,
  };

  /// 这个进程该登记的全部镜像（登记顺序）。
  static List<AppPrefMirror> forProcess({
    required bool dictionaryPopupProcess,
  }) => <AppPrefMirror>[
    for (final AppPrefMirror mirror in values)
      if (mirror.registeredIn(dictionaryPopupProcess: dictionaryPopupProcess))
        mirror,
  ];
}

/// 把这个进程该有的 [AppPrefMirror] 按声明顺序登记到 [core] 上。[applyOf] 给出每一份的
/// 推导函数。登记时不立刻推导（启动流程里各自已经推导过一次）。
void registerAppPrefMirrors(
  PrefsCore core, {
  required bool dictionaryPopupProcess,
  required AppPrefMirrorApply Function(AppPrefMirror mirror) applyOf,
}) {
  for (final AppPrefMirror mirror in AppPrefMirror.forProcess(
    dictionaryPopupProcess: dictionaryPopupProcess,
  )) {
    core.registerMirror(
      PrefMirror(
        name: mirror.mirrorName,
        causes: mirror.causes,
        apply: applyOf(mirror),
      ),
      applyNow: false,
    );
  }
}
