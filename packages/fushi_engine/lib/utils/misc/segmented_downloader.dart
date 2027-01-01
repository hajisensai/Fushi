import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_engine/utils/misc/download_plan.dart';
import 'package:fushi_engine/utils/misc/source_speed_ledger.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';

/// 打开一次请求。与 [ResumableDownloadOpen] 同形（复用 [ResumableDownloadResponse]），
/// 让单流与分片两条路共享同一套注入点和测试替身。
typedef SegmentedDownloadOpen = ResumableDownloadOpen;

/// 已收字节 / 总字节。
typedef SegmentedDownloadProgress = void Function(int received, int total);

/// 用户主动取消。与真实失败区分开：取消不重试、不删半截（下次可续）。
class SegmentedDownloadCancelledException implements Exception {
  const SegmentedDownloadCancelledException();
  @override
  String toString() => 'SegmentedDownloadCancelledException';
}

/// 下到一半服务端换了包：带 `If-Range` 的续传 / 分片请求回了 200（校验子对不上）。
/// 已收的字节属于旧包，整份作废；换哪个来源都一样，不重试。
class SegmentedDownloadResourceChangedException implements Exception {
  const SegmentedDownloadResourceChangedException(this.url);
  final String url;
  @override
  String toString() => 'SegmentedDownloadResourceChangedException($url)';
}

/// 探针结论：来源支持 Range，且给出了总长 / 校验子（见 [probeDownloadSources]）。
class RangedDownloadProbe {
  const RangedDownloadProbe({required this.totalBytes, this.validator});

  /// `Content-Range: bytes 0-0/<total>` 的总长；服务端给 `*` 时为 null。
  final int? totalBytes;

  /// 可做 `If-Range` 的强校验子（ETag 或 Last-Modified）；没有 → null。
  final String? validator;
}

/// 一次来源探针的全部结论，也是 [SegmentedDownloader] 选源账本的**初始状态**：探针
/// 已经付出的首字节超时不能在分片阶段每片再付一遍（BUG-5673 复审）。
///
/// 三类来源互斥：
/// - [ranged]：回了 206，可分片；带各自的总长与校验子。
/// - [unreachable]：连不上 / 首字节超时 / 回了 200、206 以外的状态——本次下载里降档。
/// - [rangeUnsupported]：回了 200（忽略 Range）。能整包单流下，但分不了片。
///
/// 三者都不含的来源是**没探**的（更优档已有可分片来源，见 [probeDownloadSources]）。
class DownloadSourceProbeReport {
  const DownloadSourceProbeReport({
    this.ranged = const <String, RangedDownloadProbe>{},
    this.unreachable = const <String>{},
    this.rangeUnsupported = const <String>{},
  });

  final Map<String, RangedDownloadProbe> ranged;
  final Set<String> unreachable;
  final Set<String> rangeUnsupported;

  /// 各可分片来源的校验子（来源 URL → 校验子）。
  Map<String, String> get validators => <String, String>{
    for (final MapEntry<String, RangedDownloadProbe> e in ranged.entries)
      if (e.value.validator case final String v when v.isNotEmpty) e.key: v,
  };

  /// 分片阶段一开始就不该派片的来源：连不上的，加上分不了片的。
  Set<String> get unusableForSegments => <String>{
    ...unreachable,
    ...rangeUnsupported,
  };

  /// 按 [order] 找第一个可分片来源（定总长用）；没有 → null。
  String? firstRangedIn(Iterable<String> order) {
    for (final String url in order) {
      if (ranged.containsKey(url)) return url;
    }
    return null;
  }

  /// [order] 里连得上的在前、连不上的挪到末尾（各自保持原序）：单流退路不该再从
  /// 探针已判死的来源开始逐个等超时。
  List<String> reachableFirst(Iterable<String> order) => <String>[
    ...order.where((String url) => !unreachable.contains(url)),
    ...order.where(unreachable.contains),
  ];
}

/// 按偏好档**逐档并发**探针（单字节 `Range: bytes=0-0`）：同一档的来源一起探，每个
/// 来源最多付一次首字节超时；这一档有来源回 206 就停，不再惊动更差的档——钉住的来源
/// 健康时别的候选连探针都不发，中转镜像只在首选来源全连不上时才被探（用户
/// 2026-10-18）。[sourcePreference] 未列出的来源按 0 档。
///
/// 只读一个字节：`bytes=0-` 会把整包当开放区间返回，丢弃 body 就等于整包白下
/// （BUG-534）。
Future<DownloadSourceProbeReport> probeDownloadSources({
  required ResumableDownloadOpen open,
  required List<String> urls,
  Map<String, int> sourcePreference = const <String, int>{},
  Duration? firstByteTimeout,
}) async {
  final Map<int, List<String>> tiers = <int, List<String>>{};
  for (final String url in urls) {
    tiers.putIfAbsent(sourcePreference[url] ?? 0, () => <String>[]).add(url);
  }
  final List<int> order = tiers.keys.toList()..sort();
  final Map<String, RangedDownloadProbe> ranged =
      <String, RangedDownloadProbe>{};
  final Set<String> unreachable = <String>{};
  final Set<String> rangeUnsupported = <String>{};
  for (final int tier in order) {
    final List<String> tierUrls = tiers[tier]!;
    final List<_ProbeOutcome> outcomes = await Future.wait<_ProbeOutcome>(
      tierUrls.map(
        (String url) => _probeOne(
          open: open,
          uri: Uri.parse(url),
          firstByteTimeout: firstByteTimeout,
        ),
      ),
    );
    for (int i = 0; i < tierUrls.length; i++) {
      final String url = tierUrls[i];
      switch (outcomes[i]) {
        case _ProbeRanged(:final RangedDownloadProbe probe):
          ranged[url] = probe;
        case _ProbeUnreachable():
          unreachable.add(url);
        case _ProbeRangeUnsupported():
          rangeUnsupported.add(url);
      }
    }
    if (ranged.isNotEmpty) break;
  }
  return DownloadSourceProbeReport(
    ranged: ranged,
    unreachable: unreachable,
    rangeUnsupported: rangeUnsupported,
  );
}

