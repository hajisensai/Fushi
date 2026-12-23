// 手写 FFI 绑定：native/fushi_fsrs/src/lib.rs 导出的 C ABI（`ffsrs_*`）。
//
// - ffsrs_call / ffsrs_fit 返回的 `char*` 一律由 ffsrs_free_string 释放；
// - ffsrs_zstd_decompress 返回的缓冲区由 ffsrs_free_bytes（带长度）释放。
// 高层封装见 ffi_fsrs_engine.dart，别在业务代码里直接调这些。
//
// 每个符号经 NativeFn 声明（符号名写成字面量）：tool/native_crates.py 从这些声明派生产物必须导出的
// 符号集，check（源码对账）与 native/fushi_fsrs/verify_abi.sh（产物对账）共用这一份。
//
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi' as ffi;
import 'package:fushi_ffi_view/native_call.dart' show NativeFn;

typedef _CallC = ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char>);
typedef _FitC =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Int32>,
      ffi.Pointer<ffi.Int64>,
    );
typedef _FitDart =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Int32>,
      ffi.Pointer<ffi.Int64>,
    );
typedef _TrainingSetNewC =
    ffi.Pointer<ffi.Void> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Pointer<ffi.Float>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Int64>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Uint32>,
      ffi.Size,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _TrainingSetNewDart =
    ffi.Pointer<ffi.Void> Function(
      ffi.Pointer<ffi.Uint8> ratings,
      ffi.Pointer<ffi.Float> deltaDays,
      int reviewCount,
      ffi.Pointer<ffi.Uint32> cardOffsets,
      ffi.Pointer<ffi.Int64> cardIds,
      int cardCount,
      ffi.Pointer<ffi.Uint32> itemCards,
      ffi.Pointer<ffi.Uint32> itemLengths,
      int itemCount,
      ffi.Pointer<ffi.Pointer<ffi.Char>> errorOut,
    );
typedef _TrainingSetFreeC = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _TrainingSetFreeDart = void Function(ffi.Pointer<ffi.Void>);
typedef _TrainingSetViewC =
    ffi.Void Function(
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Size>,
    );
typedef _TrainingSetViewDart =
    void Function(
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Size>,
    );
typedef _BatchC =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Size,
      ffi.Pointer<ffi.Float>,
    );
typedef _BatchDart =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      int,
      ffi.Pointer<ffi.Float>,
    );
typedef _FreeStringC = ffi.Void Function(ffi.Pointer<ffi.Char>);
typedef _FreeStringDart = void Function(ffi.Pointer<ffi.Char>);
typedef _ZstdC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _ZstdDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _AgeEncryptC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Int32>,
    );
typedef _AgeEncryptDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Int32>,
    );
typedef _ZstdFileC =
    ffi.Int32 Function(
      ffi.Pointer<ffi.Char> inPath,
      ffi.Pointer<ffi.Char> outPath,
    );
typedef _ZstdFileDart =
    int Function(ffi.Pointer<ffi.Char> inPath, ffi.Pointer<ffi.Char> outPath);
typedef _FreeBytesC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeBytesDart = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _DupeNormC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _DupeNormDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint32>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _HistoryStatesC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Int64>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _HistoryStatesDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Int64>,
      int,
      ffi.Pointer<ffi.Uint32>,
      int,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _HistorySelectC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Uint32>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _HistorySelectDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Uint32>,
      int,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _ImportEquivalentC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _ImportEquivalentDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint32>,
      int,
      ffi.Pointer<ffi.Uint32>,
      int,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _MemoryInputC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64>,
      ffi.Size,
      ffi.Int32,
      ffi.Int32,
      ffi.Int32,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _MemoryInputDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64>,
      int,
      int,
      int,
      int,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _RwkvNowRowsC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64>,
      ffi.Size,
      ffi.Int32,
      ffi.Int32,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _RwkvNowRowsDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64>,
      int,
      int,
      int,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _MaterializeC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Int64>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _MaterializeDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint32>,
      ffi.Pointer<ffi.Int64>,
      int,
      ffi.Pointer<ffi.Size>,
      ffi.Pointer<ffi.Pointer<ffi.Char>>,
    );
