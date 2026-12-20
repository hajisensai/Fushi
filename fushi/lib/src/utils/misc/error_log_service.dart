import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/frame_safe_notifier.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart' show DatabaseWorkCancelledException;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';

class ErrorLogEntry {
  ErrorLogEntry({
    required this.timestamp,
    required this.source,
    required this.error,
    this.stackTrace,
    this.seq = 0,
    this.kind = RemoteDebugLogKind.diagnostic,
  });
  final DateTime timestamp;
  final String source;
  final String error;
  final String? stackTrace;

  /// 进程内单调序号（错误与诊断两个环共用一条序列），远程调试分页的游标；
  /// 不进日志文件。0 = 不参与远程调试（数据位置取证环、旧运行读回的条目）。
  final int seq;

  /// 远程调试里的种类。
  final RemoteDebugLogKind kind;

  RemoteDebugLogRecord toRemoteDebugRecord() => RemoteDebugLogRecord(
    seq: seq,
    at: timestamp,
    kind: kind,
    source: source,
    message: error,
    stack: stackTrace,
  );

  String format() {
    final buf = StringBuffer()
      ..writeln('[$timestamp] $source')
      ..writeln(error);
    if (stackTrace != null && stackTrace!.isNotEmpty) {
      buf.writeln(stackTrace);
    }
    buf.writeln('─' * 60);
    return buf.toString();
  }
}

