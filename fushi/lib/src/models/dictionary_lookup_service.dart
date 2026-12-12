import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/foundation/storage_area.dart'
    show EngineStorageArea;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show RemoteLookupDictionaryConfig;
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'package:fushi/src/dictionary/dict_resource_materializer.dart';
import 'package:fushi/src/dictionary/dictionary_file_health.dart';
import 'package:fushi/src/lookup/lookup_match_measure.dart'
    show LookupMatchSearchHost;
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart';
import 'package:fushi/src/sync/remote_dictionary_reachability.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 两个词典服务（[DictionaryLookupService]、`DictionaryMaintenanceService`）向装配方
/// （`AppModel`）要的东西：当代的仓库 / 连接、词典资源根、查词语言判据与全局通知源。
/// 全部现取：库会话换代（切库 / 切配置）后读到的就是新一代。
abstract interface class DictionaryServicesHost {
  /// 当代的词典仓库（没有开着的库会话就抛）。
  DictionaryRepository get dictRepo;

  /// 已装载的偏好仓库（没装载就抛）。
  PreferencesRepository get prefsRepo;

  /// 当代主库连接。
  FushiDatabase get database;

  /// 词典资源根（每本词典一个子目录）。
  Directory get dictionaryResourceDirectory;

  /// 已登记的词典格式（导入用）。
  Map<String, DictionaryFormat> get dictionaryFormats;

  /// 广播「词典集合变了，已打开的查词页 / 弹窗重查一次」（`dictionarySearchAgainNotifier`）。
  void requestDictionarySearchAgain();

  /// 本机查词的默认词头预算。
  int get maximumTerms;

  /// 全局 Navigator（弹确认框 / 错误详情用）。
  GlobalKey<NavigatorState> get navigatorKey;

  /// 清空查词历史并通知查词历史的界面。
  Future<void> clearDictionaryHistory();

  /// 本次查词实际按哪种语言处理（见 `AppModel.effectiveLookupLanguage`）。
  String? effectiveLookupLanguage({
    String? requested,
    PreferencesRepository? prefs,
  });

  /// 「按中文处理（简体 ↔ 繁體双向展开）」（见 `AppModel.lookupChineseSimpToTradFor`）。
  bool lookupChineseSimpToTradFor(
    String? requested, {
    PreferencesRepository? prefs,
    DictionarySelection? filters,
    bool? requestedScriptVariants,
  });

  /// 本次查词的扫描窗口：手动设置值，没设按查词语言取出厂值（英语 32、其余 16）；
  /// [requested] / [prefs] 同 [lookupChineseSimpToTradFor]（见
  /// `AppModel.lookupScanLengthFor`）。
  int lookupScanLengthFor(String? requested, {PreferencesRepository? prefs});
}

/// [DictionaryLookupService.lookup] 本机部分的结局。
class _LocalDictionaryLookup {
  const _LocalDictionaryLookup(DictionarySearchResult this.result)
    : isTerminal = false;

  /// 本机没有命中：调用方可以继续问远端。
  const _LocalDictionaryLookup.noMatch() : result = null, isTerminal = false;

  /// 引擎未就绪，或请求在后台关停时被作废：直接以空结果收尾，不再问远端。
  const _LocalDictionaryLookup.finalEmpty() : result = null, isTerminal = true;

  final DictionarySearchResult? result;
  final bool isTerminal;
}

/// 查词这一域（架构重构 F7 第二轮）：本机 / 远端查词、查询清洗与缓存键、词典引擎装载
/// 排期（物化探测、文件状态判定、类型自愈）、远端词典服务器可达性。
///
/// 进程级（主进程、`:popup` 进程、悬浮词典 engine 各一份），依赖经 [DictionaryServicesHost]
/// 现取。Riverpod 侧经 `dictionaryLookupProvider` 取；词典仓库的
/// `onCacheRebuild` 接 [requestEngineReschedule]。
class DictionaryLookupService implements LookupMatchSearchHost {
  DictionaryLookupService(
    this._host, {
    required bool Function() isDictionaryPopupProcess,
  }) : _isDictionaryPopupProcess = isDictionaryPopupProcess;

  final DictionaryServicesHost _host;

  /// 本进程是不是 Android app 外查词的 `:popup` 进程（弹窗入口域持有这个身份，现读）。
  final bool Function() _isDictionaryPopupProcess;

  DictionaryRepository get _dictRepo => _host.dictRepo;
  PreferencesRepository get _prefs => _host.prefsRepo;
  Directory get _resourceDirectory => _host.dictionaryResourceDirectory;
  FushiDatabase get _database => _host.database;

  @override
  int get maximumTerms => _host.maximumTerms;

  bool _dictSourceBackfillStarted = false;

  /// 本进程已经探过类型的词典目录（探测结果的落库是 unawaited，写回之前
  /// [Dictionary.isTypeProbed] 还是 false，靠它防同一本被两条重建路径各探一遍）。
  final Set<String> _dictTypeProbeAttempted = <String>{};

