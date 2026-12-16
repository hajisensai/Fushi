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
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

class SrsDonationBanner extends ConsumerWidget {
  const SrsDonationBanner({super.key, required this.kind});

  final SrsDonationPromptKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsHomeStats? stats = ref.watch(srsHomeStatsProvider).valueOrNull;
    final int total = stats?.totalReviews ?? 0;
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
        ? t.srs_donation_banner_update_body(n: total - last.reviews)
        : t.srs_donation_banner_body(n: total);
    return FushiCard(
      key: const ValueKey<String>('srs-donation-banner'),
      tone: FushiCardTone.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          Row(
            spacing: tokens.spacing.gap * 1.5,
            children: <Widget>[
              const FushiIcon(FushiIcons.favorite),
              Expanded(
                child: Text(
                  reformat
                      ? t.srs_donation_reformat_title
                      : content
                      ? t.srs_donation_content_prompt_title
                      : t.srs_donation_banner_title,
                  style: context.fushiType.titleMediumEmphasized,
                ),
              ),
            ],
          ),
          Text(body),
          Wrap(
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
                  onPressed: () =>
                      srsRunLogged('SrsDonationBanner.open', () async {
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
          ),
        ],
      ),
    );
  }
}
