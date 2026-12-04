import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

/// 删除目标的种类。删除确认框据此逐项披露「会删什么 / 会保留什么」，不再由各调用点
/// 手写一句笼统正文。
///
/// 加新目标时必须同时在 [buildDeletionDisclosure] 的 switch 里补分支（穷尽 switch
/// 没有 default，漏了编译期就报错），并在 `deletion_disclosure_test.dart` 里补一条
/// 「披露集合 == 真实删除集合」的行为断言。
enum DeletionDisclosureTarget {
  /// 书架里的书（EPUB / 漫画 / PDF / 字幕书）。单删与批量删走同一底层链路
  /// `ReaderFushiSource.deleteBook`，披露内容因此完全一致。
  shelfBook,

  /// 已附加的有声书。只删有声书，书本身留在架上。
  attachedAudiobook,
}

/// 勾选「同时删除本地文件」时，披露要做的那一次替换。
///
/// 为什么不是「把 willKeep 里某条原样挪进 willDelete」：那条「会保留」的措辞覆盖面
/// 通常比真正会删的东西**宽**。书架条目保留的是「书籍、字幕、音频原件」，而勾选后
/// 真删的只有音频——原样挪过去就是在一个不可撤销的破坏性确认框里承诺删除 EPUB /
/// PDF / 字幕原件，而那些路径根本没入库（见 `ReaderFushiSource.deleteBook`）。所以
/// 替换必须显式：删的那条 [deletedEntry] 与保留的那条 [keptEntry] 是两句话，勾选后
/// 保留那条还要收窄成 [narrowedKeptEntry]。
class LocalFilesDisclosureSwap {
  const LocalFilesDisclosureSwap({
    required this.keptEntry,
    required this.deletedEntry,
    this.narrowedKeptEntry,
  });

  /// 不勾选时出现在「会被保留」里的那一条。必须是 `willKeep` 的成员。
  final String keptEntry;

  /// 勾选后加进「会被删除」的那一条——**只描述真的会被删掉的东西**。
  final String deletedEntry;

  /// 勾选后 [keptEntry] 收窄成的措辞；null = 这条整个移出「会被保留」。
  final String? narrowedKeptEntry;
}

/// 结构化删除披露：一组「会被删除」+ 一组「会被保留」的人话条目。
///
/// 这是纯数据，不含 Widget，可以在单测里与真实删除行为逐项对照——这正是本类存在的
/// 理由：确认文案与实际删除范围必须由同一份事实派生，否则又会漂开。
class DeletionDisclosure {
  const DeletionDisclosure({
    required this.willDelete,
    required this.willKeep,
    this.localFiles,
    this.statisticsEntry,
  });

  /// 确认后真的会从本机消失的东西。
  final List<String> willDelete;

  /// 确认后仍然留着的东西——尤其是用户自己导入的原始文件。
  final List<String> willKeep;

  /// 勾选「同时删除本地文件」时对上面两组做的替换；null = 这个目标没有可删的原件。
  final LocalFilesDisclosureSwap? localFiles;

  /// 勾选「同时删除统计数据」时从「会被保留」挪进「会被删除」的那一条；null = 这个
  /// 目标的披露不涉及统计。必须是 `willKeep` 的成员。
  final String? statisticsEntry;

  /// 勾选「同时删除本地文件」后的披露。
  ///
  /// 幂等：已经应用过就原样返回（勾选框反复翻转时不会把删除条目叠加两次）。
  /// [localFiles] **随结果一起带走**——早先版本在这里静默丢掉该字段，导致派生出来
  /// 的披露再也说不出「那条是原件」，任何下游二次处理都拿不到这个事实。
  DeletionDisclosure withLocalFilesDeleted() {
    final LocalFilesDisclosureSwap? swap = localFiles;
    if (swap == null || willDelete.contains(swap.deletedEntry)) return this;
    return DeletionDisclosure(
      willDelete: <String>[...willDelete, swap.deletedEntry],
      willKeep: <String>[
        for (final String item in willKeep)
          if (item != swap.keptEntry)
            item
          else if (swap.narrowedKeptEntry != null)
            swap.narrowedKeptEntry!,
      ],
      localFiles: swap,
      statisticsEntry: statisticsEntry,
    );
  }

