part of 'fushidicts.dart';

// ── 词典引擎 isolate ─────────────────────────────────────────────────
//
// 原生句柄的唯一所有者。宿主（UI isolate / 服务端的 HTTP isolate）经 [FushiDicts]
// 发命令过来，这里**严格按到达顺序**执行：
//
//   schedule(spec) ─▶ 只登记待装集合（不装）
//   任何要用引擎内容的命令 ─▶ 先把待装的装完（[_EngineOwner._settle]），再执行
//   hold / release / dispose ─▶ 销毁句柄；hold 期间不装载
//
// 状态（已装 / 待装的 spec、hold 计数、借用账本、原始结果缓存）只在这个 isolate 里；
// 宿主拿到的是每次引擎变化后推过去的 [EngineSnapshot]。
//
// 跨 isolate 的消息由**发送方**拷贝，所以成品拷贝成本落在这里，宿主收到就是现成
// 对象；媒体 / 语料字节走 [TransferableTypedData]。

/// 引擎推给宿主的快照：这一刻引擎里装着什么。
class EngineSnapshot {
  const EngineSnapshot({
    required this.serial,
    required this.termDictionaryPaths,
    required this.styles,
    required this.dictionaryCount,
  });

  /// 没有装任何集合（从未装载 / 已销毁 / 映射已释放）。
  static const EngineSnapshot empty = EngineSnapshot(
    serial: 0,
    termDictionaryPaths: <String>[],
    styles: <String, String>{},
    dictionaryCount: 0,
  );

  /// 引擎实例代次（[FushiDictsEngine.serial]）；0 = 没有引擎。集合的任何变化都换
  /// 新代次——宿主按它让自己的派生缓存（分词结果）失效。
  final int serial;

  /// 按装载顺序装进来的释义词典目录。
  final List<String> termDictionaryPaths;

  /// 词典名 → 词典自带样式。
  final Map<String, String> styles;

  /// 四桶合计装了几本。
  final int dictionaryCount;

  /// 引擎里有没有装好的集合。
  bool get isLoaded => serial != 0;
}

/// 一本词典的目录维护 / 探测（[_CmdMaintain]）。都在引擎 isolate 起的维护 isolate 里
/// 跑、登记在借用账本里（期间映射 / 打开着词典文件，释放映射要等它）：
///
/// * [redirectFlag] / [upgrade] / [tidy] / [headwordIndex] / [inlinedStylesheets]：改写 /
///   补写词典目录（返回原生返回码）；
/// * [probeContent]：原生内容探测（`fushidicts_probe_dict_content`，返回位掩码）；
/// * [metaType]：读记录文件头的 meta mode 串（返回 `(type: DictionaryType?)`）。
enum _Maintenance {
  redirectFlag,
  upgrade,
  tidy,
  headwordIndex,
  inlinedStylesheets,
  probeContent,
  metaType,
}

/// 宿主发往引擎 isolate 的命令。
sealed class _Cmd {
  const _Cmd();
}

/// **要用引擎内容**的命令（查词、分词、匹配长度、词频、媒体、借句柄的作业、显式
/// 「跟上」）。「引擎跟上最新排期」对它们是类型保证，不靠各调用点自觉：
///
/// * 宿主侧只能经 [_EngineClient.content] 发——它先等宿主的 spec 派生落定；
/// * 引擎侧 [_EngineOwner._run] 见到这一类先把待装的集合装完，再执行。
///
/// 新增读引擎内容的命令就继承它，两头的闸自动生效。
sealed class _ContentCmd extends _Cmd {
  const _ContentCmd();
}

/// 不读引擎内容的命令（配置、排期、释放 / 销毁、维护扫描……），经
/// [_EngineClient.request] 发，不等派生、不触发装载。
sealed class _ControlCmd extends _Cmd {
  const _ControlCmd();
}

class _CmdConfigure extends _ControlCmd {
  const _CmdConfigure({
    required this.libraryPath,
    required this.unionFilterCacheDirectory,
    required this.transforms,
  });
  final String? libraryPath;
  final String? unionFilterCacheDirectory;
  final List<String> transforms;
}

/// 显式的「原生库就绪」命令：在引擎 isolate 里加载原生库并绑定全部符号，失败随回信
/// 回到宿主。不建句柄、不碰任何词典目录。
class _CmdNativeReady extends _ControlCmd {
  const _CmdNativeReady();
}

class _CmdCatalog extends _ControlCmd {
  const _CmdCatalog(this.localeTag, this.translations);
  final String? localeTag;
  final Map<String, String> translations;
}

class _CmdSchedule extends _ControlCmd {
  const _CmdSchedule(this.spec);
  final EngineLoadSpec spec;
}

class _CmdSettle extends _ContentCmd {
  const _CmdSettle();
}

class _CmdLookup extends _ContentCmd {
  const _CmdLookup(this.request);
  final FushiLookupRequest request;
}

class _CmdTokenize extends _ContentCmd {
  const _CmdTokenize(this.texts, this.withReadings, this.scanLength);
  final List<String> texts;
  final bool withReadings;
  final int scanLength;
}

class _CmdMatchLengths extends _ContentCmd {
  const _CmdMatchLengths(this.texts, this.scanLength);
  final List<String> texts;
  final int scanLength;
}

