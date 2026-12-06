// 报错通道的 Dart 一半：`<p>_last_error` 的 JSON 带失败码（返回句柄的调用只拿到空指针，靠它知道码），
// 接了 ffi_exports! 的库在加载期查齐三个公共导出（缺了就是候选失败原因，不再「缺符号 = 没有原因」）。
@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:fushi_ffi_view/native_call.dart';
import 'package:fushi_ffi_view/native_library.dart';
import 'package:test/test.dart';

const NativeLibrarySpec _exports = NativeLibrarySpec.rust(
  name: 'fushi_demo_exports',
  envVar: 'FUSHI_DEMO_EXPORTS_LIB',
  abiSymbol: 'fdemo_abi_version',
  abiVersion: 1,
  commonSymbols: <String>['fdemo_extra'],
  exportsPrefix: 'fdemo',
);

/// 记账的假公共导出：`lastError` 交出 [pendingError]（读一次即取走），`freeBytes` 记下释放过的缓冲区。
final class _FakeExports {
  String? pendingError;
  final List<int> freed = <int>[];
  int stringsFreed = 0;

  late final NativeCalls calls = NativeCalls.withExports(
    freeBytes: (Pointer<Uint8> ptr, int len) {
      freed.add(len);
      malloc.free(ptr);
    },
    freeString: (Pointer<Utf8> raw) {
      stringsFreed++;
      malloc.free(raw);
    },
    lastError: () {
      final String? json = pendingError;
      pendingError = null;
      return json == null ? nullptr : json.toNativeUtf8();
    },
  );
}

typedef _Op = int Function(int);

