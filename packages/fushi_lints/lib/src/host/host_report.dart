import 'dart:convert';

import 'package:analyzer_plugin/protocol/protocol_common.dart';

import 'plugin_host.dart';

/// `tool/run_rules.dart` 与读它的人（`fushi/tool/analyze.dart`、门的哨兵）之间的格式：
/// `{"analyzed": <规则跑过的文件数>, "issues": [{severity, code, message, correction?,
/// file, line, column}]}`，路径是绝对路径，行列从 1 起，severity 是小写的
/// error / warning / info。
String encodeHostResult(PluginHostResult result) => jsonEncode(<String, Object>{
  'analyzed': result.analyzed.length,
  'issues': <Map<String, Object>>[
    for (final AnalysisError e in result.issues)
      <String, Object>{
        'severity': e.severity.name.toLowerCase(),
        'code': e.code,
        'message': e.message,
        'correction': ?e.correction,
        'file': e.location.file,
        'line': e.location.startLine,
        'column': e.location.startColumn,
      },
  ],
});
