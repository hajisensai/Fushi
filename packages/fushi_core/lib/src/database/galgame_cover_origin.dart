/// 游戏封面的来源（`galgames.cover_origin`，v187）。
///
/// 手选与自动获取的封面同名落在 `game_covers/<galgames.id>.<ext>`，盘上分不出谁是谁；
/// 来源跟着封面指针一起写在行上（[FushiDatabase.setGalgameCover] 两个参数成对必填），
/// 存储页据此判定哪张是 app 生成、可以删的（[isGenerated]）。NULL = 没有记录（v187 之前
/// 写下的存量封面）：按用户资产只读。
library;

import 'package:drift/drift.dart';

/// 一张游戏封面是怎么来的。线上值（[wire]）落库，冻结不改。
enum GalgameCoverOrigin {
  /// 用户自己挑的本地图片（库页 / 详情「设置封面」、控制通道 `game.cover.set file=`）。
  userFile('user_file'),

  /// 用户在刮削弹窗 / 在线搜索封面里亲手选中候选后下载的封面。
  scrapePicked('scrape_picked'),

  /// 自动 / 隐式刮削补齐下载的封面（只在没有可用封面文件时才下）。
  scrapeAuto('scrape_auto'),

  /// 「自动获取封面」从游戏目录里按文件名启发式挑出、拷进来的图。
  directoryImage('directory_image'),

  /// 「自动获取封面」从 exe 内嵌图标抽出的图。
  exeIcon('exe_icon');

  const GalgameCoverOrigin(this.wire);

  /// 落库值（冻结）。
  final String wire;

  /// 这张封面是不是 app 自己生成的（删掉后可由生产方按需重新生成）：自动补齐的刮削图、
  /// 自动获取的目录图与 exe 图标。用户挑的本地图片、亲手选中的刮削图不是。
  bool get isGenerated => switch (this) {
    GalgameCoverOrigin.scrapeAuto ||
    GalgameCoverOrigin.directoryImage ||
    GalgameCoverOrigin.exeIcon => true,
    GalgameCoverOrigin.userFile || GalgameCoverOrigin.scrapePicked => false,
  };

  /// [wire] 的反查；认不出的值（未来版本写下的、坏值）为 null = 来源没有记录。
  static GalgameCoverOrigin? fromWire(String? wire) {
    if (wire == null) return null;
    for (final GalgameCoverOrigin origin in values) {
      if (origin.wire == wire) return origin;
    }
    return null;
  }
}

/// `galgames.cover_origin` 的列转换：认不出的值读成 null（fail closed：按用户资产只读）。
final class GalgameCoverOriginConverter
    extends TypeConverter<GalgameCoverOrigin?, String?> {
  /// 唯一形态。
  const GalgameCoverOriginConverter();

  @override
  GalgameCoverOrigin? fromSql(String? fromDb) =>
      GalgameCoverOrigin.fromWire(fromDb);

  @override
  String? toSql(GalgameCoverOrigin? value) => value?.wire;
}