sealed class _ProbeOutcome {
  const _ProbeOutcome();
}

final class _ProbeRanged extends _ProbeOutcome {
  const _ProbeRanged(this.probe);
  final RangedDownloadProbe probe;
}

final class _ProbeUnreachable extends _ProbeOutcome {
  const _ProbeUnreachable();
}

final class _ProbeRangeUnsupported extends _ProbeOutcome {
  const _ProbeRangeUnsupported();
}

Future<_ProbeOutcome> _probeOne({
  required ResumableDownloadOpen open,
  required Uri uri,
  Duration? firstByteTimeout,
}) async {
  final ResumableDownloadResponse response;
  try {
    response = await awaitResumableResponse(
      open(uri, <String, String>{HttpHeaders.rangeHeader: 'bytes=0-0'}),
      firstByteTimeout,
    );
  } catch (_) {
    return const _ProbeUnreachable();
  }
  final int status = response.statusCode;
  if (status != HttpStatus.partialContent) {
    await discardResumableResponse(response);
    return status == HttpStatus.ok
        ? const _ProbeRangeUnsupported()
        : const _ProbeUnreachable();
  }
  try {
    await response.stream.drain<void>();
  } catch (_) {
    return const _ProbeUnreachable();
  }
  return _ProbeRanged(
    RangedDownloadProbe(
      totalBytes: contentRangeTotalOf(
        response.header(HttpHeaders.contentRangeHeader),
      ),
      validator: rangeValidatorOf(response),
    ),
  );
}

/// `Content-Range: bytes <a>-<b>/<total>` 的总长；`*` / 缺失 / 畸形 → null。
int? contentRangeTotalOf(String? value) {
  if (value == null) return null;
  final RegExpMatch? match = RegExp(
    r'^bytes\s+\d+-\d+/(\d+|\*)$',
  ).firstMatch(value.trim());
  if (match == null) return null;
  final String total = match.group(1)!;
  return total == '*' ? null : int.tryParse(total);
}

/// 响应里可做 `If-Range` 的校验子：强 ETag 优先，其次 Last-Modified。弱 ETag
/// （`W/"…"`）按 RFC 9110 不能用于 If-Range（服务器必须回整包 200），跳过。
String? rangeValidatorOf(ResumableDownloadResponse response) {
  final String? etag = response.header(HttpHeaders.etagHeader)?.trim();
  if (etag != null && etag.isNotEmpty && !etag.startsWith('W/')) return etag;
  final String? lastModified = response
      .header(HttpHeaders.lastModifiedHeader)
      ?.trim();
  return lastModified == null || lastModified.isEmpty ? null : lastModified;
}

/// 某一片把所有来源都试完仍拿不到。
class SegmentedDownloadPartException implements Exception {
  const SegmentedDownloadPartException(
    this.partIndex,
    this.cause, {
    this.sourcesUnusable = false,
  });
  final int partIndex;
  final Object cause;

  /// 每次尝试都是来源**答了但分不了片**（[SegmentedDownloadSourceUnusableException]），
  /// 换成整包单流才可能成功。false = 至少有一次是网络不通 / 超时 / 限流：已收的片仍然
  /// 有效，调用方应保留进度等下次续传，不能当「不支持分片」丢掉重下。
  final bool sourcesUnusable;
  @override
  String toString() =>
      'SegmentedDownloadPartException(片 #$partIndex 全部来源失败: $cause)';
}

/// 来源答复了，但这个答复取不出要的那一片：忽略 Range、Content-Range 不对、状态码
/// 明确拒绝、正文比声明的短。与连不上 / 超时 / 限流（408、429、5xx）区分开——后者
/// 过一会儿就好，不说明来源分不了片。
class SegmentedDownloadSourceUnusableException extends HttpException {
  const SegmentedDownloadSourceUnusableException(super.message, {super.uri});
}

/// 分片并发下载器：把 [DownloadPlan] 的每一片并发取回，按各自偏移写进**同一个**
/// 预分配的 `.part` 文件，全部完成并校验后原子改名为 [destination]。
///
/// ## 为什么不是「分卷压缩」
///
/// 分卷（`.zip.001`）下完必须再解出一个完整包才能导入，落地要 2× 磁盘——9.5 GB 的包
/// 在手机上就是 19 GB。按**字节**分片则是并发写进同一个目标文件，下完即是原封不动的
/// 原文件，消费端（备份导入）一行不用改，磁盘只要 1×。
///
/// ## 断点与换包
///
/// 每片的已收字节记在 [progressFile]，跨进程可续。服务端换包由两道闸拦住：进度文件
/// 记了计划的 `version`/`totalBytes`/`sha256`，对不上直接清空重来；续传请求还带
/// `If-Range`，服务器自己会把过期断点降级成 200（本类据此丢弃该片重下），不会拼出
/// 一个下完 9.5 GB 才在 sha256 上发现是坏的包。
///
/// ## 慢连接重连
///
/// 一直有数据、但明显慢于其它连接的那条会被断开重连，已收字节保留（见
/// [_SlowConnectionDetector]）。[bodyTimeout] 只管完全没数据的情况。
///
/// ## 取够就断
///
/// 一片取到 [DownloadPart.length] 字节就跳出 `await for`（取消订阅断连），绝不把整包
/// 读完——否则一个忽略 Range 的服务器会让每一片都去下整个 9.5 GB。
class SegmentedDownloader {
  SegmentedDownloader({
    required this.plan,
    required this.destination,
    required this.partFile,
    required this.progressFile,
    required this.open,
    this.concurrency = kDefaultDownloadConcurrency,
    this.maxAttemptsPerPart = 3,
    this.onProgress,
    this.bodyTimeout,
    this.firstByteTimeout,
    this.isCancelled,
    this.flushInterval = kDefaultFlushInterval,
    this.retryBackoff,
    this.sourceProbe = const DownloadSourceProbeReport(),
    this.onSourcePicked,
    Duration Function()? monotonicClock,
  }) : _now = monotonicClock ?? _realMonotonicNow,
       assert(concurrency > 0, 'concurrency 必须为正'),
       assert(maxAttemptsPerPart > 0, 'maxAttemptsPerPart 必须为正');

