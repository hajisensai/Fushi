/// 发布标题末尾的裸数字（`Babylon 5 - 01` / `Show 2 - 01`）在下载侧的不变量（BUG-6822）。
///
/// 逐格摆出一种库内情形，跑一次真实的订阅检查，再把该下的那几集交给整理器排位置，断言：
/// 不重复下载已有的、不漏下没有的、不移错。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/discovery/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:test/test.dart';

import 'release_number_placement.dart';

const int _nowAt = 1000;
const String _site = 'site-nyaa';
const String _provider = 'nyaa:$_site';
const String _externalId = 'work-1';
const String _otherId = '900';
const int _releases = 4;

/// 数字是什么：作品名的一部分，资料里单独一季的续作，资料把它并进第 1 季的续作，还是条目级资料源
/// 里自成一部作品的续作（条目就叫 `Show 2`，只有一季；[entrySecond] 的卡片上还排着第 1 季）。
///
/// [arc]：续作条目的名字里没有裸数字（`Show 2nd Season` / `Show Second Arc`），发布写着 `Show S2`。
///
/// [plain]：条目名里没有季号（`Show`），库里却只有第 2 季的文件，卡片也只有第 2 季；发布是 `Show - 01`。
/// 刮削时季号照文件名编、条目 id 跟着写上去，所以季行记着它也说明不了它就是第 2 季：按第 1 季照下。
/// 配外语正名的是条目 `Show Second Arc`，文件已整理成 `Show Second Arc S02E01`：真是第 2 季，但和前者
/// 长得一样，已拍板接受重下。
enum _Number { name, sequel, merged, entry, entrySecond, arc, plain }

enum _Titles {
  /// 正名就写着。
  main,

  /// 正名写着，别名里还列着续作的叫法。
  mainWithSequelAlias,

  /// 正名是别的语言，别名只有一种叫法。数字是名字一部分的，译名里也有（`巴比伦5号`）。
  foreign,

  /// 同 [foreign]，但数字是作品名一部分、译名里却没有（只配 [_Number.name]）。
  foreignWithoutNumber,

  /// 同 [foreign]，正名写着季标记（`第2季`），那不是名字里的数（只配 [_Number.sequel]）。
  foreignSeasonMark,

  /// 正名是别的语言，别名里 `X` 与 `X 2` 都有。
  foreignBothAliases,

  /// 正名是别的语言，别名只有另一种叫法：作品叫 `Babylon 5` 却只列着 `Babylon`，第 2 季的条目
  /// 却只列着 `Show 2`。
  foreignMisleadingAlias,
}

enum _Library {
  empty,

  /// 按发布原名放着第 1、2 集，已经刮好。
  ownName,

  /// 明写着第 N 季的第 1～4 集。
  real,

  /// 旧版本下好的第 1、2 集，数字当季号改了名；任务记录还在。
  legacyJob,

  /// 同上，任务记录删了，订阅条目还记着发布标题。
  legacyItem,

  /// 同上，什么记录都没有。
  legacyNone,

  /// 旧版本误放的第 1、2 集（有任务记录），另有真的第 N 季第 3、4 集。
  legacyJobAndReal,

  /// 旧版本误放的第 4 集已经重刮到对的位置，和真的第 N 季第 1～3 集在同一个目录里。
  realAndMisread,

  /// 同 [legacyJob]，任务挂在作品的另一个资料源身份下。
  legacyOtherIdentity,

  /// 同 [legacyNone]，但作品的主源是 TMDB，季表里没有第 N 季，文件没绑上。
  legacyTable,

  /// 同 [legacyNone]，但文件查过 AniDB。
  legacyHash,

  /// 同 [real]，文件查过 AniDB。
  realHash,

  /// 同 [legacyNone]，但作品的主源是 TMDB，季表里真有第 N 季：和真的第 N 季一模一样。
  legacyListed,

  /// 同 [real]，主源是 TMDB、季表里有第 N 季；整部剧在 AniDB 只有一个条目，文件都查到它。
  realListedHash,

  /// 只有续作：库里连第 1 季都没有。
  noBase,
}

/// 只在不带 [_Fourth] 时摆的。
const Set<_Library> _alone = <_Library>{
  _Library.real,
  _Library.realAndMisread,
  _Library.legacyOtherIdentity,
  _Library.legacyTable,
  _Library.legacyHash,
  _Library.realHash,
  _Library.legacyListed,
  _Library.realListedHash,
  _Library.noBase,
};

/// 第 4 集另有一份已经刮到对的位置。
enum _Fourth {
  none,

  /// 按发布原名放着。
  ownName,

  /// 在旧版本建的 `Season 0N/` 里、名字也是旧版本改的。
  legacyDirectory,
}

typedef _Cell = ({
  _Number number,
  _Titles titles,
  _Library library,
  _Fourth fourth,
  int? requested,

  /// 季行上没记着是哪个条目（旧版本刮的）。
  bool unnamed,

  /// 同一批搜索结果里还有第 1 季的发布（`Show - 01`）。
  bool mixed,
});

