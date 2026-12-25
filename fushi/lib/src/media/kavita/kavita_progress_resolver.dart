/// Kavita 进度同步的唯一判定。打开时的裁决、后台对账、推送前校验、删本地
/// 副本前的判定都走 [resolveKavitaProgress]，不各写一份。
///
/// 归属规则：**默认不认**。服务器停着的页只有等于「两侧上次一致的页」才算没被别的设备动
/// 过；一致的页只来自能证明的事——本机推送收到了成功答复、拉取时两侧同页、采用了服务器、
/// 用户亲手标记。其余一律当别的设备写的，本机又有自己的进度时交给用户选。
///
/// 不看任何时刻：Kavita 的 `lastModifiedUtc` 由服务器盖章，与本机时钟有偏差，容差内谁都
/// 可能写；答复丢失的推送也证明不了送到了，所以都不作证据。代价是偶尔多问一次。
///
/// 页号两侧都是 0 起（与 `Reader/image?page=` 一致）。
library;

enum KavitaSyncAction {
  /// 没有要做的：两侧都没有进度；作为用户的答复时 = 看过、没选。
  none,

  /// 两侧停在同一页：这一页就是新的「一致的页」，必须记下来（同
  /// [resolveKavitaProgress] 的 `agreedPage`）。不记，之后别的设备翻回旧基线那一页就会被
  /// 当成没动过。
  inSync,

  /// 采用服务器进度（跳到服务器页）。
  adoptServer,

  /// 本地更新：推给服务器。
  pushLocal,

  /// 两侧都离开了上次一致的页（或服务器被标未读）：需要用户裁决。
  conflict,
}

/// 服务器停在 [serverPage]（没有这章记录为 null）、本地在 [localPage]（从没读过为
/// null），两侧上次一致的页是 [agreedPage]（从没一致过，或基线已被淘汰，为 null）。
///
/// 从没一致过时，本机停在书首就没有进度可丢；服务器有记录却停在第 0 页则不同：打开一章不会
/// 建记录，那是有人标了未读或翻回了开头，照样要问。
///
/// [unansweredPages] 是本机发出去、没得到答复的页：服务器停在其中一页时，本机翻过页又翻回
/// 一致的页，不能当作没动过、把自己发的旧页采用回来。
///
/// [ledByAudio]：本地这一页不是用户翻到的，是没跟着采用过来的有声书把正文带回来的。它盖掉
/// 服务器之前要先问，哪怕服务器还停在一致的页。
KavitaSyncAction resolveKavitaProgress({
  required int? serverPage,
  required int? localPage,
  required int? agreedPage,
  Set<int> unansweredPages = const <int>{},
  bool ledByAudio = false,
}) {
  if (serverPage == null) {
    return (localPage ?? 0) > 0
        ? KavitaSyncAction.pushLocal
        : KavitaSyncAction.none;
  }
  if (localPage == null) {
    // 服务器记录了 0 页（刚标未读 / 刚打开）也算「没读过」，不必跳。
    return serverPage > 0
        ? KavitaSyncAction.adoptServer
        : KavitaSyncAction.none;
  }
  if (serverPage == localPage) return KavitaSyncAction.inSync;
  if (serverPage == agreedPage) {
    return ledByAudio ? KavitaSyncAction.conflict : KavitaSyncAction.pushLocal;
  }
  // 服务器被重置回第 0 页（网页端「标为未读」）：不静默丢本机进度，也问用户。
  if (localPage == (agreedPage ?? 0) &&
      serverPage > 0 &&
      !unansweredPages.contains(serverPage)) {
    return KavitaSyncAction.adoptServer;
  }
  return KavitaSyncAction.conflict;
}

/// 一次裁决的结论。[asked] = 冲突弹窗真的给用户看过；没有弹窗入口、弹窗没弹成都不算，
/// 那时 [action] 仍是 [KavitaSyncAction.conflict]。
typedef KavitaRuling = ({KavitaSyncAction action, bool asked});

/// 按 [resolveKavitaProgress] 判，是冲突才用 [ask] 问用户。
Future<KavitaRuling> ruleKavitaProgress({
  required int? serverPage,
  required int? localPage,
  required int? agreedPage,
  required Set<int> unansweredPages,
  bool ledByAudio = false,
  required Future<KavitaSyncAction> Function()? ask,
}) async {
  final KavitaSyncAction action = resolveKavitaProgress(
    serverPage: serverPage,
    localPage: localPage,
    agreedPage: agreedPage,
    unansweredPages: unansweredPages,
    ledByAudio: ledByAudio,
  );
  if (action != KavitaSyncAction.conflict || ask == null) {
    return (action: action, asked: false);
  }
  try {
    return (
      action: switch (await ask()) {
        final KavitaSyncAction a &&
            (KavitaSyncAction.adoptServer || KavitaSyncAction.pushLocal) =>
          a,
        _ => KavitaSyncAction.none,
      },
      asked: true,
    );
  } on Object {
    return (action: action, asked: false);
  }
}

/// 一章读到哪算「读完」：最后一页（0 起：`page >= pages - 1`）。
bool isKavitaChapterFinished({required int page, required int totalPages}) =>
    totalPages > 0 && page >= totalPages - 1;