class _CmdFrequencies extends _ContentCmd {
  const _CmdFrequencies(this.expressions);
  final List<String> expressions;
}

class _CmdMedia extends _ContentCmd {
  const _CmdMedia(this.requests);
  final List<({String dictionary, String path})> requests;
}

class _CmdBorrowedJob extends _ContentCmd {
  const _CmdBorrowedJob(this.job, this.scanLength, this.terms);
  final Object? Function(FushiCorpusTermsFn terms) job;
  final int scanLength;
  final _BorrowedTerms terms;
}

// ── 词典翻阅（读引擎内容，spec docs/specs/2026-12-10-mdx-browse-mode.md §5.2）──
//
// 都是内容命令：先装完待装集合再执行（新导入的词典立刻可翻）。原生调用在
// headword_engine.dart；引擎里没有集合时给空结果。

class _CmdHeadwordSearch extends _ContentCmd {
  const _CmdHeadwordSearch({
    required this.query,
    required this.scope,
    required this.match,
    required this.dictionaries,
    required this.hidden,
    required this.rowsPerDictionary,
    required this.channel,
    required this.ticket,
  });
  final String query;
  final int scope;
  final int match;
  final List<String> dictionaries;

  /// 与 [dictionaries] 等长（或为空 = 都不隐藏）。
  final List<List<String>> hidden;
  final int rowsPerDictionary;

  /// 取消通道（< 0 不可取消）与宿主在发出前领到的票据。
  final int channel;
  final int ticket;
}

class _CmdHeadwordWindow extends _ContentCmd {
  const _CmdHeadwordWindow(
    this.dictionary,
    this.rank,
    this.before,
    this.after,
    this.hidden,
  );
  final String dictionary;
  final int rank;
  final int before;
  final int after;
  final List<String> hidden;
}

class _CmdHeadwordLocate extends _ContentCmd {
  const _CmdHeadwordLocate(
    this.dictionary,
    this.key,
    this.reading,
    this.hidden,
  );
  final String? reading;
  final String dictionary;
  final String key;
  final List<String> hidden;
}

class _CmdHeadwordSections extends _ContentCmd {
  const _CmdHeadwordSections(this.dictionary, this.hidden);
  final String dictionary;
  final List<String> hidden;
}

class _CmdHeadwordSpecialKeys extends _ContentCmd {
  const _CmdHeadwordSpecialKeys(this.dictionary, this.hidden);
  final String dictionary;
  final List<String> hidden;
}

class _CmdHeadwordRecords extends _ContentCmd {
  const _CmdHeadwordRecords(this.dictionary, this.key, this.reading);
  final String? reading;
  final String dictionary;
  final String key;
}

class _CmdHeadwordDescription extends _ContentCmd {
  const _CmdHeadwordDescription(this.dictionary);
  final String dictionary;
}

class _CmdHeadwordTraits extends _ContentCmd {
  const _CmdHeadwordTraits(this.dictionaries);
  final List<String> dictionaries;
}

class _CmdHeadwordStates extends _ContentCmd {
  const _CmdHeadwordStates(this.dictionaries);
  final List<String> dictionaries;
}

class _CmdMaintain extends _ControlCmd {
  const _CmdMaintain(this.kind, this.dir);
  final _Maintenance kind;
  final String dir;
}

class _CmdHold extends _ControlCmd {
  const _CmdHold();
}

class _CmdUnhold extends _ControlCmd {
  const _CmdUnhold();
}

class _CmdRelease extends _ControlCmd {
  const _CmdRelease();
}

class _CmdDispose extends _ControlCmd {
  const _CmdDispose();
}

class _CmdAwaitBorrows extends _ControlCmd {
  const _CmdAwaitBorrows();
}

class _CmdClearCache extends _ControlCmd {
  const _CmdClearCache();
}

class _CmdStop extends _ControlCmd {
  const _CmdStop();
}

/// 只给测试用（[FushiDicts.debugDieOnNextDispose]）：下一条 [_CmdDispose] 到达时引擎 isolate
/// 不回信、直接退出，确定地造出「dispose 已发出、等回信时引擎才死」。
class _CmdDebugDieOnNextDispose extends _ControlCmd {
  const _CmdDebugDieOnNextDispose();
}

/// 发给引擎 isolate 的一条命令：[_Envelope.request] 要回信（带 [PendingIsolateReplies.open]
/// 发的编号），[_Envelope.post] 不要回信（配置、译文表、spec 重放这类单向通知）。
class _Envelope {
  const _Envelope.request(IsolateRequestId this.id, this.command);
  const _Envelope.post(this.command) : id = null;

  /// 回信编号；null = 不要回信。
  final IsolateRequestId? id;
  final _Cmd command;
}

/// 引擎变化后推给宿主的快照事件。
class _SnapshotEvent {
  const _SnapshotEvent(this.snapshot);
  final EngineSnapshot snapshot;
}

