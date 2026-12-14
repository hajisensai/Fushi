#ifndef RUNNER_ATTACHED_INSPECT_OUTCOME_H_
#define RUNNER_ATTACHED_INSPECT_OUTCOME_H_

#include "attached_shield_status_policy.h"

namespace fushi::attached_inspect_outcome {

// What InspectTarget reports once the target's identity is confirmed and the
// surface window exists. Two independent facts feed it:
//  - handshake: whether the input shield acknowledged this epoch's challenge;
//  - geometry: whether the target currently has a measurable client area
//    (it has none while minimized or in the middle of a display-mode switch).
//
// A new surface epoch always starts with the handshake reset, so the first
// inspection of a binding can never be kReady. If the handshake were allowed
// to decide the reply on its own, "client area missing" would be unobservable
// on exactly the path where it matters (BUG-6057). Hence:
//  - reference_client_available follows geometry alone. The host waits for
//    the client on that fact, never on the status string.
//  - Missing geometry also names the status, the same precedence SyncToTarget
//    uses (it measures the client before it looks at the handshake). The
//    outstanding handshake is not lost: the sync that follows the window's
//    return runs EnsureShieldHandshake again and reports it then.
struct Outcome {
  const char *state;
  const char *status;
  const char *reason;
  // The reply's referenceClient is a real measurement (non-empty).
  bool reference_client_available;
  // Lookup may proceed straight from this inspection.
  bool target_ready;
};

inline constexpr Outcome Classify(
    fushi::attached_shield_status_policy::HandshakeState handshake,
    bool geometry_available) {
  using fushi::attached_shield_status_policy::HandshakeState;
  if (!geometry_available) {
    return Outcome{"suspended", "targetMappingUnavailable",
                   "target_client_unavailable", false, false};
  }
  switch (handshake) {
  case HandshakeState::kReady:
    return Outcome{"targetReady", "ready", "", true, true};
  case HandshakeState::kUnavailable:
    return Outcome{"suspended", "shieldHandshakePending",
                   "input_shield_handshake_unavailable", true, false};
  case HandshakeState::kPending:
    break;
  }
  return Outcome{"suspended", "shieldHandshakePending",
                 "input_shield_rehandshake_pending", true, false};
}

} // namespace fushi::attached_inspect_outcome

#endif // RUNNER_ATTACHED_INSPECT_OUTCOME_H_