  /// 启动期的词典类型自愈：把历史误分类的词典改回正确的桶。
  ///
  /// **每本词典一生只探一次**（[kDictTypeProbeKey] 标记，探测器版本变了才重探）。
  /// 这不是省几毫秒的优化，是本函数能不能在词典多的设备上跑完的问题：kanji 分支的
  /// [FushiDicts.probeDictContent] 会把整张 hash 表扫完、逐槽随机跳读记录文件，
  /// 而纯 kanji 词典永远触发不了「term+kanji 都找到」的提前退出，扫的就是全表。
  /// 旧实现只在「需要改判」时才写标记，于是「探过、无需改判」和「没探过」在数据上
  /// 不可区分，纯 kanji 词典每次启动全表重扫一遍。
  ///
  /// 探测本身是词典引擎 isolate 的维护命令（[FushiDicts.probeDictContent] /
  /// [FushiDicts.probeDictMetaType]，在维护 isolate 里读盘、登记在借用账本里），UI
  /// isolate 上没有任何同步读盘 / FFI。探测结果无论是否导致改判都会落库，所以第二次
  /// 启动开始，这个循环对存量词典是纯内存遍历。
  ///
  /// BUG-4510：只对 [_dictResources] **已证明物化**的目录探——OneDrive「按需文件」/
  /// iCloud 驱逐成 dataless 的文件一读就在内核里等云端回填，维护 isolate 会被拖住，
  /// 而释放映射（删 / 覆盖词典）要等它。没证明物化的本次不探、不落标记，等物化探测
  /// 证明之后的下一次重建再探（两条重建路径都会调到这里）。
  ///
  /// 逐本串行发命令（每本一个维护 isolate）。原生库加载失败（kanji 分支的探测可能是
  /// 本进程第一个碰原生库的调用）不在这里兜底：Future 以错误结束，交给调用方的
  /// 未处理错误通道——那是硬依赖缺失，不是「这一本改判失败」。
  Future<void> _migrateDictionaryTypes() async {
    if (!_dictSourceBackfillStarted) {
      _dictSourceBackfillStarted = true;
      unawaited(_backfillDictionarySourceMetadata());
    }
    for (final Dictionary d in _dictRepo.dictionaries) {
      // 探过就跳过——包括「探过、结论是什么都不用改」。
      if (d.isTypeProbed) continue;
      final String probeDir = path.join(_resourceDirectory.path, d.name);
      if (_dictTypeProbeAttempted.contains(probeDir)) continue;
      if (!_dictResources.isReady(probeDir)) continue;

      // TODO-622 self-heal: a mixed JA-JA dictionary (term + embedded kanji
      // appendix) was misclassified as 'kanji' by the old detect_type, so its
      // 80k+ term entries only ever reached the kanji bucket and word lookup
      // returned nothing. Re-probe such dictionaries' on-disk records via the
      // native single source of truth: if it actually contains term records,
      // demote it back to 'term' and tag metadata['hasKanji'] so the bucket
      // router also registers it as a kanji dict. A genuine KANJIDIC (kanji
      // records only, no term) keeps type 'kanji' and is left untouched.
      if (d.type == DictionaryType.kanji) {
        _dictTypeProbeAttempted.add(probeDir);
        // null = 这次没探（目录不在 / 映射释放作用域内）：不落标记，下次再探。
        final int? mask = await FushiDicts.probeDictContent(probeDir);
        if (mask == null) {
          _dictTypeProbeAttempted.remove(probeDir);
          continue;
        }
        const int hasTerm = 0x1;
        const int hasKanji = 0x2;
        final bool mixed = mask & hasTerm != 0;
        // 纯 kanji 词典（mask 里没有 term）保持 kanji 类型不动，但**同样**要把
        // 标记写下去——这正是旧实现漏掉的那一半，也是每次启动全表重扫的来源。
        _dictRepo.recordTypeProbe(
          d.name,
          logSource: 'AppModel.dictKanjiReclassify',
          (Dictionary current) {
            final Map<String, String> meta = Map<String, String>.of(
              current.metadata,
            )..[kDictTypeProbeKey] = kDictTypeProbeVersion;
            if (mixed && mask & hasKanji != 0) {
              meta['hasKanji'] = 'true';
            } else if (mixed) {
              meta.remove('hasKanji');
            }
            return current.copyWith(
              type: mixed ? DictionaryType.term : current.type,
              metadata: meta,
            );
          },
        );
        if (mixed) {
          debugPrint('[Fushi] reclassified kanji→term (mixed dict): ${d.name}');
        }
        continue;
      }

      // freq/pitch 不需要探测（它们的类型来自导入时的 mode 串，没有历史误判形态），
      // 也就不落标记：这条分支不做任何 IO，重跑的代价是零。
      if (d.type != DictionaryType.term) continue;
      _dictTypeProbeAttempted.add(probeDir);
      final ({DictionaryType? type})? probe;
      try {
        probe = await FushiDicts.probeDictMetaType(probeDir);
      } on FileSystemException catch (e, stack) {
        // 读盘失败（这一本读不了；维护 isolate 里抛的原异常经回信信封原样到这里）：留痕，
        // 本次不落标记。原生库加载失败是 Error，不在这里接，沿迁移链抛出。
        ErrorLogService.instance.log('AppModel.dictTypeMigration', e, stack);
        continue;
      }
      // null = 这次没探（记录文件不在 / 不足一个头 / 映射释放作用域内）。
      if (probe == null) {
        _dictTypeProbeAttempted.remove(probeDir);
        continue;
      }
      final DictionaryType? detected = probe.type;
      // 与 kanji 分支同理：探过就落标记，哪怕结论是「类型没错，不用改」。
      _dictRepo.recordTypeProbe(
        d.name,
        logSource: 'AppModel.dictTypeMigration',
        (Dictionary current) => current.copyWith(
          type: detected ?? current.type,
          metadata: <String, String>{
            ...current.metadata,
            kDictTypeProbeKey: kDictTypeProbeVersion,
          },
        ),
      );
      if (detected != null) {
        debugPrint('[Fushi] migrated dict type: ${d.name} → ${detected.name}');
      }
    }
  }

  /// 启动期一次性：给在线更新功能之前导入的词典从磁盘 index.json 补来源字段
  /// （revision / isUpdatable / indexUrl / downloadUrl），见 [kDictSourceProbeKey]。
  /// 没有这一步，这些词典的「更新」按钮只能让用户自己去下新包再选文件，
  /// 「更新全部词典」也会漏掉它们。
  ///
  /// 异步读盘（不在 UI isolate 上同步 IO，OneDrive「仅云端」目录会同步卡死），
  /// 全部读完后一次批量落库（只重载一次引擎）。落库前按名字取**当前**缓存里的
  /// 那本再合并，不拿开头的快照覆盖读盘期间别处写下的变更（比如类型自愈标记）。
  Future<void> _backfillDictionarySourceMetadata() async {
    final Map<String, Map<String, String>> fromIndex =
        <String, Map<String, String>>{};
    for (final Dictionary d in _dictRepo.dictionaries) {
      if (!needsSourceMetadataBackfill(d.metadata)) continue;
      final File indexFile = File(
        path.join(_resourceDirectory.path, d.name, 'index.json'),
      );
      try {
        // 文件不在不打标记：可能只是还没落盘，下次启动再读。
        if (!await indexFile.exists()) continue;
        fromIndex[d.name] = parseSourceMetadataFromIndexJson(
          await indexFile.readAsString(),
        );
      } catch (e, stack) {
        ErrorLogService.instance.log('AppModel.dictSourceBackfill', e, stack);
      }
    }
    if (fromIndex.isEmpty) return;
    // 调用方是 unawaited：落库失败不能漏成未捕获的 zone 错误。不打标记即下次
    // 启动再试。
    try {
      await _dictRepo.updateDictionaryMetadata({
        for (final entry in fromIndex.entries)
          entry.key: (current) => needsSourceMetadataBackfill(current.metadata)
              ? current.copyWith(
                  metadata: mergeBackfilledSourceMetadata(
                    current.metadata,
                    entry.value,
                  ),
                )
              : null,
      });
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AppModel.dictSourceBackfill', e, stack);
    }
  }

  /// 引擎装载用的开关状态（与 [live] 逐一对应）：激活配置 ∪ 当前作品会话视图，两条装载
  /// 路径共用（[DictionaryRepository.engineLoadStatesOf]，反馈 r9SgiayKxa）。
  List<({bool hidden, Map<String, String> metadata})> _engineLoadStates(
    List<Dictionary> live,
  ) => DictionaryRepository.engineLoadStatesOf(
    live,
    WorkProfileScope.instance.lookupView?.dictionaries,
  );