  /// 并发段数默认值：国内下 CF 单连接常被限速，多连接叠加是主要提速手段；再大对
  /// 移动端内存/CDN 都不友好。
  static const int kDefaultDownloadConcurrency = 8;

  /// 每写满这么多字节就 flush 一次并落一次进度（崩溃最多丢这么多）。
  static const int kDefaultFlushInterval = 8 * 1024 * 1024;

  /// [progressFile] 里是否记着已收到的字节：决定失败后该保留进度还是可以换条路重来。
  static Future<bool> hasSavedProgress(File progressFile) async {
    try {
      if (!await progressFile.exists()) return false;
      final Object? decoded = json.decode(await progressFile.readAsString());
      return decoded is Map<String, dynamic> &&
          decoded['parts'] is Map<String, dynamic> &&
          (decoded['parts'] as Map<String, dynamic>).isNotEmpty;
    } catch (_) {
      return false; // 读不出来的进度也续不上，等同没有。
    }
  }

  final DownloadPlan plan;
  final File destination;
  final File partFile;
  final File progressFile;
  final SegmentedDownloadOpen open;
  final int concurrency;
  final int maxAttemptsPerPart;
  final SegmentedDownloadProgress? onProgress;

  /// 两个数据块之间的最大间隔（不是整片总时长）。
  final Duration? bodyTimeout;

  /// 首字节（连接 + 响应头）预算。
  final Duration? firstByteTimeout;

  /// 取消判定；返回 true 时正在跑的片尽快退出，半截保留供下次续传。
  final bool Function()? isCancelled;

  final int flushInterval;

  /// 第 [attempt] 次失败后等多久再试下一个来源。默认指数退避（1s / 2s / 4s…，
  /// 上限 30s）：移动网络抖动时背靠背重试三次基本是三次一起失败，退避才有意义。
  /// 单测注入 [Duration.zero] 免得空等。
  final Duration Function(int attempt)? retryBackoff;

  /// 调用方已经做过的来源探针（[probeDownloadSources]），是选源账本与校验子的初始
  /// 状态，不是参考信息：
  /// - 可分片来源的校验子：对该来源从第一个请求起带 `If-Range`，各片同认一个版本；
  ///   进度文件里记的同一来源校验子与它不同 = 服务端换包，旧进度整份作废。
  /// - 连不上 / 分不了片的来源：账本一开始就把它们记成本次下载不可达，片不再派过去
  ///   逐片撞首字节超时（该来源后来有片成功才恢复，见 [SourceSpeedLedger]）。
  final DownloadSourceProbeReport sourceProbe;

  /// 每次给一片选定来源时回调（来源 URL）：多来源下载的诊断（「正在从哪儿下」）用。
  final void Function(String url)? onSourcePicked;

  /// 单调时钟：返回某个固定起点以来经过的时长，只用来量每片的传输耗时（喂给
  /// [SourceSpeedLedger] 的吞吐样本）。默认是进程内一块常驻的真实 [Stopwatch]。
  ///
  /// 可注入是为了让「按实测吞吐派活」能被确定性地测：测试用虚拟网络时间驱动，每片
  /// 耗时精确已知；量真实墙钟的话，CI runner 一忙，快源的写盘耗时就能和慢源的网络
  /// 延迟混成同一量级，派活结论随调度漂移。
  final Duration Function() _now;

  static final Stopwatch _realMonotonic = Stopwatch()..start();

  static Duration _realMonotonicNow() => _realMonotonic.elapsed;

  static Duration _defaultBackoff(int attempt) {
    final int seconds = 1 << (attempt > 4 ? 4 : attempt);
    return Duration(seconds: seconds > 30 ? 30 : seconds);
  }

  late RandomAccessFile _raf;
  final _AsyncLock _ioLock = _AsyncLock();
  late _ProgressStore _store;
  int _receivedTotal = 0;

  /// [_receivedTotal] 到过的最大值：「这段时间里整包有没有前进」的唯一判据。用峰值
  /// 而不是现值，坏片清零重下的字节不算前进。
  int _peakReceived = 0;

  /// 某片彻底拿不到、整包注定完不成：其余 worker 尽快退出，不再烧流量。
  bool _aborted = false;

  /// 各来源的校验子（来源 URL → 强 ETag / Last-Modified）。按来源分开记：不同镜像
  /// 的 ETag 本来就不同，拿 A 的校验子去 B 做 If-Range 只会被当成换包。
  final Map<String, String> _validators = <String, String>{};

  final _SlowConnectionDetector _slowDetector = _SlowConnectionDetector();

