import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;

import 'card_type.dart';

/// 漫画卡图的裁切矩形：**相对原页图**（`bakeOrientation` 之后）的 0..1 归一化坐标。
///
/// 与分镜检测 `PanelRect` 同一坐标系，所以「所在分镜」可以不经换算直接落进来。
/// [pageIndex] 是被裁的那一页（双页模式下 = 查词命中的那一页），与宿主的
/// `_miningPageIndex` 对账：两者不一致时宿主应放弃裁切、退回整页，绝不裁错页。
class MiningImageCrop {
  const MiningImageCrop({
    required this.pageIndex,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  /// 解析 [toJson] 的产物；字段缺失 / 非数字 / 退化矩形一律返回 null（宁可整页也不裁出
  /// 一张空图）。
  static MiningImageCrop? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? page = raw['page'];
    final double? l = _num(raw['l']);
    final double? t = _num(raw['t']);
    final double? r = _num(raw['r']);
    final double? b = _num(raw['b']);
    if (page is! num || l == null || t == null || r == null || b == null) {
      return null;
    }
    final MiningImageCrop crop = MiningImageCrop(
      pageIndex: page.toInt(),
      left: l,
      top: t,
      right: r,
      bottom: b,
    ).clamped();
    return crop.isDegenerate ? null : crop;
  }

  static double? _num(Object? v) => v is num ? v.toDouble() : null;

  final int pageIndex;
  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;

  /// 整页（不需要裁）：四边都贴着页面边缘。
  bool get isWholePage => left <= 0 && top <= 0 && right >= 1 && bottom >= 1;

  /// 宽或高不足页面的 1%：当成无效输入，不裁。
  bool get isDegenerate => width < 0.01 || height < 0.01;

  /// 夹进 0..1，并保证 left<=right、top<=bottom。
  MiningImageCrop clamped() {
    double c(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
    final double l = c(left), r = c(right), t = c(top), b = c(bottom);
    return MiningImageCrop(
      pageIndex: pageIndex,
      left: l < r ? l : r,
      top: t < b ? t : b,
      right: l < r ? r : l,
      bottom: t < b ? b : t,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'page': pageIndex,
    'l': left,
    't': top,
    'r': right,
    'b': bottom,
  };

  @override
  bool operator ==(Object other) =>
      other is MiningImageCrop &&
      other.pageIndex == pageIndex &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(pageIndex, left, top, right, bottom);
}

/// 卡图上的一块打码区域：**相对未裁切原图**的 0..1 归一化矩形。
///
/// 坐标系与 [MiningImageCrop] 相同（漫画 = `bakeOrientation` 之后的原页图；视频 /
/// galgame = 那一帧截图本身）。打码先于裁切落到原图上，所以用户改了取景框也不必换算
/// 打码位置，预览与出卡共用同一套坐标。
class MiningMosaicRegion {
  const MiningMosaicRegion({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  /// 解析 [toJson] 的产物；字段缺失 / 非数字 / 退化矩形返回 null。
  static MiningMosaicRegion? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final double? l = _num(raw['l']);
    final double? t = _num(raw['t']);
    final double? r = _num(raw['r']);
    final double? b = _num(raw['b']);
    if (l == null || t == null || r == null || b == null) return null;
    final MiningMosaicRegion region = MiningMosaicRegion(
      left: l,
      top: t,
      right: r,
      bottom: b,
    ).clamped();
    return region.isDegenerate ? null : region;
  }

  /// 解析一组区域，坏项逐个丢弃（不因一项坏掉而丢掉整组打码）。
  static List<MiningMosaicRegion> listFromJson(Object? raw) {
    if (raw is! List) return const <MiningMosaicRegion>[];
    return List<MiningMosaicRegion>.unmodifiable(<MiningMosaicRegion>[
      for (final Object? item in raw)
        if (fromJson(item) case final MiningMosaicRegion region) region,
    ]);
  }

  static double? _num(Object? v) =>
      v is num && v.isFinite ? v.toDouble() : null;

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;

  /// 宽或高不足图像的 0.5%：当成误触，不打码。
  bool get isDegenerate => width < 0.005 || height < 0.005;

  /// 夹进 0..1，并保证 left<=right、top<=bottom。
  MiningMosaicRegion clamped() {
    double c(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
    final double l = c(left), r = c(right), t = c(top), b = c(bottom);
    return MiningMosaicRegion(
      left: l < r ? l : r,
      top: t < b ? t : b,
      right: l < r ? r : l,
      bottom: t < b ? b : t,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'l': left,
    't': top,
    'r': right,
    'b': bottom,
  };

  @override
  bool operator ==(Object other) =>
      other is MiningMosaicRegion &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() => 'MiningMosaicRegion($left, $top, $right, $bottom)';
}

/// 「高级制卡」对话框里用户为**这一张卡**做的调整（只对本次请求生效，不改任何设置）。
///
/// 为什么走制卡请求的 fields map 而不是挂在页面 / AppModel 上：阅读器制卡串行队列
/// 是异步启动的（`serial_task_queue.dart` 的 `_tail.then`），挂在页面上的覆盖项会被
/// 前面已排队的普通「+」读走；fields map 是制卡请求的唯一载体，待发队列、互联转发、
/// 「看完再制卡」暂存都原样保留它（与 `AnkiMiningPayload.withAllowDuplicate` 同一先例）。
///
/// wire 形态：[wireKey] → JSON 字符串（应用内桥是全字符串 `Map<String, String>`）；
/// 保类型线（扩展 / 远端 API）上也接受直接是 Map。旧主机不认识这个键 → 忽略 →
/// 卡照常按主机自己的默认设置制作。
class MiningRequestOverrides {
  const MiningRequestOverrides({
    this.deckName,
    this.omitAudio = false,
    this.audioStartDeltaMs = 0,
    this.audioEndDeltaMs = 0,
    this.audioSource,
    this.omitImage = false,
    this.videoImageMode,
    this.coverFrameAtMs,
    this.crop,
    this.mosaic = const <MiningMosaicRegion>[],
    this.blurImage = false,
    this.fieldValues = const <String, String>{},
    this.fieldTemplates = const <String, String>{},
    this.noteTypeName,
    this.cardType,
  });

  /// fields map 里的键名。
  static const String wireKey = 'miningOverrides';

  /// 本次写进哪个卡组（按名字，Anki 的卡组名全库唯一）；null = 用设置里的卡组。
  /// 后端在 `availableDecks` 里找不到这个名字时退回设置里的卡组并留诊断，不新建卡组。
  final String? deckName;

  /// 不要句子音频。
  final bool omitAudio;

  /// 句子音频起点偏移（毫秒，负数 = 提前）。加在宿主算好（含首尾留白与 A/V 偏移）的
  /// **最终区间**上，不夹相邻句——用户就是要越过边界。
  final int audioStartDeltaMs;

  /// 句子音频终点偏移（毫秒，正数 = 推后）。同 [audioStartDeltaMs]。
  final int audioEndDeltaMs;

  /// 视频句子音频来源：`SentenceAudioSourcePick.wireName`（current / front_center /
  /// `track:<N>`）；null = 用设置。本包不依赖引擎，所以存 wire 字符串。
  final String? audioSource;

  /// 不要卡图（封面 / 截图 / 动图 / 视频片段都不要）。
  final bool omitImage;

  /// 视频图片方式：`VideoMiningImageMode.wireName`（gif / current_frame /
  /// subtitle_start / video_clip）；null = 用设置。本包不依赖引擎，所以存 wire 字符串。
  final String? videoImageMode;

  /// 静态封面取哪一帧（视频时间轴毫秒，播放器轴）；null = 按图片方式的默认帧。
  /// 用户在对话框里逐帧挪过首帧时由宿主填入。
  final int? coverFrameAtMs;

  /// 漫画卡图裁切；null = 不裁（整页，或按「一键制卡默认裁到分镜」设置）。
  final MiningImageCrop? crop;

  /// 卡图打码区域（相对未裁切原图，见 [MiningMosaicRegion]）；空 = 不打码。
  ///
  /// 非空时宿主**只能**出静态图（动图 / 视频片段逐帧打码做不到所见即所得），且打码
  /// 失败时宁可不要卡图也不能退回原图——用户打码就是不想让那块进卡。
  final List<MiningMosaicRegion> mosaic;

  /// 全图打码（可逆）：原图无损写入卡片，卡片图片默认整图模糊，鼠标移到图片上取消
  /// 打码，点击图片照常走模板的放大（Lightbox），并追加 `NSFW` 标签以兼容 Lapis /
  /// Kiku / Fushi 卡片的原生规则。不强制将动图 / 视频片段降级为静态截图。
  final bool blurImage;

  /// 用户在对话框里手改的卡片字段（Anki 字段名 → 写进卡片的值，反馈 -K86qlwBg6）。
  ///
  /// 只含**真的改过**的字段：值非空才算改，空串 / 纯空白在编解码时一律丢弃（对话框里
  /// 留空 = 照常按字段映射自动生成）。宿主渲染完映射后用它整段替换同名字段
  /// （`AnkiNoteComposer.buildMinedFields`），不在映射里的字段名不会凭空多写一个字段。
  final Map<String, String> fieldValues;

  /// 这一张卡改用的**字段模板**（Anki 字段名 → 占位符模板，如 `{reading}`），拍板台
  /// b1JDe8McbS「查词弹窗多个制卡按钮」：每颗制卡按钮绑一套制卡方案，方案只记它和
  /// 字段映射不一样的那几个字段（「假名」按钮把 Expression 换成 `{reading}`），其余继承。
  ///
  /// 与 [fieldValues] 的区别：这里是**模板**，照常走 handlebar 渲染；[fieldValues] 是
  /// 已渲染好的手写值。两者都有时手写值优先。空串模板 = 这张卡该字段留空。只对映射里
  /// 已有的字段生效（`AnkiNoteComposer.buildMinedFields`），不会凭空多写一个字段。
  final Map<String, String> fieldTemplates;

  /// 这一张卡改用的**笔记类型**（按名字，拍板台 b1JDe8McbS「句子」按钮换笔记类型）；
  /// null = 用设置里的笔记类型。换了笔记类型时字段按它自己的字段清单取模板：
  /// [fieldTemplates] 写了的用它，没写的继承当前映射里同名字段，再没有就按字段名推的
  /// 出厂默认（`AnkiSettings.forRequest`）。后端找不到这个名字时退回设置里的笔记类型
  /// 并留诊断（与 [deckName] 同一纪律），不新建笔记类型。
  final String? noteTypeName;

  /// 这一张卡的卡型（制卡按钮的「卡型」，`card_type.dart`）；null = 照设置
  /// （`AnkiSettings.cardType`）。优先级：按钮卡型 > 按钮字段模板 > 设置卡型 > 字段映射
  /// （`AnkiSettings.miningMappingFor`）。笔记类型没有对应开关时不生效。
  final CardType? cardType;

  /// 这套覆盖项会不会改变「这张卡是谁」（落进哪个卡组 / 笔记类型、字段长什么样），
  /// 也就是查重与反查同词卡要不要按它重新算。只调音频 / 画面的覆盖项不改。
  bool get changesNoteIdentity =>
      deckName != null || noteTypeName != null || fieldTemplates.isNotEmpty;

  /// 在一份字段映射上叠这一次的字段模板：只替换映射里已有字段（不凭空多写字段），
  /// 其余继承。[fieldNameOf] 给映射键 → 字段名（Fushi 复习的映射键是 fieldId）；null =
  /// 映射键本身就是字段名（Anki 后端）。模板按**字段名**登记，所以两种后端同一套方案。
  Map<String, String> applyFieldTemplates(
    Map<String, String> mapping, {
    Map<String, String>? fieldNameOf,
  }) {
    if (fieldTemplates.isEmpty) return mapping;
    return <String, String>{
      for (final MapEntry<String, String> e in mapping.entries)
        e.key: fieldTemplates[fieldNameOf?[e.key] ?? e.key] ?? e.value,
    };
  }

  /// 一次制卡**实际**用的字段映射，Anki 与 Fushi 复习两条后端的唯一实现：在 [base]（键 → 模板）上
  /// 依次叠 设置卡型 [settingsCardType] → 按钮字段模板 → 按钮卡型（[cardType]）。
  ///
  /// 于是优先级是「按钮卡型 > 按钮字段模板 > 设置卡型 > 字段映射」：按钮点名了卡型就是它；按钮只
  /// 手写了开关字段的模板时，手写的开关定出卡型（[_cardTypeWrittenByTemplates]），覆盖设置的卡型。[fieldNameOfKey] 是这个笔记类型**全部**字段的
  /// 「映射键 → 字段名」（Anki 后端键即字段名，复习后端键是 fieldId）：卡型要能写到 [base] 里还没有的
  /// 开关字段（内置类型的出厂映射不含开关）。
  static Map<String, String> effectiveMapping(
    Map<String, String> base, {
    required MiningRequestOverrides? overrides,
    required CardType? settingsCardType,
    required Map<String, String> fieldNameOfKey,
  }) {
    final Map<String, String> withSettings = applyCardType(
      base,
      settingsCardType,
      fieldNameOfKey: fieldNameOfKey,
    );
    final Map<String, String> withTemplates =
        overrides?.applyFieldTemplates(
          withSettings,
          fieldNameOf: fieldNameOfKey,
        ) ??
        withSettings;
    return applyCardType(
      withTemplates,
      overrides?.cardType ??
          overrides?._cardTypeWrittenByTemplates(fieldNameOfKey.values),
      fieldNameOfKey: fieldNameOfKey,
    );
  }

  /// 按钮没点名卡型、却手写了开关字段的模板（`IsAudioCard: x`、`IsWordAndSentenceCard` 留空……）时，
  /// 它手写的开关就是它要的卡型：写了的开关按值判（非空 = 开），没写的开关算关，按
  /// [CardTypeSwitches.typeOf] 得出卡型，再整组设置（其余开关一并关掉）。否则只替换已有键会
  /// 够不着内置类型出厂映射里没有的开关，也会和设置的卡型叠出两个开关同时开着。没写任何开关为 null。
  CardType? _cardTypeWrittenByTemplates(Iterable<String> fieldNames) {
    if (fieldTemplates.isEmpty) return null;
    final CardTypeSwitches switches = CardTypeSwitches.of(fieldNames);
    final Map<String, String> written = <String, String>{
      for (final String field in switches.fieldOf.values)
        if (fieldTemplates[field] case final String template) field: template,
    };
    return written.isEmpty ? null : switches.typeOf(written);
  }

  bool get hasMosaic => mosaic.isNotEmpty;

  bool get hasAudioDelta => audioStartDeltaMs != 0 || audioEndDeltaMs != 0;

  /// 什么都没改：等价于普通一键制卡，调用方不必往 fields 里写任何东西。
  bool get isEmpty =>
      deckName == null &&
      !omitAudio &&
      !hasAudioDelta &&
      audioSource == null &&
      !omitImage &&
      videoImageMode == null &&
      coverFrameAtMs == null &&
      crop == null &&
      mosaic.isEmpty &&
      !blurImage &&
      fieldValues.isEmpty &&
      fieldTemplates.isEmpty &&
      noteTypeName == null &&
      cardType == null;

  MiningRequestOverrides copyWith({
    String? deckName,
    bool clearDeckName = false,
    bool? omitAudio,
    int? audioStartDeltaMs,
    int? audioEndDeltaMs,
    String? audioSource,
    bool clearAudioSource = false,
    bool? omitImage,
    String? videoImageMode,
    bool clearVideoImageMode = false,
    int? coverFrameAtMs,
    bool clearCoverFrameAtMs = false,
    MiningImageCrop? crop,
    bool clearCrop = false,
    List<MiningMosaicRegion>? mosaic,
    bool? blurImage,
    Map<String, String>? fieldValues,
    Map<String, String>? fieldTemplates,
    String? noteTypeName,
    bool clearNoteTypeName = false,
    CardType? cardType,
    bool clearCardType = false,
  }) => MiningRequestOverrides(
    deckName: clearDeckName ? null : (deckName ?? this.deckName),
    omitAudio: omitAudio ?? this.omitAudio,
    audioStartDeltaMs: audioStartDeltaMs ?? this.audioStartDeltaMs,
    audioEndDeltaMs: audioEndDeltaMs ?? this.audioEndDeltaMs,
    audioSource: clearAudioSource ? null : (audioSource ?? this.audioSource),
    omitImage: omitImage ?? this.omitImage,
    videoImageMode: clearVideoImageMode
        ? null
        : (videoImageMode ?? this.videoImageMode),
    coverFrameAtMs: clearCoverFrameAtMs
        ? null
        : (coverFrameAtMs ?? this.coverFrameAtMs),
    crop: clearCrop ? null : (crop ?? this.crop),
    mosaic: mosaic ?? this.mosaic,
    blurImage: blurImage ?? this.blurImage,
    fieldValues: fieldValues ?? this.fieldValues,
    fieldTemplates: fieldTemplates ?? this.fieldTemplates,
    noteTypeName: clearNoteTypeName
        ? null
        : (noteTypeName ?? this.noteTypeName),
    cardType: clearCardType ? null : (cardType ?? this.cardType),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    if (deckName != null) 'deck': deckName,
    if (omitAudio) 'omitAudio': true,
    if (audioStartDeltaMs != 0) 'audioStartDeltaMs': audioStartDeltaMs,
    if (audioEndDeltaMs != 0) 'audioEndDeltaMs': audioEndDeltaMs,
    if (audioSource != null) 'audioSource': audioSource,
    if (omitImage) 'omitImage': true,
    if (videoImageMode != null) 'videoImageMode': videoImageMode,
    if (coverFrameAtMs != null) 'coverFrameAtMs': coverFrameAtMs,
    if (crop != null) 'crop': crop!.toJson(),
    if (mosaic.isNotEmpty)
      'mosaic': <Map<String, Object?>>[
        for (final MiningMosaicRegion region in mosaic) region.toJson(),
      ],
    if (blurImage) 'blurImage': true,
    if (fieldValues.isNotEmpty) 'fields': fieldValues,
    if (fieldTemplates.isNotEmpty) 'fieldTemplates': fieldTemplates,
    if (noteTypeName != null) 'noteType': noteTypeName,
    if (cardType != null) 'cardType': cardType!.wire,
  };

  /// 解析 `fields`：只留「非空字符串键 → 非空白字符串值」，坏项逐个丢弃。
  static Map<String, String> _fieldValuesFromJson(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    final Map<String, String> out = <String, String>{
      for (final MapEntry<Object?, Object?> e in raw.entries)
        if (e.key case final String name
            when name.isNotEmpty &&
                e.value is String &&
                (e.value! as String).trim().isNotEmpty)
          name: e.value! as String,
    };
    return out.isEmpty
        ? const <String, String>{}
        : Map<String, String>.unmodifiable(out);
  }

  /// 解析 `fieldTemplates`：只留「非空字符串键 → 字符串值」（空串值保留：它的意思是
  /// 「这张卡该字段留空」），坏项逐个丢弃。
  static Map<String, String> _fieldTemplatesFromJson(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    final Map<String, String> out = <String, String>{
      for (final MapEntry<Object?, Object?> e in raw.entries)
        if (e.key case final String name
            when name.isNotEmpty && e.value is String)
          name: e.value! as String,
    };
    return out.isEmpty
        ? const <String, String>{}
        : Map<String, String>.unmodifiable(out);
  }

  static MiningRequestOverrides fromJson(Map<Object?, Object?> json) {
    final Object? deck = json['deck'];
    final Object? mode = json['videoImageMode'];
    final Object? frame = json['coverFrameAtMs'];
    final Object? start = json['audioStartDeltaMs'];
    final Object? end = json['audioEndDeltaMs'];
    final Object? source = json['audioSource'];
    final Object? noteType = json['noteType'];
    final Object? cardType = json['cardType'];
    return MiningRequestOverrides(
      deckName: deck is String && deck.trim().isNotEmpty ? deck : null,
      omitAudio: json['omitAudio'] == true,
      audioStartDeltaMs: start is num ? start.toInt() : 0,
      audioEndDeltaMs: end is num ? end.toInt() : 0,
      audioSource: source is String && source.isNotEmpty ? source : null,
      omitImage: json['omitImage'] == true,
      videoImageMode: mode is String && mode.isNotEmpty ? mode : null,
      coverFrameAtMs: frame is num ? frame.toInt() : null,
      crop: MiningImageCrop.fromJson(json['crop']),
      mosaic: MiningMosaicRegion.listFromJson(json['mosaic']),
      blurImage: json['blurImage'] == true,
      fieldValues: _fieldValuesFromJson(json['fields']),
      fieldTemplates: _fieldTemplatesFromJson(json['fieldTemplates']),
      noteTypeName: noteType is String && noteType.trim().isNotEmpty
          ? noteType
          : null,
      cardType: CardType.tryParse(cardType is String ? cardType : null),
    );
  }

  /// 把覆盖项拍进一份弹窗字段（全字符串线）。[overrides] 为空时原样返回，不留空键。
  static Map<String, String> attach(
    Map<String, String> fields,
    MiningRequestOverrides overrides,
  ) {
    if (overrides.isEmpty) return fields;
    return <String, String>{...fields, wireKey: jsonEncode(overrides.toJson())};
  }

  /// 从一份制卡字段里读出覆盖项（两条线都认：JSON 字符串或 Map）。没有 / 解析失败 →
  /// null（按普通一键制卡处理，不抛）。
  static MiningRequestOverrides? readFrom(Map<String, dynamic> fields) {
    final Object? raw = fields[wireKey];
    if (raw == null) return null;
    try {
      final Object? decoded = raw is String
          ? (raw.isEmpty ? null : jsonDecode(raw))
          : raw;
      if (decoded is! Map) return null;
      final MiningRequestOverrides o = fromJson(decoded);
      return o.isEmpty ? null : o;
    } catch (e, stack) {
      fushiDebugPrint('MiningRequestOverrides.readFrom: $e\n$stack');
      return null;
    }
  }
}