class ErrorLogService extends ChangeNotifier
    with FrameSafeNotifier
    implements EngineLogSink {
  ErrorLogService._();
  static final instance = ErrorLogService._();

  static const int _maxEntries = 200;
  static const int _maxDiagnosticEntries = 100;
  static const int _maxFileBytes = 512 * 1024;

  /// 超过 [_maxFileBytes] 时裁到的字节数（BUG-5571）。正好裁到上限的话文件长满后下一条
  /// 就又超限、每条日志都整文件读回重写；留 1/4 余量，两次裁之间至少隔 128 KB 新内容。
  static const int _trimTargetBytes = _maxFileBytes * 3 ~/ 4;

  final List<ErrorLogEntry> _entries = [];
  List<ErrorLogEntry> get entries => List.unmodifiable(_entries);

  /// 远程调试（拍板台 Q-VhIhw-1v）：本次运行的标识与最近发出的序号。错误环与诊断环
  /// 共用一条序列，分页按它把两个环合成一条时间线（[readRemoteDebugLog]）。
  final String remoteDebugEpoch = newRemoteDebugEpoch();
  int _seq = 0;

  /// 本机日志一页（远程调试拉 / 推都经它）。两个环里还留着的条目就是全部可给的；被挤掉
  /// 的按序号空缺计进 [RemoteDebugLogPage.dropped]。
  RemoteDebugLogPage readRemoteDebugLog({
    required int after,
    String? clientEpoch,
    int? limit,
  }) => pageRemoteDebugLog(
    <RemoteDebugLogRecord>[
      for (final ErrorLogEntry e in _entries)
        if (e.seq > 0) e.toRemoteDebugRecord(),
      for (final ErrorLogEntry e in _diagnosticEntries)
        if (e.seq > 0) e.toRemoteDebugRecord(),
    ],
    epoch: remoteDebugEpoch,
    latestSeq: _seq,
    after: after,
    clientEpoch: clientEpoch,
    limit: limit,
  );

  /// TODO-1083：诊断/取证条目（**不是**用户可见的「报错」）。与 [_entries] 分列：
  /// 瞬时网络探测失败摘要、WGC 帧捕获生命周期取证（BUG-209）等既非应用错误、又不该
  /// 混进「错误日志」页用户可见错误计数/正文，但仍有排障与上传价值的信息进这里。
  ///
  /// 契约：
  /// * 不计入 [entries]（错误日志页顶部列表 + 标题计数只反映真实错误）。
  /// * 不写进持久化 [_logFile]（避免跨运行无界回灌噪声；诊断是本次运行内的排障线索，
  ///   WGC 取证本身已是「读后清」的上次运行残留，无需再落进本次错误日志文件）。
  /// * 仍进 [getFullLog]（复制/分享/上传链路），单独成一「诊断/取证」段，保住 BUG-209
  ///   崩前生命周期证据可上传，不做删除式绕过。
  final List<ErrorLogEntry> _diagnosticEntries = [];
  List<ErrorLogEntry> get diagnosticEntries =>
      List.unmodifiable(_diagnosticEntries);

  /// BUG-5490：数据位置取证环的条数上限。书库根 / 支持根的判定与纠正、沙箱重定位、
  /// 散书合并、数据根迁移被拒、词典文件缺失——这些一次启动只出现几条，60 条足够覆盖
  /// 几十次「有事发生」的启动；平静的启动一条都不写（见 [logDataLocationIfChanged]）。
  static const int maxDataLocationEntries = 60;

  /// 单条正文上限（字符）。重定位摘要会带样本路径，超长截尾，免得一条吃满整个环。
  static const int maxDataLocationEntryChars = 2000;

  /// 整个环落盘的字节上限；超出从最旧的一条丢起。
  static const int maxDataLocationFileBytes = 64 * 1024;

  /// BUG-5490：数据位置取证环（[logDataLocation]）。与 [_diagnosticEntries] 分开存放：
  /// 那一段只在内存、上限 100 条、被网络探测等普通诊断挤着滚动，丢数据那次启动做了
  /// 什么，用户重开 app 再提反馈时早已不在了（反馈 cH-HbP8XkQ / nrMj_CBwCC）。这里
  /// 单独落盘成固定条数的小文件，跨运行保留，随反馈日志放在最末尾一起上传。
  final List<ErrorLogEntry> _dataLocationEntries = [];
  List<ErrorLogEntry> get dataLocationEntries =>
      List.unmodifiable(_dataLocationEntries);
  File? _dataLocationFile;

  File? _logFile;
  String _persistedLog = '';

  /// TODO-1383：[log] 的落盘走 fire-and-forget 的 [_appendToFile]（异步，不被调用方
  /// await）。测试无从得知它何时真正写完，只能靠 `pumpEventQueue(times:N)` 猜时序；
  /// 并发全量 `flutter test`（多进程抢盘 IO）下 N 次事件轮转不足以等落盘落定，于是
  /// 断言读到半成品、或 append 落在 tearDown 删临时目录之后（Windows `errno 32` 占用 /
  /// `PathNotFoundException`）而漂移误红。
  ///
  /// 这里把每次 append 挂进一条**串行链**（挂在上一条之后；[_appendToFile] 内部吞异常、
  /// 永不 reject，链不会断），一举两得：① 串行化落盘，消除多条 append 各自
  /// `writeAsString(append)`+回读裁剪的交错；② 给出一个可 await 的尾 future
  /// [pendingFileWrite]，让测试**确定性**地等到所有在途落盘写完再断言 / 删临时目录。
  /// 生产语义不变，[log] 仍不 await（热路径不受影响），[clear] 也**不**去 await 这条链
  /// ——[clear] 会在 testWidgets 的 FakeAsync 区里被调到，await 真实 IO 会因续延不被
  /// 泵到而死锁，故只在**纯 `test()`**（真实事件循环）里经 [pendingFileWrite] 排空。
  Future<void> _pendingFileWrite = Future<void>.value();

  /// 见 [_pendingFileWrite]：暴露给测试确定性 await「fire-and-forget 落盘」是否写完，
  /// 取代靠 `pumpEventQueue(times:N)` 猜时序（并发跑时不足 → 竞态误红）。生产不读。
  /// 只在纯 `test()`（真实事件循环）里 await；testWidgets 的 FakeAsync 区不要 await。
  @visibleForTesting
  Future<void> get pendingFileWrite => _pendingFileWrite;

  /// BUG-1505：**生产**用的落盘屏障——等在途的 fire-and-forget append 全部写完。
  ///
  /// [log] 刻意不 await（热路径），代价是「记完日志立刻结束进程」的调用方会把在途
  /// 写入一起带走。迁移导入失败路径就是这样：它记了原因、2 秒后 System.exit，于是
  /// 用户机器上导入失败后诊断页显示「错误日志 (0)」——唯一有价值的那条恰恰丢了。
  /// 任何「记完就要退出/重启」的路径都必须先 await 本方法。
  Future<void> flush() => _pendingFileWrite;

  /// 导入面包屑文件：在每本词典调 native FFI 前**同步**写入，返回后清空。
  /// native 硬崩溃（访问违例 / 栈溢出）会绕过 Dart try/catch 直接带崩进程，
  /// 异步日志缓冲来不及落盘；这个文件因为同步写入而能存活崩溃，下次启动
  /// 把残留内容折进错误日志，即可定位是哪本词典把进程带崩的。
  File? _breadcrumbFile;

  /// 目录路径，经 FFI 透传给 native 词典导入（TODO-892）：native 在每条 bank 提交前
  /// **同步**覆写 [_importStepFile]（`import_step_breadcrumb.txt`），文件名与 native
  /// `import_breadcrumb::kStepFileName` 保持一致。导入热路径在 worker 线程并发解压时
  /// 发生 native 访问违例（SEH，绕过所有 Dart / C++ try-catch）会带崩进程，此文件因
  /// 同步落盘而存活；下次启动把「崩前最后一步（哪本词典 / 哪个 bank / 解压 vs 写盘）」
  /// 折进 [_breadcrumbFile] 的 `DictImport.crashRecovered`，回应「日志写不清楚」。
  Directory? _appDir;
  File? _importStepFile;

  /// 查词面包屑文件（TODO-607 P0-2，**独立**于导入面包屑 [_breadcrumbFile]）：
  /// 在每次「查词弹窗栈层进出」（顶层查词 / 嵌套查词 push / 关栈裁层）时**同步**
  /// 写入当前栈深度 + 顶层词。嵌套查词触发的 native 进程级闪退（跨线程 teardown
  /// 竞态，文档推断同 603-B / BUG-344，待 dump 坐实）会绕过所有 Dart 错误捕获
  /// （`FlutterError.onError` / `runZonedGuarded` / `PlatformDispatcher.onError`），
  /// 异步日志缓冲来不及落盘；这个文件因为**同步**写入而能存活崩溃，下次启动折成
  /// [_foldLookupBreadcrumb] 的 `Lookup.crashRecovered`，记下「上次嵌套查词把进程
  /// 带崩 + 崩时第几层」。与导入面包屑分文件，互不覆盖。
  File? _lookupBreadcrumbFile;

  /// TODO-1260：**启动步进面包屑**文件（`init_step_breadcrumb.txt`，独立于导入 /
  /// 查词面包屑）。app 启动的「无限加载」根因是某早期 IO（对掉线的自定义数据根盘做
  /// stat / 目录创建）永不返回，`initialise()` 无逃生口 → 卡死首帧。这类 hang 不是
  /// 崩溃（没有异常、进程还在），只能靠用户「强杀重开」。在 `initialise()` 每个高风险
  /// IO 步骤前**同步**写入当前步骤名，正常跑完清空；下次启动若读到残留，说明上次卡在
  /// 这一步没返回，折成 `AppInit.hangRecovered` 写进错误日志，让 hang 可从 error_log.txt
  /// 精确定位到哪一步。必须同步落盘，否则强杀时异步缓冲来不及写盘。
  File? _initStepFile;

  static String _trimToMaxUtf8Bytes(
    String content, {
    int maxBytes = _maxFileBytes,
  }) {
    if (maxBytes <= 0) return '';
    // 常态下内容本来就在上限内：别逐 rune 编码一遍（BUG-5571）。
    if (utf8.encode(content).length <= maxBytes) return content;
    int totalBytes = 0;
    final List<int> suffixRunes = <int>[];
    for (final int rune in content.runes.toList().reversed) {
      final int runeBytes = utf8.encode(String.fromCharCode(rune)).length;
      if (totalBytes + runeBytes > maxBytes) break;
      suffixRunes.add(rune);
      totalBytes += runeBytes;
    }
    return String.fromCharCodes(suffixRunes.reversed);
  }

  static String _trimLogBytes(List<int> bytes) {
    if (bytes.length > _trimTargetBytes) {
      bytes = bytes.sublist(bytes.length - _trimTargetBytes);
    }
    var content = utf8.decode(bytes, allowMalformed: true);
    final String separator = '─' * 60;
    final firstSep = content.indexOf(separator);
    if (firstSep != -1) {
      final String afterSeparator = content
          .substring(firstSep + separator.length)
          .trimLeft();
      if (afterSeparator.isNotEmpty) {
        content = afterSeparator;
      }
    }
    return _trimToMaxUtf8Bytes(content);
  }

  static String _formatEntryForFile(ErrorLogEntry entry) {
    final String formatted = entry.format();
    if (utf8.encode(formatted).length <= _maxFileBytes) {
      return formatted;
    }

    final String separator = '─' * 60;
    final String header =
        '[${entry.timestamp}] ${entry.source}\n'
        '[truncated: single log entry exceeded $_maxFileBytes bytes]\n';
    final StringBuffer body = StringBuffer(entry.error);
    final String? stackTrace = entry.stackTrace;
    if (stackTrace != null && stackTrace.isNotEmpty) {
      body
        ..writeln()
        ..write(stackTrace);
    }
    final String footer = '\n$separator\n';
    final int bodyBudget =
        _maxFileBytes - utf8.encode(header).length - utf8.encode(footer).length;
    final String tail = _trimToMaxUtf8Bytes(
      body.toString(),
      maxBytes: bodyBudget,
    );
    return '$header$tail$footer';
  }

  /// 裁剪判据只查文件**长度**（stat，O(1)），超限了才把内容读回来裁。
  ///
  /// 原实现每次 append 后都 `readAsBytes()` 整个文件再比长度——在未超限的常态下，
  /// 读回来的字节除了被 `bytes.length` 量一下之外原样丢弃。日志文件长期贴着
  /// [_maxFileBytes] 上限运行，于是**每条日志**都要付一次最多 512 KB 的读盘 +
  /// 解码。任何高频日志源（渲染期每行释义一条的 popup console 桥就是一个）都会
  /// 把这条放大成成百上千次整文件回读，压在同一条串行落盘链上，拖住其后的所有
  /// UI 工作。`length()` 拿的是文件元数据，不触碰内容，超限分支的行为逐字不变。
  Future<void> _trimLogFileToMaxBytes() async {
    final File? file = _logFile;
    if (file == null || !await file.exists()) return;
    if (await file.length() <= _maxFileBytes) return;
    final List<int> bytes = await file.readAsBytes();
    if (bytes.length <= _maxFileBytes) return;
    await file.writeAsString(_trimLogBytes(bytes));
  }

  void _trimLogFileToMaxBytesSync() {
    final File? file = _logFile;
    if (file == null || !file.existsSync()) return;
    if (file.lengthSync() <= _maxFileBytes) return;
    final List<int> bytes = file.readAsBytesSync();
    if (bytes.length <= _maxFileBytes) return;
    // 不 fsync（BUG-4943）：logFatal 在主线程调，进程死不丢页缓存。
    file.writeAsStringSync(_trimLogBytes(bytes));
  }

  /// [directoryOverride] 仅供测试注入临时目录（端到端验面包屑恢复，不碰
  /// path_provider）；生产不传，走 [AppPaths.diagnosticsDirectory]（4w_veZGiQ7：
  /// 不再直落平台 Documents 根；旧位置的残留在那里先搬过来，再读面包屑做崩溃恢复）。
  Future<void> init({Directory? directoryOverride}) async {
    final Directory dir =
        directoryOverride ?? await AppPaths.diagnosticsDirectory();
    _appDir = dir;
    _logFile = File('${dir.path}/error_log.txt');
    _breadcrumbFile = File('${dir.path}/import_crash_breadcrumb.txt');
    // 文件名必须与 native `import_breadcrumb::kStepFileName` 完全一致（TODO-892）。
    _importStepFile = File('${dir.path}/import_step_breadcrumb.txt');
    _lookupBreadcrumbFile = File('${dir.path}/lookup_crash_breadcrumb.txt');
    _initStepFile = File('${dir.path}/init_step_breadcrumb.txt');
    // BUG-5492：取证环落「撑得过书库被外部清空」的目录（Android 内部 support 根），旧版
    // 写在外部诊断目录的那份第一次搬过来。
    final Directory durable =
        directoryOverride ?? await AppPaths.durableDiagnosticsDirectory();
    final File dataLocationFile = File(
      '${durable.path}/$dataLocationLogFileName',
    );
    await adoptLegacyDataLocationLog(
      legacy: File('${dir.path}/$dataLocationLogFileName'),
      target: dataLocationFile,
    );
    await _loadDataLocationLog(dataLocationFile);
    try {
      if (await _logFile!.exists()) {
        final bytes = await _logFile!.readAsBytes();
        final bool truncated = bytes.length > _maxFileBytes;
        final String content;
        if (truncated) {
          content = _trimLogBytes(bytes);
        } else {
          content = utf8.decode(bytes, allowMalformed: true);
        }
        if (truncated) {
          await _logFile!.writeAsString(content);
        }
        _persistedLog = content;
      }
    } catch (e) {
      debugPrint('[ErrorLogService] init failed: $e');
    }
    // 崩溃恢复：上次有面包屑残留 = 那本词典的 native 导入没返回就崩了。
    try {
      final String? culprit = readAndClearBreadcrumb(_breadcrumbFile!);
      // TODO-892：native 步进面包屑（崩前最后处理到的 bank / 阶段）。即便导入面包屑
      // 不在（正常清掉），步进文件若残留也单独读出，定位到「哪一步」而不仅「哪本词典」。
      final String? nativeStep = readAndClearBreadcrumb(_importStepFile!);
      if (culprit != null || nativeStep != null) {
        final String stepSuffix = nativeStep != null
            ? '，native 最后步骤=$nativeStep'
            : '';
        final String head = culprit ?? '（无导入面包屑残留）';
        log(
          'DictImport.crashRecovered',
          '上次词典导入疑似让 app 崩溃（native 进程级，Dart 无法捕获）：$head$stepSuffix',
        );
      }
    } catch (e) {
      debugPrint('[ErrorLogService] breadcrumb recovery failed: $e');
    }
    // 查词崩溃恢复（TODO-607 P0-2）：上次有**查词**面包屑残留 = 进程在某查词栈层
    // 活跃时没有正常退出——native 崩了，或者卡死后被用户强杀（BUG-2588：视频页
    // Shift 换词卡死就是后者，面包屑层面两者不可区分）。独立文件、独立分支，折成
    // `Lookup.crashRecovered`（日志 label，非 i18n key），记下当时栈深度。卡死那条
    // 由 Windows 看门狗另折 `MainThread.hangRecovered`（带 hang dump 路径）。
    try {
      final String? lookupCulprit = readAndClearBreadcrumb(
        _lookupBreadcrumbFile!,
      );
      if (lookupCulprit != null) {
        log(
          'Lookup.crashRecovered',
          '上次查词期间进程没有正常退出（native 崩溃，或卡死后被强杀——若同时有 '
              'MainThread.hangRecovered 即为卡死，dump 见诊断区「崩溃转储」）：'
              '$lookupCulprit',
        );
      }
    } catch (e) {
      debugPrint('[ErrorLogService] lookup breadcrumb recovery failed: $e');
    }
    // TODO-1260：启动 hang 恢复。上次有**启动步进**面包屑残留 = 进程在某启动步骤活跃时
    // 没跑完就被（用户强杀 / OS 杀）终止，最可能是那一步的 IO（掉线数据根盘）永不返回。
    // 折成 `AppInit.hangRecovered`（日志 label，非 i18n key），记下卡在哪一步。
    try {
      final String? initStep = readAndClearBreadcrumb(_initStepFile!);
      if (initStep != null) {
        log(
          'AppInit.hangRecovered',
          '上次启动疑似卡在某步没返回（无限加载 / 首帧不出，多半是自定义数据根所在磁盘'
              '掉线致早期 IO 永不返回）：$initStep',
        );
      }
    } catch (e) {
      debugPrint('[ErrorLogService] init-step breadcrumb recovery failed: $e');
    }
    // 4w_veZGiQ7：旧位置（平台 Documents 根）的诊断文件搬迁跑在本服务就绪之前，失败条目
    // 留到这里写进错误日志——搬不走的残留要能被看见，不能静默留在用户文档根。
    if (directoryOverride == null) {
      for (final String failure in AppPaths.diagnosticsMigrationFailures) {
        log('ErrorLog.diagnosticsMigrationFailed', failure);
      }
    }
  }

  /// 在调用 native 词典导入 FFI 之前**同步**落盘一条面包屑。[detail] 应能唯一
  /// 标识本次导入（如词典文件名）。必须同步写（写进页缓存即可，不 fsync），否则进程在异步写排上队前就已崩溃。
  ///
  /// 写入内容带时间戳：用户「正常强杀」恰好命中某本 FFI 执行中时，下次启动会
  /// 把残留误报为崩溃（与真硬崩在文件层不可区分）；带上时间戳让人工读日志时
  /// 能判断这条残留有多旧，区分「刚导一半被杀」和「很久以前的残留」。
  /// TODO-892：native 词典导入步进面包屑要写入的固定目录（[AppPaths.diagnosticsDirectory]）。导入管理器
  /// 把它经 FFI 透传给 native；[init] 未跑完（极早期）时返回 `''`，native 视为禁用。
  String get importStepBreadcrumbDir => _appDir?.path ?? '';

  /// 面包屑 / 会话标记所在的诊断目录（[AppPaths.diagnosticsDirectory]）；[init] 跑完前为 null。
  Directory? get appDirectory => _appDir;

  void markImportStart(String detail) {
    try {
      // 不 fsync（BUG-4943）：进程死不丢页缓存，见 SessionMarker 文档。
      _breadcrumbFile?.writeAsStringSync('[${DateTime.now()}] $detail');
    } catch (e) {
      debugPrint('[ErrorLogService] markImportStart failed: $e');
    }
  }

  /// native 导入正常返回（成功或被捕获的失败）后清掉面包屑。
  void markImportEnd() {
    try {
      final f = _breadcrumbFile;
      if (f != null && f.existsSync()) f.deleteSync();
      // TODO-892：native 正常返回时本就 clear 了步进文件；这里再兜底删一次，避免
      // native 端 clear 失败的残留把下次启动误报成崩溃。
      final step = _importStepFile;
      if (step != null && step.existsSync()) step.deleteSync();
    } catch (e) {
      debugPrint('[ErrorLogService] markImportEnd failed: $e');
    }
  }

  /// TODO-607 P0-2：查词弹窗栈层进出时**同步**写一条查词面包屑（[_lookupBreadcrumbFile]）。
  /// [depth] 是当前**可见**查词栈深度（0=已无可见弹窗，1=顶层查词，>=2=嵌套查词第
  /// `depth` 层）；[topTerm] 是栈顶在查的词（可空）。必须同步写（不 fsync），否则进程在异步
  /// 写排上队前就已 native 崩溃。[depth]<=0 时改为清掉面包屑（栈已空，无活跃查词，
  /// 此后再崩与查词无关——避免把「正常关弹窗后很久的崩溃」误报成查词崩）。
  ///
  /// 由 [DictionaryPopupController] 的栈进出方法经注入回调驱动（三查词表面共用一份
  /// 栈原语，一处接通覆盖书内 / 视频 / 首页查词全部路径）。带时间戳：用户「正常强杀」
  /// 恰好命中查词活跃期时下次启动会把残留报为崩溃，时间戳让人工读日志能判断残留新旧。
  void markLookupStackDepth(int depth, {String? topTerm}) {
    if (depth <= 0) {
      clearLookupBreadcrumb();
      return;
    }
    try {
      final String term = (topTerm == null || topTerm.isEmpty) ? '?' : topTerm;
      // 不 fsync（BUG-4943）：查词弹窗每次进出都在主线程写，fsync 会卡出 ANR。
      _lookupBreadcrumbFile?.writeAsStringSync(
        '[${DateTime.now()}] 查词栈深度=$depth（>=2 为嵌套查词），栈顶词=「$term」',
      );
    } catch (e) {
      debugPrint('[ErrorLogService] markLookupStackDepth failed: $e');
    }
  }

  /// 查词栈清空（所有弹窗关闭）后删掉查词面包屑——此后崩溃与查词无关。
  void clearLookupBreadcrumb() {
    try {
      final f = _lookupBreadcrumbFile;
      if (f != null && f.existsSync()) f.deleteSync();
    } catch (e) {
      debugPrint('[ErrorLogService] clearLookupBreadcrumb failed: $e');
    }
  }

  /// 读取并删除面包屑文件，返回其内容（空 / 不存在返回 null）。纯文件操作，
  /// 便于单测注入临时文件。
  @visibleForTesting
  static String? readAndClearBreadcrumb(File f) {
    if (!f.existsSync()) return null;
    String content;
    try {
      content = f.readAsStringSync().trim();
    } catch (_) {
      return null;
    }
    try {
      f.deleteSync();
    } catch (_) {
      // 删不掉就留着，下次启动再试；不影响本次恢复。
    }
    return content.isEmpty ? null : content;
  }

  /// TODO-1260：在 `AppModel.initialise()` 每个高风险 IO 步骤**前**同步写一条启动步进
  /// 面包屑（带时间戳）。若这一步的 IO 永不返回（掉线数据根盘），进程被强杀后下次启动
  /// 会从 [_initStepFile] 残留读到 `[时间] $step`，折成 `AppInit.hangRecovered`。必须
  /// 同步写（进页缓存即可，不 fsync：BUG-4943），否则 hang→强杀期间异步写来不及排上。
  void markInitStep(String step) {
    try {
      // 不 fsync（BUG-4943）：进程死不丢页缓存，见 SessionMarker 文档。
      _initStepFile?.writeAsStringSync('[${DateTime.now()}] $step');
    } catch (e) {
      debugPrint('[ErrorLogService] markInitStep failed: $e');
    }
  }

  /// 启动正常跑完（`initialise()` DONE）后清掉启动步进面包屑——此后再被杀与启动无关，
  /// 避免把「开完 app 很久后正常退出」误报成启动 hang。
  void clearInitStep() {
    try {
      final f = _initStepFile;
      if (f != null && f.existsSync()) f.deleteSync();
    } catch (e) {
      debugPrint('[ErrorLogService] clearInitStep failed: $e');
    }
  }

  @override
  void log(String source, Object error, [StackTrace? stack]) {
    // BUG-5387：换库 / 关库时被取消的后台写库工作是预期内的停机，不是应用错误——
    // 进诊断段留证据，不进用户可见错误计数。
    if (error is DatabaseWorkCancelledException) {
      logDiagnostic(source, error);
      return;
    }
    final entry = ErrorLogEntry(
      timestamp: DateTime.now(),
      source: source,
      error: error.toString(),
      stackTrace: stack?.toString(),
      seq: ++_seq,
      kind: RemoteDebugLogKind.error,
    );
    _entries.add(entry);
    if (_entries.length > _maxEntries) {
      _entries.removeAt(0);
    }
    notifyListenersFrameSafe();
    // TODO-1383：挂入串行链（而非裸 fire-and-forget），串行化落盘 + 可被测试 await。
    _pendingFileWrite = _pendingFileWrite.then((_) => _appendToFile(entry));
  }

  /// TODO-1083：记录**诊断/取证**信息（非用户可见「报错」）。用于既非应用错误、又不该
  /// 混进「错误日志」页用户可见错误计数/正文、但仍有排障与上传价值的信息：
  /// * 更新检查多镜像 failover 的**瞬时网络探测失败**摘要（连不上某个 gh 镜像是预期路径，
  ///   全失败才是真失败，中途每个镜像不可达都是噪声，不该当应用错误刷进报错日志）。
  /// * WGC 帧捕获生命周期取证（BUG-209，`diag_channels.dart` 的 `wgcCaptureChannel`）。
  ///
  /// 进入 [_diagnosticEntries]（独立于 [_entries]）：不计入错误计数、不进用户可见错误
  /// 列表、不写持久化文件；但仍纳入 [getFullLog] 的「诊断/取证」段，随复制/分享/上传带走
  /// （保住 BUG-209 崩前证据可上传，不做删除式绕过）。同样 notify，让打开着的日志页刷新。
  @override
  void logDiagnostic(String source, Object info) {
    final entry = ErrorLogEntry(
      timestamp: DateTime.now(),
      source: source,
      error: info.toString(),
      seq: ++_seq,
    );
    _diagnosticEntries.add(entry);
    if (_diagnosticEntries.length > _maxDiagnosticEntries) {
      _diagnosticEntries.removeAt(0);
    }
    notifyListenersFrameSafe();
  }

  /// BUG-5490：记一条**数据位置**取证（书库根 / 支持根判定与纠正、沙箱重定位、散书
  /// 合并、数据根迁移、词典文件缺失）。进独立的持久环 [dataLocationEntries]：不计入
  /// 用户可见错误、不被普通诊断挤掉、跨运行保留（固定 [maxDataLocationEntries] 条、
  /// [maxDataLocationFileBytes] 字节），反馈日志把它放在最末尾（尾部截断时最后才丢）。
  ///
  /// 只在「有事发生」时调用：没有调用就没有任何 IO，平静的启动零开销。
  /// [init] 之前记的条目先留在内存，[init] 读出旧环后接在它后面一并落盘。
  void logDataLocation(String source, Object info) {
    final String text = _clipDataLocation(info.toString());
    _dataLocationEntries.add(
      ErrorLogEntry(timestamp: DateTime.now(), source: source, error: text),
    );
    _trimDataLocationEntries();
    notifyListenersFrameSafe();
    if (_dataLocationFile != null) {
      _pendingFileWrite = _pendingFileWrite.then((_) => _saveDataLocationLog());
    }
  }

  /// 同 [logDataLocation]，但 [source] 最近一条的正文与 [info] 相同就不记（返回 false）。
  /// 用于每次启动都会算一遍的快照（数据根位置、词典文件状态）：只有变了才占一条，
  /// 环里留下的就是「哪次启动起变了样」。
  bool logDataLocationIfChanged(String source, Object info) {
    final String text = _clipDataLocation(info.toString());
    if (lastDataLocation(source) == text) return false;
    logDataLocation(source, text);
    return true;
  }

  /// 环里 [source] 最近一条的正文；没有记过为 null。
  String? lastDataLocation(String source) {
    for (final ErrorLogEntry e in _dataLocationEntries.reversed) {
      if (e.source == source) return e.error;
    }
    return null;
  }

  static String _clipDataLocation(String text) =>
      text.length > maxDataLocationEntryChars
      ? '${text.substring(0, maxDataLocationEntryChars)}…[truncated]'
      : text;

  void _trimDataLocationEntries() {
    while (_dataLocationEntries.length > maxDataLocationEntries) {
      _dataLocationEntries.removeAt(0);
    }
    while (_dataLocationEntries.length > 1 &&
        utf8.encode(_encodeDataLocationEntries()).length >
            maxDataLocationFileBytes) {
      _dataLocationEntries.removeAt(0);
    }
  }

  String _encodeDataLocationEntries() {
    final StringBuffer buf = StringBuffer();
    for (final ErrorLogEntry e in _dataLocationEntries) {
      buf.writeln(
        jsonEncode(<String, String>{
          't': e.timestamp.toIso8601String(),
          's': e.source,
          'm': e.error,
        }),
      );
    }
    return buf.toString();
  }

  /// 读旧环：坏行（半截写入、手改）逐行跳过，不让一行坏掉整份取证。[init] 前记下的
  /// 条目比文件里的都新，接在后面。
  /// 数据位置取证环的文件名。
  static const String dataLocationLogFileName = 'data_location_log.jsonl';

  /// [target] 还不存在、[legacy] 在（且不是同一个文件）时把旧环搬过去；搬不动只记
  /// debugPrint（取证环是尽力而为，不能拦启动）。
  @visibleForTesting
  static Future<void> adoptLegacyDataLocationLog({
    required File legacy,
    required File target,
  }) async {
    try {
      if (legacy.absolute.path == target.absolute.path) return;
      if (await target.exists() || !await legacy.exists()) return;
      await target.parent.create(recursive: true);
      await legacy.copy(target.path);
      await legacy.delete();
    } catch (e) {
      debugPrint('[ErrorLogService] adopt legacy data-location log failed: $e');
    }
  }

  Future<void> _loadDataLocationLog(File file) async {
    final List<ErrorLogEntry> unsaved = _dataLocationFile == null
        ? List<ErrorLogEntry>.of(_dataLocationEntries)
        : const <ErrorLogEntry>[];
    _dataLocationFile = file;
    _dataLocationEntries.clear();
    try {
      if (await file.exists()) {
        for (final String line in await file.readAsLines()) {
          if (line.trim().isEmpty) continue;
          try {
            final Object? raw = jsonDecode(line);
            if (raw is! Map<String, dynamic>) continue;
            final DateTime? at = DateTime.tryParse('${raw['t']}');
            final Object? source = raw['s'];
            final Object? message = raw['m'];
            if (at == null || source is! String || message is! String) {
              continue;
            }
            _dataLocationEntries.add(
              ErrorLogEntry(timestamp: at, source: source, error: message),
            );
          } on FormatException {
            continue;
          }
        }
      }
    } catch (e) {
      debugPrint('[ErrorLogService] data location log load failed: $e');
    }
    _dataLocationEntries.addAll(unsaved);
    _trimDataLocationEntries();
    if (unsaved.isNotEmpty) {
      _pendingFileWrite = _pendingFileWrite.then((_) => _saveDataLocationLog());
    }
  }

  Future<void> _saveDataLocationLog() async {
    final File? file = _dataLocationFile;
    if (file == null) return;
    try {
      // 整份重写：环最多 64 KB，且只在「有事发生」时写。写临时文件再改名，进程在
      // 写一半时被杀也不会把旧环截成半份（不 fsync，同 BUG-4943：进程死不丢页缓存）。
      final File tmp = File('${file.path}.tmp');
      await tmp.writeAsString(_encodeDataLocationEntries());
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('[ErrorLogService] data location log save failed: $e');
    }
  }

  /// 数据位置取证段的正文（不含段标题）；环为空时返回空串。
  String dataLocationLogText() {
    final StringBuffer buf = StringBuffer();
    for (final ErrorLogEntry e in _dataLocationEntries.reversed) {
      buf.write(e.format());
    }
    return buf.toString();
  }

  /// TODO-607 P0-1：致命级错误（`FlutterError.onError` / `runZonedGuarded` 的
  /// UncaughtZone / `PlatformDispatcher.onError`）的**同步**落盘版本。
  ///
  /// 致命错误后进程可能立刻被带崩（尤其 `PlatformDispatcher.onError` 接住的、
  /// 来自 platform/原生回调的异常），常规 [log] 的异步 `_appendToFile` 来不及把
  /// 缓冲 flush 到磁盘——错误日志页就空了。这里在内存登记之外，额外用
  /// `writeAsStringSync`（不 fsync，BUG-4943）**同步**把这条 entry 追加进日志文件（复用
  /// 导入/查词面包屑同一「同步落盘存活崩溃」范式），保证即便下一刻崩溃，这条致命
  /// 错误也已在磁盘上，下次启动能读到。同步 IO 仅在罕见的致命路径触发，不影响热路径。
  @override
  void logFatal(String source, Object error, [StackTrace? stack]) {
    if (error is DatabaseWorkCancelledException) {
      logDiagnostic(source, error);
      return;
    }
    final entry = ErrorLogEntry(
      timestamp: DateTime.now(),
      source: source,
      error: error.toString(),
      stackTrace: stack?.toString(),
      seq: ++_seq,
      kind: RemoteDebugLogKind.fatal,
    );
    _entries.add(entry);
    if (_entries.length > _maxEntries) {
      _entries.removeAt(0);
    }
    notifyListenersFrameSafe();
    try {
      _logFile?.writeAsStringSync(
        _formatEntryForFile(entry),
        mode: FileMode.append,
        // 不 fsync（BUG-4943）：进程死不丢页缓存，见 SessionMarker 文档。
      );
      _trimLogFileToMaxBytesSync();
    } catch (e) {
      debugPrint('[ErrorLogService] logFatal sync append failed: $e');
    }
  }

  Future<void> _appendToFile(ErrorLogEntry entry) async {
    try {
      await _logFile?.writeAsString(
        _formatEntryForFile(entry),
        mode: FileMode.append,
      );
      await _trimLogFileToMaxBytes();
    } catch (e) {
      debugPrint('[ErrorLogService] append failed: $e');
    }
  }

  /// [includeDataLocation] 为 false 时不带数据位置取证段：反馈汇总
  /// （`collectFeedbackLogText`）要把它单独放到整份日志的最末尾。
  String getFullLog({bool includeDataLocation = true}) {
    final bool withDataLocation =
        includeDataLocation && _dataLocationEntries.isNotEmpty;
    if (_entries.isEmpty &&
        _persistedLog.isEmpty &&
        _diagnosticEntries.isEmpty &&
        !withDataLocation) {
      return t.error_log_empty;
    }
    final buf = StringBuffer();
    for (final e in _entries.reversed) {
      buf.write(e.format());
    }
    if (_persistedLog.isNotEmpty) {
      if (_entries.isNotEmpty) {
        buf.writeln('═' * 60);
        buf.writeln('▼ ${t.error_log_previous_run}');
        buf.writeln('═' * 60);
      }
      buf.write(_persistedLog);
    }
    // TODO-1083：诊断/取证段附在错误 + 历史之后。它不计入用户可见错误计数，但随
    // 复制/分享/上传一起带走（保住 BUG-209 WGC 崩前证据与网络排障线索的上传价值）。
    if (_diagnosticEntries.isNotEmpty) {
      if (_entries.isNotEmpty || _persistedLog.isNotEmpty) {
        buf.writeln('═' * 60);
      }
      buf.writeln('▼ ${t.error_log_diagnostics_section}');
      buf.writeln('═' * 60);
      for (final e in _diagnosticEntries.reversed) {
        buf.write(e.format());
      }
    }
    // BUG-5490：数据位置取证段放最后。
    if (withDataLocation) {
      if (buf.isNotEmpty) buf.writeln('═' * 60);
      buf.writeln('▼ ${t.error_log_data_location_section}');
      buf.writeln('═' * 60);
      buf.write(dataLocationLogText());
    }
    return buf.toString();
  }

  /// 清空错误与诊断。**不清**数据位置取证环（BUG-5490）：它固定条数自滚动，正是要
  /// 撑过「先清日志、再重现、再提反馈」这条用户路径。
  Future<void> clear() async {
    _entries.clear();
    _diagnosticEntries.clear();
    _persistedLog = '';
    notifyListenersFrameSafe();
    try {
      await _logFile?.writeAsString('');
    } catch (e) {
      debugPrint('[ErrorLogService] clear failed: $e');
    }
  }
}