void main() {
  group('NativeFn binds the symbol to the looked-up function (BUG-5776)', () {
    test('the lookup resolves exactly the declared symbol', () {
      final List<String> asked = <String>[];
      final NativeFn<_Op> fn = NativeFn<_Op>('fdemo_op', (String s) {
        asked.add(s);
        return (int x) => x + 1;
      });
      expect(asked, <String>['fdemo_op']);
      expect(fn.symbol, 'fdemo_op');
      expect(fn.fn(1), 2);
      expect(fn.toString(), 'NativeFn(fdemo_op)');
    });

    test('optional is null for a symbol the library does not provide', () {
      bool looked = false;
      final NativeFn<_Op>? fn = NativeFn.optional<_Op>(
        'fdemo_definitely_not_exported',
        DynamicLibrary.executable(),
        (String s) {
          looked = true;
          return (int x) => x;
        },
      );
      expect(fn, isNull);
      expect(looked, isFalse);
    });

    test('check / failure label every failure with fn.symbol', () {
      final _FakeExports fake = _FakeExports();
      final NativeFn<_Op> fn = NativeFn<_Op>(
        'fdemo_op',
        (_) =>
            (int x) => x,
      );
      expect(fake.calls.check(fn, (_Op f) => f(7)), 7);
      expect(fake.calls.failure(fn, (_Op f) => f(0)), isNull);

      fake.pendingError =
          '{"kind":"invalid_argument","message":"bad size","status":-2}';
      // inputStatuses 原样交给 classify：这个调用的 invalidArgument 是输入被拒，不是契约违反。
      final NativeCallException failed = fake.calls.failure(
        fn,
        (_Op f) => f(FfiStatus.invalidArgument),
        inputStatuses: const <int>{FfiStatus.invalidArgument},
      )!;
      expect(failed, isA<NativeInputRejected>());
      expect(failed.operation, 'fdemo_op');
      expect(failed.status, FfiStatus.invalidArgument);
      expect(failed.error?.message, 'bad size');
      expect(fake.stringsFreed, 1);

      expect(
        () => fake.calls.check(fn, (_Op f) => f(FfiStatus.badInput)),
        throwsA(
          isA<NativeCallException>()
              .having(
                (NativeCallException e) => e.operation,
                'operation',
                'fdemo_op',
              )
              .having(
                (NativeCallException e) => e.status,
                'status',
                FfiStatus.badInput,
              ),
        ),
      );
    });

    test('handle labels a null handle with fn.symbol', () {
      final _FakeExports fake = _FakeExports();
      final NativeFn<Pointer<Void> Function()> open =
          NativeFn<Pointer<Void> Function()>(
            'fdemo_open',
            (_) =>
                () => nullptr,
          );
      fake.pendingError = '{"kind":"io","message":"gone","status":-5}';
      expect(
        () => fake.calls.handle(
          open,
          (Pointer<Void> Function() f) => f(),
          path: '/tmp/x',
        ),
        throwsA(
          isA<NativeIoFailure>()
              .having(
                (NativeCallException e) => e.operation,
                'operation',
                'fdemo_open',
              )
              .having(
                (NativeCallException e) => e.status,
                'status',
                FfiStatus.ioError,
              ),
        ),
      );
      expect(
        () => fake.calls.handle(open, (Pointer<Void> Function() f) => f()),
        throwsA(
          isA<InvariantError>().having(
            (InvariantError e) => '${e.message}',
            'message',
            startsWith('fdemo_open returned a null handle'),
          ),
        ),
      );
    });

    // 「先问长度」协议的唯一入口：容量不够是协议里的正常应答（false，且把这次记下的原因读走），
    // 成功是 true，其余失败与 check 同一套定性（inputStatuses / path 原样透传）。
    test('checkFits: bufferTooSmall answers false and drains last_error', () {
      final _FakeExports fake = _FakeExports();
      int calls = 0;
      final NativeFn<_Op> fn = NativeFn<_Op>(
        'fdemo_fit',
        (_) => (int x) {
          calls++;
          return x;
        },
      );

      expect(fake.calls.checkFits(fn, (_Op f) => f(FfiStatus.ok)), isTrue);
      expect(fake.calls.checkFits(fn, (_Op f) => f(12)), isTrue);
      expect(calls, 2);
      expect(fake.stringsFreed, 0, reason: '成功不读 last_error');

      fake.pendingError =
          '{"kind":"buffer_too_small","message":"need 64","status":-4}';
      expect(
        fake.calls.checkFits(fn, (_Op f) => f(FfiStatus.bufferTooSmall)),
        isFalse,
      );
      expect(calls, 3, reason: '只调一次，不自己重试');
      expect(fake.pendingError, isNull, reason: '容量不够时导出记下的原因要读走');
      expect(fake.stringsFreed, 1);

      // 下一次失败读到的是它自己的原因，不是上面那条陈旧的。
      fake.pendingError = '{"kind":"io","message":"disk gone","status":-5}';
      expect(
        () => fake.calls.checkFits(
          fn,
          (_Op f) => f(FfiStatus.ioError),
          path: '/tmp/fit.bin',
        ),
        throwsA(
          isA<NativeIoFailure>()
              .having((NativeIoFailure e) => e.path, 'path', '/tmp/fit.bin')
              .having(
                (NativeIoFailure e) => e.operation,
                'operation',
                'fdemo_fit',
              )
              .having(
                (NativeIoFailure e) => e.error?.message,
                'error.message',
                'disk gone',
              ),
        ),
      );
    });

    test('checkFits: other failures are classified like check', () {
      final _FakeExports fake = _FakeExports();
      final NativeFn<_Op> fn = NativeFn<_Op>(
        'fdemo_fit',
        (_) =>
            (int x) => x,
      );
      fake.pendingError =
          '{"kind":"invalid_argument","message":"bad dims","status":-2}';
      expect(
        () => fake.calls.checkFits(
          fn,
          (_Op f) => f(FfiStatus.invalidArgument),
          inputStatuses: const <int>{FfiStatus.invalidArgument},
        ),
        throwsA(
          isA<NativeInputRejected>()
              .having(
                (NativeInputRejected e) => e.status,
                'status',
                FfiStatus.invalidArgument,
              )
              .having(
                (NativeInputRejected e) => e.error?.message,
                'error.message',
                'bad dims',
              ),
        ),
      );
      expect(
        () => fake.calls.checkFits(fn, (_Op f) => f(FfiStatus.invalidArgument)),
        throwsA(isA<ContractError>()),
      );
      expect(
        () => fake.calls.checkFits(fn, (_Op f) => f(FfiStatus.badInput)),
        throwsA(isA<NativeInputRejected>()),
      );
      expect(
        () => fake.calls.checkFits(fn, (_Op f) => f(FfiStatus.panic)),
        throwsA(isA<InvariantError>()),
      );
    });

    test(
      'callBytes copies and frees on success, frees and labels on failure',
      () {
        final _FakeExports fake = _FakeExports();
        int out(
          int status,
          Pointer<Pointer<Uint8>> outPtr,
          Pointer<Size> outLen,
        ) {
          final Pointer<Uint8> buf = malloc<Uint8>(3);
          buf.asTypedList(3).setAll(0, <int>[1, 2, 3]);
          outPtr.value = buf;
          outLen.value = 3;
          return status;
        }

        final NativeFn<_Op> fn = NativeFn<_Op>(
          'fdemo_bytes',
          (_) =>
              (int x) => x,
        );
        final Uint8List bytes = fake.calls.callBytes(
          fn,
          (_Op f, Pointer<Pointer<Uint8>> p, Pointer<Size> n) =>
              out(f(0), p, n),
        );
        expect(bytes, <int>[1, 2, 3]);
        expect(fake.freed, <int>[3]);

        expect(
          () => fake.calls.callBytes(
            fn,
            (_Op f, Pointer<Pointer<Uint8>> p, Pointer<Size> n) =>
                out(f(FfiStatus.badInput), p, n),
          ),
          throwsA(
            isA<NativeCallException>().having(
              (NativeCallException e) => e.operation,
              'operation',
              'fdemo_bytes',
            ),
          ),
        );
        expect(fake.freed, <int>[3, 3]);
      },
    );
  });

  test('last_error JSON carries kind, message and status', () {
    final NativeError? error = NativeError.fromLastErrorJson(
      '{"kind":"invalid_argument","message":"bad size","status":-2}',
    );
    expect(error, isNotNull);
    expect(error!.kind, 'invalid_argument');
    expect(error.message, 'bad size');
    expect(error.status, FfiStatus.invalidArgument);
  });

  test('error envelopes and malformed JSON', () {
    expect(
      NativeError.fromEnvelope(<String, Object?>{
        'error': 'gen4: not wired',
        'kind': 'unwired',
      })?.status,
      isNull,
    );
    expect(NativeError.fromLastErrorJson('not json'), isNull);
    expect(NativeError.fromLastErrorJson('{"kind":"io"}'), isNull);
  });

  test('exportsPrefix makes the three common exports required at load', () {
    expect(_exports.requiredSymbols, <String>[
      'fdemo_extra',
      'fdemo_free_bytes',
      'fdemo_free_string',
      'fdemo_last_error',
    ]);
    expect(NativeCalls.commonSymbolsOf('ffc'), <String>[
      'ffc_free_bytes',
      'ffc_free_string',
      'ffc_last_error',
    ]);
  });

  test('NativeCallException names the status and the native reason', () {
    const NativeCallException e = NativeCallException(
      'ffc_hash_ed2k_new',
      FfiStatus.panic,
      NativeError(kind: 'panic', message: 'panic: boom', status: -100),
    );
    expect(
      e.toString(),
      'NativeCallException(ffc_hash_ed2k_new): native panic: panic: panic: boom',
    );
  });

  group('classify: one failure type per return code, in every library', () {
    const NativeError reason = NativeError(
      kind: 'x',
      message: 'why',
      status: -3,
    );

    test('success is not a failure', () {
      expect(NativeCalls.classify('op', FfiStatus.ok, null), isNull);
      expect(NativeCalls.classify('op', 7, null), isNull);
    });

    test('badInput is a runtime input rejection (FormatException)', () {
      final NativeCallException? f = NativeCalls.classify(
        'op',
        FfiStatus.badInput,
        reason,
      );
      expect(f, isA<NativeInputRejected>());
      expect(f, isA<FormatException>());
      expect((f! as FormatException).message, 'op rejected its input: x: why');
      expect(f.status, FfiStatus.badInput);
    });

    test(
      'inputStatuses turns a code into an input rejection for this call',
      () {
        final NativeCallException? f = NativeCalls.classify(
          'op',
          FfiStatus.invalidArgument,
          null,
          inputStatuses: const <int>{FfiStatus.invalidArgument},
        );
        expect(f, isA<NativeInputRejected>());
        expect(f!.status, FfiStatus.invalidArgument);
      },
    );

    test('ioError is a FileSystemException carrying the path', () {
      final NativeCallException? f = NativeCalls.classify(
        'op',
        FfiStatus.ioError,
        null,
        path: '/a/b',
      );
      expect(f, isA<NativeIoFailure>());
      expect((f! as FileSystemException).path, '/a/b');
    });

    test('cancelled has exactly one type', () {
      expect(
        NativeCalls.classify('op', FfiStatus.cancelled, null),
        isA<NativeCallCancelled>(),
      );
    });

    test('crate-specific codes are domain failures for the binding', () {
      final NativeCallException? f = NativeCalls.classify(
        'op',
        FfiStatus.computeArchiveWrongPassword,
        null,
      );
      expect(f.runtimeType, NativeCallException);
      expect(f!.status, FfiStatus.computeArchiveWrongPassword);
    });

    test('contract violations are thrown as ContractError', () {
      for (final int status in <int>[
        FfiStatus.nullArgument,
        FfiStatus.invalidArgument,
        FfiStatus.bufferTooSmall,
      ]) {
        expect(
          () => NativeCalls.classify('op', status, reason),
          throwsA(
            isA<ContractError>().having(
              (ContractError e) => '${e.message}',
              'message',
              contains('why'),
            ),
          ),
        );
      }
    });

    test('panic and undefined generic codes are thrown as InvariantError', () {
      for (final int status in <int>[FfiStatus.panic, -7, -150]) {
        expect(
          () => NativeCalls.classify('op', status, null),
          throwsA(isA<InvariantError>()),
        );
      }
    });
  });

  test('explain keeps the native reason when mapping to a domain error', () {
    const NativeCallException withReason = NativeCallException(
      'ffc_ocrline_feed_png',
      FfiStatus.badInput,
      NativeError(kind: 'bad_input', message: 'PNG CRC mismatch', status: -6),
    );
    expect(
      withReason.explain('undecodable PNG'),
      'undecodable PNG: bad_input: PNG CRC mismatch',
    );
    const NativeCallException bare = NativeCallException(
      'ffc_ocrline_feed_png',
      FfiStatus.badInput,
    );
    expect(bare.explain('undecodable PNG'), 'undecodable PNG');
  });
}
