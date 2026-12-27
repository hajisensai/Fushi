/// 控制通道里 LNReader 筛选器（`LnReaderFilterDialog` 同一组）的 JSON 投影与文本取值
/// 套回。取值约定与 Mihon 那一半相同，见 `ops/ctl_online_filters.dart`。
library;

import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;

import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/ops/ctl_online_filters.dart';

/// LNReader 筛选器的 JSON。
List<Map<String, Object?>> ctlLnReaderFiltersJson(
  List<LnReaderFilter> filters,
) => <Map<String, Object?>>[
  for (final LnReaderFilter filter in filters)
    <String, Object?>{
      'key': filter.key,
      'name': filter.label,
      'kind': filter.type.name,
      'state': filter.value,
      if (filter.options.isNotEmpty)
        'options': <Map<String, String>>[
          for (final LnReaderFilterOption o in filter.options)
            <String, String>{'label': o.label, 'value': o.value},
        ],
    },
];

String _lnReaderOptionValue(LnReaderFilter filter, String raw) {
  final List<String> labels = <String>[
    for (final LnReaderFilterOption o in filter.options) o.label,
  ];
  final List<String> values = <String>[
    for (final LnReaderFilterOption o in filter.options) o.value,
  ];
  return values[resolveCtlOptionIndex(
    raw,
    labels,
    values: values,
    what: '筛选「${filter.label}」',
  )];
}

/// 把 `{key 或显示名: 取值}` 套到插件的筛选器上。
///
/// 取值：text → 原文；picker → 选项；toggle → 布尔；checkbox → 逗号分隔的选项；
/// excludableCheckbox → 逗号分隔、`-` 前缀表示排除（`a,b,-c`）。
List<LnReaderFilter> applyCtlLnReaderFilters(
  List<LnReaderFilter> filters,
  Map<String, String> assignments,
) {
  final List<LnReaderFilter> out = List<LnReaderFilter>.of(filters);
  for (final MapEntry<String, String> entry in assignments.entries) {
    final String key = entry.key.trim();
    int index = out.indexWhere((LnReaderFilter f) => f.key == key);
    if (index < 0) {
      final List<int> hits = <int>[
        for (int i = 0; i < out.length; i++)
          if (out[i].label.toLowerCase() == key.toLowerCase()) i,
      ];
      if (hits.length != 1) {
        throw CtlFailure.badRequest(
          hits.isEmpty
              ? '没有筛选「$key」（先 source filters 看可用项）'
              : '筛选名「$key」有歧义，改用 key',
        );
      }
      index = hits.single;
    }
    final LnReaderFilter filter = out[index];
    final String raw = entry.value;
    final Object value = switch (filter.type) {
      LnReaderFilterType.text => raw,
      LnReaderFilterType.picker =>
        filter.options.isEmpty ? raw : _lnReaderOptionValue(filter, raw),
      LnReaderFilterType.toggle => parseCtlBool(raw, '筛选「${filter.label}」'),
      LnReaderFilterType.checkbox => <String>[
        for (final String item in splitCtlList(raw))
          _lnReaderOptionValue(filter, item),
      ],
      LnReaderFilterType.excludableCheckbox => <String, List<String>>{
        'include': <String>[
          for (final String item in splitCtlList(raw))
            if (!item.startsWith('-'))
              _lnReaderOptionValue(
                filter,
                item.startsWith('+') ? item.substring(1) : item,
              ),
        ],
        'exclude': <String>[
          for (final String item in splitCtlList(raw))
            if (item.startsWith('-'))
              _lnReaderOptionValue(filter, item.substring(1)),
        ],
      },
    };
    out[index] = filter.withValue(value);
  }
  return out;
}
