import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/diag_channels.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 原生证据通道登记表（`diag_channels.dart`）：定位、读后清、按严重度折入只有一份实现，
/// 每种原生证据只是登记表里的一项。这里钉路径（与 native 端硬钉一致）、读后清语义与
/// 严重度路由。
void main() {
  const String localAppData = r'C:\Users\u\AppData\Local';

  group('resolveLocalAppDataFile', () {
    test('非 Windows / LOCALAPPDATA 缺失或为空 → null', () {
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: false,
          localAppData: r'C:\x',
        ),
        isNull,
      );
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: true,
          localAppData: null,
        ),
        isNull,
      );
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: true,
          localAppData: '',
        ),
        isNull,
      );
    });

    test('Windows 下拼出 %LOCALAPPDATA%\\<relative>', () {
      expect(
        resolveLocalAppDataFile(
          r'Fushi\x.log',
          isWindows: true,
          localAppData: r'C:\ad',
        )?.path,
        r'C:\ad\Fushi\x.log',
      );
    });
  });

  group('登记表', () {
    test('每个通道的路径与 native 写入端逐字一致', () {
      final Map<String, String> paths = <String, String>{
        for (final NativeEvidenceChannel c in kNativeEvidenceChannels)
          c.id: c.resolve(isWindows: true, localAppData: localAppData)!.path,
      };
      expect(paths, <String, String>{
        'wgc_capture': '$localAppData\\Fushi\\wgc_capture.log',
        'present_stall': '$localAppData\\Fushi\\present_stall.log',
        'hang_watchdog': '$localAppData\\Fushi\\crashdumps\\hang_watchdog.log',
        'code_integrity':
            '$localAppData\\Fushi\\crashdumps\\code_integrity.log',
      });
    });

    test('id / 路径 / source 都不重复', () {
      Set<String> distinct(String Function(NativeEvidenceChannel) f) =>
          kNativeEvidenceChannels.map(f).toSet();
      final int n = kNativeEvidenceChannels.length;
      expect(distinct((NativeEvidenceChannel c) => c.id).length, n);
      expect(distinct((NativeEvidenceChannel c) => c.relativePath).length, n);
      expect(distinct((NativeEvidenceChannel c) => c.source).length, n);
    });

    test('严重度：卡死与系统拦截进用户可见错误段，WGC / present 取证进诊断段', () {
      expect(hangWatchdogChannel.severity, DiagSeverity.error);
      expect(codeIntegrityChannel.severity, DiagSeverity.error);
      expect(wgcCaptureChannel.severity, DiagSeverity.diagnostic);
      expect(presentStallChannel.severity, DiagSeverity.diagnostic);
    });
  });

  group('readAndClearTextFile', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('diag_channels'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {
        // Windows 句柄释放时机不可控，留给 OS 回收。
      }
    });

    test('不存在 / 只有空白 → null', () {
      expect(readAndClearTextFile(File('${tmp.path}/missing.log')), isNull);
      final File blank = File('${tmp.path}/blank.log')
        ..writeAsStringSync('  \r\n ');
      expect(readAndClearTextFile(blank), isNull);
    });

    test('有内容 → 返回去掉首尾空白的内容并清空，再读为 null', () {
      final File f = File('${tmp.path}/e.log')
        ..writeAsStringSync('line1\r\nline2\r\n');
      expect(readAndClearTextFile(f), 'line1\r\nline2');
      expect(f.existsSync(), isTrue);
      expect(f.readAsStringSync(), isEmpty);
      expect(readAndClearTextFile(f), isNull);
    });

    test('native 写出的非法 UTF-8 也读得出（容错解码），不丢整份证据', () {
      final File f = File('${tmp.path}/bad.log')
        ..writeAsBytesSync(<int>[0x6F, 0x6B, 0x20, 0xFF, 0xFE, 0x21]);
      expect(readAndClearTextFile(f), startsWith('ok '));
      expect(f.readAsBytesSync(), isEmpty);
    });
  });

  group('foldNativeEvidenceChannel', () {
    late Directory tmp;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('diag_channels_fold');
      await ErrorLogService.instance.init(
        directoryOverride: Directory('${tmp.path}/log')..createSync(),
      );
      await ErrorLogService.instance.clear();
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    File seed(NativeEvidenceChannel c, String body) {
      final File f = c.resolve(isWindows: true, localAppData: tmp.path)!;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(body);
      return f;
    }

    test('error 通道进用户可见错误，diagnostic 通道进诊断段；都读后清', () {
      final ErrorLogService sink = ErrorLogService.instance;
      final File hang = seed(hangWatchdogChannel, 'pid=1 stalled 13700 ms');
      final File wgc = seed(wgcCaptureChannel, 'evt=create-pool pool=0x1');
      for (final NativeEvidenceChannel c in kNativeEvidenceChannels) {
        foldNativeEvidenceChannel(
          c,
          isWindows: true,
          localAppData: tmp.path,
          sink: sink,
        );
      }
      expect(sink.entries.map((ErrorLogEntry e) => e.source), <String>[
        'MainThread.hangRecovered',
      ]);
      expect(sink.entries.single.error, contains('pid=1 stalled 13700 ms'));
      expect(
        sink.diagnosticEntries.map((ErrorLogEntry e) => e.source),
        <String>['WGC.captureLog'],
      );
      expect(
        sink.diagnosticEntries.single.error,
        startsWith(wgcCaptureChannel.header),
      );
      expect(hang.readAsStringSync(), isEmpty);
      expect(wgc.readAsStringSync(), isEmpty);
    });

    test('非 Windows 不折入', () {
      seed(codeIntegrityChannel, 'blocked x.dll');
      expect(
        foldNativeEvidenceChannel(
          codeIntegrityChannel,
          isWindows: false,
          localAppData: tmp.path,
          sink: ErrorLogService.instance,
        ),
        isFalse,
      );
      expect(ErrorLogService.instance.entries, isEmpty);
    });
  });
}
