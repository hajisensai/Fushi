/// 导出 Anki 包的选项（与导入的 [SrsAnkiImportOptions] 对称；所有者 2026-10-20：
/// 「导出同理，支持是否兼容 anki 等开关，这些开关都会记忆」）。
///
/// 默认值 = 此前唯一的导出行为：带学习进度、带牌组预设与参数、附带 fushi-ext。
library;

import 'package:fushi_engine/srs/text/srs_table_export.dart'
    show SrsTableFormat;

class SrsAnkiExportOptions {
  const SrsAnkiExportOptions({
    this.withScheduling = true,
    this.withDeckConfigs = true,
    this.ankiCompatible = false,
  });

  /// 导出复习记录与排程（含暂停）。关闭时所有卡片作为新卡导出（按原出卡顺序）、不写
  /// revlog，fushi-ext 也不带日志。
  final bool withScheduling;

  /// 导出牌组预设（步长 / 上限 / 最大间隔 / 期望保留率 / FSRS 参数…）。关闭时每个牌组
  /// 写 Anki 默认预设，fushi-ext 也不带牌组设置。
  final bool withDeckConfigs;

  /// 只写 Anki 认识的内容：不附带 fushi-ext（Fushi 完整日志、FSRS-7 参数等牌组原值、
  /// 笔记出处）。Anki 本来就忽略 fushi-ext；它只决定回导 Fushi 时能否无损恢复。
  final bool ankiCompatible;

  SrsAnkiExportOptions copyWith({
    bool? withScheduling,
    bool? withDeckConfigs,
    bool? ankiCompatible,
  }) => SrsAnkiExportOptions(
    withScheduling: withScheduling ?? this.withScheduling,
    withDeckConfigs: withDeckConfigs ?? this.withDeckConfigs,
    ankiCompatible: ankiCompatible ?? this.ankiCompatible,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'withScheduling': withScheduling,
    'withDeckConfigs': withDeckConfigs,
    'ankiCompatible': ankiCompatible,
  };

  /// 缺项 / 坏值回落到默认值。
  static SrsAnkiExportOptions fromJson(Map<String, Object?> json) {
    const SrsAnkiExportOptions d = SrsAnkiExportOptions();
    bool b(String k, bool fallback) {
      final Object? v = json[k];
      return v is bool ? v : fallback;
    }

    return SrsAnkiExportOptions(
      withScheduling: b('withScheduling', d.withScheduling),
      withDeckConfigs: b('withDeckConfigs', d.withDeckConfigs),
      ankiCompatible: b('ankiCompatible', d.ankiCompatible),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SrsAnkiExportOptions &&
      other.withScheduling == withScheduling &&
      other.withDeckConfigs == withDeckConfigs &&
      other.ankiCompatible == ankiCompatible;

  @override
  int get hashCode =>
      Object.hash(withScheduling, withDeckConfigs, ankiCompatible);
}

/// 「导出」对话框里能选的文件格式。
enum SrsExportFormat {
  /// Anki 包：带图片、音频，可选带学习进度。
  apkg(null),
  csv(SrsTableFormat.csv),
  tsv(SrsTableFormat.tsv),
  xlsx(SrsTableFormat.xlsx);

  const SrsExportFormat(this.table);

  /// 表格文本的格式；.apkg 是 null。
  final SrsTableFormat? table;
}

/// 「导出」对话框的全部选择（格式 + 各格式自己的开关），整份记住。
class SrsExportSettings {
  const SrsExportSettings({
    this.format = SrsExportFormat.apkg,
    this.anki = const SrsAnkiExportOptions(),
    this.keepHtml = false,
  });

  final SrsExportFormat format;

  /// .apkg 的开关。
  final SrsAnkiExportOptions anki;

  /// .csv / .tsv：字段保留 HTML 与媒体引用。
  final bool keepHtml;

  SrsExportSettings copyWith({
    SrsExportFormat? format,
    SrsAnkiExportOptions? anki,
    bool? keepHtml,
  }) => SrsExportSettings(
    format: format ?? this.format,
    anki: anki ?? this.anki,
    keepHtml: keepHtml ?? this.keepHtml,
  );

  /// 与 [SrsAnkiExportOptions.toJson] 同一层加两个键：以前只存 .apkg 开关的旧值照样能读，旧版本也读得了新值。
  Map<String, Object?> toJson() => <String, Object?>{
    ...anki.toJson(),
    'format': format.name,
    'keepHtml': keepHtml,
  };

  /// 缺项 / 坏值回落到默认值。
  static SrsExportSettings fromJson(Map<String, Object?> json) =>
      SrsExportSettings(
        format:
            SrsExportFormat.values.asNameMap()[json['format']] ??
            SrsExportFormat.apkg,
        anki: SrsAnkiExportOptions.fromJson(json),
        keepHtml: json['keepHtml'] == true,
      );

  @override
  bool operator ==(Object other) =>
      other is SrsExportSettings &&
      other.format == format &&
      other.anki == anki &&
      other.keepHtml == keepHtml;

  @override
  int get hashCode => Object.hash(format, anki, keepHtml);
}