  /// 词典元数据写了一笔**可能影响装载**的改动（导入每本、类型自愈每本、隐藏 / 语言
  /// 开关、删除；纯显示写入根本不会走到这里，见 [DictionaryRepository] 的
  /// `_publishDictionaries`）：请求重新派生一次引擎装载 spec。
  ///
  /// **只登记请求，立刻返回**。盘点（逐本目录 exists、物化探测、内容版本）与装载
  /// 都不在调用方这一帧里做：此前这里同步逐本 `existsSync` + `statSync`，再把整套
  /// 重装推给下一次查词在 UI isolate 上同步做完。现在盘点走 [scheduleEngine]
  /// （与启动 / 视图切换同一条），装载走 [FushiDicts.loadPendingAsync] 的后台 isolate。
  ///
  /// 连续写入塌成一次：已有一次盘点排着队还没开始读元数据时，它会读到这次写入，
  /// 不再另排（批量导入 N 本不是 N 次盘点叠着跑）。查词不会跑在盘点前面——
  /// [FushiDicts.noteSpecDerivation] 让 [FushiDicts.loadPendingAsync] 先等盘点落定。
  ///
  /// 隐藏的词典（四种类型）一律不进引擎（BUG-177/TODO-094/BUG-3454），全空也照样
  /// 排期（删掉最后一本要落进空引擎，BUG-171）——都由 [scheduleEngine] 派生。
  void requestEngineReschedule() {
    if (_engineRescheduleQueued) return;
    _engineRescheduleQueued = true;
    // 运行期失败（[Exception]）记日志；原生库加载失败等 [Error] 不在这里吞掉，交给 zone。
    unawaited(
      scheduleEngine().then<void>((bool _) {}).onError<Exception>((
        Exception e,
        StackTrace st,
      ) {
        ErrorLogService.instance.log('AppModel.engineReschedule', e, st);
      }),
    );
  }

  /// 已有一次由元数据写入请求的盘点排着队、还没开始读元数据（见
  /// [requestEngineReschedule]）。
  bool _engineRescheduleQueued = false;

  /// 盘点一次只跑一份、按请求顺序串行：两份并发的盘点谁后落定谁说了算，较早读的
  /// 元数据可能把较新的排期盖掉。
  Future<void> _engineScheduleChain = Future<void>.value();

  /// 查词视图换了一份（作品会话装上 / 撤下 / 弹窗进程镜像了新会话）后的引擎重排：
  /// 派生出的装载 spec 与引擎当前那份相等就什么都不做（返回 false，
  /// [FushiDicts.schedule]）；变了就排期（物化探测同启动路径），返回 true。装载由
  /// 下一条内容命令（或调用方显式的 [FushiDicts.loadPendingAsync]）在词典引擎 isolate
  /// 里做，UI isolate 不参与（反馈 r9SgiayKxa）。
  Future<bool> rescheduleForLookupView() => scheduleEngine();

  /// BUG-2504 不变式「引擎装载只碰已物化的字节」：装载 spec 只有
  /// [scheduleEngine] 一条派生路径，每次都经 [_dictResources] 探，预算内
  /// 没证明可读的目录不进引擎。
  ///
  /// BUG-4510：物化状态只在这一个对象里，单调累积、同一目录至多一个在途探测；
  /// 在途探测全部回报完且有新目录变可读时只重装一次引擎（[_reloadDictsAfterLateMaterialize]），
  /// 不再「每条回报 → 重装 → 对全部目录再起 worker」地自我喂养。
  late final DictResourceAvailability _dictResources = DictResourceAvailability(
    onLateReport: (String dir, String? error) => debugPrint(
      '[Fushi] dict resource materialized after budget: '
      '${path.basename(dir)}${error == null ? '' : ' (error: $error)'}',
    ),
    onLateReady: () => unawaited(_reloadDictsAfterLateMaterialize()),
  );

  /// 预算后 worker 把剩余目录全部拉回本地后的一次重装：字节已到本地是确定信号，
  /// 不该等下次冷启动才装上（被跳过的词典对用户完全不可见：列表还在、开关还开、
  /// 查词没结果）。重装里的 [DictResourceAvailability.resolve] 不会再探已物化 /
  /// 在途的目录。
  Future<void> _reloadDictsAfterLateMaterialize() async {
    try {
      await reloadEngine();
      _dictRepo.clearDictionaryResultsCache();
      _host.requestDictionarySearchAgain();
    } on Exception catch (e, st) {
      // 业务失败（读库 / 解析）只记日志；词典引擎加载失败是 Error，抛到 zone 总出口（BUG-5633）。
      ErrorLogService.instance.log('AppModel.lateDictReload', e, st);
    }
  }