/// TODO-607 P0-2：查词栈深度变化的顶层回调（tear-off 友好），转调
/// [ErrorLogService.instance.markLookupStackDepth]。各查词宿主把它注入
/// [DictionaryPopupController.onLookupStackDepthChanged]，让 controller 保持纯逻辑
/// （不直接依赖单例 / 文件 IO），同时一处接通查词崩溃面包屑覆盖所有查词表面。
void recordLookupStackDepth(int depth, String? topTerm) {
  ErrorLogService.instance.markLookupStackDepth(depth, topTerm: topTerm);
}

/// BUG-089：制卡失败的统一处理。在所有 `MineResult.error` 分支调用：
/// ① 把**完整诊断**（原始异常 + 栈）写进 [ErrorLogService]（错误日志页可查），
/// ② 返回给用户看的**简短 toast 文案**（带后端带回的简短原因，无原因则降级到
///    通用文案）。
///
/// 单一真相源：4 个调用点（dictionary_page_mixin / reader_fushi_page /
/// video_fushi_page / app_model）都走这里，避免「记日志 +
/// 文案」逻辑被复制 4 份后各自漂移。[outcome] 应满足 `result == MineResult.error`。
String logMineFailure(MineOutcome outcome) {
  logMineOutcomeDiagnostics(outcome);
  return mineFailureMessage(outcome);
}