typedef _PredictTssC =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Int32>,
      ffi.Pointer<ffi.Int64>,
    );
typedef _PredictTssDart =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Int32>,
      ffi.Pointer<ffi.Int64>,
    );
typedef _CalibrationReportC =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Size,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Float>,
      ffi.Size,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Float>,
      ffi.Size,
      ffi.Pointer<ffi.Int64>,
    );
typedef _CalibrationReportDart =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char>,
      int,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Float>,
      int,
      ffi.Pointer<ffi.Int64>,
      ffi.Pointer<ffi.Float>,
      int,
      ffi.Pointer<ffi.Int64>,
    );
typedef _AbiVersionC = ffi.Int32 Function();
typedef _AbiVersionDart = int Function();
typedef _BootTimeC = ffi.Int64 Function();
typedef _BootTimeDart = int Function();
typedef _VolumeFreeC = ffi.Int64 Function(ffi.Pointer<ffi.Char> path);
typedef _VolumeFreeDart = int Function(ffi.Pointer<ffi.Char> path);
typedef _VolumeIdC =
    ffi.Int32 Function(ffi.Pointer<ffi.Char> path, ffi.Pointer<ffi.Uint64> out);
typedef _VolumeIdDart =
    int Function(ffi.Pointer<ffi.Char> path, ffi.Pointer<ffi.Uint64> out);

/// `ffsrs_*` 符号表。构造时就把全部符号解析完：缺符号 = 库不对，立刻抛
/// [ArgumentError]，由 `FushiFsrs.load` 转成带路径的 `NativeLibraryUnavailableError`。
class FushiFsrsBindings {
  FushiFsrsBindings(ffi.DynamicLibrary lib)
    : ffsrs_call = NativeFn(
        'ffsrs_call',
        (String s) => lib.lookupFunction<_CallC, _CallC>(s),
      ),
      ffsrs_fit = NativeFn(
        'ffsrs_fit',
        (String s) => lib.lookupFunction<_FitC, _FitDart>(s),
      ),
      ffsrs_training_set_new = NativeFn(
        'ffsrs_training_set_new',
        (String s) =>
            lib.lookupFunction<_TrainingSetNewC, _TrainingSetNewDart>(s),
      ),
      ffsrs_training_set_free = NativeFn(
        'ffsrs_training_set_free',
        (String s) =>
            lib.lookupFunction<_TrainingSetFreeC, _TrainingSetFreeDart>(s),
      ),
      ffsrs_training_set_view = NativeFn(
        'ffsrs_training_set_view',
        (String s) =>
            lib.lookupFunction<_TrainingSetViewC, _TrainingSetViewDart>(s),
      ),
      ffsrs_retrievability_batch = NativeFn(
        'ffsrs_retrievability_batch',
        (String s) => lib.lookupFunction<_BatchC, _BatchDart>(s),
      ),
      ffsrs_predict_tss = NativeFn(
        'ffsrs_predict_tss',
        (String s) => lib.lookupFunction<_PredictTssC, _PredictTssDart>(s),
      ),
      ffsrs_calibration_report = NativeFn(
        'ffsrs_calibration_report',
        (String s) =>
            lib.lookupFunction<_CalibrationReportC, _CalibrationReportDart>(s),
      ),
      ffsrs_free_string = NativeFn(
        'ffsrs_free_string',
        (String s) => lib.lookupFunction<_FreeStringC, _FreeStringDart>(s),
      ),
      ffsrs_zstd_decompress = NativeFn(
        'ffsrs_zstd_decompress',
        (String s) => lib.lookupFunction<_ZstdC, _ZstdDart>(s),
      ),
      ffsrs_zstd_decompress_file = NativeFn(
        'ffsrs_zstd_decompress_file',
        (String s) => lib.lookupFunction<_ZstdFileC, _ZstdFileDart>(s),
      ),
      ffsrs_age_encrypt = NativeFn(
        'ffsrs_age_encrypt',
        (String s) => lib.lookupFunction<_AgeEncryptC, _AgeEncryptDart>(s),
      ),
      ffsrs_free_bytes = NativeFn(
        'ffsrs_free_bytes',
        (String s) => lib.lookupFunction<_FreeBytesC, _FreeBytesDart>(s),
      ),
      ffsrs_abi_version = NativeFn(
        'ffsrs_abi_version',
        (String s) => lib.lookupFunction<_AbiVersionC, _AbiVersionDart>(s),
      ),
      ffsrs_boot_time_ms = NativeFn(
        'ffsrs_boot_time_ms',
        (String s) =>
            lib.lookupFunction<_BootTimeC, _BootTimeDart>(s, isLeaf: true),
      ),
      ffsrs_volume_free_bytes = NativeFn(
        'ffsrs_volume_free_bytes',
        (String s) => lib.lookupFunction<_VolumeFreeC, _VolumeFreeDart>(s),
      ),
      ffsrs_volume_id = NativeFn(
        'ffsrs_volume_id',
        (String s) => lib.lookupFunction<_VolumeIdC, _VolumeIdDart>(s),
      ),
      ffsrs_search_dupe_norm_batch = NativeFn(
        'ffsrs_search_dupe_norm_batch',
        (String s) => lib.lookupFunction<_DupeNormC, _DupeNormDart>(s),
      ),
      ffsrs_history_states = NativeFn(
        'ffsrs_history_states',
        (String s) =>
            lib.lookupFunction<_HistoryStatesC, _HistoryStatesDart>(s),
      ),
      ffsrs_history_select = NativeFn(
        'ffsrs_history_select',
        (String s) =>
            lib.lookupFunction<_HistorySelectC, _HistorySelectDart>(s),
      ),
      ffsrs_import_equivalent = NativeFn(
        'ffsrs_import_equivalent',
        (String s) =>
            lib.lookupFunction<_ImportEquivalentC, _ImportEquivalentDart>(s),
      ),
      ffsrs_materialize = NativeFn(
        'ffsrs_materialize',
        (String s) => lib.lookupFunction<_MaterializeC, _MaterializeDart>(s),
      ),
      ffsrs_memory_input = NativeFn(
        'ffsrs_memory_input',
        (String s) => lib.lookupFunction<_MemoryInputC, _MemoryInputDart>(s),
      ),
      ffsrs_rwkv_now_rows = NativeFn(
        'ffsrs_rwkv_now_rows',
        (String s) => lib.lookupFunction<_RwkvNowRowsC, _RwkvNowRowsDart>(s),
      );

