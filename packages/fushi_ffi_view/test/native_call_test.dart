// 报错通道的 Dart 一半：`<p>_last_error` 的 JSON 带失败码（返回句柄的调用只拿到空指针，靠它知道码），
// 接了 ffi_exports! 的库在加载期查齐三个公共导出（缺了就是候选失败原因，不再「缺符号 = 没有原因」）。
@TestOn('vm')
library;

import 'dart:io';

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

void main() {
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