/// 一次制卡失败给用户看的文案（不记日志）：[logMineFailure] 与待发队列页共用。
///
/// TODO-752a：失败已分类（errorCode 非空）时，用与 locale 无关的稳定码映射本地化
/// toast——绝不把后端带回的 errorDetail（可能含 socket/http 的英文/latin1 乱码原文）
/// 直接喂给用户。errorDetail/error 仍写进诊断日志。未分类失败维持旧行为。
///
/// 反馈 E52FUMdbR6：[AnkiErrorCode.pairedDeviceMineFailed] 的 errorDetail 是已配对
/// 主机回传的（主机已本地化的）原因，必须带上「服务端上的 Anki」前缀，用户才知道
/// 失败的不是本机的 Anki。
String mineFailureMessage(MineOutcome outcome) {
  final String? detail = outcome.errorDetail;
  if (outcome.errorCode == AnkiErrorCode.pairedDeviceMineFailed) {
    return t.anki_error_paired_device_mine_failed(reason: detail ?? '');
  }
  // BUG-5085：同上，卡要去的是那台设备上的 Fushi 复习、它的复习库在换代途中。
  if (outcome.errorCode == AnkiErrorCode.pairedDeviceReviewBlocked) {
    return t.anki_error_paired_device_review_blocked(reason: detail ?? '');
  }
  final String? localized = localizeAnkiMineError(outcome.errorCode);
  if (localized != null) return localized;
  return detail != null && detail.isNotEmpty
      ? t.card_export_failed_detail(reason: detail)
      : t.card_export_failed;
}