  /// 勾选「保留已下载章节」（在线漫画）后的披露：书目录那一条（[deletedEntry]，
  /// 即 `delete_disclosure_book_extracted`）从「会被删除」挪成「会被保留」里的
  /// [keptEntry]。幂等；与另外两种翻面可任意顺序叠加（它们原样带走两张列表）。
  DeletionDisclosure withDownloadedFilesKept({
    required String deletedEntry,
    required String keptEntry,
  }) {
    if (!willDelete.contains(deletedEntry)) return this;
    return DeletionDisclosure(
      willDelete: <String>[
        for (final String item in willDelete)
          if (item != deletedEntry) item,
      ],
      willKeep: <String>[keptEntry, ...willKeep],
      localFiles: localFiles,
      statisticsEntry: statisticsEntry,
    );
  }

  /// 勾选「同时删除统计数据」后的披露：[statisticsEntry] 从「会被保留」挪进「会被
  /// 删除」。幂等，且与 [withLocalFilesDeleted] 可任意顺序叠加。
  DeletionDisclosure withStatisticsDeleted() {
    final String? entry = statisticsEntry;
    if (entry == null || willDelete.contains(entry)) return this;
    return DeletionDisclosure(
      willDelete: <String>[...willDelete, entry],
      willKeep: <String>[
        for (final String item in willKeep)
          if (item != entry) item,
      ],
      localFiles: localFiles,
      statisticsEntry: entry,
    );
  }
}

/// 按 [target] 构造删除披露。
///
/// 不收 Slang 翻译参数：生成出来的字符串类是私有的 `_StringsEn`，没法出现在公开签名
/// 里；全局 `t` 本来就是这些弹窗统一的取词方式，测试用 `LocaleSettings.setLocale`
/// 控制语言即可。除当前 locale 外无其它输入，仍是确定性纯函数。
DeletionDisclosure buildDeletionDisclosure({
  required DeletionDisclosureTarget target,
}) {
  switch (target) {
    case DeletionDisclosureTarget.shelfBook:
      // 真实删除集合见 ReaderFushiSource.deleteBook：
      //   1) FushiDatabase.deleteEpubBook 事务删阅读进度/书签/字幕 cue/有声书行/
      //      书架行/标签映射；
      //   2) reclaimDeletedAudiobookStorage 递归删 `<documents>/audiobooks/<hash>`
      //      （bookKey 与 srt.uid）及被删行登记的持久根内目录（互联下载的明文目录，
      //      BUG-5831）；持久根外的原件不碰；
      //   3) EpubStorage.deleteBookDir(extractDir) 递归删 `<documents>/fushi_books/<key>`。
      // 不删：epub_books.epubPath 只存文件名，删除路径从不据它删用户原始文件；
      //       reading_statistics / reading_hourly_logs 默认留着；勾了「同时删除
      //       统计数据」才由 deleteBook 走 deleteReadingStatisticsForTitle 清掉
      //       （statisticsEntry 随之挪进「会被删除」）。
      // 「同时删除本地文件」只对有声书 / 配对字幕书**显式登记的原始音频**有意义：
      // 书本体（EPUB / PDF / 漫画）与字幕的原件路径根本没入库，deleteBook 无从删起。
      // 所以勾选后加进「会被删除」的是那条只讲音频的措辞，而「会被保留」那条同时
      // 收窄成「书籍与字幕原件」——原样把宽措辞挪过去，就是在破坏性确认框里承诺
      // 删除 EPUB / 字幕原件。
      return DeletionDisclosure(
        willDelete: <String>[
          t.delete_disclosure_book_records,
          t.delete_disclosure_book_extracted,
          t.delete_disclosure_book_audiobook,
        ],
        willKeep: <String>[
          t.delete_disclosure_source_kept,
          t.delete_disclosure_stats_kept,
        ],
        localFiles: LocalFilesDisclosureSwap(
          keptEntry: t.delete_disclosure_source_kept,
          deletedEntry: t.delete_disclosure_audio_source_files,
          narrowedKeptEntry: t.delete_disclosure_book_source_kept,
        ),
        statisticsEntry: t.delete_disclosure_stats_kept,
      );
    case DeletionDisclosureTarget.attachedAudiobook:
      // 真实删除集合见 AudiobookRepository.deleteAudiobook：
      //   1) deleteAudiobookAndPairedSrtBooks 删 audio_cues / shelf_entries /
      //      audiobooks 行，连同同 bookKey 的配对 srt_books 行（BUG-5828）；
      //   2) reclaimDeletedAudiobookStorage 递归删整个持久化目录与被删行登记的持久根
      //      内目录（互联下载的明文目录，BUG-5831）。
      // 书本身、解压目录、阅读进度都不动。
      return DeletionDisclosure(
        willDelete: <String>[t.delete_disclosure_audiobook_files],
        willKeep: <String>[
          t.delete_disclosure_audiobook_book_kept,
          t.delete_disclosure_audio_source_files,
        ],
        localFiles: LocalFilesDisclosureSwap(
          keptEntry: t.delete_disclosure_audio_source_files,
          deletedEntry: t.delete_disclosure_audio_source_files,
        ),
      );
  }
}