  /// 查词管线预热：跑几次真实查询，把 native 侧的去屈折表、mmap 页、Dart 侧的
  /// 结果构建路径都热一遍，用户第一次查词就不必等这些冷启动成本。
  ///
  /// 三条纪律，都是被启动卡死这件事逼出来的：
  /// 1. **等首帧画完再开始**。`searchDictionary` 里的 FFI lookup 是同步的，放在
  ///    初始化尾巴上就是首帧前的又一段主 isolate 阻塞。预热是优化，不该跟「让
  ///    用户看到界面」抢时间。
  /// 2. **串行 + 每次之间让出**，而不是 `Future.wait` 三条并发。它们本来就跑在
  ///    同一个 isolate 上，"并发"只是把三次同步阻塞连成一段更长的阻塞，还刚好
  ///    骗过了看起来很安全的 `unawaited`。
  /// 3. 失败只记日志。预热失败绝不能影响 app 可用性。
  Future<void> warmUpAfterFirstFrame() async {
    try {
      // 首帧还没画时等它画完；已经画过则立即返回下一帧的结束点。
      await WidgetsBinding.instance.endOfFrame;
      final String warmupChar = JapaneseLanguage.instance.helloWorld.substring(
        0,
        1,
      );
      final List<(String, bool)> warmups = <(String, bool)>[
        (JapaneseLanguage.instance.helloWorld, false),
        ('$warmupChar?', true),
        ('$warmupChar*', true),
      ];
      for (final (String term, bool wildcards) in warmups) {
        await lookup(
          LookupQuery(
            rawTerm: term,
            maxTerms: _host.maximumTerms,
            wildcards: wildcards,
          ),
          useCache: false,
        );
        await Future<void>.delayed(Duration.zero);
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AppModel.searchWarmup', e, stack);
      debugPrint('[Fushi] search warmup failed (non-fatal): $e');
    }
  }

  /// 启动/Profile 切换用的词典引擎装载。
  ///
  /// 装载本身在后台 isolate 里做（[FushiDicts.loadPendingAsync]）：词典多的设备上
  /// 这一步可能要好几秒，放在 UI isolate 上会连带冻掉两层启动看门狗（它们都是
  /// Timer），把「慢」变成「无逃生口地卡死」。
  ///
  /// BUG-2504：macOS iCloud「优化储存空间」/ Windows OneDrive「按需文件」会把
  /// `~/Documents` 下的词典文件驱逐成 dataless（「仅云端」），读它会在内核里无限期
  /// 等云端回填。所以装载前先做触读物化探测（[materializeDictResources]），本次只装
  /// 预算内证明了「字节在本地」的词典。
  Future<void> reloadEngine() async {
    await scheduleEngine();
    // 在这里就把它装完（而不是留给第一次查词）：装载在词典引擎 isolate 里，不占
    // UI isolate。
    await FushiDicts.loadPendingAsync();
  }

  /// 词典引擎的联合过滤器（派生索引，见 [FushiDicts.unionFilterCacheDirectory]）落
  /// 平台缓存目录：不进数据根，不随「更改数据位置」搬、不在备份范围里，被清掉只是
  /// 下次装载后重建。主进程与查词弹窗进程共用同一份文件。
  ///
  /// 缓存目录拿不到（平台通道不可用）不是装载词典的前提：留空，引擎改在内存里建
  /// 同一份过滤器，查词结果不变，只是每次装载后多花一次构建。
  Future<void> _ensureDictIndexCacheDirectory() async {
    if (FushiDicts.unionFilterCacheDirectory != null) return;
    try {
      FushiDicts.unionFilterCacheDirectory = (await AppPaths.areaDirectory(
        EngineStorageArea.dictionaryFilterCache,
      )).path;
    } on Exception catch (e) {
      debugPrint(
        '[Fushi] dict index cache dir unavailable, in-memory only: $e',
      );
    }
  }

  /// [reloadEngine] 的前半段：目录 exists + 物化探测 + 类型自愈 +
  /// 排期，**不装载**。启动期只有这一段是「数据根 IO、可能因盘掉线永不返回」，
  /// 套 12s 看门狗；装载本身（[FushiDicts.loadPendingAsync]，在词典引擎 isolate 里）
  /// 耗时随词典数线性增长，不是挂死，套看门狗只会把「词典多、盘慢」误判成启动失败
  /// （BUG-4510：121 本词典、8s 物化预算之后只剩 4s 给装载，启动直接进错误屏）。
  ///
  /// 返回是否真的排了期：派生出的 spec（含磁盘内容版本）与引擎当前那份相等时不排期，
  /// 返回 false（[FushiDicts.schedule]）。
  ///
  /// 串行（[_engineScheduleChain]）并登记给引擎（[FushiDicts.noteSpecDerivation]）：
  /// 盘点在飞期间发起的查词先等它落定，不会拿旧集合的结果当新集合的。
  ///
  /// **有界**（[kEngineSpecDerivationBudget]）：盘点里的目录 exists / stat 在掉线盘
  /// 上可能永不返回，而这条链后面排着之后的每一次盘点、引擎那边排着之后的每一次
  /// 查词。超出预算就以「维持原 spec」落定并留痕；迟到的那一份自己跑完后，若期间没有
  /// 更新的盘点就照常交给引擎，否则作废、另排一次（[_deriveEngineLoadSpecAndSchedule]
  /// 的代次检查）。
  Future<bool> scheduleEngine() async {
    final Future<void> previous = _engineScheduleChain;
    final Completer<void> settled = Completer<void>();
    _engineScheduleChain = settled.future;
    FushiDicts.noteSpecDerivation(settled.future);
    try {
      await previous;
      // 从这里往后读到的元数据都算数：之后的写入要另排一次盘点。
      _engineRescheduleQueued = false;
      final int epoch = ++_engineDerivationEpoch;
      return await _deriveEngineLoadSpecAndSchedule(epoch).timeout(
        kEngineSpecDerivationBudget,
        onTimeout: () {
          ErrorLogService.instance.log(
            'AppModel.engineReschedule',
            '词典盘点超出 ${kEngineSpecDerivationBudget.inSeconds}s 预算（数据根 IO '
                '未返回），引擎维持原集合；盘点跑完后会补排一次',
          );
          return false;
        },
      );
    } finally {
      settled.complete();
    }
  }

  /// 盘点的代次：每开始一次 +1。一份盘点跑完时代次已经变了，说明它超过了预算、期间
  /// 又开始过更新的一份——它读到的元数据可能更旧，不交给引擎，另排一次。
  int _engineDerivationEpoch = 0;

  /// [scheduleEngine] 的本体（不串行、不登记）：只由它调用。
  Future<bool> _deriveEngineLoadSpecAndSchedule(int epoch) async {
    await _ensureDictIndexCacheDirectory();
    final dictList = _dictRepo.dictionaries;
    final List<String> paths = <String>[
      for (final d in dictList) path.join(_resourceDirectory.path, d.name),
    ];
    final existsResults = await Future.wait([
      for (final p in paths) Directory(p).exists(),
    ]);
    // BUG-2504：不变式「引擎装载只碰已物化的字节」。对存在的目录逐文件在后台
    // isolate 触读 1 字节（File Provider / OneDrive 读任意字节就把整个文件拉回本地），
    // 预算内确认全部可读的才进本次装载；超时 / 读失败的本次跳过（它们的探测 isolate
    // 继续跑完把文件拉回来，下次启动就能装）。所有平台统一走这条，毫秒级代价。
    final List<String> existingDirs = <String>[
      for (var i = 0; i < paths.length; i++)
        if (existsResults[i]) paths[i],
    ];
    final DictResourceResolution materialized = await _dictResources.resolve(
      existingDirs,
    );
    final Set<String> readyDirs = materialized.ready.toSet();
    // 类型自愈只探已证明物化的目录（见 [_migrateDictionaryTypes]）。逐本在引擎的维护
    // isolate 里探，不挡这次派生；结论落库后照常触发下一次派生。
    unawaited(_migrateDictionaryTypes());
    if (materialized.pending.isNotEmpty || materialized.failed.isNotEmpty) {
      final String summary = <String>[
        if (materialized.pending.isNotEmpty)
          '超时未物化（本次跳过，后台继续拉回）: '
              '${materialized.pending.map(path.basename).join(', ')}',
        for (final MapEntry<String, String> e in materialized.failed.entries)
          '读失败（本次跳过）: ${path.basename(e.key)} → ${e.value}',
      ].join('\n');
      ErrorLogService.instance.log(
        'AppModel.dictResourceMaterialize',
        'BUG-2504 词典资源未全部物化，本次装载跳过 '
            '${materialized.pending.length + materialized.failed.length} 本 / '
            '${existingDirs.length} 本：\n$summary',
      );
      debugPrint(
        '[Fushi] dict resources not materialized, skipping this load:\n'
        '$summary',
      );
    }
    final states = _engineLoadStates(dictList);
    await _assessDictionaryFileHealth(
      dictList: dictList,
      states: states,
      paths: paths,
      exists: existsResults,
      probeFailed: materialized.failed,
    );
    final List<DictPathEntry> entries = <DictPathEntry>[
      for (var i = 0; i < dictList.length; i++)
        dictPathEntryOf(
          type: dictList[i].type,
          path: paths[i],
          // 目录存在但没在预算内证明可读 → 本次当不存在处理，不进引擎。
          exists: existsResults[i] && readyDirs.contains(paths[i]),
          hidden: states[i].hidden,
          metadata: states[i].metadata,
          order: dictList[i].order,
          languageOverride: dictList[i].languageOverride,
        ),
    ];
    final b = bucketDictPaths(entries);
    final Map<String, String> termLanguages = termDictLanguagesOf(entries);
    final List<String> loaded = <String>{
      ...b.term,
      ...b.freq,
      ...b.pitch,
      ...b.kanji,
    }.toList();
    final List<String> stamps = await Future.wait(<Future<String>>[
      for (final String p in loaded) engineContentStampOf(p),
    ]);
    if (epoch != _engineDerivationEpoch) {
      // 超过预算后才跑完，期间已有更新的盘点：这份作废，按最新元数据再排一次。
      requestEngineReschedule();
      return false;
    }
    return FushiDicts.schedule(
      EngineLoadSpec(
        termPaths: b.term,
        freqPaths: b.freq,
        pitchPaths: b.pitch,
        kanjiPaths: b.kanji,
        termLanguages: termLanguages,
        contentStamps: <String, String>{
          for (int i = 0; i < loaded.length; i++) loaded[i]: stamps[i],
        },
      ),
    );
  }

  /// BUG-5489：已登记词典的文件状态判定（异步装载路径，每次排期都重判一遍）。
  ///
  /// 装载链路对「目录不在 / 读不到」的词典只是不进引擎，界面上什么都看不出来——这里把
  /// 同一份 exists 结果与物化探测的失败，加上资源根可读性与必需文件齐全性，判成
  /// [DictionaryFileIssue]，发布到 [DictionaryFileHealthMonitor]。**只判定、不删除**：
  /// 资源根列不出来（外部存储未挂载 / 没权限）时一律判「暂时读不到」，不当成删除。
  Future<void> _assessDictionaryFileHealth({
    required List<Dictionary> dictList,
    required List<({bool hidden, Map<String, String> metadata})> states,
    required List<String> paths,
    required List<bool> exists,
    required Map<String, String> probeFailed,
  }) async {
    final bool rootReadable = await dictionaryResourceRootReadable(
      _resourceDirectory,
    );
    final List<bool> complete = await Future.wait(<Future<bool>>[
      for (var i = 0; i < paths.length; i++)
        exists[i] && !probeFailed.containsKey(paths[i])
            ? dictionaryFilesComplete(paths[i])
            : Future<bool>.value(false),
    ]);
    final Map<String, DictionaryFileIssue> issues =
        <String, DictionaryFileIssue>{};
    for (var i = 0; i < dictList.length; i++) {
      final DictionaryFileIssue? issue = classifyDictionaryFiles(
        rootReadable: rootReadable,
        dirExists: exists[i],
        filesComplete: complete[i],
        probeError: probeFailed[paths[i]],
      );
      if (issue != null) issues[dictList[i].name] = issue;
    }
    _publishDictionaryFileHealth(dictList, states, issues);
  }

  void _publishDictionaryFileHealth(
    List<Dictionary> dictList,
    List<({bool hidden, Map<String, String> metadata})> states,
    Map<String, DictionaryFileIssue> issues,
  ) {
    int total = 0;
    int missing = 0;
    int unreadable = 0;
    for (var i = 0; i < dictList.length; i++) {
      final Dictionary d = dictList[i];
      if (states[i].hidden || d.type != DictionaryType.term) continue;
      total++;
      switch (issues[d.name]) {
        case DictionaryFileIssue.missing:
          missing++;
        case DictionaryFileIssue.unreadable:
          unreadable++;
        case null:
          break;
      }
    }
    final DictionaryFileHealth health = DictionaryFileHealth(
      issues: Map<String, DictionaryFileIssue>.unmodifiable(issues),
      lookupTermTotal: total,
      lookupTermMissing: missing,
      lookupTermUnreadable: unreadable,
    );
    final DictionaryFileHealthMonitor monitor =
        DictionaryFileHealthMonitor.instance;
    if (monitor.value == health) return;
    monitor.value = health;
    // 进数据位置取证环（BUG-5490）：有问题、或环里记过问题而现在恢复了才记（文本没变
    // 不占条目）；一直正常的设备一条都不写。`:popup` 进程不记：同一份环文件只由主进程
    // 写，免得两个进程整份重写互相覆盖。
    const String source = 'AppModel.dictionaryFiles';
    if (!_isDictionaryPopupProcess() &&
        (!health.isHealthy ||
            ErrorLogService.instance.lastDataLocation(source) != null)) {
      ErrorLogService.instance.logDataLocationIfChanged(
        source,
        health.describe(resourceRoot: _resourceDirectory.path),
      );
    }
  }

  /// **本机用户查词的唯一入口**：查词页、弹窗、悬浮词典、批量制卡、控制通道
  /// （fushi_cli / AI 助手的 `dict search`、`anki mine`、`video mine`、`game mine`，
  /// BUG-4321）都是这一次调用。远端（已配对电脑 / 服务器）与本机并发、两边都有结果
  /// 就合并；本机这一路按打开的作品的作品级配置过滤词典（反馈 kEFPY4cuKZ）。
  ///
  /// 维度全在 [query] 上（与替对端查词的 [FushiRemoteLookupService.lookup] 同一个请求
  /// 类型，加维度只加字段、不再长出新的入口）：
  /// * [LookupQuery.rubySpans]：原文自带的振假名（以 [LookupQuery.rawTerm] 为坐标系）。
  ///   同匹配长度的候选里读音与原文 ruby 吻合的排前面（`<ruby>忙<rt>せわ</rt></ruby>しい`
  ///   先出「せわしい」而不是高频的「いそがしい」）；只用来源自带的读音，不推断读音。
  ///   远端那一路把对齐后的区间随请求带给对端（`ruby` 字段）。
  /// * [LookupQuery.language]：调用方声明的查词语言；null = 本机当前查词语言。
  /// * [LookupQuery.chineseScriptVariants]：null = 本机用户自己的简繁互查开关。
  /// * [LookupQuery.dictionaryConfig] / [LookupQuery.popupOnly] / [LookupQuery.timing]
  ///   是「替别人查」才有的维度，这里不读：本机用户的词典选择就是本机的设置。
  ///
  /// 替**对端 / 浏览器扩展 / Yomitan API** 查词不走这里，走 `SyncHostAssembly.createRemoteLookupService`
  /// （只查本机词典、不再转问已配对的电脑——否则两台互为 host 的设备会互相转发；也不
  /// 叠本机打开作品的作品级配置）。反过来控制通道也不能用那个服务：瘦客户端（本机
  /// 没有词典、开着「远端查词」）经它查词永远是空的。
  @override
  Future<DictionarySearchResult> lookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) => _lookupIn(
    searchTerm: query.rawTerm,
    searchWithWildcards: query.wildcards,
    maximumTerms: query.maxTerms,
    useCache: useCache,
    allowRemoteLookup: allowRemoteLookup,
    lookupLanguage: query.language,
    requestedScriptVariants: query.chineseScriptVariants,
    rubySpans: query.rubySpans,
    profileView: WorkProfileScope.instance.lookupView,
  );

