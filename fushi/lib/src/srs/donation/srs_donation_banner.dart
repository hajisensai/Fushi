/// 复习首页顶部的捐赠横幅（[srsDonationPromptProvider] 非 null 时由首页插进横幅列表）。
///
/// 三个按钮：「了解并捐赠」/「更新捐赠」进捐赠页，「以后再说」30 天后再出现，「不再提示」永不再出现。
/// 旧格式提示（[SrsDonationPromptKind.reformat]）只提示一次，两个按钮：「以后再说」关掉它，「更新捐赠」
/// 进捐赠页并直接开始重传（一键替换服务端上带单词的旧文件）；点哪个都记下已提示。
/// 「新增词与查词数据」提示（[SrsDonationPromptKind.content]，按旧文案捐过的人）也只提示一次：「不包含」直接记下选择，
/// 「了解」进捐赠页，在页上的选择卡里决定（选定前不上传内容文件）；点哪个都记下已提示。
/// [FushiCard] 与 Fushi 按钮在 M3E / Apple 两套设计系统下各自取外观。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_page.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

class SrsDonationBanner extends ConsumerWidget {
  const SrsDonationBanner({
    super.key,
    required this.kind,
    required this.totalReviews,
  });

  final SrsDonationPromptKind kind;

  /// 本机累计复习数（[SrsHomeStats.totalReviews]），由首页订阅后传进来。
  final int totalReviews;

  /// 不窄于此值时图标、文字、按钮排成一行。
  static const double _lineMin = 840;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 「更新捐赠」只在服务端有捐赠记录时出现（srsDonationPromptOf），新增数以服务端记的条数为基线。
    final SrsDonationRecord? last = ref
        .watch(srsDonationStatusProvider)
        .valueOrNull
        ?.donation;
    final bool reformat = kind == SrsDonationPromptKind.reformat;
    final bool content = kind == SrsDonationPromptKind.content;
    final String body = reformat
        ? t.srs_donation_reformat_body
        : content
        ? t.srs_donation_content_prompt_body
        : kind == SrsDonationPromptKind.update && last != null
        ? t.srs_donation_banner_update_body(n: totalReviews - last.reviews)
        : t.srs_donation_banner_body(n: totalReviews);
    const Widget icon = FushiIcon(FushiIcons.favorite);
    final Widget title = Text(
      reformat
          ? t.srs_donation_reformat_title
          : content
          ? t.srs_donation_content_prompt_title
          : t.srs_donation_banner_title,
      style: context.fushiType.titleMediumEmphasized,
    );
    final Widget actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: tokens.spacing.gap,
      runSpacing: tokens.spacing.gap,
      children: <Widget>[
        if (!reformat && !content)
          FushiPressScale(
            child: FushiTextButton(
              key: const ValueKey<String>('srs-donation-banner-never'),
              onPressed: () => srsRunLogged(
                'SrsDonationBanner.never',
                () => updateSrsDonationPrefs(
                  ref,
                  (SrsDonationPrefs p) => p.never(),
                ),
              ),
              child: Text(t.srs_donation_never),
            ),
          ),
        FushiPressScale(
          child: FushiTextButton(
            key: const ValueKey<String>('srs-donation-banner-later'),
            onPressed: () => srsRunLogged(
              'SrsDonationBanner.later',
              () => updateSrsDonationPrefs(
                ref,
                (SrsDonationPrefs p) => reformat
                    ? p.markReformatPrompted()
                    : content
                    ? p.setContentChoice(SrsDonationContentChoice.exclude)
                    : p.snooze(ref.read(srsDonationClockProvider)()),
              ),
            ),
            child: Text(
              content
                  ? t.srs_donation_content_prompt_skip
                  : t.srs_donation_later,
            ),
          ),
        ),
        FushiPressScale(
          child: FushiFilledButton.icon(
            key: const ValueKey<String>('srs-donation-banner-open'),
            onPressed: () => srsRunLogged('SrsDonationBanner.open', () async {
              // 先推页面再记「已提示」：记完横幅就从首页撤下，它的 context 随之失效。
              final Future<void> page = openSrsDonationPage(
                context,
                autoDonate: reformat,
              );
              if (reformat) {
                await updateSrsDonationPrefs(
                  ref,
                  (SrsDonationPrefs p) => p.markReformatPrompted(),
                );
              } else if (content) {
                await updateSrsDonationPrefs(
                  ref,
                  (SrsDonationPrefs p) => p.markContentPrompted(),
                );
              }
              await page;
            }),
            icon: const FushiIcon(FushiIcons.favorite),
            label: Text(
              content
                  ? t.srs_donation_content_prompt_open
                  : kind == SrsDonationPromptKind.donate
                  ? t.srs_donation_learn_more
                  : t.srs_donation_update,
            ),
          ),
        ),
      ],
    );
    Widget card({required FushiCardTone tone, required bool lineWhenWide}) =>
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final bool line = lineWhenWide && box.maxWidth >= _lineMin;
            return FushiCard(
              key: const ValueKey<String>('srs-donation-banner'),
              tone: tone,
              child: line
                  ? Row(
                      spacing: tokens.spacing.gap * 1.5,
                      children: <Widget>[
                        icon,
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[title, Text(body)],
                          ),
                        ),
                        // 正文至少留一半宽：按钮文字长的语言在自己这半边里换行，不把正文挤成窄柱。
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: box.maxWidth / 2,
                          ),
                          child: actions,
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: tokens.spacing.gap,
                      children: <Widget>[
                        Row(
                          spacing: tokens.spacing.gap * 1.5,
                          children: <Widget>[
                            icon,
                            Expanded(child: title),
                          ],
                        ),
                        Text(body),
                        actions,
                      ],
                    ),
            );
          },
        );
    // Fushi 外观宽屏压成一行、中性卡底（Apple / 墨水屏维持原排法）：它是附带的邀请，不该比「今天要复习」还显眼（用户 2026-12-25）。
    return FushiSkinSwitch(
      material: (BuildContext context) => card(
        tone: FushiCardTone.neutral,
        lineWhenWide: !isEinkTheme(context),
      ),
      apple: (BuildContext context) =>
          card(tone: FushiCardTone.primary, lineWhenWide: false),
    );
  }
}