String _keyOf(_Cell c) =>
    '${c.number.name}|${c.titles.name}|${c.library.name}'
    '${c.fourth == _Fourth.none ? '' : '+${c.fourth.name}'}|${c.requested ?? '未写季'}'
    '${c.unnamed ? '|季行没id' : ''}${c.mixed ? '|混着第1季' : ''}';

/// 数字是作品（条目）自己名字的一部分。
bool _named(_Number number) => switch (number) {
  _Number.name ||
  _Number.entry ||
  _Number.entrySecond ||
  _Number.arc ||
  _Number.plain => true,
  _Number.sequel || _Number.merged => false,
};

/// TMDB 的季表只配它说得通的作品：作品名带数字的，或单独一季的续作。
const Set<_Library> _tmdb = <_Library>{
  _Library.legacyTable,
  _Library.legacyListed,
  _Library.realListedHash,
};

const Set<_Library> _forArc = <_Library>{
  _Library.empty,
  _Library.ownName,
  _Library.real,
};

const Set<_Library> _forPlain = <_Library>{_Library.real, _Library.legacyNone};

/// 季行有没有 id × 搜索结果混不混着第 1 季。名字的写法已经单独摆过，这里只配正名与外语正名。
List<(bool unnamed, bool mixed)> _extras(
  _Number number,
  _Titles titles,
  _Library library,
) => <(bool, bool)>[
  if (number == _Number.plain) ...<(bool, bool)>[
    (false, false),
    (true, false),
    // `Show S2 - 01` 与 `Show - 01` 在同一批里。
    if (titles == _Titles.main) ...<(bool, bool)>[(false, true), (true, true)],
  ] else ...<(bool, bool)>[
    if (number != _Number.arc) (false, false),
    if (titles == _Titles.main || titles == _Titles.foreign) ...<(bool, bool)>[
      // TMDB 的季行都带着自己的 id。
      if (!_tmdb.contains(library) && number != _Number.arc) (true, false),
      // `Babylon - 01` 是另一部作品。
      if (number != _Number.name) (false, true),
      if (!_tmdb.contains(library) &&
          number != _Number.name &&
          library != _Library.empty)
        (true, true),
    ],
  ],
];

final List<_Cell> _cells = <_Cell>[
  for (final _Number number in _Number.values)
    for (final _Titles titles in _Titles.values)
      if (_named(number)
          ? titles == _Titles.main ||
                titles == _Titles.foreign ||
                (titles == _Titles.foreignMisleadingAlias &&
                    number != _Number.arc &&
                    number != _Number.plain) ||
                (titles == _Titles.foreignWithoutNumber &&
                    number == _Number.name)
          : titles != _Titles.foreignWithoutNumber &&
                (titles != _Titles.foreignSeasonMark ||
                    number == _Number.sequel))
        for (final _Library library in _Library.values)
          for (final _Fourth fourth in _Fourth.values)
            if ((fourth == _Fourth.none || !_alone.contains(library)) &&
                (number != _Number.arc ||
                    fourth == _Fourth.none && _forArc.contains(library)) &&
                (number != _Number.plain ||
                    fourth == _Fourth.none && _forPlain.contains(library)) &&
                (library != _Library.noBase || number == _Number.sequel) &&
                switch (library) {
                  // 条目级资料源没有季表。
                  _Library.legacyTable =>
                    number != _Number.entry && number != _Number.entrySecond,
                  _Library.legacyListed ||
                  _Library.realListedHash => number == _Number.name,
                  _ => true,
                })
              for (final int? requested in <int?>[
                null,
                1,
                number == _Number.name ? 5 : 2,
              ])
                for (final (bool unnamed, bool mixed) in _extras(
                  number,
                  titles,
                  library,
                ))
                  (
                    number: number,
                    titles: titles,
                    library: library,
                    fourth: fourth,
                    requested: requested,
                    unnamed: unnamed,
                    mixed: mixed,
                  ),
];

