// 手写 FFI 绑定：native/fushi_web_core/src 导出的 C ABI（`fwc_*`）。
//
// 约定（与 Rust 侧 ffi_util.rs / adblock/ffi.rs / comic_ad/ffi.rs 一致）：
// - 字符串入参是 `(ptr, len)` 的 UTF-8（不要求 NUL 结尾）；
// - 返回字节缓冲的函数把长度写进 out_len 参数，用 fwc_bytes_free(ptr, len) 释放；
// - 失败原因用 fwc_last_error 取，用 fwc_string_free 释放；
// - fwc_adblock_check 是微秒级、不分配、不回调的热路径，绑定成 leaf 调用（入参写在
//   AdblockCore 常驻的原生暂存区里，每次请求零 malloc）；其余命令走普通调用。
// 高层封装见 ../adblock/adblock_core.dart、../comic_ad/comic_ad_detector.dart 与
// ../article/web_novel_session.dart（正文提取 + 连载会话：整页 HTML 一次交进去，结果是
// 「u32 LE 头长度 + JSON 头 + 正文 XHTML 字节」的帧，正文不进 JSON）。
// 每个符号经 NativeFn 声明（符号名写成字面量）：tool/native_crates.py 从这些声明派生产物必须导出的
// 符号集，native/fushi_web_core/verify_abi.sh 与 iOS 伞形库的核对都用它；新增符号照现有写法声明即可。
//
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi' as ffi;
import 'package:fushi_ffi_view/native_call.dart' show NativeFn;

/// 不透明的广告拦截核心句柄（Rust 侧 `Box<AdblockCore>`）。
final class FwcAdblockCore extends ffi.Opaque {}

/// 不透明的连载会话句柄（Rust 侧 `Box<FwcNovelSession>`）。
final class FwcNovelSession extends ffi.Opaque {}

/// 章末广告页判定规则（Rust `#[repr(C)] ComicAdRules`）。
final class FwcComicAdRules extends ffi.Struct {
  @ffi.Uint32()
  external int tailWindow;

  @ffi.Uint32()
  external int protectedLeadingPages;

  @ffi.Double()
  external double colorfulThreshold;

  @ffi.Uint32()
  external int analysisMaxSide;
}

typedef _VersionC = ffi.Pointer<ffi.Char> Function();
typedef _StringFreeC = ffi.Void Function(ffi.Pointer<ffi.Char>);
typedef _StringFreeDart = void Function(ffi.Pointer<ffi.Char>);
typedef _BytesFreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _BytesFreeDart = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _LastErrorC = ffi.Pointer<ffi.Char> Function();

typedef _OpenC =
    ffi.Pointer<FwcAdblockCore> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Uint8,
    );
typedef _OpenDart =
    ffi.Pointer<FwcAdblockCore> Function(ffi.Pointer<ffi.Uint8>, int, int);
typedef AdblockCloseC = ffi.Void Function(ffi.Pointer<FwcAdblockCore>);
typedef _CloseDart = void Function(ffi.Pointer<FwcAdblockCore>);
typedef _CatalogC = ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Size>);
typedef _CoreOutC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Size>,
    );
typedef _CoreFlagOutC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Uint8,
      ffi.Pointer<ffi.Size>,
    );
typedef _CoreFlagOutDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _SetListC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Uint8,
      ffi.Pointer<ffi.Size>,
    );
typedef _SetListDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _CoreStrOutC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _CoreStrOutDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _IngestC =
    ffi.Int32 Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Int32,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
    );
typedef _IngestDart =
    int Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
    );
typedef _CheckC =
    ffi.Int32 Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Uint8,
    );
typedef _CheckDart =
    int Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      int,
    );
typedef _CosmeticC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _CosmeticDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _GenericC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _GenericDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _ExtractC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _ExtractDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _WorkKeyC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _WorkKeyDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _SessionOpenC =
    ffi.Pointer<FwcNovelSession> Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _SessionOpenDart =
    ffi.Pointer<FwcNovelSession> Function(ffi.Pointer<ffi.Uint8>, int);
typedef NovelSessionCloseC = ffi.Void Function(ffi.Pointer<FwcNovelSession>);
typedef _SessionCloseDart = void Function(ffi.Pointer<FwcNovelSession>);
typedef _SessionIngestC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcNovelSession>,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
      ffi.Size,
      ffi.Pointer<ffi.Size>,
    );
typedef _SessionIngestDart =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcNovelSession>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    );
typedef _SessionOutC =
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcNovelSession>,
      ffi.Pointer<ffi.Size>,
    );
typedef _DefaultRulesC = FwcComicAdRules Function();
typedef _CandidateStartC =
    ffi.Uint32 Function(ffi.Uint32, ffi.Pointer<FwcComicAdRules>);
typedef _CandidateStartDart = int Function(int, ffi.Pointer<FwcComicAdRules>);
typedef _DetectBatchC =
    ffi.Int32 Function(
      ffi.Pointer<FwcComicAdRules>,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
      ffi.Pointer<ffi.Size>,
      ffi.Size,
      ffi.Pointer<ffi.Uint8>,
    );
