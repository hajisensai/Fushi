import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../algorithm.dart';
import '../fsrs_engine.dart';
import 'fushi_fsrs_bindings.dart';
import 'fushi_fsrs_library.dart';

/// [FsrsEngine] 的唯一生产实现：native/fushi_fsrs（fsrs-rs）的 FFI 绑定。
///
/// 请求 / 响应走 JSON（见 lib.rs 的 `dispatch`），参数优化 / 评估的训练集走打包的 TypedData
/// （[SrsFsrsTrainingSet]，见 lib.rs 的 `ffsrs_fit`）；原生侧报的错误（参数不合法、数据不足、
/// 被取消、panic）一律转成 [SrsFsrsException]。所有调用都是同步阻塞的，参数优化 /
/// 外样本评估请放后台 isolate：别的 isolate 用 [FfiFsrsEngine.create] 自己再建一个
/// 引擎（同一个库，各 isolate 各自 open），取消 / 进度通道用
/// [NativeSrsOptimizerControl.fromAddress] 共享。
class FfiFsrsEngine implements FsrsBatchEngine {
  FfiFsrsEngine(this.library);

  /// 按 [FushiFsrs] 的定位规则加载原生库并建引擎（[libraryPath] 只试这一个）；加载不了抛
  /// [NativeLibraryUnavailableError]。
  static FfiFsrsEngine create({String? libraryPath}) => FfiFsrsEngine(
    libraryPath == null
        ? FushiFsrs.instance
        : FushiFsrs.load(libraryPath: libraryPath),
  );

  final FushiFsrs library;

  FushiFsrsBindings get _b => library.bindings;

  ({String rev, Set<String> known})? _version;

  /// 原生库的 `version`：当前 fsrs-rs 源码版本与本库认识的全部版本（当前版本 + 取代了的旧版本）。
  ({String rev, Set<String> known}) get _fsrsVersion {
    final ({String rev, Set<String> known})? cached = _version;
    if (cached != null) return cached;
    final Object? result = _call(<String, Object?>{'op': 'version'});
    final Object? rev = result is Map ? result['fsrsRev'] : null;
    final Object? known = result is Map ? result['knownFsrsRevs'] : null;
    if (rev is! String ||
        known is! List ||
        known.any((Object? r) => r is! String)) {
      throw SrsFsrsException('bad version response: $result');
    }
    return _version = (rev: rev, known: <String>{rev, ...known.cast<String>()});
  }

  @override
  String get fsrsRev => _fsrsVersion.rev;

  @override
  bool isKnownFsrsRev(String rev) => _fsrsVersion.known.contains(rev);

  @override
  List<double> defaultParams(SrsAlgorithm algorithm) {
    final Object? result = _call(<String, Object?>{
      'op': 'defaults',
      'algorithm': algorithm.memoryAlgorithm.wire,
    });
    final Object? params = result is Map ? result['params'] : null;
    return _doubleList(params, 'defaults');
  }

  @override
  String? validateParams(SrsAlgorithm algorithm, List<double> params) {
    try {
      _call(<String, Object?>{
        'op': 'validate',
        'algorithm': algorithm.memoryAlgorithm.wire,
        'params': params,
      });
      return null;
    } on SrsFsrsException catch (e) {
      return e.message;
    }
  }

  @override
  double retrievability({
    required SrsAlgorithm algorithm,
    required List<double> params,
    required SrsMemory memory,
    required double elapsedDays,
  }) {
    final Object? result = _call(<String, Object?>{
      'op': 'retrievability',
      'algorithm': algorithm.memoryAlgorithm.wire,
      'params': params,
      'memory': memory.toJson(),
      'elapsedDays': elapsedDays,
    });
    if (result is! num) {
      throw SrsFsrsException('bad retrievability response: $result');
    }
    return result.toDouble();
  }

