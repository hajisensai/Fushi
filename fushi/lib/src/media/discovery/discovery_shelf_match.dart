/// 「已在书架」：发现结果是不是书架上已有的那一卷。只按书名在本地比，不联网。
library;

import 'package:fushi_engine/media/collections/book_series_key.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';

/// 卷范围（`01-26`、`第1-5巻`）：合集包，不当成其中任何一卷。
final RegExp _volumeRange = RegExp(r'\d\s*[-~〜～–—]\s*\d');

final RegExp _extension = RegExp(r'\.[A-Za-z0-9]{2,5}$');

/// 书架书名的索引。
///
/// 判据宁缺毋滥（误标会让人以为不用下载）：两边都认得出卷位时系列键 + 卷号 +
/// 分册全相等；认不出卷位时整名（去扩展名、归一化）相等。
class DiscoveryShelfIndex {
  DiscoveryShelfIndex(Iterable<String> titles) {
    for (final String title in titles) {
      if (_identityOf(title) case final String id) _ids.add(id);
    }
  }

  static final DiscoveryShelfIndex empty = DiscoveryShelfIndex(
    const <String>[],
  );

  final Set<String> _ids = <String>{};

  bool containsTitle(String title) {
    if (_ids.isEmpty) return false;
    final String? id = _identityOf(title);
    return id != null && _ids.contains(id);
  }

  /// 只认小说与漫画：游戏不在书架上；有声书只凭书名分不清书架上那本是文字版还是
  /// 有声版，不标。
  bool contains(DiscoveryResourceItem item) =>
      (item.kind == DiscoveryMediaKind.novel ||
          item.kind == DiscoveryMediaKind.manga) &&
      containsTitle(item.title);

  static String? _identityOf(String title) {
    final String name = title.trim().replaceFirst(_extension, '').trim();
    if (name.isEmpty || _volumeRange.hasMatch(name)) return null;
    final BookSeriesKey? key = parseBookSeriesKey(name);
    if (key == null) return name.toLowerCase();
    return <Object?>[
      key.key,
      key.volume,
      key.episode,
      key.split,
      key.bonus,
    ].join('\u0000');
  }
}