/// 引擎 isolate **没了**（意外退出 / 起不来）时，在等的命令以它结束。
///
/// 命令自己的失败不用它：回信走共享信封（`package:fushi_isolate_reply`），宿主以引擎里抛出的
/// **原错误对象**结束等待——原生库加载失败到了调用方仍是唯一加载器抛的
/// [NativeLibraryUnavailableError]（`DynamicLibrary.open` 的 `ArgumentError` 只是它记下的某个候选的
/// 失败原因），读盘失败仍是 `FileSystemException`。这里只剩送不过去的场合。
///
/// 是 [Error] 不是 [Exception]：引擎 isolate 死亡不是「这一项业务失败」，调用方的业务兜底
/// （`on Exception` / 具体业务类型）不该接住它当降级；下一条命令会重新拉起引擎。
final class FushiBackgroundLookupException extends Error {
  FushiBackgroundLookupException(this.message, [this.remoteStack]);
  final String message;
  final String? remoteStack;

  @override
  String toString() => 'FushiBackgroundLookupException: $message';
}

// ── 引擎 isolate 内部 ────────────────────────────────────────────────

/// 引擎 isolate 入口。
void _dictEngineMain(SendPort host) {
  final RawReceivePort inbox = RawReceivePort();
  final _EngineOwner owner = _EngineOwner(host, inbox.close);
  inbox.handler = (Object? message) {
    if (message is _Envelope) owner.enqueue(message);
  };
  host.send(inbox.sendPort);
}

/// 引擎的全部状态与命令执行。只活在引擎 isolate 里。
class _EngineOwner {
  _EngineOwner(this._host, this._closeInbox);

  final SendPort _host;
  final void Function() _closeInbox;

  FushiDictsEngine? _engine;

  /// 已装实例据以建成的那份 spec（没有引擎时为 null）。
  EngineLoadSpec? _applied;

  /// 已登记但还没装的集合（null = 引擎与最后一次登记一致）。
  EngineLoadSpec? _pending;

  /// 进行中的「映射保持释放」作用域数（可嵌套）。大于 0 时不装载。
  int _holds = 0;

  /// 见 [_CmdDebugDieOnNextDispose]。
  bool _debugDieOnNextDispose = false;

  String? _libraryPath;
  String? _unionFilterCacheDirectory;
  List<String> _transforms = const <String>[];

  /// 借给后台作业的句柄引用与维护扫描（都映射着词典文件）。
  final BackgroundBorrowLedger _borrows = BackgroundBorrowLedger();
  final FushiLookupFfiCache _cache = FushiLookupFfiCache();

  final Queue<_Envelope> _queue = Queue<_Envelope>();
  bool _pumping = false;

  void enqueue(_Envelope envelope) {
    _queue.add(envelope);
    if (!_pumping) unawaited(_pump());
  }

  /// 串行执行：上一条跑完（含它等待的借用归还）才取下一条。不占队列的只有借出去
  /// 的后台作业与维护扫描本身——它们在各自的 isolate 里跑，回信另发。
  ///
  /// **查词优先道**：用户点一个词等的是首个结果，不能排在一整页分词后面（实测 4.8 万
  /// 字的整页分词期间首个查词结果要等约 140 ms）。两处让查词先跑：
  ///
  /// * 取下一条时先取 [_nextLookup]（队列里排在任何控制命令之前的查词）；
  /// * 批量内容命令（分词 / 匹配长度 / 词频 / 媒体）按 [_kBatchSlice] 切片执行
  ///   （[_sliced]），片与片之间让出事件循环、把这期间到达的查词跑掉再继续。
  ///
  /// 查词只越过内容命令，不越过控制命令（排期 / hold / 释放 / 销毁……）：越过它们会
  /// 查到旧集合或已释放的句柄。内容命令之间的先后不改变结果（都读同一个已装引擎；
  /// 跑查词时 `_pending` 一定为空——让它非空的排期是控制命令，不会在批量命令中途执行）。
  Future<void> _pump() async {
    _pumping = true;
    try {
      while (_queue.isNotEmpty) {
        await _execute(_nextLookup() ?? _queue.removeFirst());
      }
    } finally {
      _pumping = false;
    }
  }

  /// 队列里第一条查词，前提是它前面没有控制命令；有就取出返回，否则 null。
  _Envelope? _nextLookup() {
    for (final _Envelope envelope in _queue) {
      if (envelope.command is _ControlCmd) return null;
      if (envelope.command is _CmdLookup) {
        _queue.remove(envelope);
        return envelope;
      }
    }
    return null;
  }

  /// 执行一条命令并回信。
  Future<void> _execute(_Envelope envelope) async {
    try {
      final Object? out = await _run(envelope.command);
      if (out is _Deferred) {
        unawaited(_replyLater(envelope.id, out.result));
      } else {
        _reply(envelope.id, out);
      }
    } catch (error, stack) {
      // 命令的失败（含原生库加载失败）把原错误对象与堆栈发回宿主：在等这条命令的
      // Future 以同一个错误对象结束（对象发不过去时是保留类型名与文本的 RemoteError）。
      _fail(envelope.id, error, stack);
    }
  }

  /// 批量内容命令每跑满这么久就让一次查词。
  static const Duration _kBatchSlice = Duration(milliseconds: 4);