  @override
  List<double> retrievabilityBatch({
    required SrsAlgorithm algorithm,
    required List<double> params,
    required List<SrsMemory> memories,
    required List<double> elapsedDays,
  }) {
    final int n = memories.length;
    if (elapsedDays.length != n) {
      throw ArgumentError('memories and elapsedDays differ in length');
    }
    final Pointer<Char> model = _encode(<String, Object?>{
      'algorithm': algorithm.memoryAlgorithm.wire,
      'params': params,
    }).toNativeUtf8().cast<Char>();
    // 五段 f32 连续放在一块：s | d | sf | elapsed | out。
    final int slots = n == 0 ? 1 : n;
    final Pointer<Float> buf = calloc<Float>(slots * 5);
    try {
      final Float32List view = buf.asTypedListOutOfLine(slots * 5);
      for (int i = 0; i < n; i++) {
        final SrsMemory m = memories[i];
        view[i] = m.stability;
        view[slots + i] = m.difficulty;
        view[2 * slots + i] = m.stabilityFast;
        view[3 * slots + i] = elapsedDays[i];
      }
      _decodeResponse(
        _b.ffsrs_retrievability_batch.fn(
          model,
          buf,
          buf + slots,
          buf + 2 * slots,
          buf + 3 * slots,
          n,
          buf + 4 * slots,
        ),
      );
      return List<double>.of(view.sublist(4 * slots, 4 * slots + n));
    } finally {
      calloc.free(buf);
      calloc.free(model);
    }
  }

  /// 参数优化（阻塞）。
  ///
  /// [control] 是 [NativeSrsOptimizerControl] 时，原生侧运行中持续读它的取消标志、写进度，
  /// 别的 isolate 调 `cancel()` 即可中止（抛 `SrsFsrsException('cancelled')`）。
  /// 其它实现无法穿过 FFI 边界，只在开始前检查一次是否已取消。
  @override
  List<double> computeParameters({
    required SrsAlgorithm algorithm,
    required SrsFsrsTrainingSet items,
    SrsOptimizerControl? control,
  }) {
    if (control != null && control.cancelled) {
      throw const SrsFsrsException('cancelled');
    }
    final Object? result = _fit(
      <String, Object?>{
        'op': 'compute_parameters',
        'algorithm': algorithm.memoryAlgorithm.wire,
      },
      items,
      control is NativeSrsOptimizerControl ? control : null,
    );
    final Object? params = result is Map ? result['params'] : null;
    return _doubleList(params, 'compute_parameters');
  }

  @override
  SrsEvaluation evaluateTimeSeries({
    required SrsAlgorithm algorithm,
    required SrsFsrsTrainingSet items,
  }) {
    final Object? result = _fit(<String, Object?>{
      'op': 'evaluate_tss',
      'algorithm': algorithm.memoryAlgorithm.wire,
    }, items);
    return _evaluation(result, 'evaluate_tss');
  }

  @override
  SrsEvaluation evaluate({
    required SrsAlgorithm algorithm,
    required List<double> params,
    required SrsFsrsTrainingSet items,
  }) {
    final Object? result = _fit(<String, Object?>{
      'op': 'evaluate',
      'algorithm': algorithm.memoryAlgorithm.wire,
      'params': params,
    }, items);
    return _evaluation(result, 'evaluate');
  }

  /// 时间序列切分的留出预测（复习统计页的校准图）：[items] 按复习时间排好序、带卡 ID；第 k 折只用之前的条目训练，
  /// 预测这一段每条作答前的可提取度。返回与条目对齐的预测（第一段与数据不够训练的折为 NaN）。阻塞，放后台
  /// isolate；[control] 的取消 / 进度与参数优化同一套。
  Float32List predictTimeSeries({
    required SrsAlgorithm algorithm,
    required SrsFsrsTrainingSet items,
    int folds = 5,
    NativeSrsOptimizerControl? control,
  }) {
    final Pointer<Float> out = calloc<Float>(_slots(items.length));
    try {
      _fit(
        <String, Object?>{
          'algorithm': algorithm.memoryAlgorithm.wire,
          'folds': folds,
        },
        items,
        control,
        out,
      );
      return Float32List.fromList(out.asTypedListOutOfLine(items.length));
    } finally {
      calloc.free(out);
    }
  }

