import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/ops/ctl_library_routes.dart'
    show kLibraryCtlImportPath;
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, StorageReadonlyAuthority, StorageWriteAccess;

/// 控制通道每条路由的**门的回包**逐字节对照（架构重构 C5）。
///
/// 模块门、只读门从处理器里的手写判断迁成了路由上的声明、由唯一入口执行；HTTP 面上
/// 既有的拒绝（状态码、`error` 短码、文案）是外部契约。对每条路由，在「模块全关」
/// 「存储只读」「两者同时」三种状态下各调一次，记下与「全开、可写」时不同的回包——也就是
/// 门造成的那些——写成 `goldens/route_gate_replies.json`。
///
/// **相对 develop 的对照是入库的测试数据、由本文件自己比**：
/// `goldens/route_gate_replies.develop.json` 是同一套请求在 develop（7f784b6536；
/// 6e1e4c3c50 上录出来逐字节相同）上录的基线，录制器入库在
/// `goldens/route_gate_replies_develop.dart.txt`（文件头写了怎么重录、与本文件只差哪三处、
/// 为什么不影响结果）。第二条用例逐条比两份：有差异的路由必须恰好是 [_intendedVsDevelop]
/// 登记的那些，且每条的差异形状符合它所属的那一组——
/// ① 描述里才有的模块门现在 HTTP 面也执行（有声书 tasks / jobs、漫画 OCR、TTS 漫画语音包
/// tasks、video jobs / mine-queue——此前 HTTP 直连能绕过模块开关，是 bug）；它在「两者同时」
/// 下的连带效果是模块门先于只读门；② 只读门先于查库与数据相关的参数检查（此前这些路由先
/// 查库，假库落成 `ERR`）。其余路由与 develop 逐字节一致。
///
/// 路由拿到的是一个只回答模块开关与只读状态、其它一律抛错的假 [AppModel]；文件与
/// 网络访问整个封死（[IOOverrides]），所以没过门的调用不会产生任何副作用，只会落成
/// `ERR`。参数按库种类各试一遍（`kind` / `key` 取各种类的值），覆盖按参数判的门。
/// 查库之后才能判的门（先按键读出条目再看它的种类）这里够不着，由各域自己的测试管。
///
/// 有意改动时重写：`FUSHI_ROUTE_GATE_REPLIES_WRITE=1 dart tool/heavy.dart --
/// flutter test test/ops/route_gate_replies_test.dart --no-pub`，并在 PR 里说明哪条
/// 线上回包变了、为什么；相对 develop 的新差异同时登记进 [_intendedVsDevelop]。
const String _goldenPath = 'test/ops/goldens/route_gate_replies.json';
const String _developPath = 'test/ops/goldens/route_gate_replies.develop.json';

/// 相对 develop 基线的有意变化属于哪一组（见文件头）。
enum _Change {
  /// ① 模块门在 HTTP 面执行：develop 在「模块全关」「两者同时」下没被门拦，现在两种状态都
  /// 回同一句模块关闭；「只读」不变。
  moduleOnHttp,

  /// ① 的连带效果：只在「两者同时」下不同——develop 先报只读，现在先报模块关闭（与
  /// 「模块全关」同一句）。
  moduleBeforeReadonly,

  /// ② 只读门先于查库：develop 在「只读」（及「两者同时」）下先查库落成 `ERR`、不进基线，
  /// 现在回只读；「模块全关」不变。
  readonlyBeforeLookup,

  /// ③ 迁到 OpSpec 的删除（订阅，C3）：表态门（app 控制通道上约束每个调用方）由
  /// [FushiOp.run] 在模块门之后判，不再像 develop 那样写在处理器里、先于模块门回 400
  /// 「需要确认」，于是模块门在「模块全关」「两者同时」下露出来；「只读」不变。
  moduleBeforeConfirm,

  /// ④ 迁到 OpSpec 的带必填参数的操作（下载任务 C3：新建要 `target`、改优先级要
  /// `priority`；视频发现：搜作品要 `q`、入队要 `id`）：HTTP 直连先按声明解析参数（[CtlRoute] 唯一入口在直连面上的顺序：
  /// 先 prepare 再判可用性），本用例不带这些参数，于是三种状态都回同一个 400、与基准
  /// 无差；develop 的手写处理器先判模块门。参数带齐时模块门照旧（下载契约测试管）。
  paramsBeforeModule,

