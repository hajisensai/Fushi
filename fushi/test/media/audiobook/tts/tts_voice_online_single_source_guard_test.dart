// tests-for-changes: fushi/lib/**

import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/source_corpus.dart';

/// 「这份声音预设在不在线」只有一个判据：引擎侧的 `TtsProviderDescriptor.isOnline(preset)`
/// （分类用 `categoryOf(preset)`）。
///
/// 同一个引擎可以因预设而异（自定义 HTTP 选了内置在线模板），直接读引擎的
/// `capabilities.online` 或拿引擎的 `category` 和 `online` 比较，都会把这种声音当成自建：
/// 少了隐私 / 计费提示，限流参数不生效。
void main() {
  final RegExp engineLevel = RegExp(
    r'capabilities\s*\.\s*online\b'
    r'|category\s*[!=]=\s*TtsProviderCategory\s*\.\s*online\b'
    r'|TtsProviderCategory\s*\.\s*online\s*[!=]=',
  );

  test('判据认得出三种旧写法，放过按预设判断的写法', () {
    for (final String bad in <String>[
      'descriptor?.capabilities.online ?? false',
      'd.category !=\n    TtsProviderCategory.online',
      'TtsProviderCategory.online == d.category',
    ]) {
      expect(engineLevel.hasMatch(bad), isTrue, reason: bad);
    }
    for (final String good in <String>[
      'descriptor.isOnline(preset)',
      'descriptor.category != TtsProviderCategory.system',
      'TtsProviderCategory.online => FushiIcons.cloud',
    ]) {
      expect(engineLevel.hasMatch(good), isFalse, reason: good);
    }
  });

  test('app 里没有按引擎判断声音在不在线的地方', () {
    final List<SourceFile> sources = dartSourcesUnder('lib');
    expect(sources, isNotEmpty);
    expect(
      <String>[
        for (final SourceFile f in sources)
          if (engineLevel.hasMatch(f.maskedCode)) f.path,
      ],
      isEmpty,
      reason: '改用 TtsProviderDescriptor.isOnline(preset) / categoryOf(preset)',
    );
  });
}
