import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// 推荐词典「学习语言」维度：非日语学习语言动态生成 wty 双语/单语条目，
/// 日语路径必须与旧 [DictionaryDownloader.catalogForLang] 完全一致（零破坏）。
void main() {
  group('catalogForLearningLang', () {
    test('日语学习语言 == 旧目录（行为零变化）', () {
      for (final String gloss in ['en', 'zh', 'ko', 'de', 'ja']) {
        final List<RecommendedDictionary> legacy =
            DictionaryDownloader.catalogForLang(gloss);
        final List<RecommendedDictionary> viaLearning =
            DictionaryDownloader.catalogForLearningLang(
              learningLang: 'ja',
              glossLang: gloss,
            );
        expect(
          viaLearning.map((d) => d.matchPrefix).toList(),
          legacy.map((d) => d.matchPrefix).toList(),
          reason: 'gloss=$gloss 时日语目录必须与旧实现逐条一致',
        );
      }
    });

    test('学英语 + 中文释义 → 双语 en-zh + 英语兜底不重复 + 单语 en-en', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'en',
            glossLang: 'zh',
          );
      expect(cat.map((d) => d.matchPrefix), ['wty-en-zh', 'wty-en-en']);
      expect(cat[0].category, DictionaryCategory.bilingual);
      expect(
        cat[0].url,
        'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/dict/en/zh/wty-en-zh.zip',
      );
      expect(cat[1].category, DictionaryCategory.monolingual);
    });

    test('学中文 + 日语释义 → zh-ja、zh-en 兜底、zh-zh 单语', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'zh',
            glossLang: 'ja',
          );
      expect(cat.map((d) => d.matchPrefix), [
        'wty-zh-ja',
        'wty-zh-en',
        'wty-zh-zh',
      ]);
    });

    test('释义语言 == 学习语言 → 只有英语兜底双语 + 单语', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'ko',
            glossLang: 'ko',
          );
      expect(cat.map((d) => d.matchPrefix), ['wty-ko-en', 'wty-ko-ko']);
    });

    test('受限源语言（hu）缺 sv 目标与单语 → 只剩英语兜底', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'hu',
            glossLang: 'sv',
          );
      expect(cat.map((d) => d.matchPrefix), ['wty-hu-en']);
    });

    test('id 源缺 mn 目标但保留单语', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'id',
            glossLang: 'mn',
          );
      expect(cat.map((d) => d.matchPrefix), ['wty-id-en', 'wty-id-id']);
    });

    test('非日语目录不含日语专属条目（JPDB/KANJIDIC 等）', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'en',
            glossLang: 'zh',
          );
      expect(
        cat.where((d) => !d.matchPrefix.startsWith('wty-')),
        isEmpty,
        reason: '非日语学习语言只应有 wty 动态条目',
      );
    });
  });

  group('defaultSelectionForLearningLang', () {
    test('日语委托旧默认勾选', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLang('zh');
      expect(
        DictionaryDownloader.defaultSelectionForLearningLang(
          learningLang: 'ja',
          glossLang: 'zh',
          workingCatalog: cat,
        ),
        DictionaryDownloader.defaultSelectionForLang('zh', cat),
      );
    });

    test('非日语默认勾第一个双语条目', () {
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'en',
            glossLang: 'zh',
          );
      final Set<int> sel = DictionaryDownloader.defaultSelectionForLearningLang(
        learningLang: 'en',
        glossLang: 'zh',
        workingCatalog: cat,
      );
      expect(sel, {0});
      expect(cat[0].matchPrefix, 'wty-en-zh');
    });

    test('无双语（受限对全灭时）回落单语；目录空则空选', () {
      // en 学 en 释义：无双语（同语言），应勾英英单语。
      final List<RecommendedDictionary> cat =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'en',
            glossLang: 'en',
          );
      expect(cat.map((d) => d.matchPrefix), ['wty-en-en']);
      expect(
        DictionaryDownloader.defaultSelectionForLearningLang(
          learningLang: 'en',
          glossLang: 'en',
          workingCatalog: cat,
        ),
        {0},
      );
      expect(
        DictionaryDownloader.defaultSelectionForLearningLang(
          learningLang: 'en',
          glossLang: 'en',
          workingCatalog: const <RecommendedDictionary>[],
        ),
        isEmpty,
      );
    });
  });

  group('indexUrl 对任意 wty 语言对派生（在线更新能力保持）', () {
    test('wty-en-zh → 独立 index 端点', () {
      final RecommendedDictionary d = DictionaryDownloader.wtyPairDict(
        srcLang: 'en',
        tgtLang: 'zh',
      )!;
      expect(
        d.indexUrl,
        'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/index/wty-en-zh-index.json?download=true',
      );
      expect(d.isCatalogUpdatable, isTrue);
    });

    test('旧 ja 条目派生不变（wty-ja-en）', () {
      final RecommendedDictionary d = DictionaryDownloader.catalog.singleWhere(
        (x) => x.matchPrefix == 'wty-ja-en',
      );
      expect(
        d.indexUrl,
        'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/index/wty-ja-en-index.json?download=true',
      );
    });
  });

  group('wtyPairAvailable 矩阵规则', () {
    test('主流语言对全可用', () {
      expect(DictionaryDownloader.wtyPairAvailable('en', 'zh'), isTrue);
      expect(DictionaryDownloader.wtyPairAvailable('zh', 'hu'), isTrue);
      expect(DictionaryDownloader.wtyPairAvailable('ja', 'mn'), isTrue);
    });

    test('受限源 × 缺失目标 不可用', () {
      expect(DictionaryDownloader.wtyPairAvailable('hu', 'hu'), isFalse);
      expect(DictionaryDownloader.wtyPairAvailable('sv', 'mn'), isFalse);
      expect(DictionaryDownloader.wtyPairAvailable('mn', 'sl'), isFalse);
      expect(
        DictionaryDownloader.wtyPairAvailable('id', 'id'),
        isTrue,
        reason: 'id 有单语，只缺 hu/sl/sv/mn 目标',
      );
    });

    test('未知语言码不可用', () {
      expect(DictionaryDownloader.wtyPairAvailable('xx', 'en'), isFalse);
      expect(DictionaryDownloader.wtyPairAvailable('en', 'xx'), isFalse);
    });
  });

  group('印地语（hi）WTY 目录与语言对矩阵', () {
    const Set<String> publishedHindiTargets = <String>{
      'de',
      'el',
      'en',
      'es',
      'fr',
      'it',
      'ja',
      'ko',
      'ms',
      'nl',
      'pl',
      'pt',
      'ru',
      'th',
      'tr',
      'vi',
      'zh',
    };
    const Set<String> unpublishedHindiTargets = <String>{
      'hi',
      'hu',
      'sl',
      'sv',
      'id',
      'mn',
      'cs',
    };

    test('availableLanguages 含 hi 自称', () {
      expect(DictionaryDownloader.availableLanguages['hi'], 'हिन्दी');
    });

    test('hi 源仅开放已发布的 17 个主目标包（无 hi-hi 单语，无未发布目标）', () {
      for (final String tgt in publishedHindiTargets) {
        expect(
          DictionaryDownloader.wtyPairAvailable('hi', tgt),
          isTrue,
          reason: 'hi->$tgt 应可用',
        );
        final RecommendedDictionary dict = DictionaryDownloader.wtyPairDict(
          srcLang: 'hi',
          tgtLang: tgt,
        )!;
        expect(dict.matchPrefix, 'wty-hi-$tgt');
        expect(
          dict.url,
          'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/dict/hi/$tgt/wty-hi-$tgt.zip',
        );
        expect(
          dict.indexUrl,
          'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/index/wty-hi-$tgt-index.json?download=true',
        );
        expect(dict.isCatalogUpdatable, isTrue);
      }

      for (final String tgt in unpublishedHindiTargets) {
        expect(
          DictionaryDownloader.wtyPairAvailable('hi', tgt),
          isFalse,
          reason: 'hi->$tgt 上游未发布，绝不能产出 404 条目',
        );
        expect(
          DictionaryDownloader.wtyPairDict(srcLang: 'hi', tgtLang: tgt),
          isNull,
        );
      }
    });

    test('学印地语目录与默认勾选：常见释义、未发布释义、同语释义都不含 404', () {
      final List<RecommendedDictionary> hiZh =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'hi',
            glossLang: 'zh',
          );
      expect(hiZh.map((d) => d.matchPrefix), ['wty-hi-zh', 'wty-hi-en']);
      expect(
        DictionaryDownloader.defaultSelectionForLearningLang(
          learningLang: 'hi',
          glossLang: 'zh',
          workingCatalog: hiZh,
        ),
        {0},
      );

      final List<RecommendedDictionary> hiEn =
          DictionaryDownloader.catalogForLearningLang(
            learningLang: 'hi',
            glossLang: 'en',
          );
      expect(hiEn.map((d) => d.matchPrefix), ['wty-hi-en']);

      for (final String fallbackGloss in <String>['hi', 'hu', 'cs', 'id']) {
        final List<RecommendedDictionary> cat =
            DictionaryDownloader.catalogForLearningLang(
              learningLang: 'hi',
              glossLang: fallbackGloss,
            );
        expect(cat.map((d) => d.matchPrefix), [
          'wty-hi-en',
        ], reason: 'gloss=$fallbackGloss 应回落到唯一有效的 wty-hi-en');
        expect(
          DictionaryDownloader.defaultSelectionForLearningLang(
            learningLang: 'hi',
            glossLang: fallbackGloss,
            workingCatalog: cat,
          ),
          {0},
        );
      }
    });

    test('反向对（其他语言→hi）走上游真实发布的 -gloss.zip 与 -gloss-index.json', () {
      for (final String src in <String>['en', 'ja', 'zh', 'ko', 'de']) {
        expect(DictionaryDownloader.wtyPairAvailable(src, 'hi'), isTrue);
        final RecommendedDictionary d = DictionaryDownloader.wtyPairDict(
          srcLang: src,
          tgtLang: 'hi',
        )!;
        expect(d.matchPrefix, 'wty-$src-hi-gloss');
        expect(
          d.url,
          'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/dict/$src/hi/wty-$src-hi-gloss.zip',
        );
        expect(
          d.indexUrl,
          'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/index/wty-$src-hi-gloss-index.json?download=true',
        );
        expect(d.isCatalogUpdatable, isTrue);
      }

      for (final String limited in <String>['hu', 'sl', 'sv', 'id', 'mn']) {
        expect(
          DictionaryDownloader.wtyPairAvailable(limited, 'hi'),
          isFalse,
          reason: '$limited->hi 上游为 404',
        );
      }

      // 日语目录 + hi 释义：带动态 wty-ja-hi-gloss 并默认勾选。
      final List<RecommendedDictionary> jaHi =
          DictionaryDownloader.catalogForLang('hi');
      final int idx = jaHi.indexWhere(
        (d) => d.matchPrefix == 'wty-ja-hi-gloss',
      );
      expect(idx, isNonNegative);
      expect(
        jaHi[idx].url,
        'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/dict/ja/hi/wty-ja-hi-gloss.zip',
      );
      expect(
        jaHi[idx].indexUrl,
        'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/index/wty-ja-hi-gloss-index.json?download=true',
      );
      expect(
        DictionaryDownloader.defaultSelectionForLang('hi', jaHi),
        contains(idx),
      );
    });

    test('所有仅发布 -gloss.zip 的目标语言（hu/sl/sv/mn/hi）统一派生 -gloss URL 与 indexUrl', () {
      for (final String tgt in <String>['hu', 'sl', 'sv', 'mn', 'hi']) {
        final RecommendedDictionary d = DictionaryDownloader.wtyPairDict(
          srcLang: 'en',
          tgtLang: tgt,
        )!;
        expect(d.matchPrefix, 'wty-en-$tgt-gloss');
        expect(
          d.url,
          'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/dict/en/$tgt/wty-en-$tgt-gloss.zip',
        );
        expect(
          d.indexUrl,
          'https://huggingface.co/datasets/daxida/wty-release/resolve/main/latest/index/wty-en-$tgt-gloss-index.json?download=true',
        );
      }
    });
  });
}