  /// 请求 JSON → 响应 JSON（`{"ok":…}` / `{"error":"…"}`）。
  final NativeFn<ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char> request)>
  ffsrs_call;

  /// 参数优化 / 评估，阻塞到结束。[request] 是 `{"op","algorithm","params"?}` JSON，[set] 是训练集句柄
  /// （training_set.rs）。[cancel] 是 int32 取消标志，[progress] 是 int64[2] `[已处理, 总数]`，
  /// 两者都可为 nullptr，只对参数优化生效。
  final NativeFn<
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char> request,
      ffi.Pointer<ffi.Void> set,
      ffi.Pointer<ffi.Int32> cancel,
      ffi.Pointer<ffi.Int64> progress,
    )
  >
  ffsrs_fit;

  /// 用现成的列建一份训练集（拷贝并校验；`cardIds` 可为 nullptr）。列不合法 = nullptr + 错误文本
  /// （[ffsrs_free_string] 释放）；句柄由 [ffsrs_training_set_free] 释放。
  final NativeFn<_TrainingSetNewDart> ffsrs_training_set_new;
  final NativeFn<_TrainingSetFreeDart> ffsrs_training_set_free;

  /// 借出条数（`counts[4]`）与各列指针（`columns[11]`，可为 nullptr），次序见 training_set.rs。
  final NativeFn<_TrainingSetViewDart> ffsrs_training_set_view;

  /// 同一组参数下批量算可提取度：[model] 是 `{"algorithm","params"}` JSON，
  /// [s] / [d] / [elapsed] / [out] 长度均为 [n]，[sf] 可为 nullptr（取 [s]）。
  /// 返回 `{"ok":n}` / `{"error":"…"}`，由 [ffsrs_free_string] 释放。
  final NativeFn<
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char> model,
      ffi.Pointer<ffi.Float> s,
      ffi.Pointer<ffi.Float> d,
      ffi.Pointer<ffi.Float> sf,
      ffi.Pointer<ffi.Float> elapsed,
      int n,
      ffi.Pointer<ffi.Float> out,
    )
  >
  ffsrs_retrievability_batch;

  /// 时间序列切分的留出预测（校准图）：训练集同 [ffsrs_fit]，[out] 长 = 条目数（没预测的写 NaN）。
  /// 返回 `{"ok":{"folds","predicted"}}` / `{"error":"…"}`，由 [ffsrs_free_string] 释放。
  final NativeFn<
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char> request,
      ffi.Pointer<ffi.Void> set,
      ffi.Pointer<ffi.Float> out,
      ffi.Pointer<ffi.Int32> cancel,
      ffi.Pointer<ffi.Int64> progress,
    )
  >
  ffsrs_predict_tss;

  /// 校准图与 UM+ 的一整份结果（见 lib.rs `ffsrs_calibration_report`），由 [ffsrs_free_string] 释放。
  final NativeFn<
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<ffi.Char> request,
      int n,
      ffi.Pointer<ffi.Int64> cards,
      ffi.Pointer<ffi.Int64> tags,
      ffi.Pointer<ffi.Int64> ats,
      ffi.Pointer<ffi.Int64> elapsed,
      ffi.Pointer<ffi.Int64> actual,
      ffi.Pointer<ffi.Float> fsrs,
      int rwkvCount,
      ffi.Pointer<ffi.Int64> rwkvTags,
      ffi.Pointer<ffi.Float> rwkvPreds,
      int scopeCount,
      ffi.Pointer<ffi.Int64> scopeCards,
    )
  >
  ffsrs_calibration_report;

  final NativeFn<void Function(ffi.Pointer<ffi.Char> ptr)> ffsrs_free_string;

  /// 成功返回新缓冲区并写 `outLen`；失败返回 nullptr。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8> data,
      int len,
      ffi.Pointer<ffi.Size> outLen,
    )
  >
  ffsrs_zstd_decompress;

  /// zstd 文件到文件流式解码：返回 0 成功 / 1 参数非法 / 2 读写失败 / 3 数据非法 / 4 panic
  /// （native/fushi_fsrs/src/lib.rs 的 `ZSTD_FILE_*`）。
  final NativeFn<
    int Function(ffi.Pointer<ffi.Char> inPath, ffi.Pointer<ffi.Char> outPath)
  >
  ffsrs_zstd_decompress_file;

  /// 捐赠内容的 age 加密（native/fushi_fsrs/src/donation_seal.rs）：成功返回密文缓冲（[ffsrs_free_bytes] 释放）
  /// 并写 `outLen`、`status` = 0；失败返回 nullptr，`status` 是 `AGE_ENCRYPT_*`（1 参数非法 / 2 收件人非法 /
  /// 3 加密失败 / 4 panic）。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Char> recipient,
      ffi.Pointer<ffi.Uint8> data,
      int len,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Int32> status,
    )
  >
  ffsrs_age_encrypt;

  final NativeFn<void Function(ffi.Pointer<ffi.Uint8> ptr, int len)>
  ffsrs_free_bytes;

  final NativeFn<int Function()> ffsrs_abi_version;

  /// 自本次开机以来的毫秒，**含睡眠**、不受改系统时间影响（native/fushi_fsrs/src/boot_clock.rs）；
  /// 取不到返回 -1。可信时间（`SrsTrustedClock`）按它推算。
  final NativeFn<int Function()> ffsrs_boot_time_ms;

  /// [path]（UTF-8、NUL 结尾）所在卷对本进程可用的字节数（不是目录时看上级目录）；取不到返回 -1。
  /// 平台实现与复习库压缩的空间检查共用（native/fushi_fsrs/src/store/compact.rs `free_bytes`）。
  final NativeFn<int Function(ffi.Pointer<ffi.Char> path)>
  ffsrs_volume_free_bytes;

  /// [path] 所在卷的身份写进 `*out` 并返回 1；取不到返回 0、不写。同一个卷恒等、不同的卷不等（POSIX
  /// `st_dev`，Windows 卷根路径 + 卷序列号），只在本次开机内有意义。
  final NativeFn<
    int Function(ffi.Pointer<ffi.Char> path, ffi.Pointer<ffi.Uint64> out)
  >
  ffsrs_volume_id;

  /// AnkiConnect 查重规范形，批量；返回 `[u32 LE 偏移 × (n+1)][UTF-8]`，由 [ffsrs_free_bytes] 释放。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8> text,
      int textLen,
      ffi.Pointer<ffi.Uint32> offsets,
      int n,
      ffi.Pointer<ffi.Size> outLen,
    )
  >
  ffsrs_search_dupe_norm_batch;

  /// 卡片历史（落库 JSON）→ 当前状态，批量；布局见 native/fushi_fsrs/src/history.rs
  /// `states_from_json`。成功返回缓冲区（[ffsrs_free_bytes] 释放），失败返回空指针并写错误串
  /// （[ffsrs_free_string] 释放）。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8> text,
      int textLen,
      ffi.Pointer<ffi.Uint32> offsets,
      ffi.Pointer<ffi.Int64> serverTimes,
      int nLogs,
      ffi.Pointer<ffi.Uint32> groups,
      int nGroups,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Pointer<ffi.Char>> error,
    )
  >
  ffsrs_history_states;

  /// 卡片历史（列模式）→ 排序与选取标记，批量；布局见 history.rs `select_columns`。
  /// 释放规则同 [ffsrs_history_states]。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64> ints,
      int nLogs,
      ffi.Pointer<ffi.Uint8> text,
      int textLen,
      ffi.Pointer<ffi.Uint32> offsets,
      ffi.Pointer<ffi.Uint32> groups,
      int nGroups,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Pointer<ffi.Char>> error,
    )
  >
  ffsrs_history_select;

  /// Anki 导入器入库前判重（每组：导入日志 + 原生日志，落库 JSON）→ 每组一个字节，批量；
  /// 布局见 history.rs `import_equivalent_any`。释放规则同 [ffsrs_history_states]。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8> text,
      int textLen,
      ffi.Pointer<ffi.Uint32> offsets,
      int nLogs,
      ffi.Pointer<ffi.Uint32> groups,
      int nGroups,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Pointer<ffi.Char>> error,
    )
  >
  ffsrs_import_equivalent;

  /// 修改记录（落库 JSON）→ 寄存器与物化视图，批量；布局见 registers.rs `materialize`
  /// （组描述 JSON + 项原文 + 服务器时刻，结果是 JSON）。释放规则同 [ffsrs_history_states]。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8> header,
      int headerLen,
      ffi.Pointer<ffi.Uint8> text,
      int textLen,
      ffi.Pointer<ffi.Uint32> offsets,
      ffi.Pointer<ffi.Int64> serverTimes,
      int nItems,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Pointer<ffi.Char>> error,
    )
  >
  ffsrs_materialize;

  /// 记忆状态输入（铁律 A，`projection.rs` `memory_input_columns`）：一份历史的有效日志（列模式，
  /// 已排序）→ 评审序列与起点。释放规则同 [ffsrs_history_states]。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64> ints,
      int nLogs,
      int algorithm,
      int utcOffsetMin,
      int rolloverHour,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Pointer<ffi.Char>> error,
    )
  >
  ffsrs_memory_input;

  /// RWKV「此刻」行（ease 0，`projection.rs` `rwkv_now_rows`）：每行 9 个 i64 → 80 字节的
  /// `FrwkvReview`。释放规则同 [ffsrs_history_states]。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Int64> ints,
      int nRows,
      int utcOffsetMin,
      int rolloverHour,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Pointer<ffi.Char>> error,
    )
  >
  ffsrs_rwkv_now_rows;
}