  /// 校准图与 UM+（lib.rs `ffsrs_calibration_report`）：样本六列等长（[actual] 1 = 记住，[fsrs] NaN = 没有预测），
  /// RWKV 回放预测按日志数字 ID 配对，[scopeCards] 为空 = 全部卡。返回原生侧的结果 JSON。
  Map<String, Object?> calibrationReport({
    required Int64List cards,
    required Int64List tags,
    required Int64List ats,
    required Int64List elapsed,
    required Int64List actual,
    required Float32List fsrs,
    required Int64List rwkvTags,
    required Float32List rwkvPreds,
    required Int64List scopeCards,
    int? fromMs,
    int? toMs,
  }) {
    final int n = cards.length;
    final Pointer<Char> req = _encode(<String, Object?>{
      'from': ?fromMs,
      'to': ?toMs,
    }).toNativeUtf8().cast<Char>();
    final List<Pointer<Int64>> ints = <Pointer<Int64>>[];
    Pointer<Int64> i64(Int64List v) {
      final Pointer<Int64> p = calloc<Int64>(_slots(v.length));
      p.asTypedListOutOfLine(v.length).setAll(0, v);
      ints.add(p);
      return p;
    }

    final Pointer<Float> f = calloc<Float>(_slots(n));
    final Pointer<Float> rp = calloc<Float>(_slots(rwkvPreds.length));
    try {
      f.asTypedListOutOfLine(n).setAll(0, fsrs);
      rp.asTypedListOutOfLine(rwkvPreds.length).setAll(0, rwkvPreds);
      final Object? result = _decodeResponse(
        _b.ffsrs_calibration_report.fn(
          req,
          n,
          i64(cards),
          i64(tags),
          i64(ats),
          i64(elapsed),
          i64(actual),
          f,
          rwkvTags.length,
          i64(rwkvTags),
          rp,
          scopeCards.length,
          i64(scopeCards),
        ),
      );
      if (result is! Map) {
        throw SrsFsrsException('bad calibration response: $result');
      }
      return result.cast<String, Object?>();
    } finally {
      calloc.free(req);
      calloc.free(f);
      calloc.free(rp);
      ints.forEach(calloc.free);
    }
  }

  /// 一次 `ffsrs_fit`：请求头走 JSON（几十字节），训练集的六段 TypedData 各拷一次进原生内存。
  /// 前缀在原生侧展开，这里只有 O(总评分数) 的数据。
  Object? _fit(
    Map<String, Object?> request,
    SrsFsrsTrainingSet set, [
    NativeSrsOptimizerControl? control,
    Pointer<Float>? predictions,
  ]) {
    final Pointer<Char> req = _encode(request).toNativeUtf8().cast<Char>();
    final Int64List? ids = set.cardIds;
    // 长度为 0 时也分配 1 个元素，原生侧拿到的永远是合法指针。
    final Pointer<Uint8> ratings = calloc<Uint8>(_slots(set.ratings.length));
    final Pointer<Float> deltas = calloc<Float>(_slots(set.deltaDays.length));
    final Pointer<Uint32> offsets = calloc<Uint32>(set.cardOffsets.length);
    final Pointer<Int64> cardIds = ids == null
        ? nullptr
        : calloc<Int64>(_slots(ids.length));
    final Pointer<Uint32> itemCards = calloc<Uint32>(_slots(set.length));
    final Pointer<Uint32> itemLengths = calloc<Uint32>(_slots(set.length));
    try {
      ratings.asTypedListOutOfLine(set.ratings.length).setAll(0, set.ratings);
      deltas
          .asTypedListOutOfLine(set.deltaDays.length)
          .setAll(0, set.deltaDays);
      offsets
          .asTypedListOutOfLine(set.cardOffsets.length)
          .setAll(0, set.cardOffsets);
      if (ids != null) cardIds.asTypedListOutOfLine(ids.length).setAll(0, ids);
      itemCards.asTypedListOutOfLine(set.length).setAll(0, set.itemCards);
      itemLengths.asTypedListOutOfLine(set.length).setAll(0, set.itemLengths);
      // 留出预测（[predictTimeSeries]）与优化 / 评估同一份训练集打包，只是入口与输出缓冲区不同。
      return _decodeResponse(
        predictions == null
            ? _b.ffsrs_fit.fn(
                req,
                ratings,
                deltas,
                set.ratings.length,
                offsets,
                cardIds,
                set.cardCount,
                itemCards,
                itemLengths,
                set.length,
                control?.cancelPointer ?? nullptr,
                control?.progressPointer ?? nullptr,
              )
            : _b.ffsrs_predict_tss.fn(
                req,
                ratings,
                deltas,
                set.ratings.length,
                offsets,
                cardIds,
                set.cardCount,
                itemCards,
                itemLengths,
                set.length,
                predictions,
                control?.cancelPointer ?? nullptr,
                control?.progressPointer ?? nullptr,
              ),
      );
    } finally {
      calloc.free(req);
      calloc.free(ratings);
      calloc.free(deltas);
      calloc.free(offsets);
      if (cardIds != nullptr) calloc.free(cardIds);
      calloc.free(itemCards);
      calloc.free(itemLengths);
    }
  }

  static int _slots(int n) => n == 0 ? 1 : n;