/// 复习库在换代途中而制卡失败时，提示上「打开复习」按钮做的事（切到复习页，那里就是升级 / 说明页）。主窗口
/// 进程由 main.dart 装上；弹窗 / 查词窗进程不装（那里没有复习页可去，文案本身指向主窗口）。
VoidCallback? mineFailureOpenReview;

/// BUG-5085：制卡失败提示上的动作。复习库要升级 / 上次没升级完 / 要人处理时给「打开复习」（[mineFailureOpenReview]
/// 装上时）；正在升级（等它完成就行）与其它失败不给。
MineNoticeAction? mineFailureToastAction(MineOutcome outcome) {
  final VoidCallback? open = mineFailureOpenReview;
  if (open == null || outcome.result != MineResult.error) return null;
  return switch (outcome.errorCode) {
    AnkiErrorCode.srsNeedsMigration ||
    AnkiErrorCode.srsMigrationFailed ||
    AnkiErrorCode.srsNeedsAttention => MineNoticeAction(
      label: t.srs_mining_open_review,
      onPressed: open,
    ),
    _ => null,
  };
}

/// 制卡进了**待发卡片**队列（Anki 连不上，卡冻结待补发）时，提示上「查看队列」做的事：打开
/// 待发卡片列表。主窗口进程由 main.dart 装上；没装（弹窗 / 查词窗进程、测试）就不出按钮。
VoidCallback? mineQueuedOpenPending;

