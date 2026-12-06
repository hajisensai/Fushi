import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_core/fushi_core.dart'
    show spawnOwnedIsolate, runIsolateWithRoots;
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

import '../fushi_music_library.dart';

typedef _ApiC = Int32 Function();
typedef _ApiDart = int Function();
typedef _Bin1C =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _Bin1Dart =
    int Function(Pointer<Uint8>, int, Pointer<Pointer<Uint8>>, Pointer<Size>);
typedef _InstallC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _InstallDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _OpenC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _OpenDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _StepC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _StepDart =
    int Function(
      Pointer<Void>,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _CheckUrlC =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8>,
      Size,
      Int32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _CheckUrlDart =
    int Function(
      Pointer<Void>,
      Pointer<Uint8>,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _Bin2C =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _Bin2Dart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _CloseC = Void Function(Pointer<Void>);
typedef _CloseDart = void Function(Pointer<Void>);

class _PluginBindings {
  _PluginBindings(this._lib) {
    try {
      apiVersion = NativeFn(
        'ffm_plugin_api_version',
        (String s) => _lib.library.lookupFunction<_ApiC, _ApiDart>(s),
      );
      inspect = NativeFn(
        'ffm_plugin_inspect',
        (String s) => _lib.library.lookupFunction<_Bin1C, _Bin1Dart>(s),
      );
      verify = NativeFn(
        'ffm_plugin_verify',
        (String s) => _lib.library.lookupFunction<_Bin1C, _Bin1Dart>(s),
      );
      install = NativeFn(
        'ffm_plugin_install',
        (String s) => _lib.library.lookupFunction<_InstallC, _InstallDart>(s),
      );
      open = NativeFn(
        'ffm_plugin_open',
        (String s) => _lib.library.lookupFunction<_OpenC, _OpenDart>(s),
      );
      step = NativeFn(
        'ffm_plugin_step',
        (String s) => _lib.library.lookupFunction<_StepC, _StepDart>(s),
      );
      checkUrls = NativeFn(
        'ffm_plugin_check_urls',
        (String s) => _lib.library.lookupFunction<_CheckUrlC, _CheckUrlDart>(s),
      );
      close = NativeFn(
        'ffm_plugin_close',
        (String s) => _lib.library.lookupFunction<_CloseC, _CloseDart>(s),
      );
      vault = NativeFn(
        'ffm_plugin_vault',
        (String s) => _lib.library.lookupFunction<_Bin2C, _Bin2Dart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('plugin', e);
    }
  }

  final FushiMusic _lib;
  late final NativeFn<_ApiDart> apiVersion;
  late final NativeFn<_Bin1Dart> inspect;
  late final NativeFn<_Bin1Dart> verify;
  late final NativeFn<_InstallDart> install;
  late final NativeFn<_OpenDart> open;
  late final NativeFn<_StepDart> step;
  late final NativeFn<_CheckUrlDart> checkUrls;
  late final NativeFn<_CloseDart> close;
  late final NativeFn<_Bin2Dart> vault;

  static _PluginBindings? _instance;
  static _PluginBindings get instance =>
      _instance ??= _PluginBindings(FushiMusic.instance);

  /// 跑一次调用：分配输出指针，取回 JSON 并释放 Rust 缓冲区。
  Map<String, Object?> callJson<F extends Object>(
    NativeFn<F> fn,
    int Function(
      F f,
      Arena arena,
      Pointer<Pointer<Uint8>> out,
      Pointer<Size> len,
    )
    body,
  ) => using((Arena arena) {
    final Pointer<Pointer<Uint8>> out = arena<Pointer<Uint8>>();
    final Pointer<Size> len = arena<Size>();
    out.value = nullptr;
    len.value = 0;
    final NativeCallException? failed = _lib.calls.failure(
      fn,
      (F f) => body(f, arena, out, len),
    );
    final Uint8List bytes = out.value == nullptr
        ? Uint8List(0)
        : Uint8List.fromList(out.value.asTypedListOutOfLine(len.value));
    if (out.value != nullptr) _lib.freeBytes(out.value, len.value);
    if (failed != null) throw failed;
    return (jsonDecode(utf8.decode(bytes)) as Map<Object?, Object?>)
        .cast<String, Object?>();
  });
}

Pointer<Uint8> _copyIn(Uint8List bytes, Allocator alloc) {
  final Pointer<Uint8> p = alloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  p.asTypedListOutOfLine(bytes.length).setAll(0, bytes);
  return p;
}

/// 插件运行时的同步 FFI 入口（`native/fushi_music/src/plugin`）。返回 JSON 对象；校验 / 加载
/// 失败时对象里带 `error`（不是异常）。会执行 JS 或读写插件目录的调用用 [MusicPluginNativeAsync]。
abstract final class MusicPluginNative {
  /// 本平台的原生库是否带插件运行时：iOS 伞形库按 App Store 合规不编 `plugin` 特性
  /// （native/fushi_ios_umbrella/Cargo.toml），库里没有 `ffm_plugin_*`。只问「这份已加载的库导没导出
  /// 插件符号」；库本身加载不了不是「不支持」，[NativeLibraryUnavailableError] 原样抛。
  static bool get isSupported =>
      FushiMusic.instance.library.providesSymbol('ffm_plugin_api_version');

  static int get apiVersion => _PluginBindings.instance.apiVersion.fn();

  static Map<String, Object?> inspect(Uint8List zip) {
    final _PluginBindings b = _PluginBindings.instance;
    return b.callJson(
      b.inspect,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
          f(_copyIn(zip, a), zip.length, out, len),
    );
  }

  static Map<String, Object?> verify(String dir) {
    final _PluginBindings b = _PluginBindings.instance;
    final Uint8List d = utf8.encode(dir);
    return b.callJson(
      b.verify,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
          f(_copyIn(d, a), d.length, out, len),
    );
  }

  static Map<String, Object?> install(
    Uint8List zip,
    String root,
    String digest,
  ) {
    final _PluginBindings b = _PluginBindings.instance;
    final Uint8List r = utf8.encode(root);
    final Uint8List d = utf8.encode(digest);
    return b.callJson(
      b.install,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) => f(
        _copyIn(zip, a),
        zip.length,
        _copyIn(r, a),
        r.length,
        _copyIn(d, a),
        d.length,
        out,
        len,
      ),
    );
  }

  /// 建实例：成功时 `handle` 非 0（原生指针地址，可跨 isolate 传递）。
  static ({int handle, Map<String, Object?> summary}) open(
    String dir,
    int budgetMs,
  ) {
    final _PluginBindings b = _PluginBindings.instance;
    final Uint8List d = utf8.encode(dir);
    int handle = 0;
    final Map<String, Object?> summary = b.callJson(b.open, (
      f,
      Arena a,
      Pointer<Pointer<Uint8>> out,
      Pointer<Size> len,
    ) {
      final Pointer<Pointer<Void>> h = a<Pointer<Void>>();
      h.value = nullptr;
      final int rc = f(_copyIn(d, a), d.length, budgetMs, h, out, len);
      handle = h.value.address;
      return rc;
    });
    return (handle: handle, summary: summary);
  }

  /// 步进一次：[ops] 是操作数组（`complete` 的响应体以 `body: {off, len}` 引用 [blob]）。返回结果
  /// JSON 与本步新发起调用引用的二进制区（请求体）。字节一次拷入 / 拷出，不经 base64。
  /// 有 JS 执行，只在 [MusicPluginStepWorker] 的后台 isolate 里调。
  static ({Map<String, Object?> out, Uint8List blob}) step(
    int handle,
    List<Map<String, Object?>> ops,
    Uint8List blob,
  ) {
    final _PluginBindings b = _PluginBindings.instance;
    final Uint8List o = utf8.encode(jsonEncode(ops));
    return using((Arena a) {
      final Pointer<Pointer<Uint8>> out = a<Pointer<Uint8>>();
      final Pointer<Size> len = a<Size>();
      out.value = nullptr;
      len.value = 0;

      final NativeCallException? failed = b._lib.calls.failure(
        b.step,
        (f) => f(
          Pointer<Void>.fromAddress(handle),
          _copyIn(o, a),
          o.length,
          blob.isEmpty ? nullptr : _copyIn(blob, a),
          blob.length,
          out,
          len,
        ),
      );
      if (failed != null) {
        if (out.value != nullptr) b._lib.freeBytes(out.value, len.value);
        throw failed;
      }
      if (out.value == nullptr) {
        throw StateError('ffm_plugin_step returned no output');
      }
      try {
        final Uint8List frame = out.value.asTypedListOutOfLine(len.value);
        final int n = ByteData.sublistView(
          frame,
          0,
          4,
        ).getUint32(0, Endian.little);
        final Map<String, Object?> json =
            (jsonDecode(utf8.decode(Uint8List.sublistView(frame, 4, 4 + n)))
                    as Map<Object?, Object?>)
                .cast<String, Object?>();
        return (
          out: json,
          blob: Uint8List.fromList(Uint8List.sublistView(frame, 4 + n)),
        );
      } finally {
        b._lib.freeBytes(out.value, len.value);
      }
    });
  }

  /// 按插件网络授权批量核对地址（一次 FFI）：同序返回规范化 URL，不在授权内的为 null。
  static List<String?> checkUrls(
    int handle,
    List<String> urls, {
    required bool media,
  }) {
    if (urls.isEmpty) return const <String?>[];
    final _PluginBindings b = _PluginBindings.instance;
    final Uint8List u = utf8.encode(jsonEncode(urls));
    final Map<String, Object?> r = b.callJson(
      b.checkUrls,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) => f(
        Pointer<Void>.fromAddress(handle),
        _copyIn(u, a),
        u.length,
        media ? 1 : 0,
        out,
        len,
      ),
    );
    return <String?>[
      for (final Object? x in r['urls']! as List<Object?>) x as String?,
    ];
  }

  /// 凭据保险库（`native/fushi_music/src/plugin/vault.rs`）：[op] =
  /// `{"op":"get"|"set"|"remove"|"clear","plugin":id,"key"?,"value"?}`。
  static Map<String, Object?> vault(String root, Map<String, Object?> op) {
    final _PluginBindings b = _PluginBindings.instance;
    final Uint8List r = utf8.encode(root);
    final Uint8List o = utf8.encode(jsonEncode(op));
    return b.callJson(
      b.vault,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
          f(_copyIn(r, a), r.length, _copyIn(o, a), o.length, out, len),
    );
  }

  static void close(int handle) {
    if (handle == 0) return;
    _PluginBindings.instance.close.fn(Pointer<Void>.fromAddress(handle));
  }
}

/// 后台 isolate 版本：哈希校验、解压与执行 JS 都可能超过 1 ms，不放 UI isolate。
/// 句柄是原生指针地址，同一句柄的调用由 [MusicPluginInstance] 串行化。
abstract final class MusicPluginNativeAsync {
  static Future<Map<String, Object?>> inspect(Uint8List zip) =>
      runIsolateWithRoots(() => MusicPluginNative.inspect(zip));

  static Future<Map<String, Object?>> verify(String dir) =>
      runIsolateWithRoots(() => MusicPluginNative.verify(dir));

  static Future<Map<String, Object?>> install(
    Uint8List zip,
    String root,
    String digest,
  ) => runIsolateWithRoots(() => MusicPluginNative.install(zip, root, digest));

  static Future<({int handle, Map<String, Object?> summary})> open(
    String dir,
    int budgetMs,
  ) => runIsolateWithRoots(() => MusicPluginNative.open(dir, budgetMs));

  /// 保险库读写（Windows 上每次经 DPAPI 解封数据密钥，放后台 isolate）。
  static Future<Map<String, Object?>> vault(
    String root,
    Map<String, Object?> op,
  ) => runIsolateWithRoots(() => MusicPluginNative.vault(root, op));
}

/// 插件实例推进 JS 的执行面：[MusicPluginStepWorker] 是唯一的生产实现；测试经
/// [MusicPluginInstance.open] 的 `spawnStepper` 换成替身（注入 step 的失败）。
abstract interface class MusicPluginStepper {
  /// 跑一次 [MusicPluginNative.step]。失败以原异常结束（原生库加载失败就是
  /// [NativeLibraryUnavailableError] 本身，不换成别的类型）。
  Future<({Map<String, Object?> out, Uint8List blob})> step(
    int handle,
    List<Map<String, Object?>> ops,
    TransferableTypedData blob,
  );

  /// 关闭（之后的 [step] 直接失败；在途的以异常结束）。
  void close();
}

/// 一个插件实例专属的长驻后台 isolate：step（执行 JS）全在这里跑，不每步新起 isolate。
///
/// 字节走 [TransferableTypedData]（转移所有权、不复制），ops / 结果的 JSON 编解码也在后台
/// isolate 做；UI isolate 只交出结构化的操作表与一块二进制区。回信走共享信封
/// （`package:fushi_isolate_reply`，与词典引擎 isolate 同一份实现）：成败显式标记；step 的失败
/// 把**原错误对象**送回，原生库加载失败到了宿主这边仍是 [NativeLibraryUnavailableError]；对象发不
/// 过去时退成保留类型名与文本的 [RemoteError]。后台 isolate 死了（spawn 挂着 `onError` /
/// `onExit`），全部在等的 step 以错误结束，之后的 step 直接失败。
final class MusicPluginStepWorker implements MusicPluginStepper {
  MusicPluginStepWorker._(
    this._isolate,
    this._send,
    this._replies,
    this._pending,
  );

  final Isolate _isolate;
  final SendPort _send;
  final ReceivePort _replies;
  final PendingIsolateReplies<({Map<String, Object?> out, Uint8List blob})>
  _pending;
  bool _closed = false;

  /// 后台 isolate 死了的原因（非 null 之后的 step 直接以它失败）。
  RemoteError? _dead;

  static const String _name = 'music-plugin-step';

  static Future<MusicPluginStepWorker> spawn() async {
    final ReceivePort replies = ReceivePort(_name);
    final PendingIsolateReplies<({Map<String, Object?> out, Uint8List blob})>
    pending =
        PendingIsolateReplies<({Map<String, Object?> out, Uint8List blob})>(
          decode: _decodeStep,
        );
    final Completer<SendPort> ready = Completer<SendPort>();
    MusicPluginStepWorker? worker;
    replies.listen((Object? m) {
      if (m is SendPort) {
        if (!ready.isCompleted) ready.complete(m);
        return;
      }
      if (m is IsolateReply) {
        pending.deliver(m);
        return;
      }
      // onError（[错误文本, 堆栈]）/ onExit（null）：后台 isolate 没了。
      final RemoteError death = isolateDeath(m, _name);
      worker?._dead = death;
      if (!ready.isCompleted) ready.completeError(death, death.stackTrace);
      pending.failAll(death, death.stackTrace);
    });
    final Isolate isolate;
    final SendPort send;
    try {
      isolate = await spawnOwnedIsolate<SendPort>(
        _main,
        replies.sendPort,
        debugName: _name,
        onError: replies.sendPort,
        onExit: replies.sendPort,
      );
      send = await ready.future;
    } on Object {
      // 起不来：关掉回信端口（不留一个永远没人发的 ReceivePort 拖住宿主），原样抛给调用方。
      replies.close();
      rethrow;
    }
    return worker = MusicPluginStepWorker._(isolate, send, replies, pending);
  }

  static ({Map<String, Object?> out, Uint8List blob}) _decodeStep(
    Object? value,
  ) {
    final List<Object?> r = value! as List<Object?>;
    return (
      out: (r[0]! as Map<Object?, Object?>).cast<String, Object?>(),
      blob: (r[1]! as TransferableTypedData).materialize().asUint8List(),
    );
  }

  /// 在后台 isolate 里跑一次 [MusicPluginNative.step]。
  @override
  Future<({Map<String, Object?> out, Uint8List blob})> step(
    int handle,
    List<Map<String, Object?>> ops,
    TransferableTypedData blob,
  ) {
    final RemoteError? dead = _dead;
    if (dead != null) {
      return Future<({Map<String, Object?> out, Uint8List blob})>.error(
        dead,
        dead.stackTrace,
      );
    }
    if (_closed) {
      return Future<({Map<String, Object?> out, Uint8List blob})>.error(
        StateError('插件后台 isolate 已关闭'),
      );
    }
    final ({
      IsolateRequestId id,
      Future<({Map<String, Object?> out, Uint8List blob})> result,
    })
    request = _pending.open();
    _send.send(_StepRequest(request.id, handle, ops, blob));
    return request.result;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _replies.close();
    _isolate.kill(priority: Isolate.immediate);
    _pending.failAll(StateError('插件后台 isolate 已关闭'));
  }

  static void _main(SendPort replies) {
    final ReceivePort inbox = ReceivePort();
    replies.send(inbox.sendPort);
    inbox.listen((Object? raw) {
      if (raw is! _StepRequest) {
        // 宿主只发 [_StepRequest]：别的消息是程序错误，抛成未捕获错误让宿主经 onError 结束在等的
        // step，不猜它的编号。
        throw ArgumentError.value(raw, 'raw', 'not a _StepRequest');
      }
      final _StepRequest(:id, :handle, :ops, :blob) = raw;
      try {
        final ({Map<String, Object?> out, Uint8List blob}) r =
            MusicPluginNative.step(
              handle,
              ops,
              blob.materialize().asUint8List(),
            );
        IsolateReply.sendValue(replies, id, <Object?>[
          r.out,
          TransferableTypedData.fromList(<TypedData>[r.blob]),
        ]);
      } catch (error, stack) {
        // 原错误对象送回宿主（共享信封；发不过去时退成 RemoteError），宿主按原类型结束这次
        // step。
        IsolateReply.sendError(replies, id, error, stack);
      }
    });
  }
}

/// 发给插件后台 isolate 的一次 step 请求（编号由 [PendingIsolateReplies.open] 发）。
final class _StepRequest {
  const _StepRequest(this.id, this.handle, this.ops, this.blob);

  final IsolateRequestId id;
  final int handle;
  final List<Map<String, Object?>> ops;
  final TransferableTypedData blob;
}