  /// **替对端 / 浏览器扩展 / Yomitan API 查词的唯一入口**（只由 `AppModel` 的远端查词服务
  /// `_AppModelRemoteLookupService` 调）：只查本机词典、不再转问已配对的电脑（否则两台互为
  /// host 的设备会互相转发），也不叠本机打开作品的作品级配置。复用本机结果缓存。
  ///
  /// 「替谁查」的两个维度：[profileView]（请求方所选配置的视图；null = App 的 live 设置）与
  /// [filtersOverride]（按请求方的词典选择改写过的过滤，[DictionarySelection.forRequester]）。
  Future<DictionarySearchResult> lookupForRequester(
    LookupQuery query, {
    ProfileSettingsView? profileView,
    DictionarySelection? filtersOverride,
  }) => _lookupIn(
    searchTerm: query.rawTerm,
    searchWithWildcards: query.wildcards,
    maximumTerms: query.maxTerms,
    useCache: true,
    allowRemoteLookup: false,
    lookupLanguage: query.language,
    requestedScriptVariants: query.chineseScriptVariants,
    rubySpans: query.rubySpans,
    profileView: profileView,
    filtersOverride: filtersOverride,
  );

  /// [lookup] 与 [lookupForRequester] 的本体。
  Future<DictionarySearchResult> _lookupIn({
    required String searchTerm,
    required bool searchWithWildcards,
    required int maximumTerms,
    bool useCache = true,
    bool allowRemoteLookup = true,
    String? lookupLanguage,
    bool? requestedScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    ProfileSettingsView? profileView,
    DictionarySelection? filtersOverride,
  }) async {
    // 清洗 + 振假名对齐只在本机查词管线的入口做一次（与服务端 host 同一份）。
    final PreparedLookupText prepared = prepareLookupText(
      searchTerm,
      rubySpans: rubySpans,
    );
    searchTerm = prepared.term;
    rubySpans = prepared.rubySpans;

    if (prepared.isBlank) {
      return DictionarySearchResult(searchTerm: searchTerm);
    }

    final int effectiveMaxTerms = maximumTerms;
    // 全部查词 host 都已判为不可达（BUG-4692）：远端这一路根本不发起，本机结果不等它。
    // 恢复由后台探测 / 目录刷新发现，下一次查词立刻重新并发远端。
    final bool tryRemoteFirst =
        allowRemoteLookup &&
        _dictRepo.remoteLookupEnabled &&
        !_remoteDictionaryLookupKnownDead;
    // 远端（已配对电脑 / 服务器）与本地**并发**发起，两边都有结果时**合并**成一份
    // （用户 2026-11-09 拍板，[mergeDictionarySearchResults]）：以前远端一给结果就只用
    // 远端，本机装的词典（Jitendex、频率词典…）随之从弹窗里消失。以前是先等远端（最坏
    // 3s × 候选数的传输超时）再开始本地，两段时间串起来。
    final Future<DictionarySearchResult?>? remote = tryRemoteFirst
        ? _searchRemoteDictionary(
            searchTerm: searchTerm,
            searchWithWildcards: searchWithWildcards,
            maximumTerms: effectiveMaxTerms,
            lookupLanguage: lookupLanguage,
            rubySpans: rubySpans,
            profileView: profileView,
          )
        : null;
    final Future<_LocalDictionaryLookup> local = _searchLocalDictionary(
      text: prepared,
      effectiveMaxTerms: effectiveMaxTerms,
      useCache: useCache,
      lookupLanguage: lookupLanguage,
      requestedScriptVariants: requestedScriptVariants,
      profileView: profileView,
      filtersOverride: filtersOverride,
    );
    if (remote != null) {
      final DictionarySearchResult? remoteResult = await remote;
      if (remoteResult != null) {
        final _LocalDictionaryLookup localLookup;
        try {
          localLookup = await local;
        } on Exception catch (e, stack) {
          // 本机这份失败不拖垮远端已给出的结果（与以前「远端命中就不看本地」同口径），
          // 但要留痕。
          ErrorLogService.instance.log('localDictionaryLookup', e, stack);
          return markRemoteDictionarySearchResultAsync(remoteResult);
        }
        final DictionarySearchResult? localResult = localLookup.result;
        // 本机未命中 / 引擎未就绪：只有远端那份——弹窗释义照样打上服务器来源标记
        // （与合并结果同一口径，popup.js 画服务器小图标）。
        if (localResult == null) {
          return markRemoteDictionarySearchResultAsync(remoteResult);
        }
        // 合并结果不进缓存（远端结果本来就不缓存）；本机那份已在
        // [_searchLocalDictionary] 里照旧写进本机缓存。
        final DictionarySelection filters =
            filtersOverride ??
            profileView?.lookupFilters ??
            _dictRepo.lookupFilters;
        // 去重名单 = 本机这次**真能查出来**的词典：引擎此刻装着的术语词典（引擎快照，
        // 跟引擎代次走：本机这次查词的回信之前快照就已换到它用的那一代；引擎只装激活
        // 配置或当前作品会话视图开着、目录在且已物化的）∩ 这次查词视图开着的。只按视图
        // 开关算会把「工作配置开着、激活配置关着」或目录缺失 / 未物化的词典也当成本机
        // 已有，服务器那份被去重丢掉，整本消失。
        final Set<String> engineNames = <String>{
          for (final String dir in FushiDicts.snapshot.termDictionaryPaths)
            path.basename(dir),
        };
        final Set<String> localDictionaryNames = <String>{
          for (final Dictionary d
              in profileView?.dictionaries ?? _dictRepo.dictionaries)
            if (!d.isTermHidden && engineNames.contains(d.name)) d.name,
        };
        // 大结果的合并（两份弹窗文档整份编解码）在后台 isolate 里做，见
        // [mergeDictionarySearchResultsAsync]。
        return (await mergeDictionarySearchResultsAsync(
          local: localResult,
          remote: remoteResult,
          dictionaryOrder: filters.termDictionaryOrder,
          localDictionaryNames: localDictionaryNames,
          maximumTerms: effectiveMaxTerms,
          localDictionaryStyles: FushiDicts.dictionaryStyles,
        ))!;
      }
    }

    final _LocalDictionaryLookup localLookup = await local;
    final DictionarySearchResult? localResult = localLookup.result;
    if (localResult != null) return localResult;
    // 引擎未就绪：与旧实现「引擎未初始化直接返回空结果」同口径，不再去问远端。
    if (localLookup.isTerminal) {
      return DictionarySearchResult(searchTerm: searchTerm);
    }
    if (allowRemoteLookup && !tryRemoteFirst) {
      final DictionarySearchResult? remoteResult =
          await _searchRemoteDictionary(
            searchTerm: searchTerm,
            searchWithWildcards: searchWithWildcards,
            maximumTerms: effectiveMaxTerms,
            lookupLanguage: lookupLanguage,
            rubySpans: rubySpans,
            profileView: profileView,
          );
      if (remoteResult != null) {
        return remoteResult;
      }
    }
    return DictionarySearchResult(searchTerm: searchTerm);
  }

