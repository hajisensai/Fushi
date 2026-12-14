// release 也要真断言：NDEBUG 会把 assert 编成空语句（写法同
// attached_shield_status_policy_test.cpp）。
#undef NDEBUG

#include "../attached_inspect_outcome.h"

#include <cassert>
#include <string>

namespace outcome = fushi::attached_inspect_outcome;
using fushi::attached_shield_status_policy::HandshakeState;

namespace {

constexpr HandshakeState kAllHandshakes[] = {
    HandshakeState::kReady,
    HandshakeState::kPending,
    HandshakeState::kUnavailable,
};

// BUG-6057：每次绑定都换新 surface epoch、握手清零，所以首次 inspect 的握手
// 只可能是 kPending / kUnavailable。客户区为空这件事必须在这两格里照样报
// 出来，否则宿主只看得到「握手未就绪」，窗口恢复后无从知道该等客户区。
void TestEmptyClientIsReportedWhateverTheHandshake() {
  for (const HandshakeState handshake : kAllHandshakes) {
    const outcome::Outcome result = outcome::Classify(handshake, false);
    assert(!result.reference_client_available);
    assert(!result.target_ready);
    assert(std::string(result.state) == "suspended");
    assert(std::string(result.status) == "targetMappingUnavailable");
    assert(std::string(result.reason) == "target_client_unavailable");
  }
}

// 几何可用时由握手决定；referenceClient 始终带出。
void TestHandshakeDecidesOnceGeometryIsAvailable() {
  const outcome::Outcome ready =
      outcome::Classify(HandshakeState::kReady, true);
  assert(ready.reference_client_available);
  assert(ready.target_ready);
  assert(std::string(ready.state) == "targetReady");
  assert(std::string(ready.status) == "ready");
  assert(std::string(ready.reason).empty());

  const outcome::Outcome pending =
      outcome::Classify(HandshakeState::kPending, true);
  assert(pending.reference_client_available);
  assert(!pending.target_ready);
  assert(std::string(pending.state) == "suspended");
  assert(std::string(pending.status) == "shieldHandshakePending");
  assert(std::string(pending.reason) == "input_shield_rehandshake_pending");

  const outcome::Outcome unavailable =
      outcome::Classify(HandshakeState::kUnavailable, true);
  assert(unavailable.reference_client_available);
  assert(!unavailable.target_ready);
  assert(std::string(unavailable.state) == "suspended");
  assert(std::string(unavailable.status) == "shieldHandshakePending");
  assert(std::string(unavailable.reason) ==
         "input_shield_handshake_unavailable");
}

// 「是否带 client」只跟几何走，与握手无关（两个维度正交）。
void TestReferenceClientFollowsGeometryOnly() {
  for (const HandshakeState handshake : kAllHandshakes) {
    assert(outcome::Classify(handshake, true).reference_client_available);
    assert(!outcome::Classify(handshake, false).reference_client_available);
  }
}

} // namespace

int main() {
  TestEmptyClientIsReportedWhateverTheHandshake();
  TestHandshakeDecidesOnceGeometryIsAvailable();
  TestReferenceClientFollowsGeometryOnly();
  return 0;
}