  /// 对 [items] 逐个求 [each]，每满 [_kBatchSlice] 让出事件循环（让这期间发来的命令
  /// 进队），再把排在控制命令之前的查词跑掉。单个元素不切（一段文本的分词是一次原生
  /// 调用），所以让出的粒度是「一个元素」与「4 ms」中较粗的那个。
  Future<List<T>> _sliced<I, T>(List<I> items, T Function(I item) each) async {
    final List<T> out = <T>[];
    final Stopwatch slice = Stopwatch()..start();
    for (final I item in items) {
      out.add(each(item));
      if (slice.elapsed >= _kBatchSlice) {
        await Future<void>.delayed(Duration.zero);
        for (_Envelope? e = _nextLookup(); e != null; e = _nextLookup()) {
          await _execute(e);
        }
        slice.reset();
      }
    }
    return out;
  }

  Future<void> _replyLater(IsolateRequestId? id, Future<Object?> result) async {
    try {
      _reply(id, await result);
    } catch (error, stack) {
      _fail(id, error, stack);
    }
  }

  /// 把命令的失败送回宿主：要回信的命令以原错误对象结束在等的那条请求；单向通知
  /// （[_Envelope.post]，[id] 为 null）没有请求在等，失败作为不属于任何请求的
  /// [IsolateFailure] 送回，宿主按未处理错误报出去——不吞，也不当成引擎死亡。
  void _fail(IsolateRequestId? id, Object error, StackTrace stack) {
    if (id == null) {
      IsolateFailure.send(_host, error, stack);
    } else {
      IsolateReply.sendError(_host, id, error, stack);
    }
  }

  /// 结果发不过去（引用了不可发送的对象）时由 [IsolateReply.sendValue] 自己以 `RemoteError`
  /// 结束这次请求，不会抛进调用方的 `catch`。
  void _reply(IsolateRequestId? id, Object? value) {
    if (id == null) return;
    IsolateReply.sendValue(_host, id, value);
  }

  void _publishSnapshot() => _host.send(_SnapshotEvent(_snapshot()));

  EngineSnapshot _snapshot() {
    final FushiDictsEngine? engine = _engine;
    if (engine == null) return EngineSnapshot.empty;
    return EngineSnapshot(
      serial: engine.serial,
      termDictionaryPaths: engine.termDictionaryPaths,
      styles: <String, String>{
        for (final FushiDictStyle s in engine.getStyles()) s.dictName: s.styles,
      },
      dictionaryCount: _applied?.dictionaryCount ?? 0,
    );
  }

  /// 把待装的集合装进引擎（hold 期间不装）。新句柄装完才替换旧的；装载抛异常时
  /// 待装的已经清掉（同一份坏数据不该把之后每条命令都变成一次全量装载尝试），旧
  /// 引擎原样保留，异常交给触发这次装载的那条命令。
  void _settle() {
    final EngineLoadSpec? spec = _pending;
    if (spec == null || _holds > 0) return;
    _pending = null;
    final FushiDictsEngine next = FushiDictsEngine.load(
      spec,
      transforms: _transforms,
      unionFilterCacheDirectory: _unionFilterCacheDirectory,
    );
    _engine?.dispose();
    _engine = next;
    _applied = spec;
    _publishSnapshot();
  }

  /// 销毁句柄并丢掉待装的：之后引擎不对应任何一份 spec，下一次 schedule 必登记。
  void _drop() {
    _pending = null;
    _applied = null;
    final FushiDictsEngine? engine = _engine;
    if (engine == null) return;
    engine.dispose();
    _engine = null;
    _publishSnapshot();
  }