/// 现在还错的格子。译名里没有那个数字的（《Babylon 5》的正名写成「某部作品」）说不出数字是什么，按季号算：放进第
/// 5 季，或者要第 1 季时当成别的季。443f2bcf2c2 在这些格子里同样是错的。逐格写明现在的结果，
/// 哪一格变了都要看一眼。
const Map<String, String> _knownErrors = <String, String>{
  'name|foreignWithoutNumber|empty|未写季': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|empty|1': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|empty+ownName|未写季': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|empty+ownName|1': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|empty+legacyDirectory|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|empty+legacyDirectory|1':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|ownName|未写季': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|ownName|1': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|ownName+ownName|未写季': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|ownName+ownName|1': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|ownName+legacyDirectory|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|ownName+legacyDirectory|1':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|real|未写季': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|real|1': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJob|1': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJob+ownName|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyJob+ownName|1': '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJob+legacyDirectory|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyJob+legacyDirectory|1':
      '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyItem|1': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyItem+ownName|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyItem+ownName|1':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyItem+legacyDirectory|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyItem+legacyDirectory|1':
      '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyNone|1': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyNone+ownName|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyNone+ownName|1':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyNone+legacyDirectory|未写季':
      '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyNone+legacyDirectory|1':
      '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJobAndReal|未写季':
      '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJobAndReal|1': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJobAndReal+ownName|未写季':
      '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJobAndReal+ownName|1':
      '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJobAndReal+legacyDirectory|未写季':
      '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyJobAndReal+legacyDirectory|1':
      '重复下载 [] 漏下 [3] 放到第 [] 季',
  'name|foreignWithoutNumber|realAndMisread|未写季':
      '重复下载 [] 漏下 [1, 2, 3] 放到第 [] 季',
  'name|foreignWithoutNumber|realAndMisread|1': '重复下载 [] 漏下 [1, 2, 3] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyOtherIdentity|1':
      '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyTable|未写季': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyTable|1': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyHash|未写季': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyHash|1': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|realHash|未写季': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|realHash|1': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|legacyListed|未写季': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreignWithoutNumber|legacyListed|1': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|realListedHash|未写季':
      '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreignWithoutNumber|realListedHash|1':
      '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',

  // 卡片上第 1、5 季都在、季行又都没记着条目 id：和续作条目 `Show 2` 在库里一模一样，只能按作品名
  // 带着的那一季算。作品自己的文件（`Babylon 5 - 04`）绑在第 1 季的认得出来，不在这里；没有这种文件的
  // 还是错的。443f2bcf2c2 在这些格子里同样是错的。
  'name|main|real|未写季|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|main|real|1|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|main|legacyNone+ownName|未写季|季行没id': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|main|legacyNone+ownName|1|季行没id': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|main|legacyNone+legacyDirectory|未写季|季行没id':
      '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|main|legacyNone+legacyDirectory|1|季行没id': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|main|legacyJobAndReal|未写季|季行没id': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|main|legacyJobAndReal|1|季行没id': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|main|legacyHash|未写季|季行没id': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|main|legacyHash|1|季行没id': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|main|realHash|未写季|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|main|realHash|1|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreign|real|未写季|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreign|real|1|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreign|legacyNone+ownName|未写季|季行没id': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|foreign|legacyNone+ownName|1|季行没id': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|foreign|legacyNone+legacyDirectory|未写季|季行没id':
      '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|foreign|legacyNone+legacyDirectory|1|季行没id':
      '重复下载 [1, 2] 漏下 [] 放到第 [1] 季',
  'name|foreign|legacyJobAndReal|未写季|季行没id': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreign|legacyJobAndReal|1|季行没id': '重复下载 [] 漏下 [3, 4] 放到第 [] 季',
  'name|foreign|legacyHash|未写季|季行没id': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreign|legacyHash|1|季行没id': '重复下载 [] 漏下 [] 放到第 [5] 季（错）',
  'name|foreign|realHash|未写季|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',
  'name|foreign|realHash|1|季行没id': '重复下载 [] 漏下 [1, 2, 3, 4] 放到第 [] 季',

  // 条目 `Show Second Arc`、文件也整理成 `Show Second Arc S02E01`：和条目 `Show` 的 `Show S02E01` 分不开，
  // 已拍板接受重下、不漏下。443f2bcf2c2 在这些格子里结果相同。
  'plain|foreign|real|未写季': '重复下载 [1, 2, 3, 4] 漏下 [] 放到第 [1] 季（错）',
  'plain|foreign|real|未写季|季行没id': '重复下载 [1, 2, 3, 4] 漏下 [] 放到第 [1] 季（错）',
  'plain|foreign|real|1': '重复下载 [1, 2, 3, 4] 漏下 [] 放到第 [1] 季（错）',
  'plain|foreign|real|1|季行没id': '重复下载 [1, 2, 3, 4] 漏下 [] 放到第 [1] 季（错）',
  'plain|foreign|legacyNone|未写季': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季（错）',
  'plain|foreign|legacyNone|未写季|季行没id': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季（错）',
  'plain|foreign|legacyNone|1': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季（错）',
  'plain|foreign|legacyNone|1|季行没id': '重复下载 [1, 2] 漏下 [] 放到第 [1] 季（错）',
};

class _World {
  _World(this.cell);

  final _Cell cell;

  bool get isName => _named(cell.number);

  /// 明写第 N 季的与末尾裸数字的是不是同一批集：条目自成一部作品时，写 `S02` 的也是它。
  bool get sameAsWritten => cell.number != _Number.name;
  int get n => cell.number == _Number.name ? 5 : 2;
  String get base => cell.number == _Number.name ? 'Babylon' : 'Show';
  String get numbered => switch (cell.number) {
    _Number.arc => 'Show S2',
    _Number.plain => cell.mixed ? 'Show S2' : title,
    _ => '$base $n',
  };
  String get folder => title;

