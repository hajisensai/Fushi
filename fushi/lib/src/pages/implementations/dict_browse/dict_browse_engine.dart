import 'package:fushi_dictionary/fushi_dictionary.dart';

/// 翻阅页向引擎取数据的唯一出口（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §5）。
///
/// 生产实现是 [FushiDictsBrowseEngine]（`FushiDicts.headword*` 门面，键表在原生侧）；
/// widget 测试注入内存假实现。翻阅界面与控制器只经这个接口取数据，不直接调门面，
/// 也不持键表镜像。
abstract interface class DictBrowseEngine {
  Future<Map<String, HeadwordIndexState>> states(List<String> dictionaries);

  /// [channel]：同通道新请求取代旧请求（[HeadwordSearchChannel]）。
  Future<HeadwordSearchResult> search(
    String query, {
    required List<String> dictionaries,
    required HeadwordMatch match,
    required int rowsPerDictionary,
    required Map<String, List<String>> hiddenKeyPrefixes,
    int? channel,
  });

  /// 作废 [channel] 上在途的检索（离开翻阅页 / 查词结果换了）。
  void cancel(int channel);

  Future<List<HeadwordRow>> window(
    String dictionary,
    int rank, {
    required int before,
    required int after,
    required List<String> hiddenKeyPrefixes,
  });

  Future<int?> locate(
    String dictionary,
    String key, {
    required List<String> hiddenKeyPrefixes,
  });

  Future<List<HeadwordSection>> sections(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  });

  Future<List<SpecialKeyGroup>> specialKeys(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  });

  /// [key] 的全部记录（HTML），按记录偏移序；不受隐藏前缀影响。空 = 没有这个键。
  Future<List<String>> records(String dictionary, String key);

  /// 「关于」HTML；存量词典为 null（重新导入后可见）。
  Future<String?> description(String dictionary);
}

/// [DictBrowseEngine] 的生产实现：原样转发 `FushiDicts.headword*`。
class FushiDictsBrowseEngine implements DictBrowseEngine {
  const FushiDictsBrowseEngine();

  @override
  Future<Map<String, HeadwordIndexState>> states(
    List<String> dictionaries,
  ) async {
    try {
      return await FushiDicts.headwordStates(dictionaries);
    } on NativeLibraryUnavailableError {
      // 随包库缺翻阅导出（旧引擎 / 测试宿主）：一律当不可翻阅，翻阅入口自然不出。
      return <String, HeadwordIndexState>{
        for (final String d in dictionaries) d: HeadwordIndexState.unsupported,
      };
    }
  }

  @override
  Future<HeadwordSearchResult> search(
    String query, {
    required List<String> dictionaries,
    required HeadwordMatch match,
    required int rowsPerDictionary,
    required Map<String, List<String>> hiddenKeyPrefixes,
    int? channel,
  }) => FushiDicts.headwordSearch(
    query,
    dictionaries: dictionaries,
    match: match,
    rowsPerDictionary: rowsPerDictionary,
    hiddenKeyPrefixes: hiddenKeyPrefixes,
    channel: channel,
  );

  @override
  void cancel(int channel) {
    try {
      FushiDicts.headwordCancel(channel);
    } on NativeLibraryUnavailableError {
      // 随包库缺这个导出：没有可取消的检索。
    }
  }

  @override
  Future<List<HeadwordRow>> window(
    String dictionary,
    int rank, {
    required int before,
    required int after,
    required List<String> hiddenKeyPrefixes,
  }) => FushiDicts.headwordWindow(
    dictionary,
    rank,
    before: before,
    after: after,
    hiddenKeyPrefixes: hiddenKeyPrefixes,
  );

  @override
  Future<int?> locate(
    String dictionary,
    String key, {
    required List<String> hiddenKeyPrefixes,
  }) => FushiDicts.headwordLocate(
    dictionary,
    key,
    hiddenKeyPrefixes: hiddenKeyPrefixes,
  );

  @override
  Future<List<HeadwordSection>> sections(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  }) => FushiDicts.headwordSections(
    dictionary,
    hiddenKeyPrefixes: hiddenKeyPrefixes,
  );

  @override
  Future<List<SpecialKeyGroup>> specialKeys(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  }) => FushiDicts.headwordSpecialKeys(
    dictionary,
    hiddenKeyPrefixes: hiddenKeyPrefixes,
  );

  @override
  Future<List<String>> records(String dictionary, String key) =>
      FushiDicts.headwordRecords(dictionary, key);

  @override
  Future<String?> description(String dictionary) =>
      FushiDicts.headwordDescription(dictionary);
}
