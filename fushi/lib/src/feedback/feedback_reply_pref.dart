import 'package:fushi/src/models/preferences_repository.dart';

// 「有回复时通知我」开关的偏好键与读取口径，放在不依赖 AppModel 的底层：更新提醒域
// （AppUpdatesHost，lib/src/models）判断系统通知还有没有别的消费者时也要读它，而
// feedback_reply_alerts.dart 经 Provider 连着 app_model.dart。

/// 开关的偏好键（bool，默认 true）。登记在 preference_keys.dart。
const String kFeedbackReplyNotificationsPref = 'feedback_reply_notifications';

/// 「有回复时通知我」开关的唯一读取口径（默认开）。设置行显示开关值只需要它——
/// 不必为读一个布尔值去构造 `feedbackReplyAlertsProvider` 那整张依赖图（通知器 →
/// 反馈服务 → 读回执）。
bool feedbackReplyNotificationsEnabled(PreferencesRepository prefs) =>
    prefs.prefOf<bool>(kFeedbackReplyNotificationsPref, true);