  FutureOr<Object?> _run(_Cmd command) {
    // 内容命令的唯一装载点：先让引擎跟上最新排期（hold 期间不装）。
    if (command is _ContentCmd) _settle();
    switch (command) {
      case _CmdConfigure():
        _libraryPath = command.libraryPath;
        FushidictsFfiBindings.libraryPathOverride = command.libraryPath;
        _unionFilterCacheDirectory = command.unionFilterCacheDirectory;
        _transforms = command.transforms;
        return null;
      case _CmdNativeReady():
        FushiDictsEngine._bindings ??= FushidictsFfiBindings();
        return null;
      case _CmdCatalog(:final String? localeTag, :final translations):
        // 弹窗 JSON 的变形标签在这里按界面语言翻译（BUG-2038 只在显示路径翻）。
        if (localeTag == null) {
          TransformDescriptionCatalog.clear();
        } else {
          TransformDescriptionCatalog.apply(
            localeTag: localeTag,
            translations: translations,
          );
        }
        return null;
      case _CmdSchedule(:final EngineLoadSpec spec):
        final EngineLoadSpec? current =
            _pending ?? (_engine == null ? null : _applied);
        if (current == spec) return false;
        _pending = spec;
        return true;
      case _CmdSettle():
        return _snapshot();
      case _CmdLookup(:final FushiLookupRequest request):
        final FushiDictsEngine? engine = _engine;
        if (engine == null) return null;
        _cache.bindEngine(engine.serial);
        return _computeLookupOutcome(
          bindings: FushiDictsEngine._bindings!,
          handle: engine._handle!,
          request: request,
          cache: _cache,
        );
      case _CmdTokenize():
        final FushiDictsEngine? engine = _engine;
        if (engine == null) return null;
        return _sliced<String, FushiTokenizedText>(
          command.texts,
          (String text) => engine.tokenize(
            text,
            scanLength: command.scanLength,
            withReadings: command.withReadings,
          ),
        );
      case _CmdMatchLengths():
        final FushiDictsEngine? engine = _engine;
        if (engine == null) return Int32List(command.texts.length);
        return _sliced<String, int>(
          command.texts,
          (String text) =>
              engine.matchedLength(text, scanLength: command.scanLength),
        ).then(Int32List.fromList);
      case _CmdFrequencies(:final List<String> expressions):
        final FushiDictsEngine? engine = _engine;
        if (engine == null) {
          return <List<FushiTermResult>>[
            for (final String _ in expressions) const <FushiTermResult>[],
          ];
        }
        return _sliced<String, List<FushiTermResult>>(
          expressions,
          engine.queryFrequencies,
        );
      case _CmdMedia(:final requests):
        final FushiDictsEngine? engine = _engine;
        if (engine == null) {
          return <TransferableTypedData?>[for (final _ in requests) null];
        }
        return _sliced<
          ({String dictionary, String path}),
          TransferableTypedData?
        >(
          requests,
          (({String dictionary, String path}) r) =>
              _transferable(engine.getMediaFile(r.dictionary, r.path)),
        );
      case _CmdBorrowedJob():
        return _lend(command);
      case _CmdHeadwordSearch():
        return _engine?.headwordSearch(command) ?? HeadwordSearchResult.empty;
      case _CmdHeadwordWindow():
        return _engine?.headwordWindow(command) ?? const <HeadwordRow>[];
      case _CmdHeadwordLocate():
        return _engine?.headwordLocate(command);
      case _CmdHeadwordSections():
        return _engine?.headwordSections(command) ?? const <HeadwordSection>[];
      case _CmdHeadwordSpecialKeys():
        return _engine?.headwordSpecialKeys(command) ??
            const <SpecialKeyGroup>[];
      case _CmdHeadwordRecords():
        return _engine?.headwordRecords(command) ?? const <String>[];
      case _CmdHeadwordDescription():
        return _engine?.headwordDescription(command);
      case _CmdHeadwordTraits():
        return _engine?.headwordTraits(command) ??
            const <String, HeadwordTraits>{};
      case _CmdHeadwordStates(:final List<String> dictionaries):
        return _engine?.headwordStates(command) ??
            <String, HeadwordIndexState>{
              for (final String d in dictionaries)
                d: HeadwordIndexState.unsupported,
            };
      case _CmdMaintain():
        // 作用域检查与登记账本之间没有 await：hold 到达时一定等得到这次扫描。
        if (_holds > 0) return null;
        final String? libraryPath = _libraryPath;
        final String dir = command.dir;
        final _Maintenance kind = command.kind;
        return _Deferred(
          _borrows.track<Object?>(
            runIsolateWithRoots<Object?>(
              _maintainEntry(libraryPath, kind, dir),
              debugName: switch (kind) {
                _Maintenance.redirectFlag => kRedirectFlagIsolateName,
                _Maintenance.headwordIndex => kHeadwordIndexIsolateName,
                _Maintenance.inlinedStylesheets =>
                  kInlinedStylesheetsIsolateName,
                _Maintenance.upgrade ||
                _Maintenance.tidy => kDictUpgradeIsolateName,
                _Maintenance.probeContent ||
                _Maintenance.metaType => kDictProbeIsolateName,
              },
            ),
          ),
        );
      case _CmdHold():
        _holds++;
        _drop();
        return _borrows.settled();
      case _CmdUnhold():
        if (_holds > 0) _holds--;
        return null;
      case _CmdRelease():
        _drop();
        return _borrows.settled();
      case _CmdDispose():
        if (_debugDieOnNextDispose) Isolate.exit();
        _drop();
        _cache.clear();
        return _borrows.settled();
      case _CmdAwaitBorrows():
        return _borrows.settled();
      case _CmdClearCache():
        _cache.clear();
        return null;
      case _CmdStop():
        _drop();
        _closeInbox();
        return _borrows.settled();
      case _CmdDebugDieOnNextDispose():
        _debugDieOnNextDispose = true;
        return null;
    }
  }

  static TransferableTypedData? _transferable(Uint8List? bytes) =>
      bytes == null ? null : TransferableTypedData.fromList(<Uint8List>[bytes]);

  /// 借一个句柄引用给后台作业 isolate。retain / release 都在本 isolate 上做，作业
  /// 是否真的跑完这里看得见；期间重载照常 dispose 旧实例，句柄等引用归还才销毁。
  Object? _lend(_CmdBorrowedJob command) {
    final int? address = _engine?.retainForJob();
    if (address == null) return null;
    final String? libraryPath = _libraryPath;
    final int scanLength = command.scanLength;
    final Object? Function(FushiCorpusTermsFn terms) job = command.job;
    final Completer<void> returned = Completer<void>();
    _borrows.track<void>(returned.future);
    final Future<Object?> running =
        runIsolateWithRoots<Object?>(
          _borrowedJobEntry(
            address,
            libraryPath,
            scanLength,
            command.terms,
            job,
          ),
          debugName: kCorpusIngestIsolateName,
        ).whenComplete(() {
          try {
            FushiDictsEngine.releaseJob(address);
          } finally {
            returned.complete();
          }
        });
    return _Deferred(running);
  }
}