  /// [lookup] 的本机部分：结果缓存 → 词典引擎 isolate。
  ///
  /// 原生 lookup、FFI 结构转 Dart、结果文档与两个投影、汉字桶查询整段在常驻后台
  /// isolate 里跑（本机查词管线 [runLocalLookup]，与服务端 host 同一条），UI isolate
  /// 只发请求、收成品。
  ///
  /// 🔴 引擎上限 == 本次真正要消费的词头预算（[effectiveMaxTerms]，BUG-1307）：
  /// `lookup.cpp` 在 `partial_sort` + `resize(max_results)` **之后**才逐条解压
  /// glossary，传大于预算的上限就是在整条链路最贵的一段上白解压。后台原始结果缓存
  /// 的键（[buildFfiLookupCacheKey]）同样带这个上限，load-more 才不会命中短结果集。
  ///
  /// 汉字桶与 term 索引正交（TODO-094 S4）：单个汉字（`isSingleKanji`）时后台顺带
  /// 查汉字桶，结果经 `withKanjiResults(...)` 挂在词条结果上；没有词条命中时返回
  /// 带 `kanjiResults: kanjiResults` 的纯汉字结果，照常缓存。
  ///
  /// [profileView]（反馈 biLEesNqWb）：按某个非激活配置查——词典过滤 / 顺序、简繁回落
  /// 的默认内容语言都取它，缓存键带它的命名空间；null = App 当前生效的设置（键不变）。
  ///
  /// [filtersOverride]：替对端查词时按**请求方**的词典选择改写过的过滤
  /// （[DictionarySelection.forRequester]）。给了就用它查，缓存键另加它的
  /// 指纹命名空间（[requesterFiltersNamespace]），不与本机 / 配置视图的结果串键。
  Future<_LocalDictionaryLookup> _searchLocalDictionary({
    required PreparedLookupText text,
    required int effectiveMaxTerms,
    required bool useCache,
    String? lookupLanguage,
    bool? requestedScriptVariants,
    ProfileSettingsView? profileView,
    DictionarySelection? filtersOverride,
  }) async {
    // maxTerms 与 maxResults 现在恒等（引擎上限已对齐词头预算），键格式保持不变以免
    // 旧键格式守卫漂移。
    final bool simpToTrad = _host.lookupChineseSimpToTradFor(
      lookupLanguage,
      prefs: profileView?.prefs,
      filters: filtersOverride ?? profileView?.lookupFilters,
      requestedScriptVariants: requestedScriptVariants,
    );
    // 扫描窗口只取一次：缓存键与交给引擎的是同一个值（反馈 ezCjUoU2QM）；按本次
    // 查词语言取出厂值（英语 32、其余 16）。
    final int scanLength = _host.lookupScanLengthFor(
      lookupLanguage,
      prefs: profileView?.prefs,
    );
    // 原文振假名改变同长度候选的先后：带 ruby 的查询单独成键（无 ruby 时后缀为空，
    // 键与此前逐字相同）。
    final String cacheKey =
        (profileView?.lookupCacheNamespace ?? '') +
        requesterFiltersNamespace(filtersOverride) +
        buildSearchCacheKey(
          term: text.term,
          maxTerms: effectiveMaxTerms,
          maxResults: effectiveMaxTerms,
          scanLength: scanLength,
          chineseSimpToTrad: simpToTrad,
        ) +
        rubySpansCacheSuffix(text.rubySpans);
    final DictionarySearchResult? cached = _dictRepo.getCachedSearch(cacheKey);
    if (useCache && cached != null) {
      return _LocalDictionaryLookup(cached);
    }

    final DictionarySelection filters =
        filtersOverride ??
        profileView?.lookupFilters ??
        _dictRepo.lookupFilters;
    // 查询在飞期间词典集合可能变了、缓存已清：回来时代次不同就不写缓存。
    final int cacheEpoch = _dictRepo.resultsCacheEpoch;
    final FushiLookupOutcome? outcome = await runLocalLookup(
      text: text,
      maxTerms: effectiveMaxTerms,
      selection: filters,
      chineseSimpToTrad: simpToTrad,
      scanLength: scanLength,
      ffiCacheMaxBytes: _dictRepo.ffiLookupCacheBudgetBytes,
    );
    // 引擎里没有装任何集合（outcome 为 null），或引擎关停时还没开始的请求以
    // superseded 结束：都没有结果，也不得当成「查不到」写缓存。
    if (outcome == null || outcome.superseded) {
      return const _LocalDictionaryLookup.finalEmpty();
    }
    final DictionarySearchResult? result = outcome.result;
    if (result == null) return const _LocalDictionaryLookup.noMatch();
    if (_dictRepo.resultsCacheEpoch == cacheEpoch) {
      _dictRepo.cacheSearchResult(cacheKey, result);
    }
    return _LocalDictionaryLookup(result);
  }

