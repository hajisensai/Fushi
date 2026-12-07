import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_studio_availability.dart';
import 'package:fushi_core/fushi_core.dart' show BookFormat;

import '../../../../helpers/source_guard.dart';

/// BUG-5827：「有声书工作室」入口的唯一判据，以及阅读器两条入口（听书入口 / 有声书
/// 面板）都按它露出工作室——以前挂上音频后顶栏按钮与快捷键 B 改开有声书面板，面板里
/// 没有工作室，工作室就够不到了。
void main() {
  group('audiobookStudioAvailable', () {
    test('EPUB + 听书模块开着：能进（没挂音频 / 挂着自己的配对有声书都行）', () {
      expect(
        audiobookStudioAvailable(
          format: BookFormat.epub,
          listeningEnabled: true,
          bookKey: 'k',
        ),
        isTrue,
      );
      expect(
        audiobookStudioAvailable(
          format: BookFormat.epub,
          listeningEnabled: true,
          bookKey: 'k',
          subtitleBookUid: 'srtbook_epub_k',
        ),
        isTrue,
        reason: 'EPUB 有声书的配对行，正文是用户自己的书',
      );
      expect(
        audiobookStudioAvailable(
          format: BookFormat.epub,
          listeningEnabled: true,
          bookKey: 'localKey',
          subtitleBookUid: 'srtbook_epub_peerKey',
        ),
        isTrue,
        reason: '从对端下载的配对行 uid 保留对端键；I1 只按前缀判配对行（isPairedSrtBookRow）',
      );
    });

    test('听书模块关闭：不能', () {
      expect(
        audiobookStudioAvailable(
          format: BookFormat.epub,
          listeningEnabled: false,
          bookKey: 'k',
        ),
        isFalse,
      );
    });

    test('非 EPUB（PDF / 漫画）或书行缺失：不能', () {
      for (final BookFormat? format in <BookFormat?>[
        BookFormat.pdf,
        BookFormat.manga,
        null,
      ]) {
        expect(
          audiobookStudioAvailable(
            format: format,
            listeningEnabled: true,
            bookKey: 'k',
          ),
          isFalse,
          reason: '$format',
        );
      }
    });

    test('正文由字幕生成的字幕书 / 没有书行：不能', () {
      expect(
        audiobookStudioAvailable(
          format: BookFormat.epub,
          listeningEnabled: true,
          bookKey: 'k',
          subtitleBookUid: 'srtbook_1700000000000',
        ),
        isFalse,
      );
      expect(
        audiobookStudioAvailable(
          format: BookFormat.epub,
          listeningEnabled: true,
          bookKey: '',
        ),
        isFalse,
      );
    });
  });

  group('阅读器接线（源码守卫）', () {
    final String tts = File(
      'lib/src/pages/implementations/reader_fushi/tts.part.dart',
    ).readAsStringSync();
    final String chrome = File(
      'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
    ).readAsStringSync();

    test('阅读器的工作室判据就是共享判据（按书格式 + 正文来源）', () {
      final String getter = methodBody(tts, 'bool get _canOpenAudiobookStudio');
      expect(getter, contains('audiobookStudioAvailable('));
      expect(getter, contains('format: _session.format'));
      expect(getter, contains('subtitleBookUid: _audioCues.srtBookUid'));
    });

    test('听书入口（没挂音频）与有声书面板（挂着音频）都按同一判据给工作室', () {
      final String entry = methodBody(tts, 'Future<void> _openListenEntry(');
      expect(
        RegExp(
          r'if \(_canOpenAudiobookStudio\)\s*'
          r'FushiChoiceOption<_ListenEntryChoice>\(\s*'
          r'value: _ListenEntryChoice\.makeAudiobook',
        ).hasMatch(entry),
        isTrue,
      );
      expect(
        RegExp(
          r'onOpenAudiobookStudio: _canOpenAudiobookStudio\s*\?\s*'
          r'\(\) => unawaited\(_openTtsStudio\(\)\)',
        ).hasMatch(chrome),
        isTrue,
        reason: '有声书面板的工作室行走与听书入口同一个 _openTtsStudio 流程',
      );
    });
  });
}