/// 一条命令的结果要等别的 isolate：回信另发，队列不等它。
class _Deferred {
  const _Deferred(this.result);
  final Future<Object?> result;
}

/// 作业 isolate 的入口闭包。单独一个顶层函数来造：闭包只捕获这几个可发送的值——
/// 写在 [_EngineOwner._lend] 里的话会连同那里的 `Completer` 一起进上下文，
/// `Isolate.run` 发不过去。
Object? Function() _borrowedJobEntry(
  int address,
  String? libraryPath,
  int scanLength,
  _BorrowedTerms terms,
  Object? Function(FushiCorpusTermsFn terms) job,
) => () {
  FushidictsFfiBindings.libraryPathOverride = libraryPath;
  return job(switch (terms) {
    _BorrowedTerms.corpusTerms =>
      (List<String> sentences) =>
          FushiDictsEngine.corpusTermsAt(address, scanLength, sentences),
    _BorrowedTerms.lemmaCandidates =>
      (List<String> sentences) =>
          FushiDictsEngine.lemmaCandidatesAt(address, scanLength, sentences),
  });
};

/// 维护 / 探测的目标不在（目录已不存在、没有记录文件、记录文件不足一个头；
/// [_maintainIn] 的返回值，不是原生返回码）：这一本这次没被处理。
const String _kMaintainDirMissing = 'missing';

Object Function() _maintainEntry(
  String? libraryPath,
  _Maintenance kind,
  String dir,
) =>
    () => _maintainIn(libraryPath, kind, dir);

/// 跑一本词典的维护 / 探测（见 [_Maintenance]）；目录已不存在时返回
/// [_kMaintainDirMissing]（存在性在这里查，宿主 isolate 不为它读盘，命令也因此在
/// 调用的那一刻就发出——紧随其后的「释放映射」一定排在它后面、等得到它）。
///
/// 随包原生库缺某个按需解析的导出时抛 [NativeLibraryUnavailableError]（随回信回到宿主）：随包的库
/// 与 Dart 绑定版本不符是部署坏了（原生库是硬依赖），不是「这本词典不支持」。
Object _maintainIn(String? libraryPath, _Maintenance kind, String dir) {
  if (!Directory(dir).existsSync()) return _kMaintainDirMissing;
  if (kind == _Maintenance.metaType) return _metaTypeIn(dir);
  FushidictsFfiBindings.libraryPathOverride = libraryPath;
  final Pointer<Utf8> p = dir.toNativeUtf8(allocator: calloc);
  try {
    return switch (kind) {
      _Maintenance.redirectFlag => _required(
        lookupEnsureRedirectFlag(),
        'fushidicts_ensure_redirect_flag',
      )(p),
      // allow_meta_rewrite = 1：纯 freq / pitch / ipa 词典顺带预解析记录。
      _Maintenance.upgrade => _required(
        lookupUpgradeDictionary(),
        'fushidicts_upgrade_dictionary',
      )(p, 1),
      _Maintenance.tidy => _required(
        lookupTidyDictionary(),
        'fushidicts_tidy_dictionary',
      )(p),
      _Maintenance.headwordIndex => _required(
        lookupEnsureHeadwordIndex(),
        'fushidicts_ensure_headword_index',
      )(p),
      _Maintenance.inlinedStylesheets => _required(
        lookupEnsureInlinedStylesheets(),
        'fushidicts_ensure_inlined_stylesheets',
      )(p),
      _Maintenance.probeContent =>
        (FushiDictsEngine._bindings ??= FushidictsFfiBindings())
            .probeDictContent(p),
      _Maintenance.metaType => throw StateError('handled above'),
    };
  } finally {
    calloc.free(p);
  }
}

T _required<T extends Object>(T? symbol, String name) =>
    symbol ??
    (throw NativeLibraryUnavailableError(
      kFushiDictsSpec.name,
      '$name is not available in this build',
    ));

/// [_Maintenance.metaType]：记录文件头的 meta mode 串解出的类型
/// （[decodeDictTypeFromBlobHeader]）。没有记录文件、文件不足一个头时返回
/// [_kMaintainDirMissing]（这次没探成，不落「探过」标记）。读不了照常抛。
Object _metaTypeIn(String dir) {
  File? file;
  for (final String name in kDictRecordFileNames) {
    final File candidate = File('$dir${Platform.pathSeparator}$name');
    if (candidate.existsSync()) {
      file = candidate;
      break;
    }
  }
  if (file == null) return _kMaintainDirMissing;
  final RandomAccessFile raf = file.openSync();
  try {
    final int length = raf.lengthSync();
    if (length < 4) return _kMaintainDirMissing;
    // 读一个覆盖到 mode 串末尾的连续前缀：先读 4 字节头拿 exprLen，再从头读到 mode
    // 末尾的上界（modeLen 单字节、上界 255），截断到文件长度。
    final Uint8List header = raf.readSync(4);
    final int exprLen = header[1] | (header[2] << 8);
    final int prefixLen = 3 + exprLen + 1 + 255;
    raf.setPositionSync(0);
    final Uint8List head = raf.readSync(
      prefixLen < length ? prefixLen : length,
    );
    return (type: decodeDictTypeFromBlobHeader(head));
  } finally {
    raf.closeSync();
  }
}

