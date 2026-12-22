import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi/src/settings/setting_applicability.dart';

/// 系统分类里的复习设置。模块归属与平台适用性在设置行和运行时共用。
const List<ModuleId> reviewBadgeModules = <ModuleId>[ModuleId.srs];

final SettingApplicability reviewBadgeApplicability = SettingApplicability(
  id: 'system.review_app_badge',
  appliesWhen: (SettingApplicabilityInputs _) => hostPlatform.isIOS,
);

bool effectiveReviewBadge(SettingApplicabilityInputs inputs, bool stored) =>
    reviewBadgeApplicability.effective(
      inputs,
      stored: stored && reviewBadgeModules.every(inputs.modules.isEnabled),
      inert: false,
    );

final Provider<SettingApplicabilityInputs> reviewBadgeInputsProvider =
    Provider<SettingApplicabilityInputs>(
      (Ref ref) => SettingApplicabilityInputs(
        modules: ref.watch(
          appProvider.select((AppModel app) => app.moduleVisibility),
        ),
        prefs: ref.watch(preferencesRepositoryProvider),
      ),
    );

final AutoDisposeProvider<bool> reviewBadgeEnabledProvider =
    Provider.autoDispose<bool>(
      (AutoDisposeProviderRef<bool> ref) => effectiveReviewBadge(
        ref.watch(reviewBadgeInputsProvider),
        ref.watch(prefProvider(kReviewAppBadgePref)),
      ),
    );