  /// ⑤ 分支新增的路由（develop 上没有，基线里自然没有它）：与同组路由一样挂模块门，
  /// 「模块全关」「两者同时」回模块关闭，「只读」与基准无差。
  newRoute,

  /// ⑥ 分支新增的写路由（develop 上没有）：挂模块门 + 存储只读门——「模块全关」「两者同时」
  /// 回模块关闭（模块门在前），「只读」回只读。
  newWriteRoute,
}

const Map<String, _Change> _intendedVsDevelop = <String, _Change>{
  'DELETE /api/admin/library/audiobook/jobs/:id': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/jobs': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/jobs/:id': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/tasks': _Change.moduleOnHttp,
  'GET /api/admin/library/audiobook/tasks/:id': _Change.moduleOnHttp,
  'GET /api/admin/library/ocr': _Change.moduleOnHttp,
  'GET /api/admin/tts/manga-packages/tasks/:id': _Change.moduleOnHttp,
  'GET /api/admin/video/jobs': _Change.moduleOnHttp,
  'GET /api/admin/video/jobs/:id': _Change.moduleOnHttp,
  'GET /api/admin/video/mine-queue': _Change.moduleOnHttp,
  'POST /api/admin/library/audiobook/jobs': _Change.moduleBeforeReadonly,
  'POST /api/admin/library/audiobook/jobs/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/library/audiobook/jobs/:id/retry': _Change.moduleOnHttp,
  'POST /api/admin/library/audiobook/tasks/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/library/collections/:id/sort': _Change.readonlyBeforeLookup,
  'POST /api/admin/library/items/:key/audiobook': _Change.moduleBeforeReadonly,
  'POST /api/admin/library/items/:key/audiobook/rematch':
      _Change.moduleBeforeReadonly,
  'POST /api/admin/library/ocr/cancel': _Change.moduleOnHttp,
  'POST /api/admin/tts/manga-packages/tasks/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/tts/manga/:key/annotate': _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/characters/:name/regenerate':
      _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/import': _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/lines/:line/regenerate':
      _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/lines/replace': _Change.readonlyBeforeLookup,
  'POST /api/admin/tts/manga/:key/render': _Change.readonlyBeforeLookup,
  'POST /api/admin/video/jobs/:id/cancel': _Change.moduleOnHttp,
  'POST /api/admin/video/mine-queue/:id/discard': _Change.moduleOnHttp,
  'POST /api/admin/video/mine-queue/commit': _Change.moduleOnHttp,
  'PUT /api/admin/library/collections/:id/order': _Change.readonlyBeforeLookup,
  'PUT /api/admin/tts/manga/:key/characters/:name':
      _Change.readonlyBeforeLookup,
  'PUT /api/admin/tts/manga/:key/lines/:line': _Change.readonlyBeforeLookup,
  'DELETE /api/admin/subscriptions/:id': _Change.moduleBeforeConfirm,
  'POST /api/admin/downloads': _Change.paramsBeforeModule,
  'POST /api/admin/downloads/:id/priority': _Change.paramsBeforeModule,
  // 视频发现迁到 OpSpec（拍板台 q0otHl9KCO，`VideoDiscoveryOps`）：搜作品要 `q`、入队要
  // `id`（body），本用例不带，三种状态都回同一个 400；资源搜索的 `id` 在路径里，门照旧。
  'GET /api/admin/video/discovery/search': _Change.paramsBeforeModule,
  'POST /api/admin/video/discovery/acquire': _Change.paramsBeforeModule,
  // 冲突裁决与重复笔记迁到 OpSpec（`SrsConflictOps` / `SrsDuplicateOps`）：都有必填参数。
  'POST /api/admin/srs/conflicts/fields/resolve': _Change.paramsBeforeModule,
  'POST /api/admin/srs/duplicates/merge': _Change.paramsBeforeModule,
  'POST /api/admin/srs/duplicates/dismiss': _Change.paramsBeforeModule,
  'GET /api/admin/downloads/:id/subtitles': _Change.newRoute,
  // 配字幕的固定选项与核对（`VideoSubtitleChoiceOps`）：只读，挂视频模块门。
  'GET /api/admin/video/subtitle-check': _Change.newRoute,
  'GET /api/admin/video/subtitle-choice': _Change.newRoute,
  // 小说有声书选角（`TtsStudioOps`）：读只挂书架模块门，写另挂只读门。
  'GET /api/admin/tts/studio/books/:key/cast': _Change.newRoute,
  'GET /api/admin/tts/studio/books/:key/cast/lines': _Change.newRoute,
  'GET /api/admin/tts/studio/books/:key/cast/illustrations': _Change.newRoute,
  'POST /api/admin/tts/studio/books/:key/cast/avatars/:name':
      _Change.newWriteRoute,
  'DELETE /api/admin/tts/studio/books/:key/cast/avatars/:name':
      _Change.newWriteRoute,
  'POST /api/admin/tts/studio/books/:key/cast/annotate': _Change.newWriteRoute,
  // 外部 AI 写回标注：`lines` 不再必填（可以只给角色或只收尾），缺参数的 400 不再挡在门前。
  'PUT /api/admin/tts/studio/books/:key/cast/lines': _Change.newWriteRoute,
  'POST /api/admin/tts/studio/books/:key/cast/annotate/cancel':
      _Change.newWriteRoute,
  // 第 3 批把「改名 / 移动」接到下载管线任务上（f1f27590e3，`downloads.job.relocate`），
  // 与同表其余任务操作同一道「浏览」模块门。
  'POST /api/admin/downloads/:id/relocate': _Change.newRoute,
  // 第 7 批接回「边下边播」（拍板台 design-b3-n1-play-while-dl，
  // `downloads.job.import-early`），同上。
  'POST /api/admin/downloads/:id/import-early': _Change.newRoute,
  'GET /api/admin/audiobook-packages/tasks/:id': _Change.newRoute,
  'POST /api/admin/audiobook-packages/tasks/:id/cancel': _Change.newRoute,
  // 漫画标注交给外部 AI（`MangaAnnotationOps`）：漫画模块门，提交再过存储只读门。
  // 读识别结果的 `key` 在 query，本用例按库种类给，门照常露出来；改识别结果另要 body 里的
  // `edits` 等必填参数，本用例不带、三种状态都回同一个 400，没有条目。
  'GET /api/admin/library/ocr/blocks': _Change.newRoute,
  'GET /api/admin/tts/manga/:key/annotation': _Change.newRoute,
  'POST /api/admin/tts/manga/:key/annotation': _Change.newWriteRoute,
  'GET /api/admin/tts/voice-packs': _Change.newRoute,
  'PUT /api/admin/tts/voice-packs/:id': _Change.newWriteRoute,
  'DELETE /api/admin/tts/voice-packs/:id': _Change.newWriteRoute,
  'GET /api/admin/tts/studio/voices': _Change.newRoute,
  'GET /api/admin/tts/studio/books/:key': _Change.newRoute,
  'GET /api/admin/tts/studio/books/:key/status': _Change.newRoute,
  'GET /api/admin/tts/studio/books/:key/unvoiced': _Change.newRoute,
  'POST /api/admin/tts/studio/books/:key/render': _Change.newWriteRoute,
  'POST /api/admin/tts/studio/books/:key/render/cancel': _Change.newWriteRoute,
  'POST /api/admin/tts/studio/books/:key/render/retry': _Change.newWriteRoute,
  // 视频「删除文件，保留记录与封面」（用户 2026-12-17，`LibraryArchiveOps`）：「视频」
  // 模块门 + 存储只读门。
  'POST /api/admin/library/archive': _Change.newWriteRoute,
  'POST /api/admin/library/unarchive': _Change.newWriteRoute,
  // 歌单列表的排序与手动次序（拍板台 E6JyQQf6Qy-playlist，`MusicPlaylistOps`）：「音乐」
  // 模块门 + 存储只读门。
  'POST /api/admin/music/playlists/sort': _Change.newWriteRoute,
  // IPTV 频道列表导入（`VideoIptvOps`）：「视频」模块门 + 存储只读门。取帧封面
  // （`VideoCoverOps`）必带 uid / atMs，本用例不带、三种状态都回同一个 400，没有条目。
  'POST /api/admin/video/iptv-import': _Change.newWriteRoute,
  // 有声书句子列表（BUG-5123 第三批）：「书架」模块门。同批的导出都要 `out`，本用例不带，
  // 三种状态都回同一个 400，没有条目。
  'GET /api/admin/library/items/:key/audiobook/cues': _Change.newRoute,
  // 歌单看曲目 / 删除（BUG-5123 第三批）。新建、改名、加歌、移除、重排的必填参数（`name` /
  // `tracks` / `entries`）本用例不带，三种状态都回同一个 400，没有条目。
  'GET /api/admin/music/playlists/:uid/tracks': _Change.newRoute,
  'DELETE /api/admin/music/playlists/:uid': _Change.newWriteRoute,
  // 在线搜歌词（同上；选用要 `candidate`，本用例不带、没有条目）。
  'GET /api/admin/music/tracks/:uid/lyrics/search': _Change.newRoute,
  // 歌词动画素材包（同上；导入的必填参数本用例不带、没有条目）。
  'GET /api/admin/music/visualizer/assets': _Change.newRoute,
  // 字幕稿 / 转录稿读写（外部 AI 路径，`VideoSubtitleTranscriptOps`）：「视频」/「书架」
  // 模块门。写回必带 `revision` / `lines`，本用例不带、三种状态都回同一个 400，没有条目。
  'GET /api/admin/video/subtitle-transcript': _Change.newRoute,
  // 外部 AI 写歌词动画主题（`MusicLyricsThemeOps`）：读只看「音乐」模块；写另看 AI 模块与只读。
  'GET /api/admin/music/tracks/:uid/lyrics/theme': _Change.newRoute,
  'POST /api/admin/music/tracks/:uid/lyrics/theme': _Change.newWriteRoute,
  // 复习库安全重建（拍板 pr5320-ask2，`SrsRebuildOps`）：与其余复习路由同一道模块门。follow / revert /
  // clear 必带 `collection`，本用例不带、三种状态都回同一个 400，没有条目。
  'GET /api/admin/srs/rebuild': _Change.newRoute,
  'POST /api/admin/srs/rebuild/start': _Change.newRoute,
  'POST /api/admin/srs/rebuild/cancel': _Change.newRoute,
  'POST /api/admin/srs/rebuild/discard': _Change.newRoute,
  // 看到没查的词（`SrsLookupOps`）：同一道复习模块门。
  'GET /api/admin/srs/lookup/exposures': _Change.newRoute,
  'GET /api/admin/srs/trash': _Change.newRoute,
  'POST /api/admin/srs/trash/restore': _Change.newRoute,
  'POST /api/admin/srs/trash/purge': _Change.newRoute,
  // 远端书库列书（`RemoteBookOps`）：「书架」「同步与互联」两道模块门。download 必带 `id`，
  // 本用例不带、三种状态都回同一个 400，没有条目。
  'GET /api/admin/peers/books': _Change.newRoute,
  // 有声书字幕的说话人（`TtsStudioOps`，#6178 合入时漏登记）：「书架」模块门。改要 `cues`，
  // 本用例不带、三种状态都回同一个 400，没有条目。
  'GET /api/admin/tts/studio/books/:key/cast/cues': _Change.newRoute,
  // RSS 聚合服务（拍板台 II3mihiKHT，`WebFeedsOps`）：「浏览器」模块门；除看状态外都会写本机的
  // 缓存或队列，另看只读。mark / sign-in 的必填参数本用例不带，三种状态都回同一个 400。
  'GET /api/admin/web/feeds-account': _Change.newRoute,
  'GET /api/admin/web/feeds-account/articles': _Change.newWriteRoute,
  'POST /api/admin/web/feeds-account/sync': _Change.newWriteRoute,
  'DELETE /api/admin/web/feeds-account': _Change.newWriteRoute,
};