/// 「已加入待发队列」提示上的「查看队列」（用户 2026-11-22 重设计）。只给待发卡片队列
/// （[MineOutcome.deckName] 为 null）；Fushi 复习的后台写入马上就落库，没有可看的队列。
MineNoticeAction? mineQueuedToastAction(MineOutcome outcome) {
  final VoidCallback? open = mineQueuedOpenPending;
  if (open == null ||
      outcome.result != MineResult.queued ||
      outcome.deckName != null) {
    return null;
  }
  return MineNoticeAction(label: t.card_notice_view_queue, onPressed: open);
}

/// 「已存在」提示上的「仍要添加」：[remine] 是调用方用同一份字段、拍上
/// `AnkiMiningPayload.withAllowDuplicate` 再制一次（BUG-2605 同一约定）。只有结果是
/// 重复、且调用方手里有字段可重发时才给。
MineNoticeAction? mineAddAnywayToastAction(
  MineOutcome outcome,
  Future<void> Function()? remine,
) {
  if (remine == null || outcome.result != MineResult.duplicate) return null;
  return MineNoticeAction(
    label: t.card_notice_add_anyway,
    onPressed: () => unawaited(remine()),
  );
}

/// BUG-089 / BUG-4003：把一次没制成的 [MineOutcome] 的**完整诊断**写进
/// [ErrorLogService]——原始异常 [MineOutcome.error] 优先，其次后端的简短原因
/// [MineOutcome.errorDetail]，都没有时记结果枚举本身。[logMineFailure] 与游戏串流
/// 主机侧（`GameStream.mine`，结果回给对端、不出 toast）共用这一处，[source] 区分来源。
/// 不能只记 errorDetail：AnkiConnect 非网络异常时它固定是通用英文文案，真因只在 error 里。
void logMineOutcomeDiagnostics(
  MineOutcome outcome, {
  String source = 'Anki.mineEntry',
}) {
  ErrorLogService.instance.log(
    source,
    outcome.error ??
        outcome.errorDetail ??
        (outcome.result == MineResult.error
            ? 'unknown card export error'
            : 'card export ${outcome.result.name}'),
    outcome.stackTrace,
  );
}

