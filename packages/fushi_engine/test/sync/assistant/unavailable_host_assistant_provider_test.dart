import 'package:fushi_engine/sync/assistant/agent_assistant_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:test/test.dart';

/// 构建里没有某个 feature（iOS 的「AI 下视频」）时，能力位与开会话要与「有但被关掉」同形：
/// 客户端只认短码，老客户端只认顶层 reason。
void main() {
  test('没有的 feature 回自己的短码，不影响组合里的其它 feature', () async {
    final HostAssistantProvider host =
        CompositeHostAssistantProvider(<String, HostAssistantProvider>{
          kHostAssistantFeatureVideoAcquire:
              const UnavailableHostAssistantProvider(
                kHostAssistantReasonDisabled,
              ),
        });

    final Map<String, Object?> capability = await host.capability();
    expect(capability['supported'], isFalse);
    expect(capability['features'], isEmpty);
    expect(capability['reason'], kHostAssistantReasonDisabled);
    await expectLater(
      host.open(kHostAssistantFeatureVideoAcquire, locale: 'en'),
      throwsA(
        isA<HostAssistantUnavailable>().having(
          (HostAssistantUnavailable e) => e.reason,
          'reason',
          kHostAssistantReasonDisabled,
        ),
      ),
    );
  });
}