  /// [_searchLocalDictionary] 的 `filtersOverride` 缓存键命名空间；没有覆盖时为空串
  /// （键与此前逐字相同）。
  static String requesterFiltersNamespace(DictionarySelection? filters) =>
      filters == null ? '' : 'xrequester:${filters.fingerprint}|';

  /// 词典服务器可达性的唯一真相源（BUG-4692）：查词客户端按它跳过判死的 host、把
  /// 每次往返的结局写回去；目录服务（[_remoteDictionaryCatalog]）拉清单的结局也写进
  /// 同一份，并挂上后台再探测。弹窗进程没有目录服务，后台再探测由查词客户端承担
  /// （[_probeRemoteDictionaryHost]），两个进程的查词路径都不在已知死掉的 host 上等。
  final RemoteDictionaryReachability _reachability =
      RemoteDictionaryReachability();

  /// 开着查词的 host 全部判为不可达：远端这一路已知是死的。
  bool get _remoteDictionaryLookupKnownDead =>
      _reachability.allSkipped(_dictRepo.remoteLookupHostIds);

  /// 测试可见：查词此刻是否因可达性追踪而整路跳过远端。
  @visibleForTesting
  bool get isRemoteDictionaryInFailureCooldown =>
      _remoteDictionaryLookupKnownDead;

  /// 与服务器词典目录服务共用的可达性追踪（装配方拿它构造目录服务，两边同一份）。
  RemoteDictionaryReachability get remoteDictionaryReachability =>
      _reachability;

  /// 每台 host 本次运行里最近一次互联往返的结局（来源卡片的在线 / 连不上）。与查词
  /// 路径同一份（[_reachability]，BUG-4692）。
  Map<String, RemoteDictionaryHostReachability>
  get remoteDictionaryHostReachability => _reachability.hosts;

  /// 远端查词客户端：跨查词复用同一个实例，host 词典样式按 `stylesRevision` 指纹
  /// 只整表下发一次（BUG-3612，复用 BUG-3425 的门控）。每次查词新建实例的话指纹
  /// 缓存随实例丢掉，等于每次都整表重下。数据库换了（恢复备份）就跟着重建。连接由
  /// 互联通道层的共享明文 client 复用（TODO-744），这里不持有任何 http client。
  FushiRemoteLookupClient? _remoteDictionaryLookupClient;
  FushiDatabase? _remoteDictionaryLookupDatabase;