typedef _DetectBatchDart =
    int Function(
      ffi.Pointer<FwcComicAdRules>,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
      ffi.Pointer<ffi.Size>,
      int,
      ffi.Pointer<ffi.Uint8>,
    );

/// `fwc_*` 符号表。构造时就把全部符号解析完：缺符号 = 库不对 / 版本太老，立刻抛
/// [ArgumentError]（原生库是硬依赖，没有「判不可用」的退路）。
class FushiWebCoreBindings {
  FushiWebCoreBindings(ffi.DynamicLibrary lib)
    : fwc_version = NativeFn(
        'fwc_version',
        (String s) => lib.lookupFunction<_VersionC, _VersionC>(s),
      ),
      fwc_string_free = NativeFn(
        'fwc_string_free',
        (String s) => lib.lookupFunction<_StringFreeC, _StringFreeDart>(s),
      ),
      fwc_bytes_free = NativeFn(
        'fwc_bytes_free',
        (String s) => lib.lookupFunction<_BytesFreeC, _BytesFreeDart>(s),
      ),
      fwc_last_error = NativeFn(
        'fwc_last_error',
        (String s) => lib.lookupFunction<_LastErrorC, _LastErrorC>(s),
      ),
      fwc_adblock_open = NativeFn(
        'fwc_adblock_open',
        (String s) => lib.lookupFunction<_OpenC, _OpenDart>(s),
      ),
      fwc_adblock_close = NativeFn(
        'fwc_adblock_close',
        (String s) => lib.lookupFunction<AdblockCloseC, _CloseDart>(s),
      ),
      fwc_adblock_close_ptr = NativeFn(
        'fwc_adblock_close',
        (String s) => lib.lookup<ffi.NativeFunction<AdblockCloseC>>(s),
      ),
      fwc_adblock_catalog = NativeFn(
        'fwc_adblock_catalog',
        (String s) => lib.lookupFunction<_CatalogC, _CatalogC>(s),
      ),
      fwc_adblock_snapshot = NativeFn(
        'fwc_adblock_snapshot',
        (String s) => lib.lookupFunction<_CoreOutC, _CoreOutC>(s),
      ),
      fwc_adblock_set_enabled = NativeFn(
        'fwc_adblock_set_enabled',
        (String s) => lib.lookupFunction<_CoreFlagOutC, _CoreFlagOutDart>(s),
      ),
      fwc_adblock_set_list_enabled = NativeFn(
        'fwc_adblock_set_list_enabled',
        (String s) => lib.lookupFunction<_SetListC, _SetListDart>(s),
      ),
      fwc_adblock_set_allowlist = NativeFn(
        'fwc_adblock_set_allowlist',
        (String s) => lib.lookupFunction<_CoreStrOutC, _CoreStrOutDart>(s),
      ),
      fwc_adblock_subscription = NativeFn(
        'fwc_adblock_subscription',
        (String s) => lib.lookupFunction<_CoreStrOutC, _CoreStrOutDart>(s),
      ),
      fwc_adblock_restore_if_current = NativeFn(
        'fwc_adblock_restore_if_current',
        (String s) => lib.lookupFunction<_CoreStrOutC, _CoreStrOutDart>(s),
      ),
      fwc_adblock_begin_sync = NativeFn(
        'fwc_adblock_begin_sync',
        (String s) => lib.lookupFunction<_CoreFlagOutC, _CoreFlagOutDart>(s),
      ),
      fwc_adblock_ingest = NativeFn(
        'fwc_adblock_ingest',
        (String s) => lib.lookupFunction<_IngestC, _IngestDart>(s),
      ),
      fwc_adblock_finish_sync = NativeFn(
        'fwc_adblock_finish_sync',
        (String s) => lib.lookupFunction<_CoreOutC, _CoreOutC>(s),
      ),
      fwc_adblock_load_cached = NativeFn(
        'fwc_adblock_load_cached',
        (String s) => lib.lookupFunction<_CoreOutC, _CoreOutC>(s),
      ),
      fwc_adblock_check = NativeFn(
        'fwc_adblock_check',
        (String s) => lib.lookupFunction<_CheckC, _CheckDart>(s, isLeaf: true),
      ),
      fwc_adblock_cosmetic = NativeFn(
        'fwc_adblock_cosmetic',
        (String s) => lib.lookupFunction<_CosmeticC, _CosmeticDart>(s),
      ),
      fwc_adblock_generic = NativeFn(
        'fwc_adblock_generic',
        (String s) => lib.lookupFunction<_GenericC, _GenericDart>(s),
      ),
      fwc_adblock_content_blockers = NativeFn(
        'fwc_adblock_content_blockers',
        (String s) => lib.lookupFunction<_CoreOutC, _CoreOutC>(s),
      ),
      fwc_comic_ad_default_rules = NativeFn(
        'fwc_comic_ad_default_rules',
        (String s) => lib.lookupFunction<_DefaultRulesC, _DefaultRulesC>(s),
      ),
      fwc_comic_ad_candidate_start = NativeFn(
        'fwc_comic_ad_candidate_start',
        (String s) =>
            lib.lookupFunction<_CandidateStartC, _CandidateStartDart>(s),
      ),
      fwc_comic_ad_detect_batch = NativeFn(
        'fwc_comic_ad_detect_batch',
        (String s) => lib.lookupFunction<_DetectBatchC, _DetectBatchDart>(s),
      ),
      fwc_article_extract = NativeFn(
        'fwc_article_extract',
        (String s) => lib.lookupFunction<_ExtractC, _ExtractDart>(s),
      ),
      fwc_article_work_key = NativeFn(
        'fwc_article_work_key',
        (String s) => lib.lookupFunction<_WorkKeyC, _WorkKeyDart>(s),
      ),
      fwc_novel_session_open = NativeFn(
        'fwc_novel_session_open',
        (String s) => lib.lookupFunction<_SessionOpenC, _SessionOpenDart>(s),
      ),
      fwc_novel_session_close = NativeFn(
        'fwc_novel_session_close',
        (String s) =>
            lib.lookupFunction<NovelSessionCloseC, _SessionCloseDart>(s),
      ),
      fwc_novel_session_close_ptr = NativeFn(
        'fwc_novel_session_close',
        (String s) => lib.lookup<ffi.NativeFunction<NovelSessionCloseC>>(s),
      ),
      fwc_novel_session_ingest = NativeFn(
        'fwc_novel_session_ingest',
        (String s) =>
            lib.lookupFunction<_SessionIngestC, _SessionIngestDart>(s),
      ),
      fwc_novel_session_snapshot = NativeFn(
        'fwc_novel_session_snapshot',
        (String s) => lib.lookupFunction<_SessionOutC, _SessionOutC>(s),
      );