/// 「本机没有删除传播通道」说明行——顶替删除确认框里那个兑现不了的
/// 「从所有设备删除」勾选框（TODO-2470 死角②）。
///
/// 两个删除确认框（`showDeleteScopeConfirm` / `ReaderHistoryDeleteDialog`）共用本
/// 视图，保证两处措辞一致、不各自漂移——与 [DeletionDisclosureView] 同一纪律。
///
/// 刻意不做成「置灰的勾选框」：置灰件仍然长得像个可选项，用户会去点它然后困惑；
/// 一行说明直接讲清「这次删除只影响本机」，才是把承诺和事实对齐。
class DeleteScopeUnavailableNote extends StatelessWidget {
  const DeleteScopeUnavailableNote({super.key});

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    // M3E：说明放进共享 search 色调（MD3 即 surfaceContainerHigh）的小圆角色块
    // （墨水屏只留描边），与上下
    // 勾选分组区分开——它不是可操作的行。
    return DecoratedBox(
      decoration: BoxDecoration(
        color: eink ? colors.surface : tokens.surfaces.search,
        borderRadius: FushiM3eShape.smallRadius,
        border: eink ? Border.all(color: colors.outline) : null,
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacing.gap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            FushiIcon(
              FushiIcons.devices,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
            SizedBox(width: tokens.spacing.gap),
            Expanded(
              child: Text(
                t.delete_scope_no_channel,
                style: tokens.type.listSubtitle.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DeleteConfirmCheckboxRow extends StatelessWidget {
  const DeleteConfirmCheckboxRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.destructive = false,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return AdaptiveSettingsRow(
      title: title,
      subtitle: subtitle,
      onTap: () => onChanged(!value),
      // M3E 勾选框（行本身是焦点目标与点按区，勾选框不再单独抢焦点）；
      // 破坏性选项勾上后走 error 色。
      trailing: ExcludeFocus(
        child: FushiCheckbox(
          value: value,
          isError: destructive && value,
          activeColor: destructive && value ? colors.error : null,
          onChanged: (bool? v) => onChanged(v ?? !value),
        ),
      ),
    );
  }
}

/// 「同时删除本地文件」勾选行。
///
/// [subtitle] 是**必填**：这个勾选框在不同入口删的东西不一样（视频删视频文件并清
/// 下载任务；书架 / 有声书只删原始音频，书与字幕原件根本没入库），没有一句通用
/// 说明能同时对这几处都成立。以前它可以省略并回落到一句笼统的「原始文件将从本设备
/// 删除」，那句话在书架入口就是假的。
class DeleteLocalFilesRow extends StatelessWidget {
  const DeleteLocalFilesRow({
    required this.value,
    required this.onChanged,
    required this.subtitle,
    super.key,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String subtitle;

  @override
  Widget build(BuildContext context) => DeleteConfirmCheckboxRow(
    title: t.delete_local_files,
    subtitle: subtitle,
    value: value,
    onChanged: onChanged,
    destructive: true,
  );
}

/// 「同时删除统计数据」勾选行。
///
/// [subtitle] 与 [DeleteLocalFilesRow] 同样**必填**：删掉的统计在各域口径不同
/// （视频是观看时长/字幕字数/查词计数），没有一句通用说明能同时成立。
///
/// 它**不沿用**上次的勾选状态（同步 / 本地文件两项会沿用）：统计删除按媒体身份
/// 立碑、其他设备同步后也跟着删，没有撤销——这种事不该因为上次勾过就默认勾上。
class DeleteStatisticsRow extends StatelessWidget {
  const DeleteStatisticsRow({
    required this.value,
    required this.onChanged,
    required this.subtitle,
    super.key,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String subtitle;

  @override
  Widget build(BuildContext context) => DeleteConfirmCheckboxRow(
    title: t.delete_statistics,
    subtitle: subtitle,
    value: value,
    onChanged: onChanged,
    destructive: true,
  );
}

/// 把 [DeletionDisclosure] 渲染成确认框里的「会被删除 / 会被保留」两段列表。
///
/// 书架删除确认框（`ReaderHistoryDeleteDialog`）与通用删除确认框
/// （`showDeleteScopeConfirm`）共用本视图，保证两处披露长得一样、也不会各自漂移。
class DeletionDisclosureView extends StatelessWidget {
  const DeletionDisclosureView({required this.disclosure, super.key});

  final DeletionDisclosure disclosure;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;

    // M3E：「会被删除」是 errorContainer 色块、「会被保留」是 secondaryContainer
    // 色块（Apple 落到系统色淡染，墨水屏只留描边），各自一枚圆底小图标领头。
    Widget section({
      required String label,
      required IconData icon,
      required FushiCardTone tone,
      required Color fallbackColor,
      required List<String> items,
    }) {
      final FushiCardColors? toneColors = fushiCardToneColors(context, tone);
      final Color fg = toneColors?.onContainer ?? fallbackColor;
      return FushiCard(
        tone: tone,
        pressScale: false,
        borderRadius: FushiM3eShape.smallRadius,
        padding: EdgeInsets.all(tokens.spacing.gap + 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                FushiIcon(icon, size: 18, color: fg),
                SizedBox(width: tokens.spacing.gap),
                Flexible(
                  child: Text(
                    label,
                    style: context.fushiType.labelLargeEmphasized.copyWith(
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
            for (final String item in items)
              Padding(
                padding: EdgeInsets.only(
                  left: 18 + tokens.spacing.gap,
                  top: tokens.spacing.gap / 2,
                ),
                child: Text(
                  '• $item',
                  style: tokens.type.listSubtitle.copyWith(
                    color: toneColors?.onContainer ?? colors.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        section(
          label: t.delete_disclosure_will_delete_label,
          icon: FushiIcons.delete,
          tone: FushiCardTone.error,
          fallbackColor: colors.error,
          items: disclosure.willDelete,
        ),
        SizedBox(height: tokens.spacing.gap / 2),
        section(
          label: t.delete_disclosure_will_keep_label,
          icon: FushiIcons.shield,
          tone: FushiCardTone.secondary,
          fallbackColor: colors.primary,
          items: disclosure.willKeep,
        ),
      ],
    );
  }
}
