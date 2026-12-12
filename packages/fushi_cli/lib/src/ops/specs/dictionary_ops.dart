/// 词典域的操作声明（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §8）。实现在 app
/// `fushi/lib/src/ops/ctl_dictionary_routes.dart`（`buildDictionaryBrowseOps`），CLI 命令在
/// `commands/dictionary_commands.dart`，都引用这里的同一个对象。
///
/// 现在只有「翻阅」给出的两个只读能力：按键表检索、按键取整条词条。词典管理 / 查词等
/// 旧的手写路由还没迁过来（只减不增）；「在 app 里打开某词条」这类 UI 控制操作待决 D16。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class DictionaryOps {
  /// 路由根。
  static const String root = '/api/admin/dictionaries';

  /// [headwordsSearch] 每本词典默认 / 最多给几条。
  static const int defaultLimit = 20;
  static const int maxLimit = 200;

  /// [articleGet] 默认 / 最多给多少字（全部记录合计）。
  static const int defaultMaxChars = 4000;
  static const int maxMaxChars = 50000;

  static const OpParam searchQuery = OpParam.string(
    'query',
    description:
        'Headword text to look up in the dictionaries\' headword lists '
        '(matched case-, width- and kana-insensitively, punctuation ignored). '
        'Not a deinflecting lookup: "食べた" will not find "食べる".',
    required: true,
  );

  static const OpParam searchMatch = OpParam.string(
    'match',
    description:
        'prefix (default): headwords starting with the query; exact: '
        'headwords equal to it. suffix / contains are reserved and currently '
        'return no rows.',
    enumValues: <String>['prefix', 'exact', 'suffix', 'contains'],
  );

  static const OpParam searchDictionaries = OpParam.stringList(
    'dictionaries',
    description:
        'Dictionary names to search, in this order. Omit for every enabled '
        'term dictionary in the user\'s order. In an HTTP query string, '
        'give one value with the names separated by newlines.',
  );

  /// [searchDictionaries] 经 GET query 只能是一个字符串：多个名字用换行连起来（词典名
  /// 是目录名，不含换行）。实现对每一项都按它再切一次。
  static const String dictionariesSeparator = '\n';

  static const OpParam searchLimit = OpParam.integer(
    'limit',
    description: 'Headwords per dictionary (default 20, max 200).',
    min: 1,
  );

  static const OpSpec headwordsSearch = OpSpec(
    id: 'dictionary.headwords.search',
    method: 'GET',
    pattern: '$root/headwords',
    summary:
        'Search the headword lists of imported dictionaries (like the '
        'dictionary browse view): per dictionary, the matching headwords '
        'in dictionary order with a total count. Only dictionaries whose '
        'headword index is ready are searched; "notReady" lists the rest. '
        'Read the full entry with dictionary.article.get.',
    params: <OpParam>[
      searchQuery,
      searchMatch,
      searchDictionaries,
      searchLimit,
    ],
  );

  static const OpParam articleDictionary = OpParam.string(
    'dictionary',
    description: 'Dictionary name (from dictionary.headwords.search).',
    required: true,
  );

  static const OpParam articleHeadword = OpParam.string(
    'headword',
    description:
        'Exact headword key as returned by dictionary.headwords.search.',
    required: true,
  );

  static const OpParam articleMaxChars = OpParam.integer(
    'maxChars',
    description:
        'Cap on returned text, all records together (default 4000, max '
        '50000).',
    min: 1,
  );

  static const OpParam articleHtml = OpParam.boolean(
    'html',
    description: 'Also return each record\'s raw HTML (not truncated).',
  );

  static const OpSpec articleGet = OpSpec(
    id: 'dictionary.article.get',
    method: 'GET',
    pattern: '$root/article',
    summary:
        'Full entry for one headword of one dictionary: every record under '
        'that key, as plain text with markup stripped (optionally the HTML '
        'too). The key must match exactly; find it with '
        'dictionary.headwords.search.',
    params: <OpParam>[
      articleDictionary,
      articleHeadword,
      articleMaxChars,
      articleHtml,
    ],
  );
}