  String get title => switch (cell.titles) {
    _ when cell.number == _Number.arc =>
      cell.titles == _Titles.main ? 'Show 2nd Season' : 'Show Second Arc',
    _ when cell.number == _Number.plain =>
      cell.titles == _Titles.main ? 'Show' : 'Show Second Arc',
    _Titles.main || _Titles.mainWithSequelAlias => isName ? numbered : base,
    _Titles.foreignWithoutNumber => '某部作品',
    _Titles.foreignSeasonMark => '某部作品 第2季',
    _ => switch (cell.number) {
      _Number.name => '巴比伦5号',
      _Number.entry || _Number.entrySecond => '某部作品2',
      _ => '某部作品',
    },
  };

  List<String> get aliases => switch (cell.titles) {
    _Titles.main => const <String>[],
    _Titles.mainWithSequelAlias => <String>[base, numbered],
    _Titles.foreign ||
    _Titles.foreignWithoutNumber ||
    _Titles.foreignSeasonMark => <String>[if (isName) numbered else base],
    _Titles.foreignBothAliases => <String>[base, numbered],
    _Titles.foreignMisleadingAlias => <String>[if (isName) base else numbered],
  };

  /// 合集发布：哪条都不该当成某一集下。
  List<String> get packs => <String>[
    '[SubsPlease][$numbered] 1 - 12 [1080p]',
    '[SubsPlease] 1 - 12 (BD 1080p)',
    '[SubsPlease][$numbered] 13 - 24 [1080p]',
  ];

  /// 第 1 季的发布。
  String baseReleaseName(int e) => '[SubsPlease] $base - 0$e [1080p]';

  /// 第 1 季整季已经在库里。
  bool get ownsBase =>
      (!isName || cell.number == _Number.entrySecond) &&
      cell.library != _Library.noBase;

  String releaseName(int e) => '[SubsPlease] $numbered - 0$e [1080p]';

  /// 作品自己的条目排在卡片的第几季。只有一季的卡片，季号跟着文件编：旧版本把文件放进
  /// `Season 05/`，刮出来的卡片就是第 5 季；另有文件刮到第 1 季的、真有第 N 季的，是第 1 季。
  int get own => switch (cell.number) {
    _Number.sequel => cell.titles == _Titles.foreignSeasonMark ? 2 : 1,
    _Number.merged => 1,
    _Number.entrySecond || _Number.arc => 2,
    _Number.plain => cell.titles == _Titles.main ? 1 : 2,
    _Number.entry =>
      legacy || real || cell.library == _Library.realAndMisread ? 2 : 1,
    _Number.name =>
      cell.fourth == _Fourth.none && _onlyLegacy.contains(cell.library) ? n : 1,
  };

  static const Set<_Library> _onlyLegacy = <_Library>{
    _Library.legacyJob,
    _Library.legacyItem,
    _Library.legacyNone,
    _Library.legacyOtherIdentity,
  };

  /// 第 [season] 季在作品主源里的条目 id；null = 季行上没记（补充资料给的、旧版本落的）。
  String? entryIdOf(int season) {
    if (cell.unnamed) return null;
    if (cell.number == _Number.plain) return season == n ? _externalId : null;
    if (season == own) return _externalId;
    // 真的第 N 季 / 并排的另一季是另一个条目。
    return season == 1 || (!legacy && season == n)
        ? 'work-$season-other'
        : null;
  }

  /// 发布里第 [e] 集在资料里的位置。
  (int, int) truth(int e) => switch (cell.number) {
    _Number.name || _Number.entry || _Number.plain => (own, e),
    _Number.sequel || _Number.entrySecond || _Number.arc => (2, e),
    _Number.merged => (1, 12 + e),
  };

  /// 明写第 N 季第 [e] 集在资料里的位置。
  (int, int) explicit(int e) =>
      cell.number == _Number.merged ? (1, 12 + e) : (n, e);

  bool get legacy => switch (cell.library) {
    _Library.legacyJob ||
    _Library.legacyItem ||
    _Library.legacyNone ||
    _Library.legacyJobAndReal ||
    _Library.legacyOtherIdentity ||
    _Library.legacyTable ||
    _Library.legacyListed ||
    _Library.legacyHash => true,
    _ => false,
  };

  bool get real =>
      cell.library == _Library.real ||
      cell.library == _Library.realHash ||
      cell.library == _Library.realListedHash;

  bool get hashed =>
      cell.library == _Library.legacyHash ||
      cell.library == _Library.realHash ||
      cell.library == _Library.realListedHash;

  /// 季表来自 TMDB，里面没有的季绑不上。
  bool get tmdbTable => _tmdb.contains(cell.library);

  Set<int> get tmdbSeasons => <int>{
    1,
    if (cell.number == _Number.sequel) 2,
    if (cell.library != _Library.legacyTable)
      for (int season = 1; season <= n; season++) season,
  };

  bool get hasJobs =>
      cell.library == _Library.legacyJob ||
      cell.library == _Library.legacyOtherIdentity ||
      cell.library == _Library.legacyJobAndReal;

