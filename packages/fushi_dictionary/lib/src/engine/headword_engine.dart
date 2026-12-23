part of 'fushidicts.dart';

// ── 词典翻阅：引擎 isolate 里的原生调用 ─────────────────────────────────
//
// 只在引擎 isolate 上跑（由 [_EngineOwner._run] 的 `_CmdHeadword*` 分支调），句柄就是
// 已装引擎的那个；结果整批转成 headword_models.dart 的纯数据再发回宿主。原生面见
// native/fushidicts/fushidicts_include/fushidicts/headword_browser.hpp。

/// 本 isolate 解析过的翻阅绑定（按需解析；缺导出时 [lookupHeadwordBindings] 抛
/// [NativeLibraryUnavailableError] 结束这条命令，不连累查词）。
final FushidictsHeadwordBindings _headwordBindings = lookupHeadwordBindings();

/// 原生 `kNoRank`：非别名行的 canonical_rank。
const int _kHeadwordNoRank = 0xFFFFFFFF;

/// [items] 的 UTF-8 指针数组（在 [arena] 里分配；空表给 nullptr）。
Pointer<Pointer<Utf8>> _utf8Array(List<String> items, Arena arena) {
  if (items.isEmpty) return nullptr;
  final Pointer<Pointer<Utf8>> out = arena<Pointer<Utf8>>(items.length);
  for (int i = 0; i < items.length; i++) {
    out[i] = items[i].toNativeUtf8(allocator: arena);
  }
  return out;
}

int _clampU32(int v) => v < 0 ? 0 : (v > 0xFFFFFFFF ? 0xFFFFFFFF : v);

HeadwordRow _headwordRowOf(FfiHeadwordRow r) {
  final String via = _utf8OrEmpty(r.viaAlias);
  final String reading = _utf8OrEmpty(r.reading);
  final String text = _utf8OrEmpty(r.text);
  final String anchor = _utf8OrEmpty(r.anchor);
  final String title = _utf8OrEmpty(r.title);
  return HeadwordRow(
    key: _utf8OrEmpty(r.key),
    reading: reading.isEmpty ? null : reading,
    rank: r.rank,
    canonicalRank: r.canonicalRank == _kHeadwordNoRank ? null : r.canonicalRank,
    recordCount: r.recordCount,
    isAlias: (r.flags & 1) != 0,
    foldFallback: (r.flags & 2) != 0,
    viaAlias: via.isEmpty ? null : via,
    text: text.isEmpty ? null : text,
    anchor: anchor.isEmpty ? null : anchor,
    title: title.isEmpty ? null : title,
  );
}

List<HeadwordRow> _headwordRowsOf(Pointer<FfiHeadwordRow> rows, int count) =>
    <HeadwordRow>[
      if (rows != nullptr)
        for (int i = 0; i < count; i++) _headwordRowOf(rows[i]),
    ];

