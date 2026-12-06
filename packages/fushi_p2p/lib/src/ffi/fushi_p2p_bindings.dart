// 手写 FFI 绑定：native/fushi_p2p/src/lib.rs 导出的 C ABI（`fp2p_*`）。
//
// 返回 `char*` 的函数（除 fp2p_version 外）一律由调用方 fp2p_string_free 释放；
// 高层封装见 ../fushi_p2p_endpoint.dart，别在业务代码里直接调这些。
//
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi' as ffi;
import 'package:fushi_ffi_view/native_call.dart' show NativeFn;

/// 不透明的端点句柄（Rust 侧 `Box<P2p>`）。
final class Fp2pEndpoint extends ffi.Opaque {}

typedef _VersionC = ffi.Pointer<ffi.Char> Function();
typedef _StringFreeC = ffi.Void Function(ffi.Pointer<ffi.Char>);
typedef _StringFreeDart = void Function(ffi.Pointer<ffi.Char>);
typedef _LastErrorC = ffi.Pointer<ffi.Char> Function();
typedef _CreateC =
    ffi.Pointer<Fp2pEndpoint> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Char>,
    );
typedef _InfoC = ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>);
typedef _OnlineC =
    ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, ffi.Uint32);
typedef _OnlineDart =
    ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, int);
typedef _PortC =
    ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, ffi.Uint16);
typedef _PortDart =
    ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, int);
typedef _ForwardC =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<Fp2pEndpoint>,
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Char>,
    );
typedef _StatusC =
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<Fp2pEndpoint>,
      ffi.Pointer<ffi.Char>,
    );
typedef _NetworkChangeC =
    ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>);
typedef _CloseC = ffi.Void Function(ffi.Pointer<Fp2pEndpoint>);
typedef _CloseDart = void Function(ffi.Pointer<Fp2pEndpoint>);

/// `fp2p_*` 符号表。构造时就把全部符号解析完：缺符号 = 库不对，立刻抛
/// [ArgumentError]，由 [FushiP2p.load] 转成带路径的 [NativeLibraryUnavailableError]。可选符号（后加的、旧原生库
/// 没有也不影响其余能力的）用 [NativeFn.optional] 查，缺了是 null。
class FushiP2pBindings {
  FushiP2pBindings(ffi.DynamicLibrary lib)
    : fp2p_version = NativeFn(
        'fp2p_version',
        (String s) => lib.lookupFunction<_VersionC, _VersionC>(s),
      ),
      fp2p_string_free = NativeFn(
        'fp2p_string_free',
        (String s) => lib.lookupFunction<_StringFreeC, _StringFreeDart>(s),
      ),
      fp2p_last_error = NativeFn(
        'fp2p_last_error',
        (String s) => lib.lookupFunction<_LastErrorC, _LastErrorC>(s),
      ),
      fp2p_endpoint_create = NativeFn(
        'fp2p_endpoint_create',
        (String s) => lib.lookupFunction<_CreateC, _CreateC>(s),
      ),
      fp2p_endpoint_info = NativeFn(
        'fp2p_endpoint_info',
        (String s) => lib.lookupFunction<_InfoC, _InfoC>(s),
      ),
      fp2p_endpoint_online = NativeFn(
        'fp2p_endpoint_online',
        (String s) => lib.lookupFunction<_OnlineC, _OnlineDart>(s),
      ),
      fp2p_host_listen = NativeFn(
        'fp2p_host_listen',
        (String s) => lib.lookupFunction<_PortC, _PortDart>(s),
      ),
      fp2p_client_forward = NativeFn(
        'fp2p_client_forward',
        (String s) => lib.lookupFunction<_ForwardC, _ForwardC>(s),
      ),
      fp2p_client_forward_stop = NativeFn(
        'fp2p_client_forward_stop',
        (String s) => lib.lookupFunction<_PortC, _PortDart>(s),
      ),
      fp2p_conn_status = NativeFn(
        'fp2p_conn_status',
        (String s) => lib.lookupFunction<_StatusC, _StatusC>(s),
      ),
      fp2p_host_peer = NativeFn(
        'fp2p_host_peer',
        (String s) => lib.lookupFunction<_PortC, _PortDart>(s),
      ),
      fp2p_network_change = NativeFn.optional(
        'fp2p_network_change',
        lib,
        (String s) => lib.lookupFunction<_NetworkChangeC, _NetworkChangeC>(s),
      ),
      fp2p_endpoint_close = NativeFn(
        'fp2p_endpoint_close',
        (String s) => lib.lookupFunction<_CloseC, _CloseDart>(s),
      );

  /// 库版本（静态存储，不要 free）。
  final NativeFn<ffi.Pointer<ffi.Char> Function()> fp2p_version;

  /// 释放本库返回的 `char*`。
  final NativeFn<void Function(ffi.Pointer<ffi.Char>)> fp2p_string_free;

  /// 本线程最近一次 create 失败原因；可能为 NULL。
  final NativeFn<ffi.Pointer<ffi.Char> Function()> fp2p_last_error;

  /// `(secret_key_hex?, relay_urls_json?)` → 句柄；失败 NULL。
  final NativeFn<
    ffi.Pointer<Fp2pEndpoint> Function(
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Char>,
    )
  >
  fp2p_endpoint_create;

  /// 端点信息 JSON。
  final NativeFn<ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>)>
  fp2p_endpoint_info;

  /// 等连上 home relay（阻塞至多 timeout_ms），返回信息 JSON + `online`。
  final NativeFn<ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, int)>
  fp2p_endpoint_online;

  /// 主机转发到 127.0.0.1:port；0 = 停止。
  final NativeFn<ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, int)>
  fp2p_host_listen;

  /// `(node_id, addr_hint_json?)` → `{"port":N}`。
  final NativeFn<
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<Fp2pEndpoint>,
      ffi.Pointer<ffi.Char>,
      ffi.Pointer<ffi.Char>,
    )
  >
  fp2p_client_forward;

  /// 停止本地转发口。
  final NativeFn<ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, int)>
  fp2p_client_forward_stop;

  /// 到某节点的连接/路径状态 JSON。
  final NativeFn<
    ffi.Pointer<ffi.Char> Function(
      ffi.Pointer<Fp2pEndpoint>,
      ffi.Pointer<ffi.Char>,
    )
  >
  fp2p_conn_status;

  /// 主机侧：本地源端口 → 隧道对端 {"nodeId":hex|null}。
  final NativeFn<ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>, int)>
  fp2p_host_peer;

  /// OS 报告网络变化，让 iroh 重新探测路径（异步执行、立即返回）。可选：旧原生库
  /// 没有这个符号时为 null，只是收不到网络变化通知。
  final NativeFn<ffi.Pointer<ffi.Char> Function(ffi.Pointer<Fp2pEndpoint>)>?
  fp2p_network_change;

  /// 关闭并释放句柄。
  final NativeFn<void Function(ffi.Pointer<Fp2pEndpoint>)> fp2p_endpoint_close;
}