  Future<File> download() async {
    if (await destination.exists()) return destination;
    await partFile.parent.create(recursive: true);

    _store = await _ProgressStore.load(progressFile, plan);
    final Map<String, String> probedValidators = sourceProbe.validators;
    final bool changedSinceLastRun = probedValidators.entries.any((
      MapEntry<String, String> e,
    ) {
      final String? stored = _store.validators[e.key];
      return stored != null && stored != e.value;
    });
    if (changedSinceLastRun) {
      // 上次记下的校验子与这次探到的不同：服务端换包，半截属于旧包。
      _store = _ProgressStore.empty();
      await _deleteQuietly(partFile);
      await _deleteQuietly(progressFile);
    }
    _validators
      ..addAll(_store.validators)
      ..addAll(probedValidators);
    for (final String url in sourceProbe.unusableForSegments) {
      _ledger.recordFailure(url, kind: DownloadSourceFailure.unreachable);
    }
    await _preparePartFile();
    _receivedTotal = _store.receivedTotal(plan);
    // 续不上的旧进度（版本 / 切法变了、读不出来）当场删掉：留着的话 [hasSavedProgress]
    // 会把它当成「已经收到过字节」，调用方于是一直不肯改走单流。
    if (_receivedTotal == 0) await _deleteQuietly(progressFile);
    _peakReceived = _receivedTotal;
    onProgress?.call(_receivedTotal, plan.totalBytes);

    final List<DownloadPart> pending = plan.parts
        .where((DownloadPart p) => _store.receivedOf(p.index) < p.length)
        .toList();

    if (pending.isNotEmpty) {
      _raf = await _openPartFile();
      bool resourceChanged = false;
      try {
        await _runWorkers(pending);
      } on SegmentedDownloadResourceChangedException {
        resourceChanged = true;
        rethrow;
      } finally {
        try {
          await _raf.flush();
        } catch (_) {
          // flush 失败不能盖住上面真正的错误；下面 close 仍要跑。
        }
        await _raf.close();
        if (resourceChanged) {
          // 换包：半截与进度都属于旧包，留着只会让下次续出一个坏包。
          await _deleteQuietly(partFile);
          await _deleteQuietly(progressFile);
        }
      }
    }

    await _verifyOrThrow();
    return _promote();
  }

  // ── 文件准备 ────────────────────────────────────────────────────────

  /// 确保 `.part` 存在且长度**恰好**是 totalBytes（预分配）。空间不够就在这里当场
  /// 失败，而不是下到 90% 才写不进去。
  Future<void> _preparePartFile() async {
    final bool exists = await partFile.exists();
    if (!exists) {
      final RandomAccessFile raf = await partFile.open(mode: FileMode.write);
      try {
        await raf.truncate(plan.totalBytes);
      } finally {
        await raf.close();
      }
      return;
    }
    final int length = await partFile.length();
    if (length == plan.totalBytes) return;
    final RandomAccessFile raf = await partFile.open(mode: FileMode.append);
    try {
      await raf.truncate(plan.totalBytes);
    } finally {
      await raf.close();
    }
  }

  /// 以 append 模式打开做随机写：`write` 会截断已下内容，只有 `append` 既不截断又能
  /// `setPosition` 随机写。该语义由 `segmented_downloader_test.dart` 的平台守卫钉住
  /// （某平台若按 `O_APPEND` 强制追加，测试当场红，而不是把 9.5 GB 写成乱序垃圾）。
  Future<RandomAccessFile> _openPartFile() =>
      partFile.open(mode: FileMode.append);

  // ── 并发调度 ────────────────────────────────────────────────────────