// ── 宿主一侧：引擎 isolate 的客户端 ───────────────────────────────────

/// 引擎 isolate 的宿主侧客户端（每个宿主 isolate 一个，惰性启动）。
///
/// 生命周期：
/// * 第一条命令时起 isolate（[spawnOwnedIsolate]），之后常驻；启动后先送配置（库路径、过滤器缓存
///   目录、变形表、变形标签译文）与要补发的 spec。
/// * 回信端口只在有命令在等时 `keepIsolateAlive`，空闲时不拖住宿主 isolate 退出。
/// * [shutdown]：未开始的查词作废，停掉 isolate（引擎随之销毁）。
/// * 引擎 isolate 意外退出：在等的命令以错误结束，下一条命令重新拉起并补发 spec。
/// * 宿主 isolate 退出（没调 [shutdown]）：引擎 isolate 跟着退出（[spawnOwnedIsolate]）。宿主不一定与进程
///   同寿：`dart test` 每个测试文件一个 isolate、跑完 kill，不绑的话引擎 isolate 连同整个 isolate 组留在进程里。
/// * 热重启 / 进程退出：VM 连同引擎 isolate 一起收掉。
class _EngineClient {
  _EngineClient() {
    _scheduler = LookupJobScheduler<FushiLookupRequest, FushiLookupOutcome?>(
      run: (FushiLookupRequest job) async {
        if (_closed) return const FushiLookupOutcome.dropped();
        return content<FushiLookupOutcome?>(_CmdLookup(job));
      },
      onDropped: (FushiLookupRequest _) => const FushiLookupOutcome.dropped(),
      laneOf: (FushiLookupRequest request) => request.supersedeLane,
    );
  }

  static _EngineClient? _current;

  static _EngineClient get instance => _current ??= _EngineClient();

  /// 见 [FushiDicts.debugKillEngineIsolate]。
  static void debugKill() =>
      _current?._isolate?.kill(priority: Isolate.immediate);

  /// 见 [FushiDicts.debugDieOnNextDispose]。
  static Future<void> debugDieOnNextDispose() =>
      instance.request<void>(const _CmdDebugDieOnNextDispose());

  static EngineSnapshot lastSnapshot = EngineSnapshot.empty;
  static final StreamController<EngineSnapshot> _snapshots =
      StreamController<EngineSnapshot>.broadcast();
  static Stream<EngineSnapshot> get snapshots => _snapshots.stream;

  /// 查词的排队规则留在宿主一侧（最新的先跑、同 lane 只留最新）：命令一旦进了引擎
  /// 的队列就改不了主意。
  late final LookupJobScheduler<FushiLookupRequest, FushiLookupOutcome?>
  _scheduler;

  RawReceivePort? _port;
  SendPort? _worker;
  Isolate? _isolate;
  Completer<SendPort>? _starting;
  int _sentCatalogRevision = -1;
  bool _closed = false;

  /// 上一个引擎 isolate 是意外退出的：下一次启动要补发最后一份 spec。
  bool _replayOnStart = false;
  final PendingIsolateReplies<Object?> _waiting =
      PendingIsolateReplies<Object?>();

  Future<FushiLookupOutcome?> submitLookup(FushiLookupRequest request) =>
      _scheduler.submit(request);

  /// 配置变了：引擎 isolate 在跑就补送一份（没在跑的启动时自然会送）。
  static void configChanged() {
    final _EngineClient? client = _current;
    final SendPort? worker = client?._worker;
    if (client == null || worker == null) return;
    worker.send(_Envelope.post(client._config()));
  }

  static void postIfRunning(_Cmd command) =>
      _current?._worker?.send(_Envelope.post(command));

  _CmdConfigure _config() => _CmdConfigure(
    libraryPath: FushidictsFfiBindings.libraryPathOverride,
    unionFilterCacheDirectory: FushiDicts._unionFilterCacheDirectory,
    transforms: FushiDicts._cachedTransformJsons ?? const <String>[],
  );

  /// 发一条不读引擎内容的命令。
  Future<T> request<T>(_ControlCmd command) => _send<T>(command);

  /// 发一条要用引擎内容的命令：先等宿主的 spec 派生落定（写入之后发起的命令必须
  /// 用新集合），再发给引擎（引擎收到后先把待装的装完）。
  ///
  /// 没有派生在跑时**同步发出**：同一段同步代码里先后发的命令（内容的、控制的）按
  /// 调用顺序到达引擎——「先查词、紧接着释放映射」的那次查词不会被排到释放之后。
  Future<T> content<T>(_ContentCmd command) {
    if (FushiDicts._specDerivation == null) return _send<T>(command);
    return FushiDicts._derivationSettled().then((void _) => _send<T>(command));
  }

