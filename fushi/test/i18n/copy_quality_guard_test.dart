import 'package:test/test.dart';

import '../../tool/i18n_source.dart';

/// 文案质量、术语一致性与设置路径守卫。
///
/// 防止已修复的典型文案退化回流到源表中：
/// 1. 英文中混入日语双引号 `『』`（仅豁免直接描述日语引号字符的文本处理规则）；
/// 2. 简体中文中回流已淘汰词（`书库`/`卡组`/`挖矿`/`挖词`/`其它`）、日文假名/汉字泄漏
///    （`见开き`/`楽天`）、社区俗称（`N卡`/`A卡`）、底层晦涩黑话（`正交`/`侧车`/`裸左击`/
///    `裸滚轮`/`段开封`/`即时头`/`LogLoss`）、旧引号（`“”`/`『』`）或 ASCII 省略号 `...`；
/// 3. 中英繁文案中回流已废弃的设置导航路径。
void main() {
  const Set<String> japaneseBracketRuleKeys = <String>{
    'gal_line_tts_preset_skip_bracketed',
    'gal_line_tts_preset_strip_brackets_hint',
  };

  group('英文文案格式守卫', () {
    test('en 不得混入非规则性的『』双书名号', () {
      final Map<String, String> en = appI18nTable('en');
      expect(en, isNotEmpty);

      final List<String> offenders = <String>[];
      en.forEach((String key, String value) {
        if (japaneseBracketRuleKeys.contains(key)) return;
        if (value.contains('『') || value.contains('』')) {
          offenders.add('$key: $value');
        }
      });
      expect(
        offenders,
        isEmpty,
        reason: '英文文案应使用标准引号，不得混入日语『』：\n${offenders.join('\n')}',
      );
    });

    test('en 不得回流已废弃的设置导航路径', () {
      final Map<String, String> en = appI18nTable('en');
      const List<String> stalePaths = <String>[
        'Settings → System',
        'Settings → Appearance',
        'Settings > Appearance',
        'Settings → Miscellaneous',
        'Settings → Models',
        'Settings › Models',
        'Settings → Video → Subtitles',
        'Settings › Services',
        'Settings › Media servers',
        'Settings › OCR',
        'Create Lapis deck',
      ];

      final List<String> offenders = <String>[];
      en.forEach((String key, String value) {
        for (final String stale in stalePaths) {
          if (value.contains(stale)) {
            offenders.add('$key [$stale]: $value');
          }
        }
      });
      expect(
        offenders,
        isEmpty,
        reason: '英文文案存在已过时的设置路径或按钮名：\n${offenders.join('\n')}',
      );
    });
  });

  group('简体中文术语、可读性与标点守卫', () {
    test('zh-CN 不得回流淘汰词、日文泄漏、硬件俗称或底层晦涩黑话', () {
      final Map<String, String> zh = appI18nTable('zh-CN');
      expect(zh, isNotEmpty);

      const List<String> bannedTerms = <String>[
        '书库',
        '卡组',
        '挖矿',
        '挖词',
        '其它',
        '见开き',
        '楽天',
        'N卡',
        'A卡',
        '正交',
        '侧车',
        '裸左击',
        '裸滚轮',
        '段开封',
        '即时头',
        'LogLoss',
      ];

      final List<String> offenders = <String>[];
      zh.forEach((String key, String value) {
        for (final String term in bannedTerms) {
          if (value.contains(term)) {
            offenders.add('$key [$term]: $value');
          }
        }
      });
      expect(
        offenders,
        isEmpty,
        reason: 'zh-CN 命中禁用词/晦涩词，请改用统一白话术语：\n${offenders.join('\n')}',
      );
    });

    test('zh-CN 统一使用「」引号与 … 省略号', () {
      final Map<String, String> zh = appI18nTable('zh-CN');
      final List<String> offenders = <String>[];

      zh.forEach((String key, String value) {
        if (value.contains('“') || value.contains('”')) {
          offenders.add('$key [“”]: $value');
        }
        if (value.contains('...')) {
          offenders.add('$key [...]: $value');
        }
        if (!japaneseBracketRuleKeys.contains(key) &&
            (value.contains('『') || value.contains('』'))) {
          offenders.add('$key [『』]: $value');
        }
      });
      expect(
        offenders,
        isEmpty,
        reason: 'zh-CN 引号应统一为「」，省略号应统一为 …：\n${offenders.join('\n')}',
      );
    });

    test('zh-CN 不得回流已废弃的设置导航路径', () {
      final Map<String, String> zh = appI18nTable('zh-CN');
      const List<String> stalePaths = <String>[
        '设置 → 系统',
        '设置 → 外观',
        '设置 → 其他设置',
        '设置 → 模型',
        '设置 → 视频 → 字幕',
        '设置 → 下载 → 外部资源',
        '设置 › 服务',
        '设置 › 媒体服务器',
        '设置 › OCR',
        '一键创建 Lapis',
      ];

      final List<String> offenders = <String>[];
      zh.forEach((String key, String value) {
        for (final String stale in stalePaths) {
          if (value.contains(stale)) {
            offenders.add('$key [$stale]: $value');
          }
        }
      });
      expect(
        offenders,
        isEmpty,
        reason: 'zh-CN 存在已过时的设置路径或按钮名：\n${offenders.join('\n')}',
      );
    });
  });

  group('繁体中文（zh-HK）一致性守卫', () {
    test('zh-HK 不得混入非规则性『』、其它、N卡/A卡或过时设置路径', () {
      final Map<String, String> hk = appI18nTable('zh-HK');
      expect(hk, isNotEmpty);

      const List<String> banned = <String>[
        '其它',
        'N卡',
        'A卡',
        '設定 → 系統',
        '設定 → 外觀',
        '設定 → 其他設定',
        '設定 → 模型',
        '設定 → 影片 → 字幕',
        '設定 → 下載',
        '設定 › 服務',
        '設定 › 媒體伺服器',
        '設定 › OCR',
        '一鍵創建 Lapis',
      ];

      final List<String> offenders = <String>[];
      hk.forEach((String key, String value) {
        if (!japaneseBracketRuleKeys.contains(key) &&
            (value.contains('『') || value.contains('』'))) {
          offenders.add('$key [『』]: $value');
        }
        for (final String term in banned) {
          if (value.contains(term)) {
            offenders.add('$key [$term]: $value');
          }
        }
      });
      expect(
        offenders,
        isEmpty,
        reason: 'zh-HK 命中异常引号、俗称或过时设置路径：\n${offenders.join('\n')}',
      );
    });
  });
}