/// TODO-752a：把 [MineOutcome.errorCode] 映射成本地化的制卡失败 toast 文案；
/// 未分类（[code] 为 null 或未知）返回 `null`，由调用方退回旧的 [errorDetail] 文案。
/// 与 [localizeAnkiFetchError] 共享同一组 [AnkiErrorCode] 网络分类。
String? localizeAnkiMineError(String? code) {
  switch (code) {
    case AnkiErrorCode.permissionDenied:
      // BUG-824：AnkiDroid 权限未授予。native 侧已同时弹出系统授权对话框，这里给
      // 用户一句可读、可操作的提醒，替代 provider 抛出的英文技术原文。
      return t.anki_error_permission_denied;
    // BUG-2098：权限拒绝的另外两种终态，下一步动作与上面那条完全不同——「再点一次
    // 按钮就会弹框」在这两种情况下都是空头支票（系统不再弹 / 权限压根不存在）。
    case AnkiErrorCode.permissionPermanentlyDenied:
      return t.anki_error_permission_permanently_denied;
    case AnkiErrorCode.ankiDroidUnavailable:
      return t.anki_error_ankidroid_unavailable;
    // 拍板台 pr5240a：按句柄覆写 / 删除时收藏已经换了（或是收藏不明的旧记录），后端
    // 一张卡都没碰；告诉用户重新查词拿新句柄，而不是「失败请重试」——重试永远同样被拒。
    case AnkiErrorCode.noteCollectionChanged:
      return t.anki_error_note_collection_changed;
    // BUG-2150：iOS 上 `anki://` 打不开 = 没装 AnkiMobile。fetch 与制卡两条路径共用
    // 这一个码，所以放在这里（[localizeAnkiFetchError] 会回落到本函数）。
    case AnkiErrorCode.ankiMobileUnavailable:
      return t.anki_error_ankimobile_unavailable;
    case AnkiErrorCode.connectionRefused:
      return t.anki_error_connection_refused;
    case AnkiErrorCode.connectionTimeout:
      return t.anki_error_connection_timeout;
    case AnkiErrorCode.httpError:
      return t.anki_error_http;
    case AnkiErrorCode.connectionUnknown:
      return t.anki_error_connection_unknown;
    case AnkiErrorCode.pairedDeviceUnreachable:
      return t.anki_error_paired_device_unreachable;
    case AnkiErrorCode.pairedDeviceMiningUnavailable:
      return t.anki_error_paired_device_mining_unavailable;
    // BUG-1900：此前这两种情形都由 AnkiConnect 透传同一句
    // `cannot create note because it is empty`——用户既看不出是自己选错了笔记类型 /
    // 没配好字段映射，也不知道该去哪儿改。现在由本地预检分类后给可操作的文案。
    case AnkiErrorCode.fieldMappingMismatch:
      return t.anki_error_field_mapping_mismatch;
    case AnkiErrorCode.firstFieldEmpty:
      return t.anki_error_first_field_empty;
    case AnkiErrorCode.allFieldsEmpty:
      return t.anki_error_all_fields_empty;
    case AnkiErrorCode.overwriteFieldsEmpty:
      return t.anki_error_overwrite_fields_empty;
    // 拍板 lt2wobUYfE：查词弹窗直接点 ✓ 覆写时，「覆写哪些字段」一个都没勾。
    case AnkiErrorCode.overwriteNoFieldsSelected:
      return t.anki_error_overwrite_no_fields_selected;
    // 拍板台 pr5045a：没选过去向的互联 client、本机没有 Anki，这个入口又没法弹窗问。
    case AnkiErrorCode.miningDestinationUnchosen:
      return t.anki_error_destination_unchosen;
    // 反馈 u1ikGj0ams：已有卡「追加语境」写不进去的三种情形。
    case AnkiErrorCode.appendContextNoSlots:
      return t.anki_error_append_context_no_slots;
    case AnkiErrorCode.appendContextSlotsFull:
      return t.anki_error_append_context_slots_full;
    case AnkiErrorCode.appendContextEmpty:
      return t.anki_error_append_context_empty;
    case AnkiErrorCode.syncClientSignedOut:
      return t.anki_error_sync_signed_out;
    case AnkiErrorCode.syncClientUnavailable:
      return t.anki_error_sync_unavailable;
    // BUG-5085：挖词目标是 Fushi 复习、复习库在换代途中（分类见 srs_generation_kind.dart）。此前一律是
    // 「Fushi review is not available.」，用户不知道该去复习页完成升级。
    case AnkiErrorCode.srsNeedsMigration:
      return t.srs_mining_error_needs_migration;
    case AnkiErrorCode.srsMigrationFailed:
      return t.srs_mining_error_migration_failed;
    case AnkiErrorCode.srsMigrating:
      return t.srs_mining_error_migrating;
    case AnkiErrorCode.srsNeedsAttention:
      return t.srs_mining_error_needs_attention;
    // BUG-6267：沉浸媒体制卡（YouTube / bilibili / Netflix / 网页视频）中止的本地化文案。
    case AnkiErrorCode.immersionInvalidClipWindow:
      return t.mining_immersion_invalid_clip_window;
    case AnkiErrorCode.immersionStreamResolveFailed:
      return t.mining_immersion_stream_resolve_failed;
    case AnkiErrorCode.immersionBilibiliRateLimited:
      return t.mining_immersion_bilibili_rate_limited;
    case AnkiErrorCode.immersionYoutubeNetworkFailed:
      return t.mining_immersion_youtube_network_failed;
    case AnkiErrorCode.immersionMediaExtractFailed:
      return t.mining_immersion_media_extract_failed;
    case AnkiErrorCode.immersionSyncVideoExportFailed:
      return t.mining_immersion_sync_video_export_failed;
    default:
      return null;
  }
}

