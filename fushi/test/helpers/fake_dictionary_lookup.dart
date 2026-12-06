import 'package:fushi/src/models/dictionary_lookup_service.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';

export 'package:fushi/src/models/dictionary_lookup_service.dart'
    show DictionaryLookupService;

/// 替身查词函数的形状（与 [DictionaryLookupService.lookup] 同参）。
typedef FakeLookup =
    Future<DictionarySearchResult> Function(
      LookupQuery query, {
      bool useCache,
      bool allowRemoteLookup,
    });

/// 测试替身：本机用户查词的结果由 [_lookup] 给，其余（引擎排期、远端可达性……）照常走
/// 真实的 [DictionaryLookupService]。
///
/// `AppModel` 子类这样接：
/// ```dart
/// @override
/// DictionaryLookupService get dictionaryLookup => _fakeLookupService;
/// late final DictionaryLookupService _fakeLookupService =
///     FakeDictionaryLookup(this, fakeLookup);
/// ```
class FakeDictionaryLookup extends DictionaryLookupService {
  FakeDictionaryLookup(super.host, this._lookup)
    : super(isDictionaryPopupProcess: _mainProcess);

  static bool _mainProcess() => false;

  final FakeLookup _lookup;

  @override
  Future<DictionarySearchResult> lookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) =>
      _lookup(query, useCache: useCache, allowRemoteLookup: allowRemoteLookup);
}