  /// zstd 解码（.apkg 新格式的 collection.anki21b / 媒体清单 / 媒体文件）。
  ///
  /// 数据不是合法 zstd 帧时返回 null（不抛）。[library] 缺省用 [FushiFsrs.instance]。
  static Uint8List? zstdDecompress(Uint8List data, {FushiFsrs? library}) {
    final FushiFsrs lib = library ?? FushiFsrs.instance;
    final FushiFsrsBindings b = lib.bindings;
    final Pointer<Uint8> input = calloc<Uint8>(data.isEmpty ? 1 : data.length);
    final Pointer<Size> outLen = calloc<Size>();
    try {
      input.asTypedListOutOfLine(data.length).setAll(0, data);
      final Pointer<Uint8> out = b.ffsrs_zstd_decompress.fn(
        input,
        data.length,
        outLen,
      );
      if (out == nullptr) return null;
      final int len = outLen.value;
      try {
        return Uint8List.fromList(out.asTypedListOutOfLine(len));
      } finally {
        b.ffsrs_free_bytes.fn(out, len);
      }
    } finally {
      calloc.free(input);
      calloc.free(outLen);
    }
  }

  /// [path] 所在卷对本进程可用的字节数（自动备份第五期：app 与无头服务端写备份 / 还原点前查空间）。
  /// 路径还不存在时往上找到第一个存在的上级目录再问（备份目录可能还没建）。原生库不可用、平台取不到时
  /// 返回 null（调用方当「不知道」，照常写）。只 stat 一次，可以在主 isolate 调。
  static int? volumeFreeBytes(String path, {FushiFsrs? library}) {
    final FushiFsrs? lib = library ?? FushiFsrs.instance;
    final String? probe = _existingAncestor(path);
    if (lib == null || probe == null) return null;
    final Pointer<Utf8> c = probe.toNativeUtf8();
    try {
      final int free = lib.bindings.ffsrs_volume_free_bytes.fn(c.cast<Char>());
      return free < 0 ? null : free;
    } finally {
      calloc.free(c);
    }
  }

  /// [path] 所在卷的身份（同一个卷恒等、不同的卷不等；只在本次开机内比较）：写备份前查空间时把同一个卷上的
  /// 几个目标加在一起算。路径还不存在时同 [volumeFreeBytes] 往上找；取不到返回 null。
  static int? volumeId(String path, {FushiFsrs? library}) {
    final FushiFsrs? lib = library ?? FushiFsrs.instance;
    final String? probe = _existingAncestor(path);
    if (lib == null || probe == null) return null;
    final Pointer<Utf8> c = probe.toNativeUtf8();
    final Pointer<Uint64> out = calloc<Uint64>();
    try {
      return lib.bindings.ffsrs_volume_id.fn(c.cast<Char>(), out) == 1
          ? out.value
          : null;
    } finally {
      calloc.free(c);
      calloc.free(out);
    }
  }

  /// [path] 本身或往上第一个存在的目录 / 文件；空串或一直到根都不存在为 null。
  static String? _existingAncestor(String path) {
    if (path.isEmpty) return null;
    String probe = path;
    while (FileSystemEntity.typeSync(probe) == FileSystemEntityType.notFound) {
      final String parent = File(probe).parent.path;
      if (parent == probe) return null;
      probe = parent;
    }
    return probe;
  }

  /// 把 [data] 加密成 age 文件（`age-encryption.org/v1`，二进制），收件人是原生后量子混合公钥 [recipient]
  /// （`age1pq1…`，ML-KEM-768 + X25519；只认这一种，经典 X25519 `age1…` 与插件收件人一律拒收）。
  /// 捐赠内容上传前在设备端加密（native/fushi_fsrs/src/donation_seal.rs，
  /// docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）。收件人非法抛 [SrsAgeRecipientException]，
  /// 其余失败抛 [StateError]。阻塞到加密完——大数据在后台 isolate 里调。
  static Uint8List ageEncrypt(
    String recipient,
    Uint8List data, {
    FushiFsrs? library,
  }) {
    final FushiFsrs lib = library ?? FushiFsrs.instance;
    final FushiFsrsBindings b = lib.bindings;
    final Pointer<Utf8> r = recipient.toNativeUtf8();
    final Pointer<Uint8> input = calloc<Uint8>(data.isEmpty ? 1 : data.length);
    final Pointer<Size> outLen = calloc<Size>();
    final Pointer<Int32> status = calloc<Int32>();
    try {
      input.asTypedListOutOfLine(data.length).setAll(0, data);
      final Pointer<Uint8> out = b.ffsrs_age_encrypt.fn(
        r.cast<Char>(),
        input,
        data.length,
        outLen,
        status,
      );
      if (out == nullptr) {
        if (status.value == _ageEncryptBadRecipient) {
          throw SrsAgeRecipientException(recipient);
        }
        throw StateError('ffsrs_age_encrypt failed: status ${status.value}');
      }
      final int len = outLen.value;
      try {
        return Uint8List.fromList(out.asTypedListOutOfLine(len));
      } finally {
        b.ffsrs_free_bytes.fn(out, len);
      }
    } finally {
      calloc.free(r);
      calloc.free(input);
      calloc.free(outLen);
      calloc.free(status);
    }
  }