extension _HeadwordEngine on FushiDictsEngine {
  HeadwordSearchResult headwordSearch(_CmdHeadwordSearch c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      // 隐藏前缀按词典摊平：hiddenCounts[i] 是第 i 本的前缀数。
      final List<String> flat = <String>[
        for (final List<String> prefixes in c.hidden) ...prefixes,
      ];
      Pointer<Int32> counts = nullptr;
      if (flat.isNotEmpty) {
        counts = arena<Int32>(c.dictionaries.length);
        for (int i = 0; i < c.dictionaries.length; i++) {
          counts[i] = i < c.hidden.length ? c.hidden[i].length : 0;
        }
      }
      final FfiHeadwordGroups r = b.search(
        _handle!,
        c.query.toNativeUtf8(allocator: arena),
        c.scope,
        c.match,
        _utf8Array(c.dictionaries, arena),
        c.dictionaries.length,
        _utf8Array(flat, arena),
        counts,
        c.rowsPerDictionary,
        c.channel,
        c.ticket,
      );
      final Pointer<FfiHeadwordGroups> p = arena<FfiHeadwordGroups>()..ref = r;
      try {
        return HeadwordSearchResult(
          superseded: r.cancelled != 0,
          groups: <HeadwordGroup>[
            if (r.groups != nullptr)
              for (int i = 0; i < r.count; i++)
                HeadwordGroup(
                  dictionaryName: _utf8OrEmpty(r.groups[i].dictName),
                  total: r.groups[i].total,
                  totalCapped: r.groups[i].totalCapped != 0,
                  rows: _headwordRowsOf(r.groups[i].rows, r.groups[i].count),
                ),
          ],
        );
      } finally {
        b.freeGroups(p);
      }
    });
  }

  List<HeadwordRow> headwordWindow(_CmdHeadwordWindow c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      final FfiHeadwordRows r = b.window(
        _handle!,
        c.dictionary.toNativeUtf8(allocator: arena),
        _clampU32(c.rank),
        _clampU32(c.before),
        _clampU32(c.after),
        _utf8Array(c.hidden, arena),
        c.hidden.length,
      );
      final Pointer<FfiHeadwordRows> p = arena<FfiHeadwordRows>()..ref = r;
      try {
        return _headwordRowsOf(r.rows, r.count);
      } finally {
        b.freeRows(p);
      }
    });
  }

  int? headwordLocate(_CmdHeadwordLocate c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      final int rank = b.locate(
        _handle!,
        c.dictionary.toNativeUtf8(allocator: arena),
        c.key.toNativeUtf8(allocator: arena),
        c.reading?.toNativeUtf8(allocator: arena) ?? nullptr,
        _utf8Array(c.hidden, arena),
        c.hidden.length,
      );
      return rank < 0 ? null : rank;
    });
  }

  List<HeadwordSection> headwordSections(_CmdHeadwordSections c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      final FfiHeadwordSections r = b.sections(
        _handle!,
        c.dictionary.toNativeUtf8(allocator: arena),
        _utf8Array(c.hidden, arena),
        c.hidden.length,
      );
      final Pointer<FfiHeadwordSections> p = arena<FfiHeadwordSections>()
        ..ref = r;
      try {
        return <HeadwordSection>[
          if (r.items != nullptr)
            for (int i = 0; i < r.count; i++)
              HeadwordSection(
                bucket: _utf8OrEmpty(r.items[i].bucket),
                startRank: r.items[i].startRank,
                count: r.items[i].count,
              ),
        ];
      } finally {
        b.freeSections(p);
      }
    });
  }

  List<SpecialKeyGroup> headwordSpecialKeys(_CmdHeadwordSpecialKeys c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      final FfiSpecialKeyGroups r = b.specialKeys(
        _handle!,
        c.dictionary.toNativeUtf8(allocator: arena),
        _utf8Array(c.hidden, arena),
        c.hidden.length,
      );
      final Pointer<FfiSpecialKeyGroups> p = arena<FfiSpecialKeyGroups>()
        ..ref = r;
      try {
        return <SpecialKeyGroup>[
          if (r.groups != nullptr)
            for (int i = 0; i < r.count; i++)
              SpecialKeyGroup(
                name: _utf8OrEmpty(r.groups[i].name),
                isContents: r.groups[i].contents != 0,
                pages: <SpecialKeyPage>[
                  if (r.groups[i].pages != nullptr)
                    for (int j = 0; j < r.groups[i].count; j++)
                      SpecialKeyPage(
                        key: _utf8OrEmpty(r.groups[i].pages[j].key),
                        page: r.groups[i].pages[j].page,
                        pageCount: r.groups[i].pages[j].pageCount,
                        recordCount: r.groups[i].pages[j].recordCount,
                      ),
                ],
              ),
        ];
      } finally {
        b.freeSpecialKeys(p);
      }
    });
  }

  List<String> headwordRecords(_CmdHeadwordRecords c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      final FfiHeadwordRecords r = b.records(
        _handle!,
        c.dictionary.toNativeUtf8(allocator: arena),
        c.key.toNativeUtf8(allocator: arena),
        c.reading?.toNativeUtf8(allocator: arena) ?? nullptr,
      );
      final Pointer<FfiHeadwordRecords> p = arena<FfiHeadwordRecords>()
        ..ref = r;
      try {
        return <String>[
          if (r.glossaries != nullptr)
            for (int i = 0; i < r.count; i++) _utf8OrEmpty(r.glossaries[i]),
        ];
      } finally {
        b.freeRecords(p);
      }
    });
  }

  String? headwordDescription(_CmdHeadwordDescription c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      final Pointer<Utf8> text = b.description(
        _handle!,
        c.dictionary.toNativeUtf8(allocator: arena),
      );
      if (text == nullptr) return null;
      try {
        return _utf8OrEmpty(text);
      } finally {
        b.freeString(text);
      }
    });
  }

  Map<String, HeadwordTraits> headwordTraits(_CmdHeadwordTraits c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      return <String, HeadwordTraits>{
        for (final String dict in c.dictionaries)
          dict: HeadwordTraits.fromMask(
            b.traits(_handle!, dict.toNativeUtf8(allocator: arena)),
          ),
      };
    });
  }

  Map<String, HeadwordIndexState> headwordStates(_CmdHeadwordStates c) {
    final FushidictsHeadwordBindings b = _headwordBindings;
    return using((Arena arena) {
      return <String, HeadwordIndexState>{
        for (final String dict in c.dictionaries)
          dict: HeadwordIndexState.fromCode(
            b.state(_handle!, dict.toNativeUtf8(allocator: arena)),
          ),
      };
    });
  }
}