  String legacyPath(int e) => '$folder/Season 0$n/$folder - S0${n}E0$e.mkv';

  /// 文件的 AniDB 条目：作品自己是 1，真的第 N 季 / 单独一季的续作是 2。
  int get anime => switch (cell.number) {
    _Number.name => legacy || cell.library == _Library.realListedHash ? 1 : 2,
    _Number.entry || _Number.entrySecond => 1,
    _ => 2,
  };

  /// 库内文件 → 刮到的位置。
  Map<String, (int, int)> get files => <String, (int, int)>{
    if (ownsBase)
      for (int e = 1; e <= 12; e++)
        '$folder/[SubsPlease] $base - ${'$e'.padLeft(2, '0')} [1080p].mkv': (
          1,
          e,
        ),
    if (cell.library == _Library.ownName)
      for (int e = 1; e <= 2; e++) '$folder/${releaseName(e)}.mkv': truth(e),
    if (cell.library == _Library.realAndMisread)
      for (int e = 1; e <= _releases; e++)
        legacyPath(e): e == _releases ? truth(e) : explicit(e),
    if (real)
      for (int e = 1; e <= _releases; e++)
        '$folder/$numbered/${switch (cell.number) {
          _Number.arc => base,
          _Number.plain => title,
          _ => numbered,
        }} S0${n}E0$e.mkv': explicit(
          e,
        ),
    if (legacy)
      for (int e = 1; e <= 2; e++)
        // 季表里没有的季绑不上。
        legacyPath(e): cell.library == _Library.legacyTable
            ? (n, e)
            : explicit(e),
    if (cell.library == _Library.legacyJobAndReal)
      for (int e = 3; e <= _releases; e++)
        '$folder/$numbered S0${n}E0$e.mkv': explicit(e),
    if (cell.fourth == _Fourth.ownName)
      '$folder/${releaseName(4)}.mkv': truth(4),
    if (cell.fourth == _Fourth.legacyDirectory) legacyPath(4): truth(4),
  };

  bool owned(int e) => cell.number == _Number.plain
      ? files.containsValue((placedIn, e))
      : (cell.library == _Library.ownName && e <= 2) ||
            (legacy && e <= 2) ||
            (cell.fourth != _Fourth.none && e == 4) ||
            // 明写第 N 季的只有在数字真是季号、或用户要的就是第 N 季时才是同一集。
            (cell.library == _Library.realAndMisread &&
                (e == 4 || sameAsWritten)) ||
            ((real ||
                    cell.library == _Library.realAndMisread ||
                    (cell.library == _Library.legacyJobAndReal && e > 2)) &&
                (sameAsWritten || cell.requested == n));

  /// 要第 1 季时，资料并进第 1 季的续作也要；库里什么都说明不了它并没并时只能当成别的季。
  bool get wanted =>
      cell.requested != 1 ||
      switch (cell.number) {
        _Number.name || _Number.entry || _Number.entrySecond => true,
        _Number.plain => !cell.mixed,
        _Number.sequel || _Number.arc => false,
        _Number.merged =>
          (cell.library != _Library.empty &&
                  cell.library != _Library.legacyTable) ||
              cell.fourth != _Fourth.none,
      };

  /// 旧版本误放的那两集没有任何依据，和真的第 N 季一模一样：季表里真有第 N 季，或季行上没记是
  /// 哪个条目。已拍板按真的第 N 季算，会再下一遍（BUG-6822）。
  Set<int> get unprovable => <int>{
    if (cell.number == _Number.name &&
        cell.requested != n &&
        (cell.library == _Library.legacyListed ||
            (cell.library == _Library.legacyNone &&
                cell.fourth != _Fourth.none))) ...<int>[1, 2],
  };

  Set<int> get expected => <int>{
    if (wanted)
      for (int e = 1; e <= _releases; e++)
        if (!owned(e)) e,
  };

  /// [_Number.plain] 的新集放第几季。
  int get placedIn => cell.mixed || cell.requested == n ? n : own;

  /// 混着的 `Show - 01` 该下哪几集；null = 这里不管。
  Set<int>? get expectedBase => cell.number != _Number.plain || !cell.mixed
      ? null
      : <int>{
          if (cell.requested != n)
            for (int e = 1; e <= _releases; e++) e,
        };

  Set<int> get expectedSeasons => switch (cell.number) {
    _Number.plain => <int>{placedIn},
    // 用户要的就是第 5 季：按第 5 季放；已有同名文件的跟着它。
    _Number.name ||
    _Number.entry ||
    _Number.entrySecond => <int>{own, if (cell.requested == n) n},
    // 发布组按第 2 季编号，放进第 2 季目录，刮削再按资料绑。
    _ => <int>{2},
  };
}

class _Result {
  _Result(this.world, this.downloaded, this.placed, this.packs, this.base);

  final _World world;
  final Set<int> downloaded;
  final Set<int> placed;

  /// 当成某一集下了的合集发布。
  final Set<String> packs;