  /// 一片试满 [maxAttemptsPerPart] 次仍失败，不等于整包失败：只要这段时间里整包还在
  /// 前进（别的片在收字节，或本片自己收到过），就说明网络是通的，把它排回队尾再来。
  /// 整整一轮一个字节都没收到才算失败。每次重排都对应真实前进，所以必然终止。
  ///
  /// 来源分不了片、片摘要不符不重排：再等也不会变好。
  Future<void> _runWorkers(List<DownloadPart> pending) async {
    final Queue<DownloadPart> queue = Queue<DownloadPart>.of(pending);
    final Map<int, int> failedAttempts = <int, int>{};

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (_aborted) return;
        _throwIfCancelled();
        final DownloadPart part = queue.removeFirst();
        final int peakBefore = _peakReceived;
        final int priorAttempts = failedAttempts[part.index] ?? 0;
        try {
          await _fetchPart(part, priorAttempts: priorAttempts);
        } on SegmentedDownloadPartException catch (e) {
          if (!_aborted &&
              !e.sourcesUnusable &&
              e.cause is! ResumableDownloadIntegrityException &&
              _peakReceived > peakBefore) {
            failedAttempts[part.index] = priorAttempts + maxAttemptsPerPart;
            queue.addLast(part);
            continue;
          }
          _aborted = true;
          queue.clear();
          rethrow;
        } catch (_) {
          _aborted = true;
          queue.clear();
          rethrow;
        }
      }
    }

    final int workerCount = math.min(concurrency, pending.length);
    // 不 eagerError：等全部 worker 停下（之后要关文件）才以先到的那个错误结束。
    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
  }

  /// 各来源的实测吞吐账本，也是选源的唯一依据（见 [SourceSpeedLedger]）。
  ///
  /// 采样门槛跟着**最小的那片**走（半片），不写死字节数：门槛高于片长的话每个样本都
  /// 会被丢掉，账本永远停在「谁都没测过」，选源退化成轮转——正是要修掉的那个行为。
  late final SourceSpeedLedger _ledger = SourceSpeedLedger(
    minSampleBytes: math.max(
      1,
      math.min(
        1 << 20,
        plan.parts.fold<int>(
              plan.totalBytes,
              (int least, DownloadPart p) => math.min(least, p.length),
            ) ~/
            2,
      ),
    ),
  );

  /// 单来源在飞上限：让快来源多拿片，但留得下另外几家的采样与带宽。
  late final int _perSourceLimit = SourceSpeedLedger.perSourceLimitFor(
    concurrency: concurrency,
    sourceCount: plan.parts.fold<int>(
      1,
      (int most, DownloadPart p) => math.max(most, p.sources.length),
    ),
  );

  /// 取一片：按**当前实测最快**的来源取，失败就换一家，直到取到或试满
  /// [maxAttemptsPerPart] 次。
  ///
  /// 这里以前是 `part.sources[(part.index + attempt) % 来源数]`——片和源静态绑定，
  /// 于是每个来源固定分到 1/N 的片，整包时长由**最慢**的那家决定，快的那家把自己
  /// 那份下完就空转。选源改成运行时决策之后，快来源自然承担更多片。
  ///
  /// [priorAttempts] 是本片前几轮已失败的次数（见 [_runWorkers] 的重排）：退避从那里
  /// 接着涨，不会每轮都从最短间隔重新轰炸来源。
  Future<void> _fetchPart(DownloadPart part, {int priorAttempts = 0}) async {
    if (priorAttempts > 0) await _backOff(priorAttempts - 1);
    Object? lastError;
    StackTrace? lastStack;
    bool sourcesUnusable = true;
    final Set<String> failedHere = <String>{};
    int attempt = 0;
    while (attempt < maxAttemptsPerPart) {
      _throwIfCancelled();
      final DownloadSource source = _ledger.pick(
        part.sources,
        perSourceLimit: _perSourceLimit,
        exclude: failedHere,
      );
      onSourcePicked?.call(source.url);
      // 本次净增字节。切片来源被服务端忽略 Range 时（200，见 _fetchPartFrom）实际
      // 传输量比这个大，吞吐会被略微低估——罕见路径，不值得为它把字节数一路回传。
      final int before = _store.receivedOf(part.index);
      final Duration startedAt = _now();
      final _AttemptPhase phase = _AttemptPhase();
      try {
        await _fetchPartFrom(part, source, phase);
        _ledger.recordSuccess(
          source.url,
          bytes: part.length - before,
          elapsed: _now() - startedAt,
        );
        return;
      } on SegmentedDownloadCancelledException {
        rethrow;
      } on SegmentedDownloadResourceChangedException {
        rethrow;
      } on _SlowConnectionException {
        // 不是失败：不占尝试次数、不退避、不冷却来源，从断点换一条连接接着下。低速样本
        // 照记，有别的来源时下一次自然派给更快的那家。
        _ledger.recordSuccess(
          source.url,
          bytes: _store.receivedOf(part.index) - before,
          elapsed: _now() - startedAt,
        );
      } on Exception catch (e, st) {
        lastError = e;
        lastStack = st;
        sourcesUnusable =
            sourcesUnusable && e is SegmentedDownloadSourceUnusableException;
        // 超时 / 连接异常的文本不含请求地址，来源挂在异常上供展示点读（BUG-5995）。
        tagDownloadFailure(
          e,
          DownloadFailureOrigin.fromUrls(<String>[
            source.url,
          ], fileName: destination.uri.pathSegments.lastOrNull),
        );
        // 账本是**跨片**的：这家挂了，别的片也别再撞上去。上层的 backoff 只管本片。
        // 两类失败代价不同：还没开始收 body 就失败（连不上 / 首字节超时 / 状态或
        // Content-Range 不对）下次多半还是要白等一个超时，本次下载里降档；收到一半
        // 断流只是传输抖动，短冷却后照常派片。
        _ledger.recordFailure(
          source.url,
          kind: phase.streaming
              ? DownloadSourceFailure.interrupted
              : DownloadSourceFailure.unreachable,
        );
        failedHere.add(source.url);
        if (attempt + 1 < maxAttemptsPerPart) {
          await _backOff(priorAttempts + attempt);
        }
        attempt += 1;
      } finally {
        _ledger.release(source.url);
      }
    }
    Error.throwWithStackTrace(
      SegmentedDownloadPartException(
        part.index,
        lastError!,
        sourcesUnusable: sourcesUnusable,
      ),
      lastStack!,
    );
  }

  Future<void> _backOff(int attempt) async {
    final Duration wait = (retryBackoff ?? _defaultBackoff)(attempt);
    if (wait <= Duration.zero) return;
    await Future<void>.delayed(wait);
    _throwIfCancelled();
  }

  Future<void> _fetchPartFrom(
    DownloadPart part,
    DownloadSource source,
    _AttemptPhase phase,
  ) async {
    int done = _store.receivedOf(part.index);
    if (done >= part.length) return;

    final int start = source.remoteOffset + done;
    final int end = source.remoteOffset + part.length - 1;
    final Map<String, String> headers = <String, String>{
      HttpHeaders.rangeHeader: 'bytes=$start-$end',
    };
    // 校验子一旦已知，每个请求都带 If-Range：各片必须出自同一个版本的包，否则拼出来的
    // 文件只会在最后的 sha256 上（或没有 sha256 时根本不会）被发现是坏的。
    final String? validator = _validators[source.url];
    final bool sentIfRange = validator != null && validator.isNotEmpty;
    if (sentIfRange) {
      headers[HttpHeaders.ifRangeHeader] = validator;
    }

    // 首字节超时同时接管那次请求：晚到的响应立刻断开，不留孤儿连接。
    final ResumableDownloadResponse response = await awaitResumableResponse(
      open(Uri.parse(source.url), headers),
      firstByteTimeout,
    );

    if (response.statusCode == HttpStatus.partialContent) {
      // 206 必须带可解析的 Content-Range（RFC 9110）。缺了或看不懂就**不猜**——
      // 猜错就是把别处的字节写进本片偏移，最后只体现为一个 sha256 不符的坏包。
      final int? gotStart = _contentRangeStart(
        response.header(HttpHeaders.contentRangeHeader),
      );
      if (gotStart != start) {
        await _abort(response);
        throw SegmentedDownloadSourceUnusableException(
          'content-range 起点不符：要 $start 实到 $gotStart',
          uri: Uri.parse(source.url),
        );
      }
    } else if (response.statusCode == HttpStatus.ok && sentIfRange) {
      // If-Range 对不上：服务端换包了。
      await _abort(response);
      throw SegmentedDownloadResourceChangedException(source.url);
    } else if (response.statusCode == HttpStatus.ok) {
      // 服务器忽略了 Range，body 从**资源第 0 字节**开始。
      if (source.remoteOffset != 0) {
        // 整包来源：这条 body 是整个包，不是本片。绝不能消费（会下满 9.5 GB），
        // 直接断连换下一个来源。
        await _abort(response);
        throw SegmentedDownloadSourceUnusableException(
          '来源忽略 Range，整包来源无法定位片 #${part.index}',
          uri: Uri.parse(source.url),
        );
      }
      // 切片来源：body 就是本片，从头重写（旧的半截作废）。
      done = 0;
      await _ioLock.run(() async {
        _receivedTotal -= _store.receivedOf(part.index);
        _store.setReceived(part.index, 0);
      });
    } else {
      await _abort(response);
      final int status = response.statusCode;
      final String message = 'download failed ($status)';
      final Uri uri = Uri.parse(source.url);
      final bool temporary =
          status == HttpStatus.requestTimeout ||
          status == HttpStatus.tooManyRequests ||
          status >= HttpStatus.internalServerError;
      throw temporary
          ? HttpException(message, uri: uri)
          : SegmentedDownloadSourceUnusableException(message, uri: uri);
    }

    final String? captured = rangeValidatorOf(response);
    if (captured != null) _validators.putIfAbsent(source.url, () => captured);

    phase.streaming = true;
    await _consumePart(part: part, response: response, alreadyDone: done);
  }

  /// 消费一片的 body：边写盘边算摘要，取够 [DownloadPart.length] 立刻跳出。
  Future<void> _consumePart({
    required DownloadPart part,
    required ResumableDownloadResponse response,
    required int alreadyDone,
  }) async {
    final String? expected = part.sha256;
    FfcSha256Hasher? hasher;
    try {
      if (expected != null) {
        hasher = FfcSha256Hasher.create();
        if (alreadyDone > 0) {
          await _seedHasher(hasher, part, alreadyDone);
        }
      }

      int written = alreadyDone;
      int sinceFlush = 0;
      final Duration bodyStartedAt = _now();
      _slowDetector.start(part.index, bodyStartedAt);

      Stream<List<int>> body = response.stream;
      if (bodyTimeout != null) body = body.timeout(bodyTimeout!);

      // 断流 / 超时也把已写的前缀记成已收：这些字节出自校验过起点的 206，是有效数据。
      // 不记的话 [_receivedTotal] 已经加过它们，重试从头再写一遍就会重复计数（进度
      // 超过 100%），还白白重下已到手的部分。
      try {
        await for (final List<int> chunk in body) {
          if (_aborted || (isCancelled?.call() ?? false)) {
            await _flushAndPersist(part.index, written);
            throw const SegmentedDownloadCancelledException();
          }
          if (chunk.isEmpty) continue;
          // 服务器多给了就只取够（忽略 Range 的 200 会一路送到文件末尾）。
          final int take = math.min(chunk.length, part.length - written);
          if (take <= 0) break;

          final int writeAt = part.offset + written;
          await _ioLock.run(() async {
            await _raf.setPosition(writeAt);
            await _raf.writeFrom(chunk, 0, take);
          });
          hasher?.addSlice(chunk, 0, take);

          written += take;
          sinceFlush += take;
          _receivedTotal += take;
          _peakReceived = math.max(_peakReceived, _receivedTotal);
          onProgress?.call(_receivedTotal, plan.totalBytes);

          if (sinceFlush >= flushInterval) {
            await _flushAndPersist(part.index, written);
            sinceFlush = 0;
          }
          if (written >= part.length) break; // 取够就断连，不读整包
          if (_slowDetector.shouldReconnect(
            part.index,
            bytes: take,
            remaining: part.length - written,
            now: _now(),
          )) {
            throw const _SlowConnectionException();
          }
        }
      } on SegmentedDownloadCancelledException {
        rethrow;
      } catch (_) {
        await _flushAndPersist(part.index, written);
        rethrow;
      }

      if (written < part.length) {
        await _flushAndPersist(part.index, written);
        throw SegmentedDownloadSourceUnusableException(
          '片 #${part.index} 提前结束：$written / ${part.length}',
        );
      }

      if (expected != null) {
        final String actual = hasher!.finishHex();
        if (actual != expected) {
          // 坏片不留：已收清零，下次重下这一片（整包其余片不受影响）。
          await _ioLock.run(() async {
            _receivedTotal -= _store.receivedOf(part.index);
            _store.setReceived(part.index, 0);
          });
          await _store.persist(progressFile, plan, _validators);
          throw ResumableDownloadIntegrityException(
            '片 #${part.index} sha256 不符：得 $actual 期望 $expected',
          );
        }
      }

      await _flushAndPersist(part.index, written);
      _slowDetector.recordFinished(
        bytes: written - alreadyDone,
        elapsed: _now() - bodyStartedAt,
      );
    } finally {
      _slowDetector.stop(part.index);
      hasher?.close();
    }
  }

  /// 续传时把已落盘的前缀喂给摘要器，免得为了校验再整片重读一遍。
  Future<void> _seedHasher(
    FfcSha256Hasher hasher,
    DownloadPart part,
    int prefixLength,
  ) async {
    final RandomAccessFile reader = await partFile.open(mode: FileMode.read);
    try {
      await reader.setPosition(part.offset);
      int remaining = prefixLength;
      while (remaining > 0) {
        final int want = math.min(hasher.bufferSize, remaining);
        final int count = await reader.readInto(hasher.buffer, 0, want);
        if (count == 0) {
          throw ResumableDownloadIntegrityException(
            '片 #${part.index} 前缀读取提前结束',
          );
        }
        hasher.update(count);
        remaining -= count;
      }
    } finally {
      await reader.close();
    }
  }

  Future<void> _flushAndPersist(int partIndex, int received) async {
    await _ioLock.run(() async {
      await _raf.flush();
      _store.setReceived(partIndex, received);
    });
    await _store.persist(progressFile, plan, _validators);
  }

  /// 断开一条不要的响应流：**不能**用 `drain`——整包来源的 body 是 9.5 GB。
  Future<void> _abort(ResumableDownloadResponse response) =>
      discardResumableResponse(response);

  /// 用户取消，或别的片已判死整包（[_aborted]；对外抛的仍是那一片的错误，它先到）。
  void _throwIfCancelled() {
    if (_aborted || (isCancelled?.call() ?? false)) {
      throw const SegmentedDownloadCancelledException();
    }
  }

  // ── 收尾 ────────────────────────────────────────────────────────────

  Future<void> _verifyOrThrow() async {
    final int length = await partFile.length();
    if (length != plan.totalBytes) {
      throw ResumableDownloadIntegrityException(
        '大小不符：得 $length 期望 ${plan.totalBytes}',
      );
    }
    final String? expected = plan.sha256;
    // 每片都验过摘要时，逐片校验已严格强于整包校验，省掉一次 9.5 GB 重读。
    if (expected == null || plan.hasPerPartDigests) return;
    final String digest = await ffcSha256File(partFile.path);
    if (digest != expected) {
      await _deleteQuietly(partFile);
      await _deleteQuietly(progressFile);
      throw ResumableDownloadIntegrityException(
        '整包 sha256 不符：得 $digest 期望 $expected',
      );
    }
  }

  Future<File> _promote() async {
    await destination.parent.create(recursive: true);
    if (await destination.exists()) await _deleteQuietly(destination);
    final File promoted = await partFile.rename(destination.path);
    await _deleteQuietly(progressFile);
    return promoted;
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // best-effort
    }
  }

  static int? _contentRangeStart(String? value) {
    if (value == null) return null;
    final RegExpMatch? match = RegExp(
      r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
    ).firstMatch(value.trim());
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }
}