/// 成功结果随附、要告诉用户的提示（已本地化的整句，按顺序）：[MineOutcome.notice]（如「保存到」
/// 被主机退回默认，BUG-4287），以及 [MineOutcome.noteTypeFallback]（制卡按钮点名的笔记类型在这次
/// 落卡的库里没有、用了设置的笔记类型）。不含音频缺失（[MineOutcome.audioWarning] 各处各有说法）。
///
/// 制卡结果提示（[describeMineOutcome]）与不弹结果提示的路径（浮窗回话、收藏夹批量、视频待写
/// 队列、待发补发）都从这里取，新的随附提示只加在这一处，哪条路径都不会漏报。
List<String> mineOutcomeNotices(MineOutcome outcome) {
  final String? notice = outcome.notice;
  final String? noteType = outcome.noteTypeFallback;
  return <String>[
    if (notice != null && notice.isNotEmpty) notice,
    if (noteType != null && noteType.isNotEmpty)
      t.card_exported_note_type_fallback(name: noteType),
  ];
}

/// [mineOutcomeNotices] 连成一句（用 [separator] 隔开）；没有时 null。
String? mineOutcomeNoticeText(MineOutcome outcome, {String separator = ' '}) {
  final List<String> notices = mineOutcomeNotices(outcome);
  return notices.isEmpty ? null : notices.join(separator);
}

/// 把一次制卡结果映射成「给用户看的消息 + 是否成功 + 是否应计入制卡统计」的单一真相。
///
/// 此前这套四分支 switch（success/duplicate/notConfigured/error）在各调用点
/// （dictionary_page_mixin / reader_fushi_page / video_fushi_page /
/// app_model）各复制一份，新增 outcome 类型或改文案要改多处。
/// 收口于此后各调用点只决定**怎么展示**（toast / OSD）与**是否记账/返回 bool**。
///
/// - error 分支内调 [logMineFailure]（写日志 + 取简短文案，单一来源）。
/// - 成功消息的牌组名只认 [MineOutcome.deckName]——后端**实际落卡**用的 deck 名
///   （BUG-1549）。此前由调用方事后 `loadSettings().selectedDeckName` 猜：旧存档/
///   旧 Profile 快照只有 `selectedDeckId` 没有 name 时，AnkiConnect 按 id 照样落卡
///   成功，toast 却显示「已添加到『』」空引号。
/// - [overwrite]=true 表示这是「覆盖已有卡片」（update 路径，非新制）：成功消息用
///   `card_overwritten`、且 `record=false`（覆盖不计入制卡统计）。此前 reader/video/
///   mixin 的 update 方法各自复制一份与 mine 几乎相同的 switch（只差 card_overwritten
///   + 不记账），一并收口于此。
///
/// [detail]：制卡结果卡第二行、状态标题后面的**短说明**（用户 2026-11-22 重设计：卡片
/// 第一行是词、第二行「已制卡 · 日语::挖矿」）——成功给牌组名，有缺失给缺的原因，
/// 重复给「本次未导出」，待写入复习给牌组名；null = 没有更短的说法，卡片用 [message]。
({
  String message,
  String? detail,
  bool success,
  bool record,
  MineToastStatus status,
})
describeMineOutcome(MineOutcome outcome, {bool overwrite = false}) {
  switch (outcome.result) {
    case MineResult.success:
      // TODO-779：卡片已建好，但单词远程音频下载失败（非 200 / 网络异常）时，把
      // 失败原因（含 HTTP 码/URL）追加到成功 toast，终结用户「没音频不知为何」的盲猜。
      // audioWarning 为 null（音频本就没有或下载成功）时维持原成功文案（向后兼容）。
      final String? audioWarning = outcome.audioWarning;
      final String deckName = outcome.deckName?.trim() ?? '';
      // 后端认不出落点牌组（覆写来源回看 / 首选牌组为空的笔记、视频待写队列）时用不带牌组名的文案，
      // 不出「卡片已覆盖到『』」空引号（反馈 OGj5irRpo7）。
      final String baseMessage = deckName.isEmpty
          ? (overwrite ? t.card_overwritten_no_deck : t.card_exported_no_deck)
          : overwrite
          ? t.card_overwritten(deck: deckName)
          : t.card_exported(deck: deckName);
      final bool hasAudioWarning =
          audioWarning != null && audioWarning.isNotEmpty;
      // BUG-4287：结果附带的另几件事（如「保存到」被退回主机默认、按钮点名的笔记类型这里没有）接在
      // 同一条提示后面——单独弹会被这条结果提示顶掉。
      final List<String> notices = mineOutcomeNotices(outcome);
      final bool hasNotice = notices.isNotEmpty;
      final String message = <String>[
        baseMessage,
        if (hasAudioWarning) t.card_exported_audio_failed(reason: audioWarning),
        ...notices,
      ].join(' ');
      final String detail = <String>[
        if (!hasAudioWarning && !hasNotice && deckName.isNotEmpty) deckName,
        if (hasAudioWarning) t.card_exported_audio_failed(reason: audioWarning),
        ...notices,
      ].join(' ');
      return (
        message: message,
        detail: detail.isEmpty ? null : detail,
        success: true,
        // 覆盖已有卡片不是新制一张，不计入制卡统计（与新制路径区分）。
        record: !overwrite,
        // 新制是绿色 added，覆盖已有卡是紫色 overwritten（此前两者同绿，用户分不出）。
        // 带音频缺失提示 / 附带提醒的成功是 addedWithWarning：关掉「制卡成功提示」也照样弹。
        status: hasAudioWarning || hasNotice
            ? MineToastStatus.addedWithWarning
            : overwrite
            ? MineToastStatus.overwritten
            : MineToastStatus.added,
      );
    case MineResult.duplicate:
      return (
        message: t.card_duplicate,
        detail: t.card_notice_detail_not_exported,
        success: false,
        record: false,
        status: MineToastStatus.duplicate,
      );
    case MineResult.notConfigured:
      return (
        message: t.card_export_not_configured,
        detail: null,
        success: false,
        record: false,
        status: MineToastStatus.failed,
      );
    case MineResult.queued:
      // 卡已经冻结进待发队列（媒体都拷走了），对用户而言「收下了」：清草稿、画 ✓、
      // 计入制卡统计与句子历史，与成功同待遇；toast 用蓝色说明它还没进 Anki。
      // 代价：补发时若被 Anki 判重复，统计会多算这一张——可接受。
      // deckName 非空 = 进的是 Fushi 复习的后台写入队列（不是等着发往 Anki 的待发卡片），
      // 稍后就写进这个牌组（见 MineOutcome.queued）。
      // notice 非空 = 这张卡在等的不是后端可达（去向还没选，见 MineOutcome.queued），原样说明。
      final String? queuedDeck = outcome.deckName;
      final String? queuedNotice = outcome.notice;
      return (
        message: queuedNotice != null && queuedNotice.isNotEmpty
            ? queuedNotice
            : queuedDeck == null
            ? t.anki_pending_mine_queued
            : t.srs_mining_background_queued(
                deck: queuedDeck.isEmpty ? t.srs_mining_target_srs : queuedDeck,
              ),
        detail: queuedDeck == null || queuedDeck.isEmpty ? null : queuedDeck,
        success: true,
        record: !overwrite,
        status: MineToastStatus.queued,
      );
    case MineResult.error:
      return (
        message: logMineFailure(outcome),
        detail: null,
        success: false,
        record: false,
        status: MineToastStatus.failed,
      );
  }
}