  /// native/fushi_fsrs/src/lib.rs `AGE_ENCRYPT_BAD_RECIPIENT`。
  static const int _ageEncryptBadRecipient = 2;

  /// zstd 文件到文件流式解码（.apkg 新格式的 collection.anki21b）：一次 FFI 调用解完整个
  /// 文件，内存峰值与文件大小无关。阻塞到结束——大文件要在后台 isolate 里调。
  ///
  /// 成功返回 [SrsZstdFileResult.ok]，其余见 [SrsZstdFileResult]。
  /// 失败时 [outPath] 可能残留半截内容，由调用方删除。
  static SrsZstdFileResult zstdDecompressFile(
    String inPath,
    String outPath, {
    FushiFsrs? library,
  }) {
    final FushiFsrs lib = library ?? FushiFsrs.instance;
    final Pointer<Utf8> i = inPath.toNativeUtf8();
    final Pointer<Utf8> o = outPath.toNativeUtf8();
    try {
      final int code = lib.bindings.ffsrs_zstd_decompress_file.fn(
        i.cast<Char>(),
        o.cast<Char>(),
      );
      return code >= 0 && code < SrsZstdFileResult.values.length
          ? SrsZstdFileResult.values[code]
          : SrsZstdFileResult.panic;
    } finally {
      calloc.free(i);
      calloc.free(o);
    }
  }

  /// 向内核要 ID（`ids`，native/fushi_fsrs/src/gen4_ids/derive.rs）：[items] 逐项对应结果。经 [SrsKernelIds] 调。
  List<Object?> deriveIds(String? profile, List<List<Object?>> items) =>
      parseContract(
        'ffsrs ids',
        _call(<String, Object?>{
          'op': 'ids',
          'profile': ?profile,
          'items': items,
        }),
        (Object? r) => r! as List<Object?>,
      );

  /// 复习卡文本导入（CSV / TSV / TXT）的解析（`text_import_parse`，native/fushi_fsrs/src/text_import.rs）：一次调用读完
  /// 整个文件。[delimiter] / [html] 为 null 时按文件头或猜；[limit] 只回前几条（预览），`total` 仍是全部条数。阻塞到
  /// 读完——在后台 isolate 里调。
  Map<String, Object?> textImportParse(
    String path, {
    String? delimiter,
    bool? html,
    int? limit,
  }) {
    final Object? r = _call(<String, Object?>{
      'op': 'text_import_parse',
      'path': path,
      'delimiter': ?delimiter,
      'html': ?html,
      'limit': ?limit,
    });
    if (r is! Map) throw SrsFsrsException('bad text_import_parse response: $r');
    return r.cast<String, Object?>();
  }

  // ---- JSON 往返 ----

  Object? _call(Map<String, Object?> request) {
    final Pointer<Char> req = _encode(request).toNativeUtf8().cast<Char>();
    try {
      return _decodeResponse(_b.ffsrs_call.fn(req));
    } finally {
      calloc.free(req);
    }
  }

  static String _encode(Map<String, Object?> request) {
    try {
      return jsonEncode(request);
    } on JsonUnsupportedObjectError catch (e) {
      // NaN / Infinity 不能进 JSON：按参数不合法报。
      throw SrsFsrsException('request not encodable: ${e.cause ?? e}');
    }
  }

  /// 读出并释放原生返回的响应串，解包 `{"ok":…}` / `{"error":…}`。
  Object? _decodeResponse(Pointer<Char> resp) {
    if (resp == nullptr) {
      throw const SrsFsrsException('null response from fushi_fsrs');
    }
    final String text;
    try {
      text = resp.cast<Utf8>().toDartString();
    } finally {
      _b.ffsrs_free_string.fn(resp);
    }
    final Object? body;
    try {
      body = jsonDecode(text);
    } on FormatException catch (e) {
      throw SrsFsrsException('response is not json: ${e.message}');
    }
    if (body is! Map) throw SrsFsrsException('bad response: $text');
    if (body.containsKey('error')) {
      throw SrsFsrsException('${body['error']}');
    }
    if (!body.containsKey('ok')) throw SrsFsrsException('bad response: $text');
    return body['ok'];
  }