  Future<T> _send<T>(_Cmd command) async {
    final SendPort worker = _worker ?? await _start();
    final int revision = TransformDescriptionCatalog.revision;
    if (revision != _sentCatalogRevision) {
      // 同一端口的消息按序到达：译文表先于下面的命令。
      worker.send(
        _Envelope.post(
          _CmdCatalog(
            TransformDescriptionCatalog.localeTag,
            TransformDescriptionCatalog.translations,
          ),
        ),
      );
      _sentCatalogRevision = revision;
    }
    final ({IsolateRequestId id, Future<Object?> result}) reply = _waiting
        .open();
    _port?.keepIsolateAlive = true;
    worker.send(_Envelope.request(reply.id, command));
    return (await reply.result) as T;
  }

  Future<void> dispose() async {
    await _scheduler.drain();
    // 引擎 isolate 从没起过：没有句柄可销毁，不为销毁专门拉起它。
    if (_worker == null && _starting == null) return;
    try {
      await request<void>(const _CmdDispose());
    } on FushiBackgroundLookupException {
      // 引擎 isolate 在释放途中没了：句柄随它一起不在了，释放已经达成，不把判死抛给调用方。
    }
  }

  static Future<void> shutdown() {
    final _EngineClient? client = _current;
    _current = null;
    lastSnapshot = EngineSnapshot.empty;
    return client?._shutdown() ?? Future<void>.value();
  }

  Future<void> _shutdown() async {
    await _scheduler.drain();
    _closed = true;
    if (_worker != null) {
      // 停止命令排在已发出的命令之后：等它回信，句柄已销毁、借用已归还。
      try {
        await request<void>(const _CmdStop());
      } on FushiBackgroundLookupException {
        // ignored: the engine isolate is already gone.
      }
    }
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _teardown();
  }

  void _teardown() {
    _port?.close();
    _port = null;
    _worker = null;
    _isolate = null;
    _starting = null;
  }

  Future<SendPort> _start() {
    final Completer<SendPort>? starting = _starting;
    if (starting != null) return starting.future;
    final Completer<SendPort> started = _starting = Completer<SendPort>();
    final RawReceivePort port = _port = RawReceivePort(_onMessage);
    port.keepIsolateAlive = true;
    // 客户端按 isolate 各一份，没 [shutdown] 时常驻到所有者退出为止。
    spawnOwnedIsolate<SendPort>(
      _dictEngineMain,
      port.sendPort,
      debugName: kDictEngineIsolateName,
      onExit: port.sendPort,
      onError: port.sendPort,
      errorsAreFatal: true,
    ).then(
      (Isolate isolate) {
        if (identical(_port, port)) _isolate = isolate;
      },
      onError: (Object error, StackTrace stack) {
        if (!identical(_port, port)) return;
        _teardown();
        if (!started.isCompleted) started.completeError(error, stack);
      },
    );
    return started.future;
  }

  void _onMessage(Object? message) {
    if (message is SendPort) {
      _worker = message;
      message.send(_Envelope.post(_config()));
      // 只在引擎 isolate **意外退出后重新拉起**时补发：首次启动 / 关停后重启时，
      // 触发启动的那条命令（或它后面的 schedule）自己会把 spec 带到。
      final EngineLoadSpec? replay = _replayOnStart
          ? FushiDicts._replaySpec
          : null;
      _replayOnStart = false;
      if (replay != null) message.send(_Envelope.post(_CmdSchedule(replay)));
      final Completer<SendPort>? starting = _starting;
      if (starting != null && !starting.isCompleted) starting.complete(message);
      _updateKeepAlive();
      return;
    }
    if (message is _SnapshotEvent) {
      lastSnapshot = message.snapshot;
      _snapshots.add(message.snapshot);
      return;
    }
    if (message is IsolateFailure) {
      // 单向通知（[_Envelope.post]：配置、译文表、排期重放、清缓存）的失败：没有请求在等、
      // 引擎仍在跑。按未处理错误报出去（与宿主里 unawaited 的 Future 失败同一去处）。
      final (Object error, StackTrace stack) = message.failure;
      Zone.current.handleUncaughtError(error, stack);
      return;
    }
    if (message is IsolateReply) {
      // 成功以结果结束；失败以引擎里抛出的原错误对象结束（共享信封）。
      if (_waiting.deliver(message)) {
        debugLastEngineIsolate = message.origin ?? '';
      }
      _updateKeepAlive();
      return;
    }
    // onError（[错误文本, 栈]）或 onExit（null）：引擎 isolate 没了（句柄随进程内
    // 的原生析构 / isolate 结束而不再被调用）。在等的命令以错误结束。
    final RemoteError death = isolateDeath(message, kDictEngineIsolateName);
    final FushiBackgroundLookupException gone = FushiBackgroundLookupException(
      '$death',
      '${death.stackTrace}',
    );
    final Completer<SendPort>? starting = _starting;
    _teardown();
    _replayOnStart = true;
    _sentCatalogRevision = -1;
    lastSnapshot = EngineSnapshot.empty;
    _snapshots.add(EngineSnapshot.empty);
    if (starting != null && !starting.isCompleted) {
      starting.completeError(gone);
    }
    _waiting.failAll(gone);
  }

  void _updateKeepAlive() {
    _port?.keepIsolateAlive = _waiting.isNotEmpty;
  }
}