  /// 下了第 1 季的哪几集。
  final Set<int> base;

  Set<int> get duplicate => downloaded.difference(world.expected);
  Set<int> get missed => world.expected.difference(downloaded);
  bool get misplaced =>
      packs.isNotEmpty ||
      !world.expectedSeasons.containsAll(placed) ||
      switch (world.expectedBase) {
        null => false,
        final Set<int> expected =>
          expected.length != base.length || !expected.containsAll(base),
      };

  @override
  String toString() =>
      '重复下载 ${duplicate.toList()} 漏下 ${missed.toList()} '
      '放到第 ${placed.toList()} 季${misplaced ? '（错）' : ''}'
      '${packs.isEmpty ? '' : ' 合集当单集 ${packs.length}'}'
      '${world.cell.mixed ? ' 第 1 季下了 ${base.toList()}' : ''}';
}

class _Candidate extends VideoResourceCandidate {
  _Candidate(String title)
    : super(
        providerId: 'nyaa',
        providerInstanceId: _site,
        releaseGroup: 'SubsPlease',
        resolution: '1080p',
        remoteId: title,
        title: title,
        providerPriority: 1,
        infoHash: title.codeUnits
            .map((int c) => c.toRadixString(16))
            .join()
            .padLeft(80, '0')
            .substring(40),
        trusted: true,
        seeders: 1,
      );
}

class _Provider implements VideoResourceProvider {
  _Provider(this.titles);

  final List<String> titles;

  @override
  String get id => _provider;

  @override
  int get priority => 1;

  @override
  Set<VideoDiscoveryCategory> get categories =>
      const <VideoDiscoveryCategory>{};

  @override
  Future<ProviderBatchResult<VideoResourceCandidate>> search(
    VideoResourceSearchRequest request,
  ) async => ProviderBatchResult<VideoResourceCandidate>.success(
    <VideoResourceCandidate>[
      for (final String title in titles) _Candidate(title),
    ],
  );

  @override
  Future<TorrentAddPayload> resolve(VideoResourceCandidate candidate) async =>
      throw UnimplementedError();

  @override
  void close() {}
}

Future<void> _addWork(FushiDatabase db, _World world, int sourceId) async {
  final Map<String, (int, int)> files = world.files;
  if (files.isEmpty) return;
  final int collectionId = await db.createMediaCollection(
    world.title,
    collectionType: 'playlist',
  );
  final int workId = await db.upsertVideoMetadataWork(
    VideoMetadataWorksCompanion.insert(
      collectionId: Value<int?>(collectionId),
      mediaType: 'tv',
      title: world.title,
      updatedAt: _nowAt,
    ),
  );
  await db.replaceVideoMetadataProviderIdentities(
    workId: workId,
    identities: <VideoMetadataProviderIdentitiesCompanion>[
      VideoMetadataProviderIdentitiesCompanion.insert(
        identityKey: 'work:$workId:anilist',
        provider: 'anilist',
        externalId: _externalId,
        isPrimary: Value<bool>(!world.tmdbTable),
        updatedAt: _nowAt,
      ),
      if (world.tmdbTable || world.cell.library == _Library.legacyOtherIdentity)
        VideoMetadataProviderIdentitiesCompanion.insert(
          identityKey: 'work:$workId:tmdb',
          provider: 'tmdb',
          externalId: _otherId,
          isPrimary: Value<bool>(world.tmdbTable),
          updatedAt: _nowAt,
        ),
      if (world.hashed)
        VideoMetadataProviderIdentitiesCompanion.insert(
          identityKey: 'work:$workId:anidb',
          provider: 'anidb',
          externalId: '1',
          updatedAt: _nowAt,
        ),
    ],
  );
  final Set<int> seasons = <int>{
    if (world.tmdbTable)
      ...world.tmdbSeasons
    else ...<int>[
      if (world.cell.number != _Number.plain) world.own,
      for (final (int season, _) in files.values) season,
    ],
  };
  await db.replaceVideoMetadataSeasons(workId, <VideoMetadataSeasonsCompanion>[
    for (final int season in seasons)
      VideoMetadataSeasonsCompanion.insert(
        workId: workId,
        seasonNumber: season,
        updatedAt: _nowAt,
      ),
  ]);
  for (final String file in files.keys) {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(file),
        title: Value<String>(file),
        videoPath: Value<StoredPath?>(rootRegistry.toStored('/v/$file')),
        sourceId: Value<int?>(sourceId),
      ),
    );
    await db.addToCollection(collectionId, MediaKind.video, file);
  }
  if (world.hashed) {
    for (final String file in files.keys) {
      final int? episode = parseVideoFilename(file.split('/').last).episode;
      if (!file.contains('S0${world.n}E')) continue;
      await db.upsertAnidbFileIdentity(
        AnidbFileIdentitiesCompanion.insert(
          ed2k: file.hashCode.toRadixString(16).padLeft(32, '0'),
          fileSize: 4,
          anidbFileId: Value<int?>(file.hashCode),
          anidbAnimeId: Value<int?>(world.anime),
          anidbEpisodeId: Value<int?>(file.hashCode),
          episodeNumber: Value<String>('$episode'),
          romajiTitle: Value<String>(
            !world.sameAsWritten && !world.legacy
                ? '${world.numbered} Fifth'
                : world.numbered,
          ),
          filePath: Value<StoredPath?>(rootRegistry.toStored('/v/$file')),
          resolvedAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
    }
  }
  for (final VideoMetadataSeasonRow season in await db.getVideoMetadataSeasons(
    workId,
  )) {
    await db.replaceVideoMetadataProviderIdentities(
      seasonId: season.id,
      identities: <VideoMetadataProviderIdentitiesCompanion>[
        if (world.tmdbTable)
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'season:${season.id}:tmdb',
            seasonId: Value<int?>(season.id),
            provider: 'tmdb',
            externalId: '9${season.seasonNumber}',
            updatedAt: _nowAt,
          ),
        if (!world.tmdbTable)
          if (world.entryIdOf(season.seasonNumber) case final String id)
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'season:${season.id}:anilist',
              seasonId: Value<int?>(season.id),
              provider: 'anilist',
              externalId: id,
              updatedAt: _nowAt,
            ),
        if (world.hashed && season.seasonNumber == world.n && world.anime == 2)
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'season:${season.id}:anidb',
            seasonId: Value<int?>(season.id),
            provider: 'anidb',
            externalId: '2',
            updatedAt: _nowAt,
          ),
      ],
    );
    await db.replaceVideoMetadataEpisodes(
      season.id,
      <VideoMetadataEpisodesCompanion>[
        for (final MapEntry<String, (int, int)> file in files.entries)
          if (file.value.$1 == season.seasonNumber)
            VideoMetadataEpisodesCompanion.insert(
              seasonId: season.id,
              bookUid: Value<String?>(file.key),
              episodeNumber: file.value.$2,
              updatedAt: _nowAt,
            ),
      ],
    );
  }
}