  static List<double> _doubleList(Object? value, String op) {
    if (value is! List) throw SrsFsrsException('bad $op response: $value');
    return <double>[
      for (final Object? v in value)
        if (v is num)
          v.toDouble()
        else
          throw SrsFsrsException('bad $op response: $value'),
    ];
  }

  static SrsEvaluation _evaluation(Object? value, String op) {
    if (value is Map) {
      final Object? logLoss = value['logLoss'];
      final Object? rmse = value['rmseBins'];
      if (logLoss is num && rmse is num) {
        return SrsEvaluation(
          logLoss: logLoss.toDouble(),
          rmseBins: rmse.toDouble(),
        );
      }
    }
    throw SrsFsrsException('bad $op response: $value');
  }
}

/// 原生内存实现的优化器取消 / 进度通道：一个 int32 取消标志 + int64[2] 进度
/// `[已处理, 总数]`，由 `ffsrs_fit`（参数优化）的看门线程读写。
///
/// 跨 isolate：在 UI isolate 建一个（拥有内存），把 [cancelAddress] / [progressAddress]
/// 两个 int 传给后台 isolate，那边用 [NativeSrsOptimizerControl.fromAddress] 包一层
/// （不拥有内存）交给 [FfiFsrsEngine.computeParameters]。拥有者必须等优化调用返回后
/// 才 [dispose]，否则原生侧会写已释放的内存。
///
/// 取消标志是对齐的 int32，单次读写在所有目标架构上都是原子的；进度的 int64 在
/// armeabi-v7a 上可能读到撕裂值，只用于展示，不参与判定。
class NativeSrsOptimizerControl implements SrsOptimizerControl {
  /// 分配并拥有原生内存（初值全 0）。
  NativeSrsOptimizerControl()
    : _cancel = calloc<Int32>(),
      _progress = calloc<Int64>(2),
      _owned = true;

  /// 包装别的 isolate 分配的同一块内存；不拥有，[dispose] 不释放。
  NativeSrsOptimizerControl.fromAddress({
    required int cancelAddress,
    required int progressAddress,
  }) : _cancel = Pointer<Int32>.fromAddress(cancelAddress),
       _progress = Pointer<Int64>.fromAddress(progressAddress),
       _owned = false;

  final Pointer<Int32> _cancel;
  final Pointer<Int64> _progress;
  final bool _owned;
  bool _disposed = false;

  /// 取消标志的地址（跨 isolate 传递用）。
  int get cancelAddress => _cancel.address;

  /// 进度数组的地址（跨 isolate 传递用）。
  int get progressAddress => _progress.address;

  Pointer<Int32> get cancelPointer {
    _checkAlive();
    return _cancel;
  }

  Pointer<Int64> get progressPointer {
    _checkAlive();
    return _progress;
  }

  @override
  bool get cancelled => !_disposed && _cancel.value != 0;

  @override
  void cancel() {
    if (_disposed) return;
    _cancel.value = 1;
  }

  @override
  (int, int) get progress => _disposed ? (0, 0) : (_progress[0], _progress[1]);

  /// 释放拥有的原生内存；非拥有者只是标记失效。重复调用无害。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_owned) {
      calloc.free(_cancel);
      calloc.free(_progress);
    }
  }

  void _checkAlive() {
    if (_disposed) {
      throw InvariantError('NativeSrsOptimizerControl already disposed');
    }
  }
}

/// [FfiFsrsEngine.zstdDecompressFile] 的结果（与 native 的 `ZSTD_FILE_*` 同序）。
/// [FfiFsrsEngine.ageEncrypt] 的收件人不是合法的后量子 age 公钥（`age1pq1…`）：格式错、是私钥，或是经典 X25519
/// （`age1…`）/ 插件等其他收件人类型（内核只认后量子一种，不降级）。
final class SrsAgeRecipientException implements Exception {
  const SrsAgeRecipientException(this.recipient);

  final String recipient;

  @override
  String toString() =>
      'SrsAgeRecipientException: not a post-quantum age recipient (age1pq1…)';
}

enum SrsZstdFileResult {
  ok,
  badArgs,

  /// 读源文件 / 写目标文件失败。
  io,

  /// 不是合法的 zstd 帧（含截断）。
  corrupt,
  panic,
}