/// 串行化写盘：多个片并发到达，但只有一个 [RandomAccessFile]，`setPosition` +
/// `writeFrom` 必须成对地不被打断，否则两片会写到彼此的偏移上。
///
/// 用锁而不是「每片开一个 fd」是有意的：瓶颈在网络不在盘，一把锁最笨也最不会错。
class _AsyncLock {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() body) {
    final Completer<void> gate = Completer<void>();
    final Future<void> previous = _tail;
    _tail = gate.future;
    return previous.then((_) => body()).whenComplete(gate.complete);
  }
}

/// 各片已收字节的持久化。与计划的 `version` / `totalBytes` / `sha256` 绑定：任何一项
/// 对不上说明服务端换包了，整份进度作废（而不是把新旧两个包的字节拼在一起）。
class _ProgressStore {
  _ProgressStore._(this._received, this.validators);

  factory _ProgressStore.empty() =>
      _ProgressStore._(<int, int>{}, <String, String>{});

  static const int _formatVersion = 1;

  final Map<int, int> _received;

  /// 来源 URL → 校验子。早期版本只记一个不分来源的 `validator`，读到时丢弃（只少了
  /// 一道 If-Range，换包仍由计划的 `version` / `sha256` 拦下）。
  Map<String, String> validators;

  static Future<_ProgressStore> load(File file, DownloadPlan plan) async {
    try {
      if (!await file.exists()) return _ProgressStore.empty();
      final Object? decoded = json.decode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        return _ProgressStore.empty();
      }
      if (decoded['version'] != _formatVersion ||
          decoded['totalBytes'] != plan.totalBytes ||
          decoded['planVersion'] != plan.version ||
          decoded['sha256'] != plan.sha256) {
        return _ProgressStore.empty();
      }
      // 片表签名：缺键是早期版本写的进度（按原样沿用）；有键且对不上 = 切法变了，
      // 按片序号记的已收字节会落到别的偏移上，整份作废。
      final Object? layout = decoded['layout'];
      if (layout != null && layout != plan.layoutSignature) {
        return _ProgressStore.empty();
      }
      final Object? parts = decoded['parts'];
      final Map<int, int> received = <int, int>{};
      if (parts is Map<String, dynamic>) {
        for (final MapEntry<String, dynamic> entry in parts.entries) {
          final int? index = int.tryParse(entry.key);
          final Object? value = entry.value;
          if (index == null || value is! int || value < 0) continue;
          received[index] = value;
        }
      }
      // 越界的记录（片表变了）一律丢弃，避免把已收字节记到不存在的偏移上。
      final Map<int, int> clamped = <int, int>{};
      for (final DownloadPart part in plan.parts) {
        final int? got = received[part.index];
        if (got == null || got <= 0) continue;
        clamped[part.index] = math.min(got, part.length);
      }
      final Object? rawValidators = decoded['validators'];
      final Map<String, String> validators = <String, String>{};
      if (rawValidators is Map<String, dynamic>) {
        for (final MapEntry<String, dynamic> e in rawValidators.entries) {
          final Object? v = e.value;
          if (v is String && v.isNotEmpty) validators[e.key] = v;
        }
      }
      // 旧版进度只记一个全局 `validator`（单来源时代）：一次性迁成该计划首个来源的
      // 条目，续传的第一轮请求照样带 If-Range；下次落盘只写 `validators`。
      final Object? legacyValidator = decoded['validator'];
      if (rawValidators == null &&
          legacyValidator is String &&
          legacyValidator.isNotEmpty &&
          plan.parts.isNotEmpty &&
          plan.parts.first.sources.isNotEmpty) {
        validators[plan.parts.first.sources.first.url] = legacyValidator;
      }
      return _ProgressStore._(clamped, validators);
    } catch (_) {
      return _ProgressStore.empty();
    }
  }

  /// 落盘排队：断网时各片几乎同时失败、各落一次进度，并发写同一个文件会把两份 JSON
  /// 叠在一起，读出来是坏的，整份进度作废。
  final _AsyncLock _persistLock = _AsyncLock();

  int receivedOf(int index) => _received[index] ?? 0;

  void setReceived(int index, int value) => _received[index] = value;

  int receivedTotal(DownloadPlan plan) {
    int sum = 0;
    for (final DownloadPart part in plan.parts) {
      sum += math.min(receivedOf(part.index), part.length);
    }
    return sum;
  }

  Future<void> persist(
    File file,
    DownloadPlan plan,
    Map<String, String> validators,
  ) {
    this.validators = Map<String, String>.of(validators);
    return _persistLock.run(() => _write(file, plan));
  }

  /// 先写临时文件再改名：写到一半被杀也留着上一份完整的进度。
  Future<void> _write(File file, DownloadPlan plan) async {
    try {
      await file.parent.create(recursive: true);
      final File staged = File('${file.path}.tmp');
      await staged.writeAsString(
        json.encode(<String, Object?>{
          'version': _formatVersion,
          'totalBytes': plan.totalBytes,
          'planVersion': plan.version,
          'sha256': plan.sha256,
          'layout': plan.layoutSignature,
          'validators': this.validators,
          'parts': <String, int>{
            for (final MapEntry<int, int> e in _received.entries)
              if (e.value > 0) '${e.key}': e.value,
          },
        }),
      );
      await staged.rename(file.path);
    } catch (_) {
      // 进度落盘失败只影响续传效率，不该中断正在进行的下载。
    }
  }
}