/// 一条路由相对 develop 的差异不符合 [change] 那一组的形状时回原因。
String? _shapeMismatch(
  _Change change,
  Map<String, Object?> develop,
  Map<String, Object?> branch,
) {
  const String readonlyReply = '422 rejected $kReadonlyDirectMessage';
  bool isModuleOff(Object? reply) =>
      // 参数带库种类的路由按种类各一句，每一句都要是。
      reply is Map<String, Object?>
      ? reply.isNotEmpty && reply.values.every(isModuleOff)
      : reply is String &&
            reply.startsWith('422 rejected ') &&
            reply != readonlyReply;
  switch (change) {
    case _Change.moduleOnHttp:
      if (develop['modulesOff'] != null || develop['both'] != null) {
        return 'develop 在模块全关时已被门拦';
      }
      if (!isModuleOff(branch['modulesOff']) ||
          branch['both'] != branch['modulesOff']) {
        return '分支在模块全关 / 两者同时下没回同一句模块关闭';
      }
      if (develop['readonly'] != branch['readonly']) return '只读状态的回包也变了';
    case _Change.moduleBeforeReadonly:
      if (develop['modulesOff'] != branch['modulesOff'] ||
          develop['readonly'] != branch['readonly']) {
        return '除「两者同时」外还有别的状态变了';
      }
      if (develop['both'] != readonlyReply ||
          branch['both'] != branch['modulesOff'] ||
          !isModuleOff(branch['both'])) {
        return '「两者同时」不是从只读变成模块关闭';
      }
    case _Change.readonlyBeforeLookup:
      if (develop['modulesOff'] != branch['modulesOff']) {
        return '模块全关的回包也变了';
      }
      for (final String state in <String>['readonly', 'both']) {
        if (develop[state] == branch[state]) continue;
        if (develop[state] != null || branch[state] != readonlyReply) {
          return '$state 不是从「先查库」变成只读';
        }
      }
      if (branch['readonly'] != readonlyReply) return '只读状态下没回只读';
    case _Change.paramsBeforeModule:
      if (branch.isNotEmpty) return '分支上仍有门的回包（参数没有先于门）';
      if (develop['readonly'] != null) return 'develop 在只读状态下也有回包';
      if (!isModuleOff(develop['modulesOff']) ||
          develop['both'] != develop['modulesOff']) {
        return 'develop 在模块全关 / 两者同时下不是同一句模块关闭';
      }
    case _Change.newRoute:
    case _Change.moduleBeforeConfirm:
      if (develop.isNotEmpty) return 'develop 已有门的回包';
      if (branch['readonly'] != null) return '只读状态的回包也变了';
      for (final String state in <String>['modulesOff', 'both']) {
        if (!isModuleOff(branch[state])) return '$state 不是回模块关闭';
      }
    case _Change.newWriteRoute:
      if (develop.isNotEmpty) return 'develop 已有门的回包';
      if (branch['readonly'] != readonlyReply) return '只读状态不是回只读';
      for (final String state in <String>['modulesOff', 'both']) {
        if (!isModuleOff(branch[state])) return '$state 不是回模块关闭';
      }
  }
  return null;
}

