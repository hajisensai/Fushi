// tests-for-changes: fushi/i18n_src/**

import 'package:test/test.dart';

import '../../tool/i18n_source.dart';

/// 文案术语与设置路径守卫。只管两类事：
///
/// 1. 已统一掉的旧词（`书库` / `卡组` / `挖矿` / `其它` / `AI 服务商` / `API Key` …）回流；
/// 2. 已改名 / 搬走的设置路径与按钮名回流。
///
/// 文案写得好不好懂、用什么引号不归它管（2026-12-24 用户拍板）。
void main() {
  // 引用的是对方网站上的英文菜单名，不是本应用的用词。
  const Set<String> foreignMenuKeys = <String>{'video_anidb_udp_api_key_hint'};

  final Map<String, List<Pattern>> retiredTerms = <String, List<Pattern>>{
    'zh-CN': <Pattern>[
      '书库',
      '卡组',
      '挖矿',
      '挖词',
      '其它',
      'AI 服务商',
      'N卡',
      'A卡',
      // `API keys` 是第三方站点的页面名。
      RegExp(r'API [Kk]ey(?!s)'),
    ],
    'zh-HK': <Pattern>[
      '卡組',
      '挖礦',
      '挖詞',
      '其它',
      'AI 服務商',
      'AI 供應商',
      'N卡',
      'A卡',
      RegExp(r'API [Kk]ey(?!s)'),
    ],
  };

  // 分隔符统一成 `›` 之后再比，写成 `→` / `>` 的同一条旧路径也拦得住。
  const Map<String, List<String>> stalePaths = <String, List<String>>{
    'en': <String>[
      'Settings › System ›',
      'Settings › Appearance › Feature modules',
      'Settings › Miscellaneous',
      'Settings › Models',
      'Settings › Local models',
      'Settings › Video › Subtitles',
      'Settings › Services',
      'Settings › Media servers',
      'Settings › OCR',
      'Settings › Manga OCR',
      'Create Lapis deck',
    ],
    'zh-CN': <String>[
      '设置 › 系统 ›',
      '设置 › 外观 › 功能模块',
      '设置 › 其他设置',
      '设置 › 模型',
      '设置 › 视频 › 字幕',
      '设置 › 下载 › 外部资源',
      '设置 › 服务',
      '设置 › 媒体服务器',
      '设置 › OCR',
      '设置 › 漫画 OCR',
      '一键创建 Lapis',
    ],
    'zh-HK': <String>[
      '設定 › 系統 ›',
      '設定 › 外觀 › 功能模塊',
      '設定 › 其他設定',
      '設定 › 模型',
      '設定 › 影片 › 字幕',
      '設定 › 下載 › 外部資源',
      '設定 › 服務',
      '設定 › 媒體伺服器',
      '設定 › OCR',
      '設定 › 漫畫 OCR',
      '一鍵創建 Lapis',
    ],
    'ja': <String>[
      '設定 › システム ›',
      '設定 › 外観 › 機能モジュール',
      '設定 › その他の設定',
      '設定 › 動画 › 字幕',
      '設定 › ダウンロード › 外部リソース',
      '設定 › サービス',
      '設定 › メディアサーバー',
      '設定 › OCR',
      '設定 › マンガ OCR',
    ],
  };

  for (final MapEntry<String, List<Pattern>> entry in retiredTerms.entries) {
    test('${entry.key} 不得回流已统一掉的旧词', () {
      final Map<String, String> table = appI18nTable(entry.key);
      expect(table, isNotEmpty);
      final List<String> offenders = <String>[
        for (final MapEntry<String, String> row in table.entries)
          if (!foreignMenuKeys.contains(row.key))
            for (final Pattern term in entry.value)
              if (row.value.contains(term)) '${row.key} [$term]: ${row.value}',
      ];
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });
  }

  for (final MapEntry<String, List<String>> entry in stalePaths.entries) {
    test('${entry.key} 不得回流已搬走的设置路径或按钮名', () {
      final Map<String, String> table = appI18nTable(entry.key);
      expect(table, isNotEmpty);
      final List<String> offenders = <String>[
        for (final MapEntry<String, String> row in table.entries)
          for (final String stale in entry.value)
            if (_normalizePath(row.value).contains(stale))
              '${row.key} [$stale]: ${row.value}',
      ];
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });
  }
}

/// 把 `→` / `->` / `>` 与 `›` 两侧空白归一成 ` › `。
String _normalizePath(String value) =>
    value.replaceAll(RegExp(r'\s*(?:→|->|>|›)\s*'), ' › ');