/// 这条连接明显偏慢，换一条接着下（见 [_SlowConnectionDetector]）。不出本文件。
class _SlowConnectionException implements Exception {
  const _SlowConnectionException();
}

/// 判定「这条连接该断开重连吗」。只做**相对**比较：整体网速慢时大家一起慢，重连没有
/// 用，不该触发；只有一条明显落后于别的连接，才说明问题在这条连接自己身上。
///
/// 每条连接按 [window] 量一次平均速度，低于参照速度的 1/[slowFactor] 判慢。参照取其它
/// 在飞连接的中位数；在飞的不足两条时（收尾阶段），补上最近下完的那些片的速度。
///
/// 三道限制防止白白重连：每片最多 [maxReconnectsPerPart] 次；剩余部分一个 [window] 内
/// 就能下完的不断；凑不出两个参照样本的不判。
class _SlowConnectionDetector {
  static const Duration window = Duration(seconds: 10);
  static const int slowFactor = 4;
  static const int maxReconnectsPerPart = 3;
  static const int _finishedSamples = 8;

  final Map<int, Duration> _windowStart = <int, Duration>{};
  final Map<int, int> _windowBytes = <int, int>{};

  /// 在飞连接（片序号 → 最近一个窗口的字节/秒）。
  final Map<int, double> _live = <int, double>{};
  final Queue<double> _finished = Queue<double>();
  final Map<int, int> _reconnects = <int, int>{};

