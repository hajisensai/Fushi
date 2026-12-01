// 报错通道的 Dart 一半：`<p>_last_error` 的 JSON 带失败码（返回句柄的调用只拿到空指针，靠它知道码），
// 接了 ffi_exports! 的库在加载期查齐三个公共导出（缺了就是候选失败原因，不再「缺符号 = 没有原因」）。
@TestOn('vm')
library;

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