  FushiRemoteLookupClient get _remoteDictionaryLookup {
    final FushiRemoteLookupClient? cached = _remoteDictionaryLookupClient;
    if (cached != null &&
        identical(_remoteDictionaryLookupDatabase, _database)) {
      return cached;
    }
    _remoteDictionaryLookupDatabase = _database;
    return _remoteDictionaryLookupClient = FushiRemoteLookupClient(
      repo: SyncRepository(_database),
      trackDictionaryStyles: true,
      skipDictionaryHost: _reachability.shouldSkip,
    );
  }

  /// 没有目录服务的进程（`:popup` / 悬浮词典 engine）挂给 [_reachability]
  /// 的后台再探测：查词客户端用短预算拉一次目录清单，结局照常记回追踪器。主进程由
  /// 目录服务的 [RemoteDictionaryCatalogService.probeHost] 承担（探通顺带对账）。
  Future<void> _probeRemoteDictionaryHost(String hostId) =>
      _remoteDictionaryLookup.probeDictionaryHost(hostId);

  /// 没有目录服务的进程（`:popup` / 悬浮词典 engine）初始化时调：后台再探测由查词客户端
  /// 自己做（[_probeRemoteDictionaryHost]），并跟随配对列表，判死的 host 不在查词路径上
  /// 重付连接超时。
  Future<void> attachPopupReachabilityProbe() async {
    _reachability.probe = _probeRemoteDictionaryHost;
    await _reachability.watchPairings(SyncRepository(_database));
  }

  /// 每台 host 最近一次是否套用了本端发去的词典选择（见
  /// [FushiRemoteLookupClient.dictionaryConfigAppliedByHost]），UI 据此提示老 host。
  Map<String, bool> get remoteDictionaryConfigAppliedByHost =>
      _remoteDictionaryLookupClient?.dictionaryConfigAppliedByHost ??
      const <String, bool>{};

  /// 本端生效配置对 [candidate] 这台 host 的词典选择，随远端查词请求的 `dictionaries`
  /// 字段发出；host 只按它排除与排序，不需要知道配置是什么。[profileView] 非 null 时用
  /// 作品 / 扩展所选的配置视图，否则用激活配置。null = 没有可说的（请求体与旧版相同）。
  ///
  /// 普通远端查词、游戏串流与视频遥控查词共用这一份：用户在词典管理里对这台 host 做的
  /// 隐藏与排序在三条路径上一致生效（拍板台 pr3602：尊重接收端的选择）。
  ///
  /// 词典仓库没装载就抛（BUG-5637）：不把「没装载」当成「没有选择」按旧版形状发。
  ///
  /// [hostId] 是那台 host 的 [HostIdentity.key]（查词客户端按候选算好传进来）。
  RemoteLookupDictionaryConfig? remoteLookupDictionaryConfigFor(
    String hostId, {
    ProfileSettingsView? profileView,
  }) {
    if (profileView != null) return profileView.filtersForHost(hostId);
    return _dictRepo.filtersForHost(hostId);
  }

  Future<DictionarySearchResult?> _searchRemoteDictionary({
    required String searchTerm,
    required bool searchWithWildcards,
    required int maximumTerms,
    String? lookupLanguage,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    ProfileSettingsView? profileView,
  }) async {
    if (!_dictRepo.remoteLookupEnabled) return null;
    // 全部查词 host 都已判为不可达时直接短路（BUG-1302 / BUG-4692）：不短路的话设备
    // 离线/换网/休眠时每次查词都要重付一遍「3s × 候选数」的传输层超时。只有部分 host
    // 判死时由客户端逐 host 跳过（[RemoteDictionaryReachability.shouldSkip]）。
    if (_remoteDictionaryLookupKnownDead) return null;
    try {
      // await 必须收进 try：原实现直接 return 未 await 的 Future，catch 只能抓
      // 同步 throw，异步错误全部漏出成 uncaught（音频路径 lookupRemoteAudio 已
      // 修过同一处写法，词典路径此前遗留）。
      // BUG-3612：结果由电脑查出，弹窗却在本机渲染、Glossary 也在本机导出——
      // 客户端开着 `trackDictionaryStyles`，结果随附电脑的词典样式
      // （[DictionarySearchResult.remoteDictionaryStyles]）。
      // 带上本机这次查词的语言：对端按它（而不是对端自己正在读的内容）决定是否开
      // 简体 → 繁體回落。语言未知时不带，对端按旧行为。
      final DictionarySearchResult? result = await _remoteDictionaryLookup
          .searchDictionary(
            term: searchTerm,
            wildcards: searchWithWildcards,
            maximumTerms: maximumTerms,
            language: _host.effectiveLookupLanguage(requested: lookupLanguage),
            // 本机用户的简繁互查开关（不是最终结论）：对端用它代替自己的开关，语言未知时
            // 看对端的词典——瘦客户端本机可能一本中文词典都没有。
            chineseScriptVariants:
                (profileView?.prefs ?? _prefs).lookupChineseScriptVariants,
            // 原文振假名（已对齐到清洗后的 searchTerm）；空时不发字段。
            rubySpans: rubySpans,
            // 本端生效配置（作品 / 扩展所选配置视图，否则激活配置）对每台 host 的词典
            // 选择：host 只按它排除与排序，不需要知道配置是什么。
            dictionaryConfigFor: (String hostKey) =>
                remoteLookupDictionaryConfigFor(
                  hostKey,
                  profileView: profileView,
                ),
          );
      // 每台 host 的可达 / 不可达已由传输层经全局上报点逐候选记进 [_reachability]。
      return result;
    } on RemoteLookupUnreachableError catch (e, stack) {
      // 首次发现全部不可达（之后的查词直接跳过，见上）。
      ErrorLogService.instance.log('remoteDictionaryLookup', e, stack);
      return null;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('remoteDictionaryLookup', e, stack);
      return null;
    }
  }

  /// 进程收尾：停弹窗进程挂的后台再探测（[attachPopupReachabilityProbe]）。
  void dispose() => _reachability.dispose();
}

/// 词典搜索结果缓存键的单一真相，逐字不变（变=缓存击穿/旧条目命中不了）。格式：
/// `<term.length>:<term>/<maxTerms>/<maxResults>`。此前是 [DictionaryLookupService.lookup]
/// 内联插值，无法独立断言「键格式不漂移」。本机查词与远端请求方的弹窗缓存共用这一份。
///
/// [scanLength]：本次查词交给引擎的扫描窗口（[DictionaryServicesHost.lookupScanLengthFor]，反馈
/// ezCjUoU2QM）。同一个查询串在不同窗口下最长匹配不同，键必须带它；窗口 16 时后缀为空，
/// 键与此前逐字相同（[scanLengthCacheSuffix]）。
String buildSearchCacheKey({
  required String term,
  required int maxTerms,
  required int maxResults,
  required int scanLength,
  bool chineseSimpToTrad = false,
}) {
  return '${term.length}:$term/$maxTerms/$maxResults'
      '${scanLengthCacheSuffix(scanLength)}'
      '${chineseSimpToTrad ? '/zh' : ''}';
}
