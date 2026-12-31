#pragma once

#include <cstddef>
#include <cstdint>

namespace fushi_voice_hook {

// Generic, engine-independent left-button filtering primitives used by the
// v19 lookup input shield.  They deliberately know nothing about HWNDs, hooks
// or shared memory: every intercepted input surface owns one latch and the
// injected coordinator decides when all latches have drained before advancing
// lookup_shield_applied_seq.
//
// Once a surface has hidden any part of a physical click it owns that click
// until the matching release and one later neutral observation.  This is the
// important invariant: ending a popup/request may never expose the tail of a
// down that the game did not see.
struct LeftButtonShieldLatch {
  bool owned = false;
  bool release_seen = false;
  // BUG-2140：ownership 是**推测**上的（PreArm，没有任何真实按下作证），还是被一次
  // 真实采样坐实的。推测上的 latch 不该把 applied_seq 永久扣住——见
  // AbandonSpeculativeLeftButtonLatch。
  bool speculative = false;
  // BUG-7004：本输入面已经处理过的最近一笔 Popup 事务 id。用于吸收「down→up 在
  // 游戏两帧采样之间走完」后残留在 GetAsyncKeyState 低位 0x0001 或缓冲队列里的
  // 快击余波；同一笔 id 只消费一次，且随 latch 退役保留，绝不重放。
  uint64_t seen_transaction_id = 0;
};

inline bool HasUnconsumedCompletedPopupTransaction(
    bool request_active, uint64_t completed_popup_transaction_id,
    const LeftButtonShieldLatch &latch) {
  return !request_active && completed_popup_transaction_id != 0 &&
         completed_popup_transaction_id != latch.seen_transaction_id;
}

struct InputShieldFilterResult {
  bool supported = false;
  bool changed = false;
  bool pending = false;
};

inline bool IsLeftButtonShieldPending(const LeftButtonShieldLatch &latch) {
  return latch.owned;
}

// A host click can complete physically before the injected game thread sees
// the v19 down request. The coordinator must therefore own every required and
// ready input surface before acknowledging that request; waiting for an API's
// first down sample would expose an already-queued fast click after host
// publishes release.
inline void PreArmLeftButtonShieldLatch(LeftButtonShieldLatch *latch) {
  if (latch == nullptr)
    return;
  latch->owned = true;
  latch->release_seen = false;
  latch->speculative = true;
}

// BUG-2140：宿主已经发布中性请求（active_buttons==0）之后，一个**从未被真实采样坐实**
// 的推测 latch 就不该再扣住 applied_seq。它等的那条「释放 + 中性尾」可能永远不会到：
// 该输入面在这一局里根本不再被游戏采样（例如引擎自带的 GetAsyncKeyState 轮询被适配器
// 接管、或这一局改走别的 API）。真机 WoH 上就是这样死锁的：applied_seq 恒比 request_seq
// 落后 1 ⇒ 宿主 IsNeutralForRehandshake 恒假 ⇒ attached 表面首次查词后再也武装不起来，
// 之后每次点击都穿透并推进剧情。
// 被真实按下坐实过的 latch（speculative=false）不受影响，「绝不暴露游戏没看见的 down
// 的尾巴」这条不变式一字未改。
inline void AbandonSpeculativeLeftButtonLatch(bool request_active,
                                              LeftButtonShieldLatch *latch) {
  if (latch == nullptr || request_active || !latch->owned ||
      !latch->speculative || latch->release_seen) {
    return;
  }
  latch->owned = false;
  latch->release_seen = false;
  latch->speculative = false;
}

inline uint32_t PreArmEligibleShieldMask(uint32_t required_mask,
                                         uint32_t ready_mask,
                                         uint32_t observed_mask) {
  // Installed does not mean consumed. Pre-arming never-observed alternatives
  // would leave their neutral tails unobservable and deadlock release.
  return required_mask & ready_mask & observed_mask;
}

inline bool IsCompleteGenericKeyStateCoverage(uint32_t coverage,
                                              uint32_t complete_coverage,
                                              bool observation_only) {
  // An observation detour may prove which API the engine calls, but a
  // pass-through return value suppresses nothing. It must never complete the
  // shield-ready surface even when every export is technically hooked.
  return !observation_only &&
         (coverage & complete_coverage) == complete_coverage;
}

enum class GenericShieldCoverageConclusion : uint8_t {
  kUnknown = 0,
  kPartial = 1,
  kKnownUncovered = 2,
  kFaulted = 3,
};

inline GenericShieldCoverageConclusion
ClassifyGenericShieldCoverage(uint32_t fault_mask, uint32_t uncovered_mask,
                              uint32_t ready_mask) {
  if (fault_mask != 0)
    return GenericShieldCoverageConclusion::kFaulted;
  if (uncovered_mask != 0)
    return GenericShieldCoverageConclusion::kKnownUncovered;
  if (ready_mask != 0)
    return GenericShieldCoverageConclusion::kPartial;
  return GenericShieldCoverageConclusion::kUnknown;
}

inline uint32_t TargetScopedGenericShieldFaultMask(uint32_t runtime_fault_mask,
                                                   uint32_t required_mask,
                                                   bool target_valid) {
  // Hook-install/runtime failures survive across requests. HWND validity does
  // not: a destroyed same-PID window faults only its own request so a newly
  // created target can perform a fresh handshake against the same hooks.
  return target_valid ? runtime_fault_mask
                      : (runtime_fault_mask | required_mask);
}

// Observe a sample which contains no left-button transition/state.  A neutral
// sample after the hidden release is the tail barrier.  request_active keeps
// ownership alive even when the physical release has already been observed;
// host publishes the zero-button request as a new transaction boundary first.
inline void ObserveLeftButtonNeutralTail(bool request_active,
                                         LeftButtonShieldLatch *latch) {
  if (latch == nullptr || request_active || !latch->owned ||
      !latch->release_seen) {
    return;
  }
  latch->owned = false;
  latch->release_seen = false;
  latch->speculative = false;
}

// GetKeyState/GetAsyncKeyState expose the current state in bit 15.  The latter
// additionally exposes a process-wide "pressed since last call" edge in bit 0;
// callers select whether that edge is meaningful with |has_press_edge|.
// Clearing only these two bits preserves unrelated ABI bits and, critically,
// leaves every non-left virtual key untouched at the detour call site.
inline InputShieldFilterResult
FilterSampledLeftButtonState(bool request_active, bool has_press_edge,
                             int16_t *state, LeftButtonShieldLatch *latch,
                             uint64_t active_transaction_id = 0,
                             uint64_t completed_popup_transaction_id = 0) {
  InputShieldFilterResult out;
  if (state == nullptr || latch == nullptr)
    return out;
  out.supported = true;

  const uint16_t raw = static_cast<uint16_t>(*state);
  const bool down = (raw & 0x8000u) != 0;
  const bool pressed = has_press_edge && (raw & 0x0001u) != 0;
  const bool signal = down || pressed;

  if (request_active && active_transaction_id != 0) {
    latch->seen_transaction_id = active_transaction_id;
  }

  if (request_active && signal) {
    latch->owned = true;
    // 被真实采样坐实：不再是推测（BUG-2140）。
    //
    // **花括号是必须的**。没有它时 `speculative = false` 每次调用都无条件执行，而
    // 两条释放路径的前置条件正好互补：
    //   · AbandonSpeculativeLeftButtonLatch 要 `speculative && !release_seen`；
    //   · ObserveLeftButtonNeutralTail    要 `release_seen`。
    // 于是只要存在「清了 speculative 却没置 release_seen」的调用，latch 就两条路都走
    // 不了、永久 owned ⇒ applied_seq 恒落后 request_seq 一拍 ⇒ 宿主 IsNeutralForRehandshake
    // 恒假 ⇒ attached 表面首次查词后再也武装不起来，正是 BUG-2140 那条死锁本身。
    //
    // 本函数（raw input）与 FilterDirectInputBufferedLeftButton 恰恰就是那种调用：
    // 与左键无关的数据包（纯鼠标移动——游戏里最常见的事件）走 `signal == false` /
    // `left == false` 分支，不置 release_seen。另外三条采样路径每次都会置，所以单独看
    // 无害；但五处是同一个形状，一起收口。
    latch->speculative = false;
  }
  const bool suppress = request_active || latch->owned;
  if (suppress) {
    const uint16_t filtered = static_cast<uint16_t>(
        raw & static_cast<uint16_t>(has_press_edge ? ~0x8001u : ~0x8000u));
    *state = static_cast<int16_t>(filtered);
    out.changed = filtered != raw;

    // A high-bit clear after ownership is the sampled API's release.  Do not
    // retire on this same observation: a later neutral sample is the tail.
    if (latch->owned && !down) {
      if (latch->release_seen) {
        ObserveLeftButtonNeutralTail(request_active, latch);
      } else {
        latch->release_seen = true;
      }
    }
  } else if (has_press_edge &&
             HasUnconsumedCompletedPopupTransaction(
                 request_active, completed_popup_transaction_id, *latch)) {
    // BUG-7004：快击（down→up 落在两次采样之间）结束后，GetAsyncKeyState 低位
    // 0x0001 仍会留到下一次调用。只吞「此刻未按住、仅有低位边沿」的余波并记下
    // 事务 id，不挂 owned（键已松、低位已被本次原始调用清掉）；若此刻高位 0x8000
    // 为真则说明用户已经在别处按下了新键，只退役旧 id 不吞新键。
    latch->seen_transaction_id = completed_popup_transaction_id;
    if (!down && pressed) {
      const uint16_t filtered = static_cast<uint16_t>(raw & ~0x0001u);
      *state = static_cast<int16_t>(filtered);
      out.changed = filtered != raw;
    }
  }
  out.pending = latch->owned;
  return out;
}

// GetKeyboardState returns exactly 256 bytes.  VK_LBUTTON is byte 1 and only
// its high state bit is relevant.  Unknown/truncated layouts fail open.
inline InputShieldFilterResult
FilterKeyboardStateLeftButton(bool request_active, uint8_t *keys,
                              size_t key_count, LeftButtonShieldLatch *latch) {
  InputShieldFilterResult out;
  constexpr size_t kVkLButton = 1;
  constexpr size_t kKeyboardStateBytes = 256;
  if (keys == nullptr || latch == nullptr || key_count != kKeyboardStateBytes) {
    return out;
  }
  out.supported = true;
  const uint8_t raw = keys[kVkLButton];
  const bool down = (raw & 0x80u) != 0;
  if (request_active && down) {
    latch->owned = true;
    // 被真实采样坐实：不再是推测（BUG-2140）。花括号必须有，理由见
    // FilterSampledLeftButtonState 处。
    latch->speculative = false;
  }
  const bool suppress = request_active || latch->owned;
  if (suppress) {
    keys[kVkLButton] = static_cast<uint8_t>(raw & ~0x80u);
    out.changed = keys[kVkLButton] != raw;
    if (latch->owned && !down) {
      if (latch->release_seen) {
        ObserveLeftButtonNeutralTail(request_active, latch);
      } else {
        latch->release_seen = true;
      }
    }
  }
  out.pending = latch->owned;
  return out;
}

enum class DirectInputMouseLayout : uint8_t {
  kUnknown = 0,
  kMouseState = 1,
  kMouseState2 = 2,
};

inline DirectInputMouseLayout
ClassifyDirectInputMouseLayout(size_t state_bytes) {
  // DIMOUSESTATE and DIMOUSESTATE2 both place rgbButtons at byte 12.  Only the
  // standard byte sizes are admitted; custom SetDataFormat layouts fail open
  // and are reported partial/known-uncovered by the coordinator.
  if (state_bytes == 16u)
    return DirectInputMouseLayout::kMouseState;
  if (state_bytes == 20u)
    return DirectInputMouseLayout::kMouseState2;
  return DirectInputMouseLayout::kUnknown;
}

inline InputShieldFilterResult
FilterDirectInputImmediateLeftButton(bool request_active, uint8_t *state,
                                     size_t state_bytes,
                                     LeftButtonShieldLatch *latch) {
  InputShieldFilterResult out;
  if (state == nullptr || latch == nullptr ||
      ClassifyDirectInputMouseLayout(state_bytes) ==
          DirectInputMouseLayout::kUnknown) {
    return out;
  }
  out.supported = true;
  constexpr size_t kButton0Offset = 12;
  const uint8_t raw = state[kButton0Offset];
  const bool down = (raw & 0x80u) != 0;
  if (request_active && down) {
    latch->owned = true;
    // 被真实采样坐实：不再是推测（BUG-2140）。花括号必须有，理由见
    // FilterSampledLeftButtonState 处。
    latch->speculative = false;
  }
  const bool suppress = request_active || latch->owned;
  if (suppress) {
    // DirectInput button bytes are data, not a bit field shared with another
    // button.  Clear the complete left-button byte; axes and buttons 1..7 stay
    // byte-for-byte unchanged.
    state[kButton0Offset] = 0;
    out.changed = raw != 0;
    if (latch->owned && !down) {
      if (latch->release_seen) {
        ObserveLeftButtonNeutralTail(request_active, latch);
      } else {
        latch->release_seen = true;
      }
    }
  }
  out.pending = latch->owned;
  return out;
}

// Raw Input button flag values are fixed by RAWMOUSE.  Keep local constants so
// this header remains platform-independent and its reducer tests run without a
// Win32 message pump.
inline constexpr uint16_t kRawMouseLeftButtonDown = 0x0001u;
inline constexpr uint16_t kRawMouseLeftButtonUp = 0x0002u;

inline InputShieldFilterResult
FilterRawInputLeftButtonFlags(bool request_active, uint16_t *button_flags,
                              LeftButtonShieldLatch *latch,
                              uint64_t active_transaction_id = 0,
                              uint64_t completed_popup_transaction_id = 0) {
  InputShieldFilterResult out;
  if (button_flags == nullptr || latch == nullptr)
    return out;
  out.supported = true;
  const uint16_t raw = *button_flags;
  const bool down = (raw & kRawMouseLeftButtonDown) != 0;
  const bool up = (raw & kRawMouseLeftButtonUp) != 0;
  const bool signal = down || up;
  if (request_active && signal) {
    latch->owned = true;
    // 被真实采样坐实：不再是推测（BUG-2140）。
    //
    // **花括号是必须的**。没有它时 `speculative = false` 每次调用都无条件执行，而
    // 两条释放路径的前置条件正好互补：
    //   · AbandonSpeculativeLeftButtonLatch 要 `speculative && !release_seen`；
    //   · ObserveLeftButtonNeutralTail    要 `release_seen`。
    // 于是只要存在「清了 speculative 却没置 release_seen」的调用，latch 就两条路都走
    // 不了、永久 owned ⇒ applied_seq 恒落后 request_seq 一拍 ⇒ 宿主 IsNeutralForRehandshake
    // 恒假 ⇒ attached 表面首次查词后再也武装不起来，正是 BUG-2140 那条死锁本身。
    //
    // 本函数（raw input）与 FilterDirectInputBufferedLeftButton 恰恰就是那种调用：
    // 与左键无关的数据包（纯鼠标移动——游戏里最常见的事件）走 `signal == false` /
    // `left == false` 分支，不置 release_seen。另外三条采样路径每次都会置，所以单独看
    // 无害；但五处是同一个形状，一起收口。
    latch->speculative = false;
    if (active_transaction_id != 0) {
      latch->seen_transaction_id = active_transaction_id;
    }
  } else if (down && !latch->owned &&
             HasUnconsumedCompletedPopupTransaction(
                 request_active, completed_popup_transaction_id, *latch)) {
    // BUG-7004：排在 RawInput 队列里的覆盖窗口快击在 WM_LBUTTONUP 之后才被游戏读到。
    // 接管这笔 down 并把事务 id 标为已消费，配对的 up 由 latch->owned 一并吞掉。
    latch->seen_transaction_id = completed_popup_transaction_id;
    latch->owned = true;
    latch->speculative = false;
  }
  const bool suppress = request_active || latch->owned;
  if (suppress && signal) {
    *button_flags = static_cast<uint16_t>(
        raw & ~(kRawMouseLeftButtonDown | kRawMouseLeftButtonUp));
    out.changed = *button_flags != raw;
    if (latch->owned && up)
      latch->release_seen = true;
  } else if (!signal) {
    ObserveLeftButtonNeutralTail(request_active, latch);
  }
  out.pending = latch->owned;
  return out;
}

// DIDEVICEOBJECTDATA-compatible reducer.  The real structure has additional
// timestamp/sequence/application fields; stable compaction copies the whole
// event so those fields and all non-left events remain unchanged.
template <typename Event>
inline InputShieldFilterResult FilterDirectInputBufferedLeftButton(
    bool request_active, Event *events, size_t *event_count,
    uint32_t button0_offset, LeftButtonShieldLatch *latch,
    uint64_t active_transaction_id = 0,
    uint64_t completed_popup_transaction_id = 0) {
  InputShieldFilterResult out;
  if (events == nullptr || event_count == nullptr || latch == nullptr) {
    return out;
  }
  out.supported = true;
  const size_t count = *event_count;
  size_t write = 0;
  for (size_t read = 0; read < count; ++read) {
    const bool left = events[read].dwOfs == button0_offset;
    const bool down = left && (events[read].dwData & 0x80u) != 0;
    const bool up = left && !down;
    if (request_active && left) {
      latch->owned = true;
      // 被真实采样坐实：不再是推测（BUG-2140）。花括号必须有，理由见
      // FilterSampledLeftButtonState 处。
      latch->speculative = false;
      if (active_transaction_id != 0) {
        latch->seen_transaction_id = active_transaction_id;
      }
    } else if (down && !latch->owned &&
               HasUnconsumedCompletedPopupTransaction(
                   request_active, completed_popup_transaction_id, *latch)) {
      latch->seen_transaction_id = completed_popup_transaction_id;
      latch->owned = true;
      latch->speculative = false;
    }
    const bool suppress = left && (request_active || latch->owned);
    if (suppress) {
      out.changed = true;
      if (up && latch->owned)
        latch->release_seen = true;
      continue;
    }
    if (write != read)
      events[write] = events[read];
    ++write;
    // A later non-left event proves the buffered tail after the removed up has
    // been drained.  It is safe to retire within the same returned batch.
    if (!left)
      ObserveLeftButtonNeutralTail(request_active, latch);
  }
  *event_count = write;
  if (count == 0)
    ObserveLeftButtonNeutralTail(request_active, latch);
  out.pending = latch->owned;
  return out;
}

} // namespace fushi_voice_hook