Future<void> _addSubscription(
  FushiDatabase db,
  _World world,
  int sourceId, {
  required String id,
  required int? season,
  required bool due,
}) => db.upsertVideoDownloadSubscription(
  VideoDownloadSubscriptionsCompanion.insert(
    subscriptionId: id,
    resourceProvider: _provider,
    metadataProvider: const Value<String?>('anilist'),
    externalId: const Value<String?>(_externalId),
    mediaKind: 'tv',
    discoveryCategory: const Value<String?>('anime'),
    title: world.title,
    season: Value<int?>(season),
    identityJson: Value<String?>(
      encodeVideoMediaReference(
        VideoMediaReference(
          providerId: 'anilist',
          mediaId: _externalId,
          mediaKind: VideoMetadataMediaKind.tv,
          discoveryCategory: VideoDiscoveryCategory.anime,
          title: world.title,
          aliases: world.aliases,
        ),
      ),
    ),
    searchQuery: world.numbered,
    filterJson: Value<String>(
      jsonEncode(<String, Object?>{
        'strict': true,
        'releaseGroup': 'SubsPlease',
        'resolution': '1080p',
        'trustedOnly': true,
      }),
    ),
    backendKind: 'embedded',
    backendProfileId: const Value<String?>('embedded'),
    fingerprint: 'fp',
    category: const Value<String?>('fushi-video'),
    targetSourceId: Value<int?>(sourceId),
    enabled: Value<bool>(due),
    createdAt: _nowAt,
    updatedAt: _nowAt,
    nextCheckAt: Value<int?>(due ? _nowAt : null),
  ),
);