  final NativeFn<ffi.Pointer<ffi.Char> Function()> fwc_version;
  final NativeFn<void Function(ffi.Pointer<ffi.Char>)> fwc_string_free;
  final NativeFn<void Function(ffi.Pointer<ffi.Uint8>, int)> fwc_bytes_free;
  final NativeFn<ffi.Pointer<ffi.Char> Function()> fwc_last_error;

  final NativeFn<
    ffi.Pointer<FwcAdblockCore> Function(ffi.Pointer<ffi.Uint8>, int, int)
  >
  fwc_adblock_open;
  final NativeFn<void Function(ffi.Pointer<FwcAdblockCore>)> fwc_adblock_close;

  /// 给 `NativeFinalizer` 用的原生函数指针（核心对象被 GC 时兜底释放）。
  final NativeFn<ffi.Pointer<ffi.NativeFunction<AdblockCloseC>>>
  fwc_adblock_close_ptr;
  final NativeFn<ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Size>)>
  fwc_adblock_catalog;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_snapshot;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_set_enabled;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_set_list_enabled;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_set_allowlist;
  final NativeFn<_CoreStrOutDart> fwc_adblock_subscription;
  final NativeFn<_CoreStrOutDart> fwc_adblock_restore_if_current;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_begin_sync;
  final NativeFn<
    int Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
    )
  >
  fwc_adblock_ingest;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_finish_sync;

  /// 暖机：不联网，按磁盘缓存装引擎（慢，后台 isolate 调）。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_load_cached;

  /// leaf 调用（微秒级、不回调 Dart）。
  final NativeFn<
    int Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      int,
    )
  >
  fwc_adblock_check;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_cosmetic;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_generic;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcAdblockCore>,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_adblock_content_blockers;

  final NativeFn<FwcComicAdRules Function()> fwc_comic_ad_default_rules;
  final NativeFn<int Function(int, ffi.Pointer<FwcComicAdRules>)>
  fwc_comic_ad_candidate_start;
  final NativeFn<
    int Function(
      ffi.Pointer<FwcComicAdRules>,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
      ffi.Pointer<ffi.Size>,
      int,
      ffi.Pointer<ffi.Uint8>,
    )
  >
  fwc_comic_ad_detect_batch;

  /// 慢调用（整页 DOM 解析，毫秒级）：放后台 isolate。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_article_extract;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_article_work_key;
  final NativeFn<
    ffi.Pointer<FwcNovelSession> Function(ffi.Pointer<ffi.Uint8>, int)
  >
  fwc_novel_session_open;
  final NativeFn<void Function(ffi.Pointer<FwcNovelSession>)>
  fwc_novel_session_close;
  final NativeFn<ffi.Pointer<ffi.NativeFunction<NovelSessionCloseC>>>
  fwc_novel_session_close_ptr;

  /// 慢调用（提取 + 并进会话）：放后台 isolate。
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcNovelSession>,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_novel_session_ingest;
  final NativeFn<
    ffi.Pointer<ffi.Uint8> Function(
      ffi.Pointer<FwcNovelSession>,
      ffi.Pointer<ffi.Size>,
    )
  >
  fwc_novel_session_snapshot;
}