class _Unreached implements Exception {
  const _Unreached();
}

class _GateRef implements WidgetRef {
  _GateRef(this.app);

  final AppModel app;

  @override
  T read<T>(ProviderListenable<T> provider) {
    if (identical(provider, appProvider)) return app as T;
    throw const _Unreached();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

/// 门之后的处理器碰库就以 [_Unreached] 结束（门的回包只看门）：库是真的 [FushiDatabase]
/// （它是 `base class`，库外不能 `implements`），只读门用真的写入门，执行器上的一切 SQL
/// 都到不了。
FushiDatabase _gateDb(bool readonly) => FushiDatabase.forTesting(
  const _UnreachedExecutor(),
  access: StorageWriteAccess.gated(StorageReadonlyAuthority(() => readonly)),
);

final class _UnreachedExecutor implements QueryExecutor {
  const _UnreachedExecutor();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

class _GateApp implements AppModel {
  _GateApp({required this.modulesOn, required this.readonly})
    : database = _gateDb(readonly);

  final bool modulesOn;
  final bool readonly;

  @override
  final FushiDatabase database;

  @override
  bool get isInitialised => true;

  @override
  ModuleVisibility get moduleVisibility => ModuleVisibility.resolve(
    prefOf: (ModuleId _) => modulesOn,
    isWindows: true,
    isDesktop: true,
    isIOS: false,
    isAndroid: false,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

/// 按库种类给参数取值：`kind` 类参数给种类名，键类参数给对应存储的键，其余给 `1`。
const Map<String, String> _kindStores = <String, String>{
  'book': 'book',
  'pdf': 'book',
  'manga': 'book',
  'audiobook': 'srt',
  'video': 'video',
  'game': 'game',
  'music': 'book',
};

CtlCall _callFor(CtlRoute route, String? kind) {
  final String key = kind == null ? '1' : '${_kindStores[kind]}:1';
  String valueOf(String name) {
    final String lower = name.toLowerCase();
    if (lower.contains('kind') || lower == 'type' || lower == 'format') {
      return kind ?? '1';
    }
    return lower.contains('key') ? key : '1';
  }

  final List<String> segments = route.pattern.split('/');
  final Map<String, String> params = <String, String>{
    for (final String segment in segments)
      if (segment.startsWith(':') || segment.startsWith('*'))
        segment.substring(1): valueOf(segment.substring(1)),
  };
  final String path = segments
      .map(
        (String s) => s.startsWith(':') || s.startsWith('*')
            ? Uri.encodeComponent(params[s.substring(1)]!)
            : s,
      )
      .join('/');
  // 与 HTTP 入口（`CtlShelfDispatcher`）同一个口径：按库种类塞的 `kind` / `key` 等，
  // 路由没声明的告警不拒绝（`CtlCall.ignoredParams`），门照常对这次调用生效。
  return CtlCall(
    method: route.method,
    path: path,
    params: params,
    ignoredParams: <String>[],
    body: <String, Object?>{
      if (kind != null) ...<String, Object?>{
        'kind': kind,
        'mediaKind': kind,
        'key': key,
        'keys': <String>[key],
      },
      // 导入先核对参数、再判只读门：参数不合法的话各状态都先回 400，看不到门。
      // （`kind` 可省，且不收 pdf / music，所以不传。）
      if (route.pattern == kLibraryCtlImportPath) ...<String, Object?>{
        'kind': null,
        'paths': <String>[p.join(p.rootPrefix(p.current), 'gate', '1.epub')],
      },
      // 写歌词主题必带读到的 `revision`；给一个，看得到后面的门。
      if (route.method == MusicLyricsThemeOps.write.method &&
          route.pattern == MusicLyricsThemeOps.write.pattern)
        MusicLyricsThemeOps.revision.name: '1',
    },
  );
}

Future<String> _reply(CtlRoute route, CtlCall call) async {
  final Completer<String> done = Completer<String>();
  void finish(String value) {
    if (!done.isCompleted) done.complete(value);
  }

  String describe(Object error) => error is CtlFailure
      ? '${error.status} ${error.code} ${error.message ?? ''}'.trimRight()
      : 'ERR';
  // 处理器里放出去不等的 Future 报错不算这次调用的结果。
  runZonedGuarded(() {
    IOOverrides.runZoned(
      () {
        try {
          route
              .invoke(call)
              .then<void>(
                (Object? _) => finish('OK'),
                onError: (Object error) => finish(describe(error)),
              );
        } on Object catch (error) {
          finish(describe(error));
        }
      },
      createFile: (String _) => throw const _Unreached(),
      createDirectory: (String _) => throw const _Unreached(),
      createLink: (String _) => throw const _Unreached(),
      socketConnect:
          (
            dynamic host,
            int port, {
            dynamic sourceAddress,
            int sourcePort = 0,
            Duration? timeout,
          }) => throw const _Unreached(),
    );
  }, (Object _, StackTrace _) {});
  return done.future.timeout(
    const Duration(seconds: 2),
    onTimeout: () => 'PENDING',
  );
}

const List<String?> _kinds = <String?>[null, ..._kindNames];
const List<String> _kindNames = <String>[
  'book',
  'pdf',
  'manga',
  'audiobook',
  'video',
  'game',
  'music',
];

List<CtlRoute> _routes({required bool modulesOn, required bool readonly}) {
  final OpContext context = OpContext(
    ref: _GateRef(_GateApp(modulesOn: modulesOn, readonly: readonly)),
  );
  return buildOpRoutes(context);
}

/// 一种状态下每条路由、每种参数取值的回包。
Future<Map<String, List<String>>> _replies({
  required bool modulesOn,
  required bool readonly,
}) async {
  final Map<String, List<String>> out = <String, List<String>>{};
  for (final CtlRoute route in _routes(
    modulesOn: modulesOn,
    readonly: readonly,
  )) {
    if (route.isRaw) continue;
    out['${route.method} ${route.pattern}'] = <String>[
      for (final String? kind in _kinds)
        await _reply(route, _callFor(route, kind)),
    ];
  }
  return out;
}

/// 与基准（全开、可写）不同的回包，按参数取值收拢：各取值都一样就只记一条。
Object? _fired(List<String> baseline, List<String> now) {
  final Map<String, String> byKind = <String, String>{
    for (int i = 0; i < _kinds.length; i++)
      if (now[i] != baseline[i]) _kinds[i] ?? '': now[i],
  };
  if (byKind.isEmpty) return null;
  final Set<String> distinct = byKind.values.toSet();
  return byKind.length == _kinds.length && distinct.length == 1
      ? distinct.single
      : byKind;
}

Future<String> _render() async {
  final Map<String, List<String>> baseline = await _replies(
    modulesOn: true,
    readonly: false,
  );
  final Map<String, Map<String, List<String>>> states =
      <String, Map<String, List<String>>>{
        'modulesOff': await _replies(modulesOn: false, readonly: false),
        'readonly': await _replies(modulesOn: true, readonly: true),
        'both': await _replies(modulesOn: false, readonly: true),
      };
  final Map<String, Object?> out = <String, Object?>{};
  for (final String route in baseline.keys.toList()..sort()) {
    final Map<String, Object?> fired = <String, Object?>{
      for (final MapEntry<String, Map<String, List<String>>> state
          in states.entries)
        if (_fired(baseline[route]!, state.value[route]!)
            case final Object reply)
          state.key: reply,
    };
    if (fired.isNotEmpty) out[route] = fired;
  }
  return '${const JsonEncoder.withIndent('  ').convert(out)}\n';
}

void main() {
  final bool Function() hostSupport = gameOpsPlatformSupported;
  setUp(() => gameOpsPlatformSupported = () => true);
  tearDown(() => gameOpsPlatformSupported = hostSupport);

  test('模块门 / 只读门的回包与迁移前逐字节一致', () async {
    final String actual = await _render();
    final File file = File(_goldenPath);
    if (Platform.environment['FUSHI_ROUTE_GATE_REPLIES_WRITE'] == '1') {
      file
        ..createSync(recursive: true)
        ..writeAsStringSync(actual);
      return;
    }
    expect(file.existsSync(), isTrue, reason: '缺基线 $_goldenPath（见本文件头）');
    expect(
      actual,
      file.readAsStringSync().replaceAll('\r\n', '\n'),
      reason: '某条路由的门的回包变了：状态码、error 短码、文案是 HTTP 面的既有契约',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('相对 develop 基线的差异恰好是登记的两组', () {
    Map<String, Object?> load(String path) =>
        jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;
    final Map<String, Object?> develop = load(_developPath);
    final Map<String, Object?> branch = load(_goldenPath);
    const Map<String, Object?> none = <String, Object?>{};
    final Map<String, String> problems = <String, String>{};
    final Set<String> changed = <String>{};
    for (final String route in <String>{...develop.keys, ...branch.keys}) {
      final Map<String, Object?> d =
          (develop[route] as Map<String, Object?>?) ?? none;
      final Map<String, Object?> b =
          (branch[route] as Map<String, Object?>?) ?? none;
      if (jsonEncode(d) == jsonEncode(b)) continue;
      changed.add(route);
      final _Change? change = _intendedVsDevelop[route];
      final String? mismatch = change == null
          ? '没登记的差异'
          : _shapeMismatch(change, d, b);
      if (mismatch != null) problems[route] = mismatch;
    }
    expect(problems, isEmpty, reason: '相对 develop 的差异只允许登记的那几组');
    expect(
      changed,
      _intendedVsDevelop.keys.toSet(),
      reason: '登记了却与 develop 没有差异的条目要删掉',
    );
  });
}