Future<void> _addLegacyRecords(
  FushiDatabase db,
  _World world,
  int sourceId,
) async {
  final bool other = world.cell.library == _Library.legacyOtherIdentity;
  if (world.hasJobs) {
    for (int e = 1; e <= 2; e++) {
      await db.upsertVideoDownloadJob(
        VideoDownloadJobsCompanion.insert(
          jobId: 'legacy-$e',
          resourceProvider: 'other',
          selectedResourceId: 'legacy-$e',
          metadataProvider: Value<String?>(other ? 'tmdb' : 'anilist'),
          externalId: Value<String?>(other ? _otherId : _externalId),
          mediaKind: 'tv',
          title: world.title,
          season: Value<int?>(world.n),
          backendKind: 'embedded',
          fingerprint: 'fp',
          targetSourceId: Value<int?>(sourceId),
          lifecycle: const Value<String>('completed'),
          createdAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
      await db.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: 'legacy-$e',
          originalRelativePath: '${world.releaseName(e)}.mkv',
          currentRelativePath: world.legacyPath(e),
          targetRelativePath: Value<String?>(world.legacyPath(e)),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStored('/v/${world.legacyPath(e)}'),
          ),
          season: Value<int?>(world.n),
          episode: Value<int?>(e),
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          createdAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
    }
  }
  if (world.cell.library == _Library.legacyItem) {
    await _addSubscription(
      db,
      world,
      sourceId,
      id: 'old',
      season: null,
      due: false,
    );
    for (int e = 1; e <= 2; e++) {
      await db.upsertVideoDownloadSubscriptionItem(
        VideoDownloadSubscriptionItemsCompanion.insert(
          subscriptionId: 'old',
          logicalItemKey: 'S0${world.n}E0$e',
          resourceProvider: _provider,
          selectedResourceId: 'legacy-$e',
          title: world.releaseName(e),
          season: Value<int?>(world.n),
          episode: Value<int?>(e),
          status: const Value<String>(
            VideoDownloadSubscriptionItemStatus.queued,
          ),
          discoveredAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
    }
  }
}

Future<_Result> _run(_Cell cell) async {
  final _World world = _World(cell);
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  final List<VideoDownloadEnqueueRequest> requests =
      <VideoDownloadEnqueueRequest>[];
  final VideoDownloadSubscriptionService service =
      VideoDownloadSubscriptionService(
        database: db,
        resourceRegistry: VideoResourceRegistry(<VideoResourceProvider>[
          _Provider(<String>[
            ...world.packs,
            if (cell.mixed)
              for (int e = 1; e <= _releases; e++) world.baseReleaseName(e),
            for (int e = 1; e <= _releases; e++) world.releaseName(e),
          ]),
        ]),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          requests.add(request);
          final String id = 'job-${requests.length}';
          await db.upsertVideoDownloadJob(
            VideoDownloadJobsCompanion.insert(
              jobId: id,
              resourceProvider: _provider,
              selectedResourceId: request.resource.remoteId,
              metadataProvider: const Value<String?>('anilist'),
              externalId: const Value<String?>(_externalId),
              mediaKind: 'tv',
              title: request.media.title,
              season: Value<int?>(request.media.season),
              backendKind: 'embedded',
              fingerprint: 'fp',
              targetSourceId: Value<int?>(request.targetSourceId),
              createdAt: _nowAt,
              updatedAt: _nowAt,
            ),
          );
          return id;
        },
        workerId: 'w',
        now: () => DateTime.fromMillisecondsSinceEpoch(_nowAt),
      );
  try {
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'v',
        mediaKind: 'video',
        rootPath: '/v',
        createdAt: _nowAt,
      ),
    );
    await _addWork(db, world, sourceId);
    await _addLegacyRecords(db, world, sourceId);
    await _addSubscription(
      db,
      world,
      sourceId,
      id: 'sub',
      season: cell.requested,
      due: true,
    );
    await service.checkNow();
    final String? error = (await db.getVideoDownloadSubscription(
      'sub',
    ))!.lastError;
    if (error != null) fail(error);
    final Set<int> placed = <int>{};
    for (final VideoDownloadEnqueueRequest request in requests) {
      if (<String>[
        ...world.packs,
        if (cell.mixed)
          for (int e = 1; e <= _releases; e++) world.baseReleaseName(e),
      ].contains(request.resource.title)) {
        continue;
      }
      placed.add(
        await placedSeason(
          db,
          provider: 'anilist',
          externalId: _externalId,
          title: world.title,
          season: request.media.season,
          file: '${request.resource.title}.mkv',
        ),
      );
    }
    return _Result(
      world,
      <int>{
        for (final VideoDownloadEnqueueRequest request in requests)
          for (int e = 1; e <= _releases; e++)
            if (request.resource.title == world.releaseName(e)) e,
      },
      placed,
      <String>{
        for (final VideoDownloadEnqueueRequest request in requests)
          if (world.packs.contains(request.resource.title))
            request.resource.title,
      },
      <int>{
        for (final VideoDownloadEnqueueRequest request in requests)
          for (int e = 1; e <= _releases; e++)
            if (request.resource.title == world.baseReleaseName(e)) e,
      },
    );
  } finally {
    await service.dispose();
    await db.close();
  }
}

void main() {
  final String? dump = Platform.environment['RELEASE_MATRIX_DUMP'];
  group('发布标题末尾裸数字：不重下、不漏下、不移错', () {
    for (final _Cell cell in _cells) {
      test(_keyOf(cell), () async {
        final _Result result = await _run(cell);
        if (dump != null) {
          File(dump).writeAsStringSync(
            '${_keyOf(cell)}\t${result.duplicate.isEmpty ? 1 : 0}'
            '${result.missed.isEmpty ? 1 : 0}${result.misplaced ? 0 : 1}'
            '\t$result\n',
            mode: FileMode.append,
          );
          return;
        }
        if (_knownErrors[_keyOf(cell)] case final String known) {
          expect('$result', known);
          return;
        }
        expect(result.duplicate, result.world.unprovable, reason: '$result');
        expect(result.missed, isEmpty, reason: '$result');
        expect(result.misplaced, isFalse, reason: '$result');
        if (result.world.ownsBase) {
          expect(result.base, isEmpty, reason: '$result');
        }
      });
    }
  });
}
