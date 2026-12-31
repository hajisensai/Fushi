import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-911 守卫：fail-open 的 catch 静默吞异常致线上不可诊断。
///
/// 这批修复**不改 fail-open 语义**（继续吞 / 继续降级 / 继续返回空 / 继续 fire-and-forget），
/// 只在原本静默的 catch / 未捕获的 DB 写路径补 ErrorLogService.log（用户可见错误、计数落盘）
/// 或 ErrorLogService.logDiagnostic（预期网络失败、不计数）。
///
/// 本守卫用**方法体切片**（按方法名锚点，不用裸行号）钉住每个补日志点仍在其对应方法体内，
/// 未来有人把日志删掉会变红。
void main() {
  String libFile(String relative) =>
      File(relative).readAsStringSync().replaceAll('\r\n', '\n');

  // 容忍 dart format 把 ErrorLogService.instance.log( 折行成
  // ErrorLogService.instance 换行后 .log(，用正则匹配中间任意空白。
  // fushi_engine 里的文件走 engineLog（ErrorLogService 在 app 实现该 sink）。
  final RegExp logRe = RegExp(
    r'(ErrorLogService\.instance\s*\.|engineLog\.)log\(',
  );
  final RegExp diagRe = RegExp(
    r'(ErrorLogService\.instance\s*\.|engineLog\.)logDiagnostic\(',
  );

  group('collection_exporter.saveOrShareExport fail-open 补 log', () {
    test('catch 仍走 notify 且补 ErrorLogService.log', () {
      final DartSource ast = DartSource.library(
        'lib/src/utils/misc/collection_exporter.dart',
      );
      final String body = ast.bodyCode('saveOrShareExport');
      expect(
        body,
        contains('collectionExport.saveOrShareExport'),
        reason:
            'saveOrShareExport 的 catch 必须补 ErrorLogService.log（source tag）。',
      );
      expect(
        logRe.hasMatch(body),
        isTrue,
        reason: 'saveOrShareExport 方法体内必须有 ErrorLogService.instance.log 调用。',
      );
      // fail-open 未变：仍向用户提示导出失败。
      expect(
        body,
        contains('notify(t.collection_export_failed)'),
        reason: 'fail-open 语义未变：catch 仍 notify 用户导出失败。',
      );
    });
  });

  group('jimaku_client 预期网络失败路径补 logDiagnostic', () {
    const String jimakuPath =
        '../packages/fushi_engine/lib/media/video/jimaku_client.dart';
    late String src;
    late DartSource jimakuAst;
    setUpAll(() {
      src = libFile(jimakuPath);
      jimakuAst = DartSource.library(jimakuPath);
    });

    test('_searchEntries catch 补 diagnostic 且仍返回空列表', () {
      final String body = jimakuAst.bodyCode('_searchEntries');
      expect(body, contains('JimakuClient.searchEntries'));
      expect(diagRe.hasMatch(body), isTrue);
      expect(
        body,
        contains('return const <JimakuEntry>[];'),
        reason: 'fail-open 未变：仍返回空列表。',
      );
    });

    test('listFiles catch 补 diagnostic 且仍返回空列表', () {
      final String body = jimakuAst.bodyCode('listFiles');
      expect(body, contains('JimakuClient.listFiles'));
      expect(diagRe.hasMatch(body), isTrue);
      expect(
        body,
        contains('return const <JimakuFile>[];'),
        reason: 'fail-open 未变：仍返回空列表。',
      );
    });

    test('downloadFile catch 补 diagnostic 且仍返回 null', () {
      final String body = jimakuAst.bodyCode('downloadFile');
      expect(body, contains('JimakuClient.downloadFile'));
      expect(diagRe.hasMatch(body), isTrue);
      expect(body, contains('return null;'), reason: 'fail-open 未变：仍返回 null。');
    });

    test('纯解析兜底也补 diagnostic', () {
      expect(src, contains('JimakuClient.parseJimakuEntries'));
      expect(src, contains('JimakuClient.parseJimakuFiles'));
    });
  });

  // v92：观看时长的 DB 写挪进 StudyClock（`_flush` 已删）。BUG-3491 起播放不再写
  // 「已看」标记，`_checkCompletionAt` 只剩单集看完的外部上报（媒体追踪，会写库；由 `_reportCompletion` 去报），
  // 判定点 = 播放中每个采样点 + 离开时一次。
  group('video_watch_tracker._checkCompletionAt fire-and-forget 补 log', () {
    test('_checkCompletionAt 的上报包 try/catch 并补 ErrorLogService.log', () {
      const String trackerPath = 'lib/src/media/video/video_watch_tracker.dart';
      final String src = libFile(trackerPath);
      final DartSource tracker = DartSource.library(trackerPath);
      expect(
        callsNamed(tracker.body('_checkCompletionAt'), '_reportCompletion'),
        hasLength(1),
        reason: '上报只经 _reportCompletion，日志补在它里面。',
      );
      final String body = tracker.bodyCode('_reportCompletion');
      expect(
        body,
        contains('VideoWatchTracker.checkCompletion'),
        reason: '_reportCompletion 的上报异常必须补 ErrorLogService.log（source tag）。',
      );
      expect(
        logRe.hasMatch(body),
        isTrue,
        reason: '_reportCompletion 方法体内必须有 ErrorLogService.instance.log 调用。',
      );
      // fail-open：采样点上的判定是 unawaited fire-and-forget（异常不冒泡阻塞播放）。
      expect(
        src,
        contains('unawaited(_checkCompletionAt('),
        reason: 'fail-open：采样点判定 fire-and-forget。',
      );
    });
  });

  group('reader navigation 阅读统计 / 位置落盘补 log', () {
    test('阅读计时 flush 只委托 StudyClock；时钟写链 fail-open 保持 dirty 并 debugPrint', () {
      // v92：阅读统计的 DB 写挪进 fushi_audio 的 StudyClock（页面侧没有 try/catch 可
      // 补日志了）。fail-open 语义现在由时钟写链承担：写失败不冒泡、段留 dirty、
      // 下个 tick 用绝对值重写。fushi_audio 不依赖 ErrorLogService，只能 fushiDebugPrint。
      final String body = DartSource.library(
        'lib/src/pages/implementations/reader_fushi/controllers/'
        'reader_study_clock_controller.dart',
      ).bodyCode('flush');
      expect(
        body,
        contains('_clock?.flushNow()'),
        reason: '阅读计时 flush 只能是结算时钟，不得再自己写库。',
      );
      final String enqueue = DartSource.library(
        '../packages/fushi_audio/lib/src/audiobook/study_clock.dart',
      ).bodyCode('_enqueueWrite');
      expect(
        enqueue,
        contains('catchError('),
        reason: 'StudyClock 写链必须捕获写失败（fail-open：不阻塞阅读 / 播放）。',
      );
      expect(
        enqueue,
        contains('seg.dirty = true'),
        reason: '写失败保持 dirty，下个 tick 用绝对值重写。',
      );
      expect(
        enqueue,
        contains("fushiDebugPrint('[study-clock] write error"),
        reason:
            'fail-open 未变：保留 fushiDebugPrint 诊断（fushi_audio 零 Flutter 后的装配点）。',
      );
    });

    test('_persistPosition 的 repo.save 包 catch 并补 ErrorLogService.log', () {
      final String body = DartSource.library(
        'lib/src/pages/implementations/reader_fushi_page.dart',
      ).bodyCode('_persistPosition');
      expect(body, contains('ReaderFushi._persistPosition'));
      expect(logRe.hasMatch(body), isTrue);
    });
  });
}