  void start(int part, Duration now) {
    _windowStart[part] = now;
    _windowBytes[part] = 0;
  }

  void stop(int part) {
    _windowStart.remove(part);
    _windowBytes.remove(part);
    _live.remove(part);
  }

  void recordFinished({required int bytes, required Duration elapsed}) {
    if (bytes <= 0 || elapsed <= Duration.zero) return;
    _finished.addLast(_speed(bytes, elapsed));
    if (_finished.length > _finishedSamples) _finished.removeFirst();
  }

  bool shouldReconnect(
    int part, {
    required int bytes,
    required int remaining,
    required Duration now,
  }) {
    final int total = _windowBytes[part]! + bytes;
    final Duration elapsed = now - _windowStart[part]!;
    if (elapsed < window) {
      _windowBytes[part] = total;
      return false;
    }
    final double speed = _speed(total, elapsed);
    _live[part] = speed;
    start(part, now);

    final double? reference = _referenceFor(part);
    if (reference == null || speed * slowFactor >= reference) return false;
    if (remaining <= speed * window.inSeconds) return false;
    final int reconnects = _reconnects[part] ?? 0;
    if (reconnects >= maxReconnectsPerPart) return false;
    _reconnects[part] = reconnects + 1;
    return true;
  }

  double? _referenceFor(int part) {
    final List<double> samples = <double>[
      for (final MapEntry<int, double> e in _live.entries)
        if (e.key != part) e.value,
    ];
    if (samples.length < 2) samples.addAll(_finished);
    if (samples.length < 2) return null;
    samples.sort();
    // 偶数个取偏低的那个：宁可少断，不误断。
    return samples[(samples.length - 1) ~/ 2];
  }

  static double _speed(int bytes, Duration elapsed) =>
      bytes * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
}

/// 一次取片尝试走到了哪一步：失败时据此区分「连不上」与「传到一半断了」
/// （见 [DownloadSourceFailure]）。
class _AttemptPhase {
  /// 已经验过响应、开始收 body。
  bool streaming = false;
}
