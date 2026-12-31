#include "voice_hook_reader.h"

#include "layer_origin_solver.h"

#include "game_client_extent.h"

#include <windows.h>

// v19 准入兜底：注入侧算不出游戏 exe 摘要时由 host 自己算（见 [ExeDigestCache]）。
#include <bcrypt.h>

#include <algorithm>
#include <atomic>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

// v15 游戏内查词通道要往 Dart 投 hit / input，并接 Dart 的 present / dismiss / capture suppress。
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

// 🔴 IPC 契约**只有一份真相源**：`native/galgame_hook/include/voice_hook_ipc.h`。
// 这里曾经放一份 host 端手抄副本（`runner/voice_hook_ipc.h`），注释还写着「真相源在独立仓库
// hibiki-hook，须同步」——那个仓库早已合进本仓，人工同步这一步就成了纯粹的漂移源：本体
// fushi.exe 编副本、内置 helper 编真相源，两边一旦不同步，读侧就会拿旧契约去判新 helper。
// 实际已经漂开过：副本里的 `HasReadyGameResourceAudio` 漏了 Tyrano/BGI/Artemis/CatSystem2/
// Malie 五个引擎的 ready 位，这些引擎资源 hook 装好了本体也判 `raw_voice_ready=false`，
// 直接退回整机混音。副本已删除，改为直接 include 真相源——两侧编同一组常量与同一份结构布局，
// 版本漂移在结构上不再可能（守卫见 test/mining/gal_ipc_contract_single_source_test.dart）。
#include "../../../native/galgame_hook/include/voice_clip_energy.h"
#include "../../../native/galgame_hook/include/voice_hook_ipc.h"
#include "../../../native/galgame_hook/include/voice_hook_utterance_window.h"
#include "lookup_hit_validation.h"
#include "lookup_geometry_snapshot.h"
#include "fushi_channel_names.h"

// galgame 一键制卡 C 阶段 —— 引擎-hook 共享内存读侧实现。见 voice_hook_reader.h。
// 纯 Win32 文件映射，无 COM、无异常（runner 以 _HAS_EXCEPTIONS=0 编译，全程句柄/契约校验）。
namespace fushi {

namespace {

using fushi_voice_hook::kSharedMagic;
using fushi_voice_hook::kSharedVersion;
using fushi_voice_hook::SharedHeader;
using fushi_voice_hook::SharedMemoryName;

struct ReaderState {
  std::mutex mutex;
  HANDLE mapping = nullptr;
  SharedHeader* header = nullptr;
  // 反馈 -AynHxzwNe（左键偶发穿透）— 映射寿命锁。WH_MOUSE_LL 回调发布覆盖窗口护盾
  // 只需要「header 此刻有效」，不需要 [mutex]：护盾请求的写者互斥靠共享内存里 seq 的
  // write-in-progress CAS。此前回调 try_lock [mutex]，而平台线程持 [mutex] 做 PCM
  // 拷贝（GrabRecent / GrabClipNear / GrabUtterance）、写查词帧位图、PollText 等
  // 毫秒级工作——撞上就发布失败、fail-open，这一下左键漏给采样型引擎，表现为「点查词
  // 窗口任何位置都偶发跳文本」。映射只在 Open / Close 时变，回调改拿共享锁（只在
  // 正在开 / 关段时才拿不到），header 的赋值与解除映射在这把锁的独占模式下进行。
  SRWLOCK mapping_lifetime = SRWLOCK_INIT;
  uint32_t pid = 0;
  // ── v14 查词通道游标（与上面同一把锁）───────────────────────────────────────
  // 三个游标都在 Open 时对齐到「现在」而不是 0：会话重开时把注入侧遗留的旧 hit
  // 当成新命中重放，用户会看到一张莫名其妙的卡片弹出来。
  //
  // ── 段级状态：换段必须**整体归零** ─────────────────────────────────────────
  // 这些字段的寿命恰好等于一个共享内存段。收成一个子结构、由 [CloseLocked] 整体
  // 重置，而**不是**在 CloseLocked 里逐字段枚举——枚举漏一个就是静默 bug，而且
  // 已经漏过：`layer_origin_solved_*` 没被清，于是退出一局再开一局后窗口尺寸没变，
  // 「这个尺寸解过了」的早退恒真 ⇒ 新段永远不再求解层原点、永远不再 publish ⇒
  // 注入侧 fail-closed 退回贴合层，「免手动校准」静默失效且毫无报错。
  // 新增段级字段只要写进这个结构，就自动被覆盖，不依赖有人记得去改 CloseLocked。
  struct SegmentScoped {
    uint64_t lookup_hit_count = 0;  // 上次见到的 header->lookup_hit_count
    uint64_t lookup_hit_seq = 0;  // 上次消费掉的 hit seq（计数变了但 seq 没前进=重复）
    uint64_t lookup_input_seq = 0;  // 上次消费到的输入环序号
    // Validated outside WH_MOUSE_LL. The callback compares this exact handle and
    // never calls IsWindow/GetWindowThreadProcessId while the system waits.
    HWND lookup_shield_prevalidated_target = nullptr;
    // BUG-2136：已经解出过原点的客户区尺寸（0 = 本段还没解过）。origin 是常量，
    // 但缩放随客户区变，所以按尺寸记一次。
    int32_t layer_origin_solved_client_w = 0;
    int32_t layer_origin_solved_client_h = 0;
    // ── v19 查词准入游标 ────────────────────────────────────────────────────
    // 上次向 Dart 报过的 lookup_admission_seq。[primed] 单独存在，是因为「新段刚开
    // 出来、hook 还没上报」时共享 seq 就是 0，与游标 0 相等——只比 seq 会让新会话一
    // 条准入事件都不发，Dart 侧就会继续挂着**上一局**的状态（上一局 SensorInstalled、
    // 这一局引擎根本不支持，设置页照样说"能用"）。primed=false 保证换段后必发一条
    // 如实的 Unknown。
    uint32_t lookup_admission_seq = 0;
    bool lookup_admission_primed = false;
  };
  SegmentScoped seg;
  // 帧**发布序**：每投一帧（present 或 dismiss）+1。与 hit seq 分开是硬要求——两者
  // 合一时收卡帧会复用刚 present 过的 seq，被注入侧的"这帧我处理过了"过滤当场丢掉，
  // 卡片永远挂在屏幕上。见 voice_hook_ipc.h 的 LookupFrame 注释。
  uint64_t lookup_publish_seq = 0;
  // 用户的开关**意图**，与共享内存段的身份无关。
  //
  // 🔴 段会被换掉：退出一局再开一局 = 注入器建一段全新的共享内存，`lookup_enabled`
  // 从 0 开始。而 Dart 侧缓存着「我已经推过 true 了」，`desired == _pushedEnabled`
  // 当场早退，于是新段永远停在 0——传感器一个 hook 都不装，用户点字毫无反应，且
  // 表面上开关还是开着的。段的身份只有这一层知道（Open 是唯一的映射点），所以重放
  // 的责任也只能在这里，不能指望上层记得。
  bool lookup_enabled_desired = false;
  uint32_t lookup_geometry_admission_mode_desired =
      fushi_voice_hook::kLookupGeometryAdmissionDisabled;
  bool lookup_geometry_attached_ready_desired = false;
  // Host risk/provider admission for semantic native input.  It shares the
  // v21 geometry-admission request generation and is replayed into every new
  // mapping before lookup runtime is enabled.  正边沿只有在发布到活映射之后
  // 才写这里（见 SetLookupGeometryAdmission）：not_open 不得武装替换映射。
  bool lookup_native_input_allowed_desired = false;
};

ReaderState& State() {
  static ReaderState state;
  return state;
}

bool ProtocolMatches(const SharedHeader* h) {
  return h != nullptr && h->magic == kSharedMagic &&
         h->version == kSharedVersion &&
         h->ipc_protocol_version == fushi_voice_hook::kStableIpcVersion &&
         h->luna_bridge_abi_version ==
             fushi_voice_hook::kLunaBridgeAbiVersion &&
         h->luna_vendored_version == fushi_voice_hook::kLunaVendoredVersion;
}

bool AttachedGeometryProviderOwns(const SharedHeader* h) {
  return fushi_voice_hook::LookupGeometryAttachedProviderOwns(h);
}

// 无符号整数 → 十六进制字面（magic / vendored 版本按 hex 读才认得出来）。
std::string ToHex(uint32_t value) {
  static const char* kDigits = "0123456789abcdef";
  std::string out = "0x";
  bool leading = true;
  for (int shift = 28; shift >= 0; shift -= 4) {
    const uint32_t nibble = (value >> shift) & 0xF;
    if (nibble == 0 && leading && shift != 0) continue;
    leading = false;
    out.push_back(kDigits[nibble]);
  }
  return out;
}

// 契约不匹配时列出**不一致的字段**及双方取值（一致的不列，免得淹没结论）。
std::string ProtocolMismatchDetail(const SharedHeader* h) {
  if (h == nullptr) return "header=null";
  std::string out;
  auto add = [&out](const char* name, const std::string& got,
                    const std::string& want) {
    if (!out.empty()) out.push_back(' ');
    out += name;
    out += "=";
    out += got;
    out += "/want ";
    out += want;
  };
  if (h->magic != kSharedMagic) {
    add("magic", ToHex(h->magic), ToHex(kSharedMagic));
  }
  if (h->version != kSharedVersion) {
    add("shm", std::to_string(h->version), std::to_string(kSharedVersion));
  }
  if (h->ipc_protocol_version != fushi_voice_hook::kStableIpcVersion) {
    add("ipc", std::to_string(h->ipc_protocol_version),
        std::to_string(fushi_voice_hook::kStableIpcVersion));
  }
  if (h->luna_bridge_abi_version !=
      fushi_voice_hook::kLunaBridgeAbiVersion) {
    add("luna_abi", std::to_string(h->luna_bridge_abi_version),
        std::to_string(fushi_voice_hook::kLunaBridgeAbiVersion));
  }
  if (h->luna_vendored_version != fushi_voice_hook::kLunaVendoredVersion) {
    add("vendored", ToHex(h->luna_vendored_version),
        ToHex(fushi_voice_hook::kLunaVendoredVersion));
  }
  return out;
}

std::string WideToUtf8(const wchar_t* text, int length) {
  if (text == nullptr || length <= 0) return std::string();
  const int need = WideCharToMultiByte(CP_UTF8, 0, text, length, nullptr, 0,
                                        nullptr, nullptr);
  if (need <= 0) return std::string();
  std::string utf8(static_cast<size_t>(need), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text, length, &utf8[0], need, nullptr,
                      nullptr);
  return utf8;
}

// 从 header 填状态（不读环形缓冲）。契约不匹配返回 ok=false。调用方持锁。
VoiceHookStatus StatusFromHeaderLocked(const SharedHeader* h) {
  VoiceHookStatus s;
  if (!ProtocolMatches(h)) {
    return s;  // 全零、ok=false
  }
  s.ipc_protocol_version = static_cast<int>(h->ipc_protocol_version);
  s.luna_bridge_abi_version = static_cast<int>(h->luna_bridge_abi_version);
  s.luna_vendored_version = static_cast<int>(h->luna_vendored_version);
  s.hooked = h->hooked != 0;
  s.calibrating = h->calibrating != 0;
  s.text_hooked = h->text_hooked != 0;
  s.sample_rate = static_cast<int>(h->sample_rate);
  s.channels = static_cast<int>(h->channels);
  s.bits_per_sample = static_cast<int>(h->bits_per_sample);
  s.is_float = h->is_float != 0;
  s.audio_hooks_ready =
      (h->hook_diagnostics &
       fushi_voice_hook::kDiagStartupAudioHooksReady) != 0;
  // 原始资源语音不要求共享环已有 PCM：KiriKiriZ/Siglus 直接导出逐句 Ogg；Unity
  // 由 injector 落逐句 WAV。统一契约确保资源优先，系统回环只作某句配对失败时的 fallback。
  s.raw_voice_ready = fushi_voice_hook::HasReadyGameResourceAudio(
      h->reserved_luna, h->hook_diagnostics,
      h->reserved_hook_diagnostics, h->xaudio_diagnostics);
  // 两个诊断字原样带出。第二个字不参与 raw_voice_ready 的判定（它装的是身份/锚点
  // 分型位，不是"资源音频已就绪"），但必须能被读到：否则 hook 侧 SetXAudioDiagnostic2
  // 置的每一位在 Fushi 这一侧都不存在。
  s.xaudio_diagnostics = h->xaudio_diagnostics;
  s.xaudio_diagnostics2 = h->xaudio_diagnostics2;
  s.text_lane_recycles = static_cast<int64_t>(h->text_lane_recycle_count);
  s.text_lane_overflows = static_cast<int64_t>(h->text_lane_overflow_count);
  s.native_loopback_requested =
      fushi_voice_hook::AtomicLoadShared32(&h->native_loopback_requested);
  s.native_loopback_request_seq =
      fushi_voice_hook::AtomicLoadShared32(&h->native_loopback_request_seq);
  s.native_loopback_state =
      fushi_voice_hook::AtomicLoadShared32(&h->native_loopback_state);
  s.native_loopback_applied_seq =
      fushi_voice_hook::AtomicLoadShared32(&h->native_loopback_applied_seq);
  // 格式就绪（hook 已填有效格式）才算 ok；hooked 但格式全 0（还没收到语音）时 ok=false。
  s.ok = s.hooked && s.sample_rate > 0 && s.channels > 0 && s.bits_per_sample > 0;
  return s;
}

// ── v14 查词通道：共享内存侧的判据与游标 ─────────────────────────────────────
//
// 三个方法（enable / present / dismiss）都要先过同一道闸，且**必须分得出**是哪一种
// 不可用：kNotOpen 要开会话，kNoRegion 要更新 helper（旧 injector 没有查词区），
// kNotEnabled 是 host 自己关着。把它们糊成一个 bool，下游就只能一律说"查词不可用"。
// 调用方持锁。
VoiceHookLookupError LookupGateLocked(const SharedHeader* h,
                                      bool require_enabled) {
  if (!ProtocolMatches(h)) {
    return VoiceHookLookupError::kNotOpen;
  }
  if (!fushi_voice_hook::HasLookupRegion(h)) {
    return VoiceHookLookupError::kNoRegion;
  }
  if (require_enabled && h->lookup_enabled == 0) {
    return VoiceHookLookupError::kNotEnabled;
  }
  return VoiceHookLookupError::kNone;
}

// Callback-safe counterpart of PublishLookupShieldRequest. The regular helper
// intentionally retries its writer claim for up to one second; WH_MOUSE_LL may
// never do that because Windows synchronously stalls global input until the
// callback returns. This path accepts one CAS attempt and otherwise fails open.
// |expected_seq| != 0 makes the write conditional: it only lands on that exact
// stable generation, so "retire what I just read" can never overwrite a request
// another owner published in between.
uint32_t TryPublishLookupShieldRequestOnce(
    SharedHeader* header, uint32_t owner_kind, uint64_t target_hwnd,
    uint64_t transaction_id, uint32_t active_buttons, bool allow_risk,
    uint32_t expected_seq = 0) {
  if (header == nullptr) return 0;
  const uint32_t normalized_buttons =
      active_buttons & fushi_voice_hook::kLookupShieldButtonMask;
  const uint32_t normalized_risk = allow_risk ? 1u : 0u;
  const fushi_voice_hook::LookupShieldRequestSnapshot stable =
      fushi_voice_hook::ReadLookupShieldRequest(header);
  if (stable.valid && stable.owner_kind == owner_kind &&
      stable.target_hwnd == target_hwnd &&
      stable.transaction_id == transaction_id &&
      stable.active_buttons == normalized_buttons &&
      stable.allow_risk == allow_risk) {
    return stable.seq;
  }

  auto* seq = reinterpret_cast<volatile LONG*>(
      &header->lookup_shield_request_seq);
  const uint32_t current =
      fushi_voice_hook::AtomicLoadShared32(&header->lookup_shield_request_seq);
  if ((current & fushi_voice_hook::kLookupShieldRequestWriteInProgress) != 0) {
    return 0;
  }
  if (expected_seq != 0 && current != expected_seq) return 0;
  const uint32_t token =
      current | fushi_voice_hook::kLookupShieldRequestWriteInProgress;
  const LONG observed = InterlockedCompareExchange(
      seq, static_cast<LONG>(token), static_cast<LONG>(current));
  if (static_cast<uint32_t>(observed) != current) return 0;

  // The optimistic check in TryPublishLookupShieldTransaction avoids taking
  // the writer token for a stale surface in the common case, but it cannot be
  // the authority: the registry may complete an attached -> native switch
  // between that check and this CAS.  Re-check only after owning the shared
  // fence.  If native won first, restore the exact stable sequence and fail
  // open; if this down won first, the registry cannot switch until its release
  // tail is applied.  This is bounded atomic work and keeps WH_MOUSE_LL free of
  // waits, mutex acquisition, and window calls.
  if (owner_kind == fushi_voice_hook::kLookupShieldOwnerAttachedGlyph &&
      (normalized_buttons & fushi_voice_hook::kLookupShieldButtonLeft) != 0 &&
      !AttachedGeometryProviderOwns(header)) {
    fushi_voice_hook::AtomicStoreShared32(
        &header->lookup_shield_request_seq, current);
    return 0;
  }

  fushi_voice_hook::AtomicStoreShared32(&header->lookup_shield_owner_kind,
                                        owner_kind);
  fushi_voice_hook::AtomicStorePreview64(&header->lookup_shield_target_hwnd,
                                         target_hwnd);
  fushi_voice_hook::AtomicStorePreview64(&header->lookup_shield_transaction_id,
                                         transaction_id);
  fushi_voice_hook::AtomicStoreShared32(&header->lookup_shield_active_buttons,
                                        normalized_buttons);
  fushi_voice_hook::AtomicStoreShared32(&header->lookup_shield_allow_risk,
                                        normalized_risk);
  uint32_t published =
      (current & fushi_voice_hook::kLookupShieldRequestSequenceMask) + 1u;
  published &= fushi_voice_hook::kLookupShieldRequestSequenceMask;
  if (published == 0) published = 1;
  fushi_voice_hook::AtomicStoreShared32(&header->lookup_shield_request_seq,
                                        published);
  return published;
}

// 把三个游标对齐到当前计数（"从现在开始"）。调用方持锁。
void ResetLookupCursorsLocked(ReaderState& st, const SharedHeader* h) {
  st.seg.lookup_hit_count = 0;
  st.seg.lookup_hit_seq = 0;
  st.seg.lookup_input_seq = 0;
  st.lookup_publish_seq = 0;
  // 准入游标**在查词区那道早退之前**复位：准入活在 SharedHeader 里，没有查词区的
  // 会话照样要报（"本引擎没做查词传感器"正是必须报得出来的那一类）。
  st.seg.lookup_admission_seq = 0;
  st.seg.lookup_admission_primed = false;
  if (!fushi_voice_hook::HasLookupRegion(h)) {
    return;
  }
  st.seg.lookup_hit_count =
      fushi_voice_hook::AtomicLoadPreview64(&h->lookup_hit_count);
  const fushi_voice_hook::LookupHitSlot* slot =
      fushi_voice_hook::LookupHitOf(h);
  if (slot != nullptr) {
    st.seg.lookup_hit_seq = fushi_voice_hook::AtomicLoadPreview64(&slot->seq);
  }
  st.seg.lookup_input_seq =
      fushi_voice_hook::AtomicLoadPreview64(&h->lookup_input_count);
  // Fushi 可在游戏进程不退出时重启/重连。hook 端的 presented cursor 仍保留在 DLL，
  // 所以新 host 必须从现有双槽最大发布序继续，而不是从 1 重新开始并被全判为陈旧帧。
  for (uint32_t i = 0; i < h->lookup_frame_count; ++i) {
    const fushi_voice_hook::LookupFrame* frame =
        fushi_voice_hook::LookupFrameAt(h, i);
    if (frame == nullptr) continue;
    const uint64_t seq =
        fushi_voice_hook::AtomicLoadPreview64(&frame->seq);
    if (seq > st.lookup_publish_seq) st.lookup_publish_seq = seq;
  }
}

// BUG-6972 — 解除映射前退役覆盖窗口（Popup）留在请求槽里的事务。Fushi 可以在游戏还
// 开着时关掉会话：之后宿主再也够不着这块共享内存，槽里若停在「按下」，游戏的左键会被
// 一直藏掉；停在「已结束」，下一次真正点游戏的那一下会被当成快击余波吞掉。
// 调用方持 mapping_lifetime 独占端，因此没有覆盖窗口回调正在写。
void RetireOverlayClickShieldBeforeUnmap(SharedHeader* header) {
  if (LookupGateLocked(header, false) != VoiceHookLookupError::kNone) return;
  const fushi_voice_hook::LookupShieldRequestSnapshot stable =
      fushi_voice_hook::ReadLookupShieldRequest(header);
  if (!stable.valid ||
      stable.owner_kind != fushi_voice_hook::kLookupShieldOwnerPopup ||
      (stable.transaction_id == 0 && stable.active_buttons == 0)) {
    return;
  }
  TryPublishLookupShieldRequestOnce(
      header, fushi_voice_hook::kLookupShieldOwnerPopup, stable.target_hwnd,
      /*transaction_id=*/0, /*active_buttons=*/0u, false, stable.seq);
}

// 解除映射、清句柄。调用方持锁。
void CloseLocked(ReaderState& st) {
  if (st.header != nullptr) {
    AcquireSRWLockExclusive(&st.mapping_lifetime);
    RetireOverlayClickShieldBeforeUnmap(st.header);
    UnmapViewOfFile(st.header);
    st.header = nullptr;
    ReleaseSRWLockExclusive(&st.mapping_lifetime);
  }
  if (st.mapping != nullptr) {
    CloseHandle(st.mapping);
    st.mapping = nullptr;
  }
  st.pid = 0;
  // 段级状态整体重置——见 [ReaderState::SegmentScoped] 的注释：逐字段枚举漏过一次，
  // 代价是「免手动校准」在第二局静默失效。
  st.seg = ReaderState::SegmentScoped{};
}

// 把一条 clip 的 PCM 从环形读出**追加**到 [out]（多段拼接用）；clip 已被环形覆盖返回 false。
// 调用方持锁。移植自 ring_probe.cpp 的 ReadClipPcm。
bool ReadClipPcmLocked(const SharedHeader* h, const uint8_t* ring,
                       const fushi_voice_hook::VoiceClip* c,
                       std::vector<uint8_t>& out) {
  const uint32_t cap = h->ring_capacity;
  const uint32_t len = c->byte_len;
  if (len == 0 || len > cap) {
    return false;
  }
  if (h->total_written > c->total_at_write &&
      h->total_written - c->total_at_write > cap - len) {
    return false;  // 已被环形覆盖
  }
  const uint32_t off = c->ring_offset % cap;
  const size_t base = out.size();
  out.resize(base + len);
  const uint32_t first = (len <= cap - off) ? len : (cap - off);
  memcpy(out.data() + base, ring + off, first);
  if (len > first) {
    memcpy(out.data() + base + first, ring, len - first);
  }
  return true;
}

// 一条 clip 的平均绝对幅值（能量代理），**归一到 16-bit 标度、与位深/浮点无关**。
// 位深真的不认识才返回 -1；已被环形覆盖返回 0。调用方持锁。
//
// BUG-1769：旧实现只认 16-bit（`bits_per_sample != 16 || is_float` 一律 -1），而能量是
// `GrabUtterance` 选语音源的唯一判据，于是 float32 输出的游戏（XAudio2 的默认格式）
// `any_energy` 恒假、`filter_by_src` 退化成 false，拼接循环把窗口内**所有源**顺序拼进一句
// ——「同一句念两遍 + 断续杂音」。算法与跨环边界处理搬进 `voice_clip_energy.h`，由
// native CTest `fushi_voice_clip_energy_test` 固定「换编码后能量一致」这条不变量。
//
// 顺带去掉了旧实现里那次全量 memcpy：改成在环上就地单遍扫描（本函数每次 GrabUtterance
// 要跑上千次，全程持锁在平台线程上）。
double ClipEnergyLocked(const SharedHeader* h, const uint8_t* ring,
                        const fushi_voice_hook::VoiceClip* c) {
  const uint32_t cap = h->ring_capacity;
  const uint32_t len = c->byte_len;
  if (cap == 0 || len == 0 || len > cap) {
    return -1.0;
  }
  if (h->total_written > c->total_at_write &&
      h->total_written - c->total_at_write > cap - len) {
    return 0.0;  // 已被环形覆盖
  }
  return fushi_voice_hook::ClipEnergy16Scale(ring, cap, c->ring_offset % cap,
                                             len, c->bits_per_sample,
                                             c->is_float != 0);
}

// 两条 clip 的 PCM 格式是否一致。格式不同的段按字节拼在一起就是垃圾（采样率/声道/位深
// 全被首段的 fmt 冒充），必须整段跳过。
bool ClipFormatMatches(const fushi_voice_hook::VoiceClip* a,
                       const fushi_voice_hook::VoiceClip* b) {
  return a->sample_rate == b->sample_rate && a->channels == b->channels &&
         a->bits_per_sample == b->bits_per_sample && a->is_float == b->is_float;
}

// 收集环形里有效（seq 匹配、byte_len 合法）的语音 clip 指针（seq 升序）。调用方持锁。
std::vector<const fushi_voice_hook::VoiceClip*> CollectValidClipsLocked(
    const SharedHeader* h) {
  std::vector<const fushi_voice_hook::VoiceClip*> valid;
  const uint32_t cap = h->ring_capacity;
  const uint64_t clips = h->clip_write_count;
  if (cap == 0 || clips == 0) {
    return valid;
  }
  const uint32_t clip_slots = fushi_voice_hook::kClipCount;
  const uint8_t* clip_base =
      reinterpret_cast<const uint8_t*>(h) + h->clip_region_offset;
  const uint64_t scan_from = (clips > clip_slots) ? clips - clip_slots : 0;
  for (uint64_t seq = scan_from + 1; seq <= clips; seq++) {
    const uint32_t idx = static_cast<uint32_t>((seq - 1) % clip_slots);
    const auto* c = reinterpret_cast<const fushi_voice_hook::VoiceClip*>(
        clip_base + static_cast<size_t>(idx) *
                        sizeof(fushi_voice_hook::VoiceClip));
    if (c->seq == seq && c->byte_len != 0 && c->byte_len <= cap) {
      valid.push_back(c);
    }
  }
  return valid;
}

// ══ v15 查词通道：轮询泵 + MethodChannel ═══════════════════════════════════════
//
// ══ v19 准入兜底：游戏主 exe 的 SHA-256 ══════════════════════════════════════
//
// 为什么 host 还要自己算：Leaf/AQUAPLUS（白色相簿2）与 SGRE 两家 adapter 的 probe()
// **本身就是精确 exe SHA-256 门**。用户的 exe 不在白名单里时这些 adapter 直接 probe
// 失败、根本不参与汇总——而这类用户最终落到的 kLookupAdmissionEngineUnsupported
// 恰恰是「把自己的 exe 摘要报上来」唯一能推进事情的状态。
//
// 注入侧现在会填（hook/host_executable_digest.h 的共享槽：profile 解析本来就算过这个
// 摘要，存进一个不属于任何 adapter 的槽，由汇总处在这一档读出来），所以常态下走不到
// 这里 —— NeedsHostExeDigest 的第一句就是"注入侧已经填了就别算"。
//
// 但这条兜底不能删，它覆盖注入侧够不着的两种情形：hook 还没走到 profile 解析就发布了
// 快照，以及 hook 侧读自己 exe 失败。反过来也成立：**游戏提权而 Fushi 没提权**时
// OpenProcess 必然失败，host 这条算不出来，而 hook 跑在游戏进程里读自己的 exe 反而没
// 问题——两条路各能覆盖对方的盲区，优先级由 NeedsHostExeDigest 一处定死。
//
// 三条纪律：
//  1. **只在 EngineUnsupported / IdentityRejected 两个状态下算**。exe 动辄几十 MB，
//     一次几百毫秒，稳态下每轮都算等于白烧 IO。
//  2. **不在平台线程上算**。泵跑在平台线程（MethodChannel/WebView2 的线程亲和性要求），
//     在那里读几十 MB 文件就是几百毫秒的界面卡死。丢进 Win32 线程池。
//  3. **算不出来就报空串**，绝不用全 0 或占位串冒充摘要——游戏以管理员身份跑而 Fushi
//     没有时 OpenProcess 必然失败，此时 Dart 侧要说的是"无法获取"，不是一串假摘要。
struct ExeDigestCache {
  std::mutex mutex;
  uint32_t pid = 0;        // 摘要属于哪个进程；pid 一换整份作废
  bool computing = false;  // 线程池里有一笔在算
  bool done = false;       // 算完了（[sha256] 为空表示"算不出来"，也是终态）
  std::string sha256;
};

ExeDigestCache& DigestCache() {
  static ExeDigestCache cache;
  return cache;
}

std::string HexOfDigest(const uint8_t* bytes, size_t length) {
  static const char* kDigits = "0123456789abcdef";
  std::string out;
  out.reserve(length * 2);
  for (size_t i = 0; i < length; ++i) {
    out.push_back(kDigits[(bytes[i] >> 4) & 0x0f]);
    out.push_back(kDigits[bytes[i] & 0x0f]);
  }
  return out;
}

// 文件全文 SHA-256 → 小写十六进制。任何一步失败都返回空串（不猜、不部分摘要）。
std::string Sha256HexOfFile(const std::wstring& path) {
  // 游戏正在跑，它自己的映像是以 FILE_SHARE_READ 打开的；共享位给全，否则必被拒。
  HANDLE file = CreateFileW(
      path.c_str(), GENERIC_READ,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN,
      nullptr);
  if (file == INVALID_HANDLE_VALUE) return std::string();
  BCRYPT_ALG_HANDLE alg = nullptr;
  if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(
          &alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0))) {
    CloseHandle(file);
    return std::string();
  }
  DWORD object_bytes = 0;
  DWORD copied = 0;
  std::string result;
  if (BCRYPT_SUCCESS(BCryptGetProperty(
          alg, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&object_bytes),
          sizeof(object_bytes), &copied, 0))) {
    std::vector<uint8_t> object(object_bytes);
    BCRYPT_HASH_HANDLE hash = nullptr;
    if (BCRYPT_SUCCESS(BCryptCreateHash(alg, &hash, object.data(),
                                        object_bytes, nullptr, 0, 0))) {
      std::vector<uint8_t> chunk(64 * 1024);
      bool ok = true;
      for (;;) {
        DWORD read = 0;
        if (!ReadFile(file, chunk.data(), static_cast<DWORD>(chunk.size()),
                      &read, nullptr)) {
          ok = false;
          break;
        }
        if (read == 0) break;
        if (!BCRYPT_SUCCESS(BCryptHashData(hash, chunk.data(), read, 0))) {
          ok = false;
          break;
        }
      }
      uint8_t digest[32] = {};
      if (ok && BCRYPT_SUCCESS(BCryptFinishHash(hash, digest, sizeof(digest),
                                                0))) {
        result = HexOfDigest(digest, sizeof(digest));
      }
      BCryptDestroyHash(hash);
    }
  }
  BCryptCloseAlgorithmProvider(alg, 0);
  CloseHandle(file);
  return result;
}

// pid → 主 exe 全路径。PROCESS_QUERY_LIMITED_INFORMATION 是能拿到路径的最低权限；
// 目标完整性级别更高（游戏以管理员跑）时这里就会失败，如实返回空。
std::wstring ProcessImagePath(uint32_t pid) {
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE,
                               static_cast<DWORD>(pid));
  if (process == nullptr) return std::wstring();
  constexpr DWORD kPathChars = MAX_PATH * 2;
  wchar_t buffer[kPathChars] = {};
  DWORD length = kPathChars;
  const BOOL ok = QueryFullProcessImageNameW(process, 0, buffer, &length);
  CloseHandle(process);
  if (!ok || length == 0) return std::wstring();
  return std::wstring(buffer, length);
}

VOID CALLBACK ExeDigestWorker(PTP_CALLBACK_INSTANCE, PVOID context) {
  const uint32_t pid =
      static_cast<uint32_t>(reinterpret_cast<UINT_PTR>(context));
  const std::wstring path = ProcessImagePath(pid);
  const std::string digest =
      path.empty() ? std::string() : Sha256HexOfFile(path);
  ExeDigestCache& cache = DigestCache();
  std::lock_guard<std::mutex> lock(cache.mutex);
  // 会话在算的过程中换了：这份摘要属于上一局，丢掉。不丢就会把上一个游戏的身份
  // 报成这一局的，用户照着它报版本，谁都对不上。
  if (cache.pid != pid) return;
  cache.sha256 = digest;
  cache.done = true;
  cache.computing = false;
}

// 取本进程主 exe 的摘要。返回 true = 已有终态（[out] 可能是空串，表示算不出来）；
// false = 还没有，已在后台开算或正在算，调用方下一拍再问。
bool TakeExeDigest(uint32_t pid, std::string* out) {
  if (pid == 0 || out == nullptr) return false;
  ExeDigestCache& cache = DigestCache();
  bool submit = false;
  {
    std::lock_guard<std::mutex> lock(cache.mutex);
    if (cache.pid != pid) {
      cache.pid = pid;
      cache.computing = false;
      cache.done = false;
      cache.sha256.clear();
    }
    if (cache.done) {
      *out = cache.sha256;
      return true;
    }
    if (!cache.computing) {
      cache.computing = true;
      submit = true;
    }
  }
  if (submit &&
      !TrySubmitThreadpoolCallback(
          ExeDigestWorker,
          reinterpret_cast<PVOID>(static_cast<UINT_PTR>(pid)), nullptr)) {
    // 线程池拒了（极罕见）：把 computing 放回去，下一拍重试，绝不永久卡在"算不出"。
    std::lock_guard<std::mutex> lock(cache.mutex);
    if (cache.pid == pid) cache.computing = false;
  }
  return false;
}

// 这份准入快照要不要 host 补摘要：注入侧没填、而状态又正是"用户得报版本"的那两种。
bool NeedsHostExeDigest(const VoiceHookLookupAdmission& admission) {
  if (!admission.executable_sha256.empty()) return false;
  return admission.state == fushi_voice_hook::kLookupAdmissionEngineUnsupported ||
         admission.state == fushi_voice_hook::kLookupAdmissionIdentityRejected;
}

// 泵是「平台线程上的 WM_TIMER」而不是后台线程，理由是两侧的线程亲和性都硬：
//   * MethodChannel::InvokeMethod 只能在平台线程调；
//   * WebView2 的 SendMouseInput / CapturePreview 是 STA，也只能在平台线程调。
// 用后台线程就必须再造一层跨线程投递，而每 16ms 读几百字节共享内存本来就不阻塞
// 消息循环——多一层只会多一个可以出错的地方。
constexpr wchar_t kLookupPumpClassName[] = L"FushiGalLookupPump";
// 事件出口复用 galgame 浮窗那条既有通道：Dart 侧 GalHookTextOverlayChannel 就在这条
// 通道上分发 onGalLookupHit / onGalLookupInput。另开一条同名通道注册 handler 会顶掉
// flutter_window 的处理器，所以这里的通道对象**只用来 InvokeMethod**。
constexpr const char* kGalHookTextChannel = fushi_channels::kGalHookText;
constexpr UINT_PTR kLookupPumpTimerId = 1;
constexpr UINT kLookupPumpIntervalMs = 16;  // ~60Hz：查词要跟手，卡片重绘也吃这个节拍
// 查词没开时泵仍要跑，因为准入状态（v19）与开关正交：设置页在开关关着时也得知道
// 「本引擎没做」/「本 exe 不在白名单」。但那一路一局游戏只变几次，没有跟手需求，
// 用 60Hz 空转整局游戏纯属浪费。两档节拍由 [SyncLookupPump] 按当前闸门自动选。
constexpr UINT kLookupAdmissionPumpIntervalMs = 250;
// 这只是“游戏主线程不再前进”的失败上界，不参与正确性同步。真正的屏障是共享内存里的
// lookup_frame_applied_seq；绝不靠等若干毫秒猜卡片已经从合成画面消失。
constexpr ULONGLONG kLookupCaptureSuppressTimeoutMs = 3000;

// 帧尺寸的**维度**上界，与 IsLookupFrameSane 同值。字节上界不在这里管：卡片多高才
// 放得进 3MiB 取决于它多宽，只有拿到真实宽度之后才算得出来，故字节预算统一在
// WriteLookupFrame 里按行裁（见那里）。
constexpr uint32_t kLookupMaxDimension = 0x4000u;

using LookupChannel = flutter::MethodChannel<flutter::EncodableValue>;
using LookupResult = flutter::MethodResult<flutter::EncodableValue>;

// 泵状态：**只在平台线程上访问**（Attach/Detach/Set*/WndProc 全在平台线程），
// 故不需要锁。共享内存那部分的并发由 ReaderState::mutex 管，两者不重叠。
struct LookupPumpState {
  std::unique_ptr<LookupChannel> channel;
  VoiceHookReader::LookupDirectPresenter direct_presenter;
  VoiceHookReader::LookupCaptureRequest capture;
  VoiceHookReader::LookupInputSink input_sink;
  VoiceHookReader::LookupGeometryStatusSink geometry_status_sink;
  VoiceHookLookupGeometryStatus last_geometry_status;
  bool has_last_geometry_status = false;
  // CapturePreview completes asynchronously.  A dismiss or a newer present
  // must invalidate the older callback before it can publish another bitmap;
  // otherwise a card can reappear after the user closed it.  Platform-thread
  // only, like the rest of this struct.
  uint64_t capture_generation = 0;
  // galLookupSuspendForCapture 的 MethodResult 必须悬到游戏线程确认。只允许一笔在途；
  // Dart 的 capture lease 会合并并发制卡，native 再守一道，避免两个目标 seq 相互覆盖。
  std::shared_ptr<LookupResult> capture_suppress_reply;
  uint64_t capture_suppress_publish_seq = 0;
  ULONGLONG capture_suppress_deadline = 0;
  // 最近一次准入快照，以及它是否还等着 host 兜底算 exe 摘要（见 [TakeExeDigest]）。
  // 存住它而不是每次现读，是因为摘要要几百毫秒才算得出来，补上之后得把**同一份**
  // 快照连同摘要再发一次；重新读共享内存拿到的是"没变过"，什么都发不出去。
  VoiceHookLookupAdmission admission;
  bool admission_digest_pending = false;
  HWND hwnd = nullptr;
  // 点击唤醒（见 [EnsureLookupWake]）：本会话 pid 对应的命名事件与它的线程池等待。
  HANDLE wake_event = nullptr;
  HANDLE wake_wait = nullptr;
  uint32_t wake_pid = 0;
  bool timer_running = false;
  // 当前 WM_TIMER 的周期。记着它才能在两档节拍间切换时判断"要不要重设"——
  // 同 id 的 SetTimer 会替换既有定时器，但每拍都无脑重设等于永远推迟第一次触发。
  UINT timer_interval_ms = 0;
};

LookupPumpState& Pump() {
  static LookupPumpState pump;
  return pump;
}

// ── 点击唤醒 ──────────────────────────────────────────────────────────────────
// 定时器之外的第二个泵入口：hook 每发布一次点击（submit hit）就 SetEvent 这个命名
// 事件（voice_hook_ipc.h 的 LookupWakeEventName），线程池里的等待一醒就往泵窗口投
// 一条消息，平台线程立刻跑一次 [PumpLookupOnce]——点击不再平均多等半拍、最坏一整拍
// 16ms。定时器原样保留：输入环、准入、截图确认都还靠它，hook 打不开事件时它也是
// 唯一的入口，所以唤醒只会让读到点击更早，不会改变任何结果。
constexpr UINT kLookupWakeMessage = WM_APP + 0x31;
// 线程池回调只读这个句柄投消息（PostMessage 不阻塞、可跨线程），不碰泵状态。
std::atomic<HWND> g_lookup_wake_target{nullptr};

void CALLBACK OnLookupWake(PVOID /*context*/, BOOLEAN /*timed_out*/) {
  const HWND target = g_lookup_wake_target.load(std::memory_order_acquire);
  if (target != nullptr) PostMessageW(target, kLookupWakeMessage, 0, 0);
}

void StopLookupWake() {
  LookupPumpState& pump = Pump();
  g_lookup_wake_target.store(nullptr, std::memory_order_release);
  if (pump.wake_wait != nullptr) {
    // INVALID_HANDLE_VALUE：等在途回调跑完再返回。回调只 PostMessage，不会反过来
    // 等平台线程，这里阻塞不会死锁。
    UnregisterWaitEx(pump.wake_wait, INVALID_HANDLE_VALUE);
    pump.wake_wait = nullptr;
  }
  if (pump.wake_event != nullptr) {
    CloseHandle(pump.wake_event);
    pump.wake_event = nullptr;
  }
  pump.wake_pid = 0;
}

void EnsureLookupWake(uint32_t pid) {
  LookupPumpState& pump = Pump();
  if (pid == 0 || pump.hwnd == nullptr) {
    StopLookupWake();
    return;
  }
  if (pump.wake_pid == pid && pump.wake_wait != nullptr) return;
  StopLookupWake();
  // 自动复位：连点几下只合并成「至少再泵一次」，泵本来就是 latest-wins。
  pump.wake_event = CreateEventW(
      nullptr, FALSE, FALSE,
      fushi_voice_hook::LookupWakeEventName(static_cast<DWORD>(pid)).c_str());
  if (pump.wake_event == nullptr) return;
  g_lookup_wake_target.store(pump.hwnd, std::memory_order_release);
  if (!RegisterWaitForSingleObject(&pump.wake_wait, pump.wake_event,
                                   OnLookupWake, nullptr, INFINITE,
                                   WT_EXECUTEINWAITTHREAD)) {
    pump.wake_wait = nullptr;
    StopLookupWake();
    return;
  }
  pump.wake_pid = pid;
}

void StopLookupPump() {
  LookupPumpState& pump = Pump();
  if (pump.hwnd != nullptr && pump.timer_running) {
    KillTimer(pump.hwnd, kLookupPumpTimerId);
  }
  pump.timer_running = false;
  pump.timer_interval_ms = 0;
  StopLookupWake();
}

flutter::EncodableValue LookupErrorMap(VoiceHookLookupError error) {
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("error"),
       flutter::EncodableValue(std::string(
           fushi::VoiceHookLookupErrorToken(error)))}});
}

void CompleteLookupCaptureSuppressError(VoiceHookLookupError error) {
  LookupPumpState& pump = Pump();
  std::shared_ptr<LookupResult> reply =
      std::move(pump.capture_suppress_reply);
  pump.capture_suppress_publish_seq = 0;
  pump.capture_suppress_deadline = 0;
  if (reply != nullptr) {
    reply->Success(LookupErrorMap(error));
  }
}

void CompleteLookupCaptureSuppressSuccess(uint64_t applied_seq) {
  LookupPumpState& pump = Pump();
  const uint64_t publish_seq = pump.capture_suppress_publish_seq;
  std::shared_ptr<LookupResult> reply =
      std::move(pump.capture_suppress_reply);
  pump.capture_suppress_publish_seq = 0;
  pump.capture_suppress_deadline = 0;
  if (reply != nullptr) {
    reply->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("ok"), flutter::EncodableValue(true)},
        {flutter::EncodableValue("publishSeq"),
         flutter::EncodableValue(static_cast<int64_t>(publish_seq))},
        {flutter::EncodableValue("appliedSeq"),
         flutter::EncodableValue(static_cast<int64_t>(applied_seq))},
    }));
  }
}

flutter::EncodableValue LookupHitMap(const VoiceHookLookupHit& hit) {
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("seq"),
       flutter::EncodableValue(static_cast<int64_t>(hit.seq))},
      {flutter::EncodableValue("line"), flutter::EncodableValue(hit.line_utf8)},
      {flutter::EncodableValue("providerKind"),
       flutter::EncodableValue(static_cast<int64_t>(hit.provider_kind))},
      {flutter::EncodableValue("providerId"),
       flutter::EncodableValue(static_cast<int64_t>(hit.provider_id))},
      {flutter::EncodableValue("charIndex"),
       flutter::EncodableValue(static_cast<int64_t>(hit.char_index))},
      {flutter::EncodableValue("sourceLength"),
       flutter::EncodableValue(static_cast<int64_t>(hit.source_length))},
      {flutter::EncodableValue("charCount"),
       flutter::EncodableValue(static_cast<int64_t>(hit.char_count))},
      {flutter::EncodableValue("textGeneration"),
       flutter::EncodableValue(static_cast<int64_t>(hit.text_generation))},
      {flutter::EncodableValue("geometryGeneration"),
       flutter::EncodableValue(static_cast<int64_t>(hit.geometry_generation))},
      {flutter::EncodableValue("coordinateSpace"),
       flutter::EncodableValue(static_cast<int64_t>(hit.coordinate_space))},
      {flutter::EncodableValue("writingMode"),
       flutter::EncodableValue(static_cast<int64_t>(hit.writing_mode))},
      {flutter::EncodableValue("glyphX"), flutter::EncodableValue(hit.glyph_x)},
      {flutter::EncodableValue("glyphY"), flutter::EncodableValue(hit.glyph_y)},
      {flutter::EncodableValue("glyphW"), flutter::EncodableValue(hit.glyph_w)},
      {flutter::EncodableValue("glyphH"), flutter::EncodableValue(hit.glyph_h)},
      {flutter::EncodableValue("viewW"), flutter::EncodableValue(hit.view_w)},
      {flutter::EncodableValue("viewH"), flutter::EncodableValue(hit.view_h)},
      {flutter::EncodableValue("clientW"),
       flutter::EncodableValue(hit.client_w)},
      {flutter::EncodableValue("clientH"),
       flutter::EncodableValue(hit.client_h)},
      {flutter::EncodableValue("publishQpcUs"),
       flutter::EncodableValue(static_cast<int64_t>(hit.publish_qpc_us))},
      {flutter::EncodableValue("dispatchQpcUs"),
       flutter::EncodableValue(static_cast<int64_t>(hit.dispatch_qpc_us))},
      {flutter::EncodableValue("submit"), flutter::EncodableValue(hit.submit)},
  });
}

flutter::EncodableValue LookupInputMap(const VoiceHookLookupInput& input) {
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("seq"),
       flutter::EncodableValue(static_cast<int64_t>(input.seq))},
      {flutter::EncodableValue("x"), flutter::EncodableValue(input.x)},
      {flutter::EncodableValue("y"), flutter::EncodableValue(input.y)},
      {flutter::EncodableValue("kind"),
       flutter::EncodableValue(static_cast<int64_t>(input.kind))},
      {flutter::EncodableValue("wheel"), flutter::EncodableValue(input.wheel)},
      {flutter::EncodableValue("keys"),
       flutter::EncodableValue(static_cast<int64_t>(input.keys))},
  });
}

flutter::EncodableValue LookupAdmissionMap(
    const VoiceHookLookupAdmission& admission) {
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("state"),
       flutter::EncodableValue(static_cast<int64_t>(admission.state))},
      {flutter::EncodableValue("executableSha256"),
       flutter::EncodableValue(admission.executable_sha256)},
  });
}

// 一次泵动：准入快照 + 一条 hit（latest-wins，多的没意义）+ 环里全部新输入。
void PumpLookupOnce() {
  LookupPumpState& pump = Pump();
  VoiceHookReader& reader = VoiceHookReader::Instance();
  if (pump.capture_suppress_reply != nullptr) {
    uint64_t applied_seq = 0;
    const VoiceHookLookupError applied_error =
        reader.ReadLookupFrameAppliedSeq(&applied_seq);
    if (applied_error != VoiceHookLookupError::kNone) {
      CompleteLookupCaptureSuppressError(applied_error);
    } else if (applied_seq >= pump.capture_suppress_publish_seq) {
      CompleteLookupCaptureSuppressSuccess(applied_seq);
    } else if (GetTickCount64() >= pump.capture_suppress_deadline) {
      CompleteLookupCaptureSuppressError(
          VoiceHookLookupError::kCaptureSuppressTimeout);
    }
  }
  // 会话没了（关游戏 / Close）就把定时器停掉，别在没有映射的情况下空转。会话一开
  // （[Open] 尾部的 [SyncLookupPump]）泵就起来，不再等 galLookupSetEnabled——准入
  // 要在开关关着时也报得出来。
  if (!reader.HasSession()) {
    StopLookupPump();
    return;
  }
  const VoiceHookLookupGeometryStatus geometry = reader.LookupGeometryStatus();
  const bool geometry_changed =
      !pump.has_last_geometry_status ||
      geometry.error != pump.last_geometry_status.error ||
      geometry.provider_kind != pump.last_geometry_status.provider_kind ||
      geometry.provider_id != pump.last_geometry_status.provider_id ||
      geometry.provider_status != pump.last_geometry_status.provider_status ||
      geometry.lookup_diag != pump.last_geometry_status.lookup_diag ||
      geometry.generation != pump.last_geometry_status.generation ||
      geometry.text_generation != pump.last_geometry_status.text_generation;
  if (geometry_changed &&
      geometry.error != VoiceHookLookupError::kGeometrySnapshotConflicted) {
    pump.last_geometry_status = geometry;
    pump.has_last_geometry_status = true;
    if (pump.geometry_status_sink != nullptr)
      pump.geometry_status_sink(geometry);
  }
  // v19 准入：与 lookup_enabled 正交，会话在就报。放在下面那道闸**之前**，因为
  // 「本引擎不支持」恰恰是查词开不起来时才需要说出口的话。
  VoiceHookLookupAdmission fresh;
  bool publish_admission = reader.PollLookupAdmission(&fresh);
  if (publish_admission) {
    pump.admission = fresh;
    pump.admission_digest_pending = NeedsHostExeDigest(fresh);
  }
  if (pump.admission_digest_pending) {
    std::string digest;
    if (TakeExeDigest(reader.CurrentPid(), &digest)) {
      pump.admission.executable_sha256 = digest;
      pump.admission_digest_pending = false;
      // 摘要补上（哪怕是空串=确实算不出来）就得把同一份快照再发一次：第一条发出去时
      // Dart 侧显示的是"摘要不可用"，不再发一条它就永远停在那句话上。
      publish_admission = true;
    }
  }
  if (publish_admission && pump.channel != nullptr) {
    pump.channel->InvokeMethod(
        "onGalLookupAdmission",
        std::make_unique<flutter::EncodableValue>(
            LookupAdmissionMap(pump.admission)));
  }
  // 查词没开（或本会话没有查词区）：只报准入，绝不消费 hit/input——那两个游标一旦
  // 在关闭期间被推进，重新打开时用户的第一次点击就会被当成"旧输入"吞掉。
  if (reader.PeekLookupGate(true) != VoiceHookLookupError::kNone) {
    return;
  }
  VoiceHookLookupHit hit;
  if (reader.PollLookupHit(&hit) && pump.channel != nullptr) {
    // 客户区**现量现报**：host 的卡片尺寸上界要按屏幕物理像素算，而它必须在
    // 查词开始之前就知道。量不到就留 0，host 退回画布口径（保守但不越界）。
    fushi::game_client_extent::QueryGameClientExtent(
        reader.CurrentPid(), &hit.client_w, &hit.client_h);
    hit.dispatch_qpc_us = fushi_voice_hook::QpcMicrosNow();
    pump.channel->InvokeMethod(
        "onGalLookupHit",
        std::make_unique<flutter::EncodableValue>(LookupHitMap(hit)));
  }
  std::vector<VoiceHookLookupInput> inputs;
  reader.PollLookupInputs(inputs);
  for (const VoiceHookLookupInput& input : inputs) {
    // 只上报，**不**在这里直接喂 WebView2。注入由 Dart 经 galLookupInput 回调下来
    // （它才知道卡片这一刻显示没显示、该不该吃这个事件）。两处都喂 = 每个事件注入
    // 两次：点击变双击、滚轮翻倍。
    if (pump.channel != nullptr) {
      pump.channel->InvokeMethod(
          "onGalLookupInput",
          std::make_unique<flutter::EncodableValue>(LookupInputMap(input)));
    }
  }
}

LRESULT CALLBACK LookupPumpProc(HWND hwnd, UINT message, WPARAM wparam,
                                LPARAM lparam) {
  if (message == WM_TIMER && wparam == kLookupPumpTimerId) {
    PumpLookupOnce();
    return 0;
  }
  if (message == kLookupWakeMessage) {
    // 只在跟手节拍下响应：查词没开时泵只报准入，点击本来就不该被消费。
    const LookupPumpState& pump = Pump();
    if (pump.timer_running && pump.timer_interval_ms == kLookupPumpIntervalMs) {
      PumpLookupOnce();
    }
    return 0;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

// HWND_MESSAGE 消息窗：在平台线程上建，它的 WndProc 因此跑在平台线程的消息循环里。
// 这就是"轮询结果能直接调 InvokeMethod / SendMouseInput"的全部依据。
void EnsureLookupPumpWindow() {
  LookupPumpState& pump = Pump();
  if (pump.hwnd != nullptr && IsWindow(pump.hwnd)) {
    return;
  }
  pump.hwnd = nullptr;
  pump.timer_running = false;
  static bool registered = false;
  if (!registered) {
    WNDCLASSEXW wc = {};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = LookupPumpProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = kLookupPumpClassName;
    registered = RegisterClassExW(&wc) != 0 ||
                 GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
  }
  if (!registered) {
    return;
  }
  pump.hwnd = CreateWindowExW(0, kLookupPumpClassName, L"", 0, 0, 0, 0, 0,
                              HWND_MESSAGE, nullptr,
                              GetModuleHandleW(nullptr), nullptr);
}

void StartLookupPumpAt(UINT interval_ms) {
  LookupPumpState& pump = Pump();
  EnsureLookupPumpWindow();
  if (pump.hwnd == nullptr) {
    return;
  }
  if (pump.timer_running && pump.timer_interval_ms == interval_ms) {
    return;
  }
  // 同 id 的 SetTimer 就地替换周期，不必先 KillTimer。
  if (SetTimer(pump.hwnd, kLookupPumpTimerId, interval_ms, nullptr) != 0) {
    pump.timer_running = true;
    pump.timer_interval_ms = interval_ms;
  }
}

// 泵的节拍只由**当前闸门**决定，调用方不必各自判断：没会话就停，查词开着走跟手
// 节拍，只剩准入要报就走慢拍。单一裁决点，省得每个调用点各记一套条件而漂开。
void SyncLookupPump() {
  VoiceHookReader& reader = VoiceHookReader::Instance();
  if (!reader.HasSession()) {
    StopLookupPump();
    return;
  }
  StartLookupPumpAt(
      reader.PeekLookupGate(true) == VoiceHookLookupError::kNone
          ? kLookupPumpIntervalMs
          : kLookupAdmissionPumpIntervalMs);
  EnsureLookupWake(reader.CurrentPid());
}

int64_t ReadLookupInt(const flutter::MethodCall<flutter::EncodableValue>& call,
                      const char* key) {
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
  if (args == nullptr) {
    return 0;
  }
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return 0;
  }
  return it->second.TryGetLongValue().value_or(0);
}

uint32_t ReadLookupDimension(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    const char* key) {
  const int64_t value = ReadLookupInt(call, key);
  return value > 0 && value <= 0x10000 ? static_cast<uint32_t>(value) : 0;
}

bool ReadLookupBool(const flutter::MethodCall<flutter::EncodableValue>& call,
                    const char* key) {
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
  if (args == nullptr) {
    return false;
  }
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return false;
  }
  const bool* value = std::get_if<bool>(&it->second);
  return value != nullptr && *value;
}

void HandleLookupPresent(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<LookupResult> result) {
  LookupPumpState& pump = Pump();
  // full present 是 capture-suppress 的恢复动作，只能发生在 Dart 已拿到隐藏确认并完成截图
  // 之后。若它抢在确认前到达，不能让旧 suspend 继续以成功结束。
  if (pump.capture_suppress_reply != nullptr) {
    CompleteLookupCaptureSuppressError(VoiceHookLookupError::kCaptureCancelled);
  }
  // 新 present 的意图本身就是 latest-wins 闸。即使下面共享内存闸或 capture source
  // 暂时不可用，也必须先作废上一张仍在 CapturePreview 的卡；否则这次失败返回后，
  // 旧回调仍能迟到并把用户已经换掉的内容重新发布。
  const uint64_t capture_generation = ++pump.capture_generation;
  VoiceHookReader& reader = VoiceHookReader::Instance();
  VoiceHookLookupPresent meta;
  meta.seq = static_cast<uint64_t>(ReadLookupInt(call, "seq"));
  meta.anchor_x = static_cast<int32_t>(ReadLookupInt(call, "anchorX"));
  meta.anchor_y = static_cast<int32_t>(ReadLookupInt(call, "anchorY"));
  meta.highlight_start =
      static_cast<uint32_t>(ReadLookupInt(call, "highlightStart"));
  meta.highlight_len =
      static_cast<uint32_t>(ReadLookupInt(call, "highlightLen"));
  // 先探一次闸再取帧：取帧要走一整轮 PNG 编解码，为一个根本投不出去的会话做这件事
  // 纯属浪费，而且会把真正的原因（旧 helper / 开关关着）掩盖成"取帧失败"。
  const VoiceHookLookupError gate = reader.PeekLookupGate(true);
  if (gate != VoiceHookLookupError::kNone) {
    result->Success(LookupErrorMap(gate));
    return;
  }
  const uint32_t card_width = ReadLookupDimension(call, "cardWidth");
  const uint32_t card_height = ReadLookupDimension(call, "cardHeight");
  const uint32_t view_width = ReadLookupDimension(call, "viewWidth");
  const uint32_t view_height = ReadLookupDimension(call, "viewHeight");
  const int32_t glyph_x = static_cast<int32_t>(ReadLookupInt(call, "glyphX"));
  const int32_t glyph_y = static_cast<int32_t>(ReadLookupInt(call, "glyphY"));
  const uint32_t glyph_w = ReadLookupDimension(call, "glyphW");
  const uint32_t glyph_h = ReadLookupDimension(call, "glyphH");
  uint32_t client_width = 0;
  uint32_t client_height = 0;
  int32_t root_client_x = 0;
  int32_t root_client_y = 0;
  if (pump.direct_presenter && card_width > 0 && card_height > 0 &&
      view_width > 0 && view_height > 0) {
    if (pump.direct_presenter(meta.anchor_x, meta.anchor_y, card_width,
                              card_height, view_width, view_height, glyph_x,
                              glyph_y, glyph_w, glyph_h, &client_width,
                              &client_height, &root_client_x,
                              &root_client_y)) {
      // Only retire the old bitmap AFTER the live composition surface is in
      // place. Retiring first created a guaranteed blank interval whenever
      // direct presentation failed and CapturePreview had to recover.
      // This is not a dismiss: the lookup is open on the direct surface, so
      // the same frame carries the looked-up term's highlight range.
      const VoiceHookLookupError handed_off =
          reader.WriteLookupDirectSurface(meta);
      if (handed_off != VoiceHookLookupError::kNone) {
        result->Success(LookupErrorMap(handed_off));
        return;
      }
      result->Success(flutter::EncodableValue(flutter::EncodableMap{
          {flutter::EncodableValue("ok"), flutter::EncodableValue(true)},
          {flutter::EncodableValue("directSurface"),
           flutter::EncodableValue(true)},
          {flutter::EncodableValue("width"),
           flutter::EncodableValue(static_cast<int64_t>(card_width))},
          {flutter::EncodableValue("height"),
           flutter::EncodableValue(static_cast<int64_t>(card_height))},
          // 游戏客户区尺寸。Dart 手上只有画布(view)尺寸，用画布像素去夹屏幕像素会把
          // 卡片系统性压小，所以把真实上界回报过去。
          // 诊断用。**不是**卡片尺寸上界的来源：那个来源是每条 hit 上的
          // clientW/clientH（现量现报）。从 present 回执反推 cap 会晚一次查词，
          // 正是 BUG-2066 的原始症状，别再走回去。
          {flutter::EncodableValue("clientWidth"),
           flutter::EncodableValue(static_cast<int64_t>(client_width))},
          {flutter::EncodableValue("clientHeight"),
           flutter::EncodableValue(static_cast<int64_t>(client_height))},
          // BUG-2921 — 根卡在客户区里的真实左上角（物理 px）。嵌套子卡要以它为原点、
          // 以客户区为视口排版；画布域的视口与原点在放大/缩小运行的游戏里对不上真实画面。
          {flutter::EncodableValue("rootClientX"),
           flutter::EncodableValue(static_cast<int64_t>(root_client_x))},
          {flutter::EncodableValue("rootClientY"),
           flutter::EncodableValue(static_cast<int64_t>(root_client_y))},
      }));
      return;
    }
  }
  if (!pump.capture) {
    result->Success(
        LookupErrorMap(VoiceHookLookupError::kNoCaptureSource));
    return;
  }
  // MethodResult 不可拷贝，而 continuation 要经 std::function 传递（要求可拷贝），
  // 故转成 shared_ptr。语义不变：仍然只应答一次。
  std::shared_ptr<LookupResult> reply(std::move(result));
  pump.capture(
      kLookupMaxDimension, kLookupMaxDimension,
      [reply, meta, capture_generation](
          bool ok, bool clamped, const std::vector<uint8_t>& bgra,
          uint32_t width, uint32_t height, uint32_t pitch) {
        if (Pump().capture_generation != capture_generation) {
          reply->Success(LookupErrorMap(VoiceHookLookupError::kCaptureCancelled));
          return;
        }
        if (!ok || bgra.empty()) {
          reply->Success(
              LookupErrorMap(VoiceHookLookupError::kCaptureFailed));
          return;
        }
        VoiceHookLookupWriteResult wrote =
            VoiceHookReader::Instance().WriteLookupFrame(
                meta, bgra.data(), width, height, pitch);
        if (!wrote.ok()) {
          reply->Success(LookupErrorMap(wrote.error));
          return;
        }
        reply->Success(flutter::EncodableValue(flutter::EncodableMap{
            {flutter::EncodableValue("ok"), flutter::EncodableValue(true)},
            {flutter::EncodableValue("width"),
             flutter::EncodableValue(static_cast<int64_t>(wrote.width))},
            {flutter::EncodableValue("height"),
             flutter::EncodableValue(static_cast<int64_t>(wrote.height))},
            {flutter::EncodableValue("pitch"),
             flutter::EncodableValue(static_cast<int64_t>(wrote.pitch))},
            // 取帧裁剪（源画面比维度上界大）与投帧裁剪（字节超预算按行裁）都算
            // "卡片被切过"，合并成一个事实交给上层——上层要做的处置是同一个：
            // 把卡片做小点重投。
            {flutter::EncodableValue("clamped"),
             flutter::EncodableValue(clamped || wrote.clamped)},
        }));
      });
}

// 返回 true = 已消费（result 已应答）。**不认识的方法必须原样返回 false**，
// 让 flutter_window 既有的 gal_hook_text 分发链继续走：这个函数是挂在别人的
// 处理器前面的，吞掉 show/hide/updateText 就等于把 galgame 浮窗整个弄坏。
bool HandleLookupCall(const flutter::MethodCall<flutter::EncodableValue>& call,
                      std::unique_ptr<LookupResult>& out_result) {
  const std::string& method = call.method_name();
  if (method != "galLookupSetEnabled" &&
      method != "galLookupSetGeometryAdmission" &&
      method != "galLookupPresent" &&
      method != "galLookupDismiss" &&
      method != "galLookupSuspendForCapture" &&
      method != "galLookupInput") {
    return false;
  }
  std::unique_ptr<LookupResult> result = std::move(out_result);
  LookupPumpState& pump = Pump();
  VoiceHookReader& reader = VoiceHookReader::Instance();
  if (method == "galLookupInput") {
    // Dart 决定了要喂，这里只做落地。没接 sink（像素源实例还没接线）时不静默成功。
    if (!pump.input_sink) {
      result->Success(
          LookupErrorMap(VoiceHookLookupError::kNoCaptureSource));
      return true;
    }
    const bool injected = pump.input_sink(
        static_cast<uint32_t>(ReadLookupInt(call, "kind")),
        static_cast<int32_t>(ReadLookupInt(call, "x")),
        static_cast<int32_t>(ReadLookupInt(call, "y")),
        static_cast<int32_t>(ReadLookupInt(call, "wheel")),
        static_cast<uint32_t>(ReadLookupInt(call, "keys")));
    if (!injected) {
      result->Success(LookupErrorMap(VoiceHookLookupError::kInputFailed));
      return true;
    }
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("ok"), flutter::EncodableValue(true)}}));
    return true;
  }
  if (method == "galLookupSetEnabled") {
    const bool enabled = ReadLookupBool(call, "enabled");
    if (!enabled && pump.capture_suppress_reply != nullptr) {
      CompleteLookupCaptureSuppressError(VoiceHookLookupError::kCaptureCancelled);
    }
    const VoiceHookLookupError error =
        reader.SetLookupEnabled(enabled);
    if (error != VoiceHookLookupError::kNone) {
      result->Success(LookupErrorMap(error));
      return true;
    }
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("ok"), flutter::EncodableValue(true)}}));
    return true;
  }
  if (method == "galLookupSetGeometryAdmission") {
    const uint32_t mode =
        static_cast<uint32_t>(ReadLookupInt(call, "mode"));
    const bool attached_ready = ReadLookupBool(call, "attachedReady");
    const bool native_input_allowed =
        ReadLookupBool(call, "nativeInputAllowed");
    uint32_t request_seq = 0;
    uint32_t applied_seq = 0;
    const VoiceHookLookupError error = reader.SetLookupGeometryAdmission(
        mode, attached_ready, native_input_allowed, &request_seq, &applied_seq);
    if (error != VoiceHookLookupError::kNone) {
      result->Success(LookupErrorMap(error));
      return true;
    }
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("ok"), flutter::EncodableValue(true)},
        {flutter::EncodableValue("requestSeq"),
         flutter::EncodableValue(static_cast<int64_t>(request_seq))},
        {flutter::EncodableValue("appliedSeq"),
         flutter::EncodableValue(static_cast<int64_t>(applied_seq))},
    }));
    return true;
  }
  if (method == "galLookupSuspendForCapture") {
    if (pump.capture_suppress_reply != nullptr) {
      result->Success(
          LookupErrorMap(VoiceHookLookupError::kCaptureSuppressBusy));
      return true;
    }
    // suppress 必须先作废所有在途 CapturePreview；否则旧卡位图可能在 suppress 帧之后
    // 才发布，并在截图屏障解除前把卡片重新显示出来。
    ++pump.capture_generation;
    const VoiceHookLookupPublishResult wrote =
        reader.WriteLookupCaptureSuppress(
            static_cast<uint64_t>(ReadLookupInt(call, "seq")));
    if (!wrote.ok()) {
      result->Success(LookupErrorMap(wrote.error));
      return true;
    }
    pump.capture_suppress_reply =
        std::shared_ptr<LookupResult>(std::move(result));
    pump.capture_suppress_publish_seq = wrote.publish_seq;
    pump.capture_suppress_deadline =
        GetTickCount64() + kLookupCaptureSuppressTimeoutMs;
    SyncLookupPump();
    if (!pump.timer_running) {
      CompleteLookupCaptureSuppressError(
          VoiceHookLookupError::kCaptureSuppressTimeout);
    }
    return true;
  }
  if (method == "galLookupPresent") {
    HandleLookupPresent(call, std::move(result));
    return true;
  }
  // 剩下的只可能是永久 galLookupDismiss（上面的白名单已经挡住其它一切）。
  // 先使所有在途 CapturePreview 回调失效，再发布 dismiss 帧。回调和这里都
  // 在平台线程，代数比较不会与 BGRA 写入并发。
  ++pump.capture_generation;
  if (pump.capture_suppress_reply != nullptr) {
    CompleteLookupCaptureSuppressError(VoiceHookLookupError::kCaptureCancelled);
  }
  const VoiceHookLookupError error = reader.WriteLookupDismiss(
      static_cast<uint64_t>(ReadLookupInt(call, "seq")));
  if (error != VoiceHookLookupError::kNone) {
    result->Success(LookupErrorMap(error));
    return true;
  }
  result->Success(flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("ok"), flutter::EncodableValue(true)}}));
  return true;
}

}  // namespace

VoiceHookReader& VoiceHookReader::Instance() {
  static VoiceHookReader instance;
  return instance;
}

VoiceHookReader::~VoiceHookReader() {
  Close();
}

const char* VoiceHookOpenErrorToken(VoiceHookOpenError error) {
  switch (error) {
    case VoiceHookOpenError::kNone:
      return "none";
    case VoiceHookOpenError::kInvalidPid:
      return "invalid_pid";
    case VoiceHookOpenError::kMappingNotFound:
      return "mapping_not_found";
    case VoiceHookOpenError::kAccessDenied:
      return "access_denied";
    case VoiceHookOpenError::kMappingOpenFailed:
      return "mapping_open_failed";
    case VoiceHookOpenError::kMapViewFailed:
      return "map_view_failed";
    case VoiceHookOpenError::kProtocolMismatch:
      return "protocol_mismatch";
  }
  return "unknown";
}

VoiceHookOpenResult VoiceHookReader::Open(uint32_t pid) {
  VoiceHookOpenResult out;
  if (pid != 0) {
    bool replacing_lookup_session = false;
    {
      ReaderState& current = State();
      std::lock_guard<std::mutex> lock(current.mutex);
      replacing_lookup_session =
          current.header != nullptr && current.pid != pid;
    }
    if (replacing_lookup_session) {
      ++Pump().capture_generation;
      CompleteLookupCaptureSuppressError(VoiceHookLookupError::kCaptureCancelled);
    }
  }
  {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  if (pid == 0) {
    out.error = VoiceHookOpenError::kInvalidPid;
    out.detail = "pid=0";
    return out;
  }
  // 幂等：已打开同 pid 直接回报当前状态。
  if (st.header != nullptr && st.pid == pid) {
    out.status = StatusFromHeaderLocked(st.header);
    return out;
  }
  // 打开了别的 pid：先释放。
  if (st.header != nullptr) {
    // 非幂等 Open 会直接走 CloseLocked（不会经过 public Close）。先退休旧段尚在
    // CapturePreview 的回调，避免它在新段映射成功后把旧卡写进新游戏会话。
    ++Pump().capture_generation;
    CloseLocked(st);
  }
  const std::wstring name = SharedMemoryName(static_cast<DWORD>(pid));
  const std::string name_utf8 =
      "name=" + WideToUtf8(name.c_str(), static_cast<int>(name.size()));
  HANDLE mapping =
      OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, name.c_str());
  if (mapping == nullptr) {
    // 这里必须分两种：ERROR_FILE_NOT_FOUND = helper 没建会话（重开游戏）；
    // ERROR_ACCESS_DENIED = 目标进程完整性级别更高，映射的 ACL 挡住了中完整性的
    // fushi.exe（多为游戏以管理员身份运行，须以管理员运行 Fushi）。两者都被旧实现
    // 说成同一句「重启 Fushi」，而重启对二者**都没用**。
    const DWORD code = GetLastError();
    out.win32_error = static_cast<uint32_t>(code);
    out.error = (code == ERROR_FILE_NOT_FOUND)
                    ? VoiceHookOpenError::kMappingNotFound
                    : (code == ERROR_ACCESS_DENIED
                           ? VoiceHookOpenError::kAccessDenied
                           : VoiceHookOpenError::kMappingOpenFailed);
    out.detail = name_utf8 + " win32=" + std::to_string(code);
    return out;
  }
  auto* header = static_cast<SharedHeader*>(
      MapViewOfFile(mapping, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, 0));
  if (header == nullptr) {
    const DWORD code = GetLastError();
    CloseHandle(mapping);
    out.error = VoiceHookOpenError::kMapViewFailed;
    out.win32_error = static_cast<uint32_t>(code);
    out.detail = name_utf8 + " win32=" + std::to_string(code);
    return out;
  }
  // 只信任契约匹配的映射（防旧/坏映射读坏内存）。不匹配时把**双方版本**带出去：
  // 用户装的 helper 与本体版本漂开时，这是唯一能一次确诊的事实。
  if (!ProtocolMatches(header)) {
    out.detail = ProtocolMismatchDetail(header);
    UnmapViewOfFile(header);
    CloseHandle(mapping);
    out.error = VoiceHookOpenError::kProtocolMismatch;
    return out;
  }
  st.mapping = mapping;
  AcquireSRWLockExclusive(&st.mapping_lifetime);
  st.header = header;
  ReleaseSRWLockExclusive(&st.mapping_lifetime);
  st.pid = pid;
  // v14：查词游标对齐到「现在」。不这么做，会话重开时注入侧遗留的旧 hit 会被当成
  // 新命中重放，用户会看到一张莫名其妙的卡片弹出来。
  ResetLookupCursorsLocked(st, header);
  // 段换了就先重放 geometry admission，再重放 lookup runtime。attachedOnly
  // 仍会把 runtime 打开以保留 injected generic shield；两份意图都属于 reader，
  // 不能依赖 Dart 猜 mapping 何时换代。
  if (LookupGateLocked(header, false) == VoiceHookLookupError::kNone) {
    (void)fushi_voice_hook::PublishLookupGeometryAdmission(
        header, st.lookup_geometry_admission_mode_desired,
        st.lookup_geometry_attached_ready_desired,
        st.lookup_native_input_allowed_desired);
    if (st.lookup_enabled_desired) {
      InterlockedExchange(
          reinterpret_cast<volatile LONG*>(&header->lookup_enabled), 1);
    }
  }
  out.status = StatusFromHeaderLocked(header);
  }
  // 会话开出来就把泵拉起来，节拍由 [SyncLookupPump] 按当前闸门自己定——**不再**只在
  // 重放了开关时才起泵：准入状态与开关正交，开关关着的那一局同样要报得出"本引擎
  // 没做查词"。SetTimer 要进内核，按本文件既有纪律在锁外收尾。
  SyncLookupPump();
  return out;
}

uint32_t VoiceHookReader::CurrentPid() {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  return ProtocolMatches(st.header) ? st.pid : 0;
}

VoiceHookStatus VoiceHookReader::Status() {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  return StatusFromHeaderLocked(st.header);
}

uint32_t VoiceHookReader::RequestNativeLoopbackPolicy(bool allow) {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  if (!ProtocolMatches(st.header)) return 0;
  return fushi_voice_hook::PublishNativeLoopbackRequest(
      st.header, allow ? fushi_voice_hook::kNativeLoopbackAllow
                       : fushi_voice_hook::kNativeLoopbackDeny);
}

VoiceHookStatus VoiceHookReader::GrabRecent(int back_ms,
                                            std::vector<uint8_t>& out) {
  out.clear();
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  const VoiceHookStatus status = StatusFromHeaderLocked(h);
  if (!status.ok || back_ms <= 0) {
    return VoiceHookStatus{};
  }
  const uint32_t block_align = h->block_align;
  const uint32_t capacity = h->ring_capacity;
  if (block_align == 0 || capacity == 0) {
    return VoiceHookStatus{};
  }
  // 快照 volatile 计数（单写单读：读到的量至多滞后一个包）。
  const uint32_t write_pos = h->write_pos;
  const uint64_t total_written = h->total_written;
  if (total_written == 0 || write_pos > capacity) {
    return VoiceHookStatus{};
  }
  const size_t filled = static_cast<size_t>(
      (std::min)(total_written, static_cast<uint64_t>(capacity)));
  const int byte_rate = status.sample_rate * static_cast<int>(block_align);
  if (byte_rate <= 0 || filled == 0) {
    return VoiceHookStatus{};
  }
  size_t want = static_cast<size_t>(byte_rate) *
                static_cast<size_t>(back_ms) / 1000;
  want = (std::min)(want, filled);
  want -= (want % block_align);
  if (want == 0) {
    return VoiceHookStatus{};
  }
  // 环形缓冲紧跟 header 之后。最近 want 字节起点 = write_pos 往回 want（回绕）。
  const uint8_t* ring =
      reinterpret_cast<const uint8_t*>(h) + sizeof(SharedHeader);
  const size_t start =
      (static_cast<size_t>(write_pos) + capacity - want) % capacity;
  out.resize(want);
  const size_t first = (std::min)(want, static_cast<size_t>(capacity) - start);
  memcpy(out.data(), ring + start, first);
  if (want > first) {
    memcpy(out.data() + first, ring, want - first);
  }
  return status;
}

uint64_t VoiceHookReader::TextWriteCount() {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  if (!ProtocolMatches(h)) {
    return 0;
  }
  return h->text_write_count;
}

void VoiceHookReader::PollText(uint64_t from_seq,
                               std::vector<VoiceHookText>& out) {
  out.clear();
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  if (!ProtocolMatches(h)) {
    return;
  }
  const uint64_t count = h->text_write_count;
  if (count <= from_seq) {
    return;
  }
  // v13：文本按线程分道，全局序号不再能取模定位槽。改成**遍历各道**、取本道内仍在的、
  // 全局序大于游标的行，最后按全局序排序——Dart 侧拿到的仍是一串按 seq 升序的新行，
  // `pollText(fromSeq)` 契约逐字节不变。
  //
  // 一条道只覆盖自己的旧行，所以「某条逐字重绘线程刷得飞快」只会吃掉它自己的历史，
  // 别的线程（尤其是配对候选那条）一行都不少——这正是分道要买的东西。
  const uint32_t slot_bytes = fushi_voice_hook::kTextSlotBytes;
  // 归并实现只有契约头里那一份（诊断探针 ring_probe 用的是同一个函数）。
  static const fushi_voice_hook::TextSlot*
      slots[fushi_voice_hook::kTextSlotCount];
  const uint32_t found = fushi_voice_hook::CollectTextSlotsBySeq(
      h, slots, fushi_voice_hook::kTextSlotCount, from_seq);
  for (uint32_t idx = 0; idx < found; idx++) {
    {
      const fushi_voice_hook::TextSlot* slot = slots[idx];
      const uint64_t seq = slot->seq;
      if (seq > count) {
        continue;  // 半写槽读到越界序号
      }
      uint32_t blen = slot->byte_len;
    const uint32_t maxb =
        slot_bytes - static_cast<uint32_t>(sizeof(fushi_voice_hook::TextSlot));
    if (blen > maxb) {
      blen = maxb;
    }
    const uint8_t* txt =
        reinterpret_cast<const uint8_t*>(slot) + sizeof(fushi_voice_hook::TextSlot);
    VoiceHookText line;
    line.seq = seq;
    line.timestamp_ms = slot->timestamp_ms;
    line.thread_id = slot->thread_id;
    line.face_id = slot->face_id;
    line.thread_address = slot->thread_address;
    line.thread_context = slot->thread_context;
    line.thread_context2 = slot->thread_context2;
    line.process_id = slot->process_id;
    line.source_kind = slot->source_kind;
    line.event_kind = slot->event_kind;
    line.event_flags = slot->event_flags;
    const uint32_t hook_name_len = (std::min)(
        slot->hook_name_len, fushi_voice_hook::kTextHookNameChars);
    line.hook_name.assign(slot->hook_name, hook_name_len);
    const uint32_t hook_code_len = (std::min)(
        slot->hook_code_len, fushi_voice_hook::kTextHookCodeChars);
    line.hook_code = WideToUtf8(slot->hook_code,
                                static_cast<int>(hook_code_len));
    if (slot->is_utf8) {
      line.utf8.assign(reinterpret_cast<const char*>(txt), blen);
    } else {
      const int wlen = static_cast<int>(blen / 2);
      line.utf8 = WideToUtf8(reinterpret_cast<const wchar_t*>(txt), wlen);
    }
    out.push_back(std::move(line));
    }
  }
}

uint64_t VoiceHookReader::PollThreadPreviews(
    std::vector<VoiceHookThreadPreview>& out) {
  out.clear();
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  if (!ProtocolMatches(h) || h->thread_preview_offset == 0) {
    return 0;
  }
  const uint32_t slots = (std::min)(h->thread_preview_slot_count,
                                    fushi_voice_hook::kThreadPreviewCount);
  const auto* base = reinterpret_cast<const fushi_voice_hook::ThreadPreviewSlot*>(
      reinterpret_cast<const uint8_t*>(h) + h->thread_preview_offset);
  for (uint32_t i = 0; i < slots; i++) {
    const auto& slot = base[i];
    fushi_voice_hook::ThreadPreviewSnapshot snapshot;
    // writer 用 odd/even seqlock 发布；这里最多重试四次，只接受前后 seq 相同的偶数快照。
    // 所有 64 位 seq 读都走 Interlocked，x86 不会因裸 uint64_t 访问而撕裂。
    if (!fushi_voice_hook::TryReadThreadPreviewSnapshot(slot, &snapshot) ||
        snapshot.thread_id == 0) {
      continue;
    }
    VoiceHookThreadPreview preview;
    preview.thread_id = snapshot.thread_id;
    preview.seq = snapshot.seq;
    preview.timestamp_ms = snapshot.timestamp_ms;
    preview.line_count = snapshot.line_count;
    preview.artifact_count = snapshot.artifact_count;
    preview.event_flags = snapshot.event_flags;
    uint32_t blen = snapshot.byte_len;
    const uint32_t maxb =
        fushi_voice_hook::kThreadPreviewTextChars * sizeof(wchar_t);
    if (blen > maxb) {
      blen = maxb;
    }
    preview.utf8 =
        WideToUtf8(snapshot.text, static_cast<int>(blen / 2));
    out.push_back(std::move(preview));
  }
  return fushi_voice_hook::AtomicLoadPreview64(
      &h->thread_preview_write_count);
}

bool VoiceHookReader::SelectTextThread(uint64_t thread_id) {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  SharedHeader* h = st.header;
  if (!ProtocolMatches(h)) {
    return false;
  }
  InterlockedExchange64(
      reinterpret_cast<volatile LONGLONG*>(&h->selected_text_thread_id),
      static_cast<LONGLONG>(thread_id));
  return true;
}

VoiceHookStatus VoiceHookReader::GrabClipNear(
    uint64_t ts_ms, uint64_t tolerance_ms, uint64_t target_source,
    const std::vector<uint64_t>& exclude_sources, std::vector<uint8_t>& out) {
  out.clear();
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  const VoiceHookStatus status = StatusFromHeaderLocked(h);
  if (!status.ok) {
    return VoiceHookStatus{};
  }
  const uint32_t cap = h->ring_capacity;
  const uint64_t clips = h->clip_write_count;
  if (cap == 0 || clips == 0) {
    return VoiceHookStatus{};
  }
  const uint32_t clip_slots = fushi_voice_hook::kClipCount;
  const uint8_t* clip_base =
      reinterpret_cast<const uint8_t*>(h) + h->clip_region_offset;
  const uint64_t total = h->total_written;
  const uint64_t scan_from = (clips > clip_slots) ? clips - clip_slots : 0;
  const fushi_voice_hook::VoiceClip* best = nullptr;
  uint64_t best_diff = tolerance_ms + 1;
  for (uint64_t seq = scan_from + 1; seq <= clips; seq++) {
    const uint32_t idx = static_cast<uint32_t>((seq - 1) % clip_slots);
    const auto* c = reinterpret_cast<const fushi_voice_hook::VoiceClip*>(
        clip_base + static_cast<size_t>(idx) * sizeof(fushi_voice_hook::VoiceClip));
    if (c->seq != seq || c->byte_len == 0 || c->byte_len > cap) {
      continue;
    }
    // 选轨/排除契约与 GrabUtterance 一致：指定轨只取该轨，排除轨一律跳过。
    if (target_source != 0 && c->source_ptr != target_source) {
      continue;
    }
    bool excluded = false;
    for (const uint64_t ex : exclude_sources) {
      if (ex == c->source_ptr) {
        excluded = true;
        break;
      }
    }
    if (excluded) {
      continue;
    }
    // 已被环形覆盖（写该 clip 之后又写了几乎一整圈）则跳过。
    if (total > c->total_at_write && total - c->total_at_write > cap - c->byte_len) {
      continue;
    }
    const uint64_t diff = (c->timestamp_ms > ts_ms) ? (c->timestamp_ms - ts_ms)
                                                    : (ts_ms - c->timestamp_ms);
    if (diff < best_diff) {
      best_diff = diff;
      best = c;
    }
  }
  if (best == nullptr) {
    return VoiceHookStatus{};
  }
  const uint8_t* ring = reinterpret_cast<const uint8_t*>(h) + sizeof(SharedHeader);
  const uint32_t off = best->ring_offset % cap;
  const uint32_t len = best->byte_len;
  out.resize(len);
  const uint32_t first = (len <= cap - off) ? len : (cap - off);
  memcpy(out.data(), ring + off, first);
  if (len > first) {
    memcpy(out.data() + first, ring, len - first);
  }
  VoiceHookStatus s = status;
  s.sample_rate = static_cast<int>(best->sample_rate);
  s.channels = static_cast<int>(best->channels);
  s.bits_per_sample = static_cast<int>(best->bits_per_sample);
  s.is_float = best->is_float != 0;
  return s;
}

VoiceHookStatus VoiceHookReader::GrabUtterance(
    uint64_t ts_ms, uint64_t target_source,
    const std::vector<uint64_t>& exclude_sources, std::vector<uint8_t>& out,
    uint64_t end_ts_ms) {
  out.clear();
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  const VoiceHookStatus status = StatusFromHeaderLocked(h);
  if (!status.ok) {
    return VoiceHookStatus{};
  }
  const std::vector<const fushi_voice_hook::VoiceClip*> valid =
      CollectValidClipsLocked(h);
  if (valid.empty()) {
    return VoiceHookStatus{};
  }
  const uint8_t* ring =
      reinterpret_cast<const uint8_t*>(h) + sizeof(SharedHeader);

  // 每条 clip 的能量只算一遍：选源与拼接两处共用。旧实现两处各算一次，每次还先把整段
  // memcpy 出来——本函数持锁跑在 Flutter 平台线程上，收敛循环每行要调 ~24 次，环上限
  // 64MB 时那是每行几个 GB 的拷贝与扫描（宿主侧卡顿的来源，BUG-1769）。
  std::vector<double> energies(valid.size(), -1.0);
  for (size_t i = 0; i < valid.size(); i++) {
    energies[i] = ClipEnergyLocked(h, ring, valid[i]);
  }

  // 选语音源：target_source 非 0 直接用（手动选轨）；否则按能量自动选（排除 exclude_sources）。
  //
  // 这里**必须**收敛到唯一一个 source_ptr。把多个源拼进同一句永远不是合法答案：
  // 同一时刻环里通常同时有语音源、BGM 源和混音输出，拼起来就是「同一句念两遍 + 杂音」
  // （BUG-1769）。所以下面所有分支的出口都是「选出一个源」或「返回空交调用方回退」，
  // 不再有「选不出就全都要」这条退化路径。
  bool filter_by_src = false;
  uint64_t sel_src = 0;
  if (target_source != 0) {
    filter_by_src = true;
    sel_src = target_source;
  } else {
    // 每源：说话前窗口 [ts-900,ts-250] 与文本时刻窗口 [ts-150,ts+450] 的平均能量。
    std::map<uint64_t, double> e_before, e_at;
    std::map<uint64_t, int> n_before, n_at;
    std::map<uint64_t, uint64_t> bytes_at;  // 位深不认识时的格式无关代理判据
    bool any_energy = false;
    for (size_t i = 0; i < valid.size(); i++) {
      const auto* c = valid[i];
      bool excluded = false;
      for (const uint64_t ex : exclude_sources) {
        if (ex == c->source_ptr) {
          excluded = true;
          break;
        }
      }
      if (excluded) {
        continue;  // 用户标记的 BGM 源不参与自动选源
      }
      {
        const int64_t dd = static_cast<int64_t>(c->timestamp_ms) -
                           static_cast<int64_t>(ts_ms);
        if (dd >= -150 && dd <= 450) {
          bytes_at[c->source_ptr] += c->byte_len;
        }
      }
      const double e = energies[i];
      if (e < 0) {
        continue;  // 位深真的不认识（8/16/24/32 与 float32 之外）
      }
      any_energy = true;
      const int64_t d = static_cast<int64_t>(c->timestamp_ms) -
                        static_cast<int64_t>(ts_ms);
      if (d >= -900 && d <= -250) {
        e_before[c->source_ptr] += e;
        n_before[c->source_ptr]++;
      }
      if (d >= -150 && d <= 450) {
        e_at[c->source_ptr] += e;
        n_at[c->source_ptr]++;
      }
    }
    // 语音源 = (文本时刻平均能量 - 说话前平均能量) 最大者：从静音跳到有声。
    double best_delta = -1e18;
    for (const auto& kv : e_at) {
      if (kv.second <= 0 || n_at[kv.first] == 0) {
        continue;
      }
      const double at_avg = kv.second / n_at[kv.first];
      const double bef_avg =
          (n_before.count(kv.first) && n_before[kv.first] > 0)
              ? e_before[kv.first] / n_before[kv.first]
              : 0.0;
      const double delta = at_avg - bef_avg;
      if (delta > best_delta) {
        best_delta = delta;
        sel_src = kv.first;
      }
    }
    if (!any_energy) {
      // 位深真的不认识（不是 8/16/24/32 也不是 float32）：能量判据用不了，但**仍然只能
      // 选一个源**。退而用格式无关的代理——文本时刻窗内写入字节最多的那个源（正在出声的
      // 源必然在写）。这条分支在现实里几乎走不到（BUG-1769 修复后常见格式全部可算能量），
      // 留着是为了让「选不出源」永远收敛到「返回空让调用方回退」，而不是「拼所有源」。
      uint64_t best_bytes = 0;
      for (const auto& kv : bytes_at) {
        if (kv.second > best_bytes) {
          best_bytes = kv.second;
          sel_src = kv.first;
        }
      }
    }
    if (sel_src == 0) {
      return VoiceHookStatus{};  // 选不出源（全被排除／窗口内没段）——交调用方回退
    }
    filter_by_src = true;
  }

  // 拼接选定源在 [下界, ts+forward_ms] 的段；静音判据用该源峰值能量的 8%。
  // 无下一句时前向上限是 kUtteranceMaxForwardMs（旧值 6000 会把长句截在 6 秒）。
  //
  // BUG-1475：调用方给出 end_ts_ms
  // （下一句的时间戳）时收窄到那里——封口 grab 要拿回已进环、时间戳**严格早于**
  // 下一句的那点尾巴，同时保住 BUG-1109「不把下一句的段拼进上一句」的不变量。
  //
  // BUG-1593：下界**不再**是写死的 ts-200。clip 的时间戳是**提交**时刻不是播放时刻，
  // 流式引擎按缓冲深度提前提交（KiriKiri 每句新建 DirectSound buffer 并一次性灌满整个
  // 缓冲，实测比文本 hook 早 219ms 灌进 1500ms 音频），固定 200ms 回看会把整句的开头
  // 整块丢掉。判据见 voice_hook_utterance_window.h：只对「明显快于实时写入」的段回退，
  // 实时写入的混音 / BGM 源逐字节维持旧行为。
  const int64_t forward_ms = fushi_voice_hook::UtteranceForwardMs(
      static_cast<int64_t>(ts_ms), static_cast<int64_t>(end_ts_ms));
  // 选定源的段（按提交顺序）喂给下界推算：valid 本身就是 seq 升序。
  std::vector<fushi_voice_hook::UtteranceClipTiming> timings;
  timings.reserve(valid.size());
  for (const auto* c : valid) {
    if (filter_by_src && c->source_ptr != sel_src) {
      continue;
    }
    const uint32_t block = c->channels * (c->bits_per_sample / 8);
    const int64_t dur =
        (block == 0 || c->sample_rate == 0)
            ? 0
            : static_cast<int64_t>(static_cast<int64_t>(c->byte_len) * 1000 /
                                   (static_cast<int64_t>(block) *
                                    static_cast<int64_t>(c->sample_rate)));
    timings.push_back(fushi_voice_hook::UtteranceClipTiming{
        static_cast<int64_t>(c->timestamp_ms), dur});
  }
  const int64_t lower_ts = fushi_voice_hook::UtteranceLowerBoundMs(
      timings.data(), timings.size(), static_cast<int64_t>(ts_ms));

  std::vector<uint8_t> pcm;
  const fushi_voice_hook::VoiceClip* fmt = nullptr;
  double peak = 1.0;
  for (size_t i = 0; i < valid.size(); i++) {
    const auto* c = valid[i];
    if (filter_by_src && c->source_ptr != sel_src) {
      continue;
    }
    const int64_t d = static_cast<int64_t>(c->timestamp_ms) -
                      static_cast<int64_t>(ts_ms);
    if (static_cast<int64_t>(c->timestamp_ms) < lower_ts || d > forward_ms) {
      continue;
    }
    // 同一源中途换了格式（重建 buffer、切采样率）：拼进去会被首段的 fmt 冒充，
    // 播出来是字节级垃圾。整段跳过，宁可短一点也不给用户一段噪声（BUG-1769）。
    if (fmt != nullptr && !ClipFormatMatches(c, fmt)) {
      continue;
    }
    const double e = energies[i];
    if (e > peak) {
      peak = e;
    }
    if (ReadClipPcmLocked(h, ring, c, pcm) && fmt == nullptr) {
      fmt = c;
    }
  }
  if (fmt == nullptr || pcm.empty()) {
    return VoiceHookStatus{};
  }
  // 去首尾静音（16-bit）：阈值 = peak*0.08，帧对齐。
  if (fmt->bits_per_sample == 16 && !fmt->is_float) {
    const int16_t thr = static_cast<int16_t>(peak * 0.08);
    const int16_t* s = reinterpret_cast<const int16_t*>(pcm.data());
    const size_t n = pcm.size() / 2;
    size_t lo = 0, hi = n;
    while (lo < n && (s[lo] < 0 ? -s[lo] : s[lo]) < thr) {
      lo++;
    }
    while (hi > lo && (s[hi - 1] < 0 ? -s[hi - 1] : s[hi - 1]) < thr) {
      hi--;
    }
    const uint32_t ch = fmt->channels ? fmt->channels : 1;
    lo -= (lo % ch);  // 帧对齐
    hi -= (hi % ch);
    if (hi > lo) {
      std::vector<uint8_t> trimmed(
          pcm.begin() + static_cast<long>(lo * 2),
          pcm.begin() + static_cast<long>(hi * 2));
      pcm.swap(trimmed);
    }
  }
  out.swap(pcm);
  VoiceHookStatus s = status;
  s.sample_rate = static_cast<int>(fmt->sample_rate);
  s.channels = static_cast<int>(fmt->channels);
  s.bits_per_sample = static_cast<int>(fmt->bits_per_sample);
  s.is_float = fmt->is_float != 0;
  return s;
}

void VoiceHookReader::ListAudioTracks(uint64_t ts_ms,
                                      std::vector<VoiceTrackInfo>& out) {
  out.clear();
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  const VoiceHookStatus status = StatusFromHeaderLocked(h);
  if (!status.ok) {
    return;
  }
  const std::vector<const fushi_voice_hook::VoiceClip*> valid =
      CollectValidClipsLocked(h);
  if (valid.empty()) {
    return;
  }
  const uint8_t* ring =
      reinterpret_cast<const uint8_t*>(h) + sizeof(SharedHeader);
  // 按 source_ptr 聚合；order_index 按该源首次出现（valid 已按 seq 升序）分配。
  std::map<uint64_t, VoiceTrackInfo> tracks;
  std::map<uint64_t, uint64_t> sum_bytes;    // 段字节累计
  std::map<uint64_t, double> sum_energy_at;  // 文本时刻窗能量累计
  std::map<uint64_t, int> n_energy_at;       // 文本时刻窗**能算出能量**的段数（仅 16-bit）
  std::map<uint64_t, int> n_clips_at;        // 文本时刻窗内的段数（与位深无关，BUG-1165）
  int next_order = 0;
  for (const auto* c : valid) {
    auto it = tracks.find(c->source_ptr);
    if (it == tracks.end()) {
      VoiceTrackInfo info;
      info.source_ptr = c->source_ptr;
      info.sample_rate = static_cast<int>(c->sample_rate);
      info.channels = static_cast<int>(c->channels);
      info.bits_per_sample = static_cast<int>(c->bits_per_sample);
      info.is_float = c->is_float != 0;
      info.order_index = next_order++;
      it = tracks.emplace(c->source_ptr, info).first;
    }
    it->second.clip_count++;
    sum_bytes[c->source_ptr] += c->byte_len;
    const int64_t d =
        static_cast<int64_t>(c->timestamp_ms) - static_cast<int64_t>(ts_ms);
    if (d >= -150 && d <= 450) {
      // 先无条件计数：这条轨在这句时刻窗内**有没有出声**与能不能算能量无关（BUG-1165）。
      // BUG-1769 之后能量对 8/16/24/32-bit 与 float32 全部算得出来，`e < 0` 只剩「位深真的
      // 不认识」这一种；这条无条件计数仍然保留，作为那种情况下的兜底。
      n_clips_at[c->source_ptr]++;
      const double e = ClipEnergyLocked(h, ring, c);
      if (e >= 0) {
        sum_energy_at[c->source_ptr] += e;
        n_energy_at[c->source_ptr]++;
      }
    }
  }
  for (const auto& kv : tracks) {
    VoiceTrackInfo info = kv.second;
    if (info.clip_count > 0) {
      info.avg_bytes =
          sum_bytes[kv.first] / static_cast<uint64_t>(info.clip_count);
    }
    const int ne = n_energy_at.count(kv.first) ? n_energy_at[kv.first] : 0;
    info.avg_energy = (ne > 0) ? sum_energy_at[kv.first] / ne : -1.0;
    info.clip_count_at_cue =
        n_clips_at.count(kv.first) ? n_clips_at[kv.first] : 0;
    out.push_back(info);
  }
  // 按创建顺序返回（UI 稳定展示）。
  std::sort(out.begin(), out.end(),
            [](const VoiceTrackInfo& a, const VoiceTrackInfo& b) {
              return a.order_index < b.order_index;
            });
}

void VoiceHookReader::Close() {
  // A WebView2 CapturePreview may outlive the mapping it was requested for.
  // Retire it before closing so its callback cannot publish the old card into
  // a newly opened game session whose hit sequence restarted from 1.
  ++Pump().capture_generation;
  CompleteLookupCaptureSuppressError(VoiceHookLookupError::kCaptureCancelled);
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  CloseLocked(st);
}

// ══ v15 游戏内查词通道 ═════════════════════════════════════════════════════════

const char* VoiceHookLookupErrorToken(VoiceHookLookupError error) {
  switch (error) {
    case VoiceHookLookupError::kNone:
      return "none";
    case VoiceHookLookupError::kNotOpen:
      return "not_open";
    case VoiceHookLookupError::kNoRegion:
      return "no_lookup_region";
    case VoiceHookLookupError::kNotEnabled:
      return "lookup_disabled";
    case VoiceHookLookupError::kNoCaptureSource:
      return "no_capture_source";
    case VoiceHookLookupError::kCaptureFailed:
      return "capture_failed";
    case VoiceHookLookupError::kCaptureCancelled:
      return "capture_cancelled";
    case VoiceHookLookupError::kInputFailed:
      return "input_failed";
    case VoiceHookLookupError::kCaptureSuppressBusy:
      return "capture_suppress_busy";
    case VoiceHookLookupError::kCaptureSuppressTimeout:
      return "capture_suppress_timeout";
    case VoiceHookLookupError::kFrameRejected:
      return "frame_rejected";
    case VoiceHookLookupError::kControlRejected:
      return "control_rejected";
    case VoiceHookLookupError::kGeometrySnapshotConflicted:
      return "geometry_snapshot_conflicted";
  }
  return "unknown";
}

void VoiceHookReader::AttachLookupChannel(flutter::BinaryMessenger* messenger) {
  if (messenger == nullptr) {
    DetachLookupChannel();
    return;
  }
  LookupPumpState& pump = Pump();
  EnsureLookupPumpWindow();
  // 🔴 只建对象、**不** SetMethodCallHandler：同名通道在 messenger 里只有一个
  // handler 槽位，注册就顶掉 flutter_window 的 gal_hook_text 处理器，浮窗的
  // show/hide/updateText 会一起失效。Dart→runner 那半边走 TryHandleLookupMethodCall。
  pump.channel = std::make_unique<LookupChannel>(
      messenger, kGalHookTextChannel,
      &flutter::StandardMethodCodec::GetInstance());
}

void VoiceHookReader::DetachLookupChannel() {
  LookupPumpState& pump = Pump();
  CompleteLookupCaptureSuppressError(VoiceHookLookupError::kCaptureCancelled);
  StopLookupPump();
  // 同上：从没注册过 handler，所以这里也不能注销（注销会把 flutter_window 那份
  // 一起清掉）。只丢自己的通道对象。
  pump.channel.reset();
  pump.direct_presenter = nullptr;
  pump.capture = nullptr;
  pump.input_sink = nullptr;
  ++pump.capture_generation;
  if (pump.hwnd != nullptr) {
    DestroyWindow(pump.hwnd);
    pump.hwnd = nullptr;
  }
}

bool VoiceHookReader::TryHandleLookupMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>& result) {
  return HandleLookupCall(call, result);
}

void VoiceHookReader::SetLookupDirectPresenter(
    LookupDirectPresenter presenter) {
  Pump().direct_presenter = std::move(presenter);
}

void VoiceHookReader::SetLookupCaptureRequest(LookupCaptureRequest request) {
  Pump().capture = std::move(request);
}

void VoiceHookReader::SetLookupInputSink(LookupInputSink sink) {
  Pump().input_sink = std::move(sink);
}

void VoiceHookReader::SetLookupGeometryStatusSink(
    LookupGeometryStatusSink sink) {
  LookupPumpState& pump = Pump();
  pump.geometry_status_sink = std::move(sink);
  pump.has_last_geometry_status = false;
}

bool VoiceHookReader::HasLookupChannel() {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  return LookupGateLocked(st.header, false) == VoiceHookLookupError::kNone;
}

bool VoiceHookReader::HasSession() {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  return ProtocolMatches(st.header);
}

bool VoiceHookReader::PollLookupAdmission(VoiceHookLookupAdmission* out) {
  if (out == nullptr) {
    return false;
  }
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  // 闸门是**协议匹配**，不是 HasLookupRegion：准入字段活在 SharedHeader 里，而
  // 「本引擎没做查词传感器」这条恰恰可能来自一个没有查词区的会话。用查词区当闸
  // 会把最需要说出口的那一类静音掉。
  if (!ProtocolMatches(h)) {
    return false;
  }
  uint32_t seq = 0;
  const fushi_voice_hook::LookupAdmissionReport report =
      fushi_voice_hook::ReadLookupAdmission(h, &seq);
  // primed 而且 seq 没动 = 这份快照 Dart 已经有了。**不**拿 state 做比较：hook 侧
  // 只在内容真变时推进 seq，seq 才是"变没变"的唯一真值。
  if (st.seg.lookup_admission_primed && seq == st.seg.lookup_admission_seq) {
    return false;
  }
  st.seg.lookup_admission_primed = true;
  st.seg.lookup_admission_seq = seq;
  // seq==0 时 ReadLookupAdmission 返回的就是 kLookupAdmissionUnknown + 空摘要，
  // 原样往上报——"还不知道"是一个必须能表达的状态，绝不在这里替它猜一个。
  out->state = report.state;
  out->executable_sha256 = report.executable_sha256;
  return true;
}

VoiceHookLookupError VoiceHookReader::PeekLookupGate(bool require_enabled) {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  return LookupGateLocked(st.header, require_enabled);
}

VoiceHookLookupError VoiceHookReader::SetLookupEnabled(bool enabled) {
  {
    ReaderState& st = State();
    std::lock_guard<std::mutex> lock(st.mutex);
    SharedHeader* h = st.header;
    // 意图先记，且**在闸门之前**记：用户可以在游戏还没起来时就打开开关，此时没有段、
    // 写不进去，但这依然是一个有效意图——等 Open 拿到段时按它重放。把它记在闸门后面
    // 就等于「开关只在游戏已经在跑时才算数」，而那正是用户最容易踩的顺序。
    st.lookup_enabled_desired = enabled;
    const VoiceHookLookupError gate = LookupGateLocked(h, false);
    if (gate != VoiceHookLookupError::kNone) {
      return gate;
    }
    const bool was_enabled =
        InterlockedCompareExchange(
            reinterpret_cast<volatile LONG*>(&h->lookup_enabled), 0, 0) != 0;
    InterlockedExchange(reinterpret_cast<volatile LONG*>(&h->lookup_enabled),
                        enabled ? 1 : 0);
    if (enabled && !was_enabled) {
      // 只在真正的 false -> true 边沿重新对齐游标。active 会话会重放 enable 意图
      // 以覆盖 mapping 换代；若每次幂等 true 都重置，同一拍刚写入、尚未被 16ms
      // pump 读取的 wheel/click 会被当成“旧输入”永久吞掉。新 mapping 的初始对齐由
      // Open() 自己完成，不依赖这里的幂等调用。
      ResetLookupCursorsLocked(st, h);
    }
  }
  // SetTimer/KillTimer 在锁外：它们要进内核，没理由在持锁时做。关掉查词**不停泵**，
  // 只降到慢拍——准入还得继续报（会话没了泵会在下一拍自己停）。
  SyncLookupPump();
  return VoiceHookLookupError::kNone;
}

VoiceHookLookupError VoiceHookReader::SetLookupGeometryAdmission(
    uint32_t mode, bool attached_ready, bool native_input_allowed,
    uint32_t* request_seq, uint32_t* applied_seq) {
  if (request_seq != nullptr) *request_seq = 0;
  if (applied_seq != nullptr) *applied_seq = 0;
  if (!fushi_voice_hook::IsLookupGeometryAdmissionMode(mode)) {
    return VoiceHookLookupError::kControlRejected;
  }
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  // Persist before the mapping gate for the same reason as lookup_enabled:
  // Open() is the only layer that can replay intent into a replacement map.
  st.lookup_geometry_admission_mode_desired = mode;
  st.lookup_geometry_attached_ready_desired = attached_ready;
  // A positive input edge is safe to replay only after it was published to a
  // live mapping. A not_open request must not arm the replacement mapping
  // before Dart has reopened its local route. Negative edges always revoke any
  // prior replayable permission immediately.
  st.lookup_native_input_allowed_desired = false;
  SharedHeader* h = st.header;
  const VoiceHookLookupError gate = LookupGateLocked(h, false);
  if (gate != VoiceHookLookupError::kNone) return gate;
  const uint32_t published =
      fushi_voice_hook::PublishLookupGeometryAdmission(
          h, mode, attached_ready, native_input_allowed);
  if (published == 0) return VoiceHookLookupError::kControlRejected;
  st.lookup_native_input_allowed_desired = native_input_allowed;
  if (request_seq != nullptr) *request_seq = published;
  if (applied_seq != nullptr) {
    *applied_seq = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_geometry_admission_applied_seq);
  }
  return VoiceHookLookupError::kNone;
}

bool VoiceHookReader::TrySolveAndPublishLookupLayerOrigin(HWND game) {
  if (game == nullptr || !IsWindow(game)) return false;
  RECT client{};
  if (!GetClientRect(game, &client)) return false;
  const int32_t client_w = client.right - client.left;
  const int32_t client_h = client.bottom - client.top;
  if (client_w <= 0 || client_h <= 0) return false;

  fushi_voice_hook::LookupLayerLineSnapshot line;
  {
    ReaderState& st = State();
    std::lock_guard<std::mutex> lock(st.mutex);
    if (st.header == nullptr) return false;
    if (st.seg.layer_origin_solved_client_w == client_w &&
        st.seg.layer_origin_solved_client_h == client_h) {
      return false;  // 这个尺寸已经解过，origin 是常量，不必重解
    }
    line = fushi_voice_hook::ReadLookupLayerLine(st.header);
  }
  if (!line.valid) return false;

  // 抓帧与像素分析在锁外做：它要几十毫秒，不能占着共享内存的锁。
  const LayerOriginSolveResult solved = SolveLookupLayerOrigin(
      game, line.left, line.top, line.right, line.bottom, line.design_w,
      line.design_h, line.glyph_count);
  if (!solved.ok) return false;

  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  if (st.header == nullptr) return false;
  // 抓帧期间注入侧可能换了行；换了就这轮作废，下一拍用新行重解。
  const fushi_voice_hook::LookupLayerLineSnapshot now =
      fushi_voice_hook::ReadLookupLayerLine(st.header);
  if (!now.valid || now.seq != line.seq) return false;
  if (!fushi_voice_hook::PublishLookupLayerOrigin(st.header, solved.origin_x,
                                                  solved.origin_y)) {
    return false;
  }
  st.seg.layer_origin_solved_client_w = client_w;
  st.seg.layer_origin_solved_client_h = client_h;
  return true;
}

bool VoiceHookReader::PrepareLookupShieldTarget(HWND target) {
  if (target == nullptr || !IsWindow(target)) return false;
  DWORD target_pid = 0;
  if (GetWindowThreadProcessId(target, &target_pid) == 0 || target_pid == 0) {
    return false;
  }
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  if (LookupGateLocked(st.header, false) != VoiceHookLookupError::kNone ||
      target_pid != st.pid) {
    if (st.seg.lookup_shield_prevalidated_target == target) {
      st.seg.lookup_shield_prevalidated_target = nullptr;
    }
    return false;
  }
  st.seg.lookup_shield_prevalidated_target = target;
  return true;
}

uint32_t VoiceHookReader::TryPublishLookupShieldTransaction(
    uint32_t owner_kind, HWND target, uint64_t transaction_id,
    uint32_t active_buttons, bool allow_risk) {
  if (target == nullptr || transaction_id == 0 ||
      owner_kind != fushi_voice_hook::kLookupShieldOwnerAttachedGlyph ||
      (active_buttons & ~fushi_voice_hook::kLookupShieldButtonLeft) != 0) {
    return 0;
  }
  ReaderState& st = State();
  std::unique_lock<std::mutex> lock(st.mutex, std::try_to_lock);
  if (!lock.owns_lock() || st.seg.lookup_shield_prevalidated_target != target ||
      LookupGateLocked(st.header, false) != VoiceHookLookupError::kNone ||
      !AttachedGeometryProviderOwns(st.header)) {
    return 0;
  }
  // GeometryProviderRegistry uses the same request writer bit as its switch
  // fence. If ownership changes after the check above, exactly one side wins
  // the CAS below: either this down becomes visible first and pins attached
  // through its tail, or the callback fails open after the registry switches.
  return TryPublishLookupShieldRequestOnce(
      st.header, owner_kind,
      static_cast<uint64_t>(reinterpret_cast<uintptr_t>(target)),
      transaction_id, active_buttons, allow_risk);
}

uint32_t VoiceHookReader::PublishLookupShieldTransaction(
    uint32_t owner_kind, HWND target, uint64_t transaction_id,
    uint32_t active_buttons, bool allow_risk) {
  if (target == nullptr || transaction_id == 0) return 0;
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  SharedHeader* h = st.header;
  if (LookupGateLocked(h, false) != VoiceHookLookupError::kNone) return 0;
  DWORD target_pid = 0;
  const bool live_target =
      IsWindow(target) &&
      GetWindowThreadProcessId(target, &target_pid) != 0 &&
      target_pid != 0 && target_pid == st.pid;
  if (!live_target) {
    // A destroyed target must not prevent the owner from publishing the
    // matching release.  Accept only the exact in-flight transaction; a new
    // down against a dead/foreign HWND still fails closed.
    const fushi_voice_hook::LookupShieldRequestSnapshot current =
        fushi_voice_hook::ReadLookupShieldRequest(h);
    const uint64_t raw_target =
        static_cast<uint64_t>(reinterpret_cast<uintptr_t>(target));
    if (active_buttons != 0 || !current.valid ||
        current.owner_kind != owner_kind ||
        current.target_hwnd != raw_target ||
        current.transaction_id != transaction_id) {
      return 0;
    }
  }
  switch (owner_kind) {
    case fushi_voice_hook::kLookupShieldOwnerNativeGlyph:
    case fushi_voice_hook::kLookupShieldOwnerAttachedGlyph:
    case fushi_voice_hook::kLookupShieldOwnerPopup:
    case fushi_voice_hook::kLookupShieldOwnerDismiss:
      break;
    default:
      return 0;
  }
  // 首期只拥有裸左击。拒绝（而不是掩掉）其它位，避免调用方误以为右键/滚轮也受保护。
  if ((active_buttons & ~fushi_voice_hook::kLookupShieldButtonLeft) != 0) {
    return 0;
  }
  return fushi_voice_hook::PublishLookupShieldRequest(
      h, owner_kind, static_cast<uint64_t>(reinterpret_cast<uintptr_t>(target)),
      transaction_id, active_buttons, allow_risk);
}

namespace {
// 映射寿命锁的共享端（见 ReaderState::mapping_lifetime）。只在 Open / Close 正在
// 进行时拿不到；拿到期间 st.header 不会被解除映射。
class MappingLifetimeShared {
 public:
  explicit MappingLifetimeShared(ReaderState& st)
      : lock_(&st.mapping_lifetime),
        owned_(TryAcquireSRWLockShared(lock_) != FALSE) {}
  ~MappingLifetimeShared() {
    if (owned_) ReleaseSRWLockShared(lock_);
  }
  MappingLifetimeShared(const MappingLifetimeShared&) = delete;
  MappingLifetimeShared& operator=(const MappingLifetimeShared&) = delete;
  bool owned() const { return owned_; }

 private:
  SRWLOCK* lock_;
  bool owned_;
};
}  // namespace

uint32_t VoiceHookReader::TryPublishOverlayClickShieldTransaction(
    HWND game, uint64_t transaction_id, bool down) {
  if (game == nullptr || transaction_id == 0) return 0;
  ReaderState& st = State();
  // 不拿 [mutex]：见 ReaderState::mapping_lifetime（左键偶发穿透的根因）。
  MappingLifetimeShared mapping(st);
  if (!mapping.owned() ||
      LookupGateLocked(st.header, false) != VoiceHookLookupError::kNone) {
    return 0;
  }
  // 与 attached 快路同一纪律：回调里不做任何 HWND 查询。|game| 由登记点在窗口线程
  // 按会话 pid 解出（FindProcessClientWindow 只会返回该 pid 的窗口）；它若在按住
  // 期间死掉，注入侧按 invalid target 判 fail-open，这里发了也只是空转一代。
  return TryPublishLookupShieldRequestOnce(
      st.header, fushi_voice_hook::kLookupShieldOwnerPopup,
      static_cast<uint64_t>(reinterpret_cast<uintptr_t>(game)),
      transaction_id,
      down ? fushi_voice_hook::kLookupShieldButtonLeft : 0u, false);
}

uint32_t VoiceHookReader::TryClearCompletedOverlayClickShieldTransaction(
    HWND game, uint64_t completed_transaction_id) {
  if (game == nullptr || completed_transaction_id == 0) return 0;
  ReaderState& st = State();
  MappingLifetimeShared mapping(st);
  if (!mapping.owned() ||
      LookupGateLocked(st.header, false) != VoiceHookLookupError::kNone) {
    return 0;
  }
  const fushi_voice_hook::LookupShieldRequestSnapshot stable =
      fushi_voice_hook::ReadLookupShieldRequest(st.header);
  if (!stable.valid ||
      stable.owner_kind != fushi_voice_hook::kLookupShieldOwnerPopup ||
      stable.transaction_id != completed_transaction_id ||
      stable.active_buttons != 0) {
    return 0;
  }
  return TryPublishLookupShieldRequestOnce(
      st.header, fushi_voice_hook::kLookupShieldOwnerPopup,
      static_cast<uint64_t>(reinterpret_cast<uintptr_t>(game)),
      /*transaction_id=*/0, /*active_buttons=*/0u, false, stable.seq);
}

bool VoiceHookReader::OverlayClickShieldTransactionOrphaned(
    HWND game, uint64_t transaction_id) {
  if (game == nullptr || transaction_id == 0) return true;
  ReaderState& st = State();
  MappingLifetimeShared mapping(st);
  if (!mapping.owned()) return false;
  if (LookupGateLocked(st.header, false) != VoiceHookLookupError::kNone) {
    return true;
  }
  const fushi_voice_hook::LookupShieldRequestSnapshot stable =
      fushi_voice_hook::ReadLookupShieldRequest(st.header);
  // 写入中：读不到稳定快照，下次再问。
  if (!stable.valid) return false;
  return stable.owner_kind != fushi_voice_hook::kLookupShieldOwnerPopup ||
         stable.transaction_id != transaction_id;
}

VoiceHookLookupShieldStatus VoiceHookReader::LookupShieldStatus() {
  VoiceHookLookupShieldStatus out;
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  out.error = LookupGateLocked(h, false);
  if (out.error != VoiceHookLookupError::kNone) return out;
  const fushi_voice_hook::LookupShieldRequestSnapshot request =
      fushi_voice_hook::ReadLookupShieldRequest(h);
  if (!request.valid) {
    // v19 mapping is valid but no transaction has ever been published.  This
    // is the defined unknown/idle state, not a channel failure.
    return out;
  }
  out.request_seq = request.seq;
  out.owner_kind = request.owner_kind;
  out.target_hwnd = request.target_hwnd;
  out.transaction_id = request.transaction_id;
  out.active_buttons = request.active_buttons;
  out.allow_risk = request.allow_risk;
  // Status publication writes payload first and applied_seq last.  Read the
  // sequence on both sides so a racing hook update cannot splice masks from a
  // different request into this snapshot.
  for (int attempt = 0; attempt < 4; ++attempt) {
    const uint32_t before = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_shield_applied_seq);
    const uint32_t required = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_shield_required_mask);
    const uint32_t ready = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_shield_ready_mask);
    const uint32_t observed = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_shield_observed_mask);
    const uint32_t fault = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_shield_fault_mask);
    const uint32_t flags = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_shield_status_flags);
    MemoryBarrier();
    const uint32_t after = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_shield_applied_seq);
    if (before != after) continue;
    out.applied_seq = after;
    out.required_mask = required;
    out.ready_mask = ready;
    out.observed_mask = observed;
    out.fault_mask = fault;
    out.status_flags = flags;
    break;
  }
  return out;
}


uint32_t VoiceHookReader::PublishGameStreamInput(
    HWND target, uint64_t transaction_id, uint32_t active_buttons,
    uint64_t deadline_tick_ms) {
  if (target == nullptr || transaction_id == 0 || deadline_tick_ms == 0 ||
      (active_buttons & ~fushi_voice_hook::kGameStreamInputButtonMask) != 0) {
    return 0;
  }
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  SharedHeader* h = st.header;
  if (!ProtocolMatches(h)) return 0;
  DWORD target_pid = 0;
  const bool live_target =
      IsWindow(target) &&
      GetWindowThreadProcessId(target, &target_pid) != 0 &&
      target_pid != 0 && target_pid == st.pid;
  if (!live_target) {
    const fushi_voice_hook::GameStreamInputRequestSnapshot current =
        fushi_voice_hook::ReadGameStreamInputRequest(h);
    const uint64_t raw_target =
        static_cast<uint64_t>(reinterpret_cast<uintptr_t>(target));
    if (active_buttons != 0 || !current.valid ||
        current.target_hwnd != raw_target ||
        current.transaction_id != transaction_id) {
      return 0;
    }
  }
  return fushi_voice_hook::PublishGameStreamInputRequest(
      h, static_cast<uint64_t>(reinterpret_cast<uintptr_t>(target)),
      transaction_id, active_buttons, deadline_tick_ms);
}

VoiceHookGameStreamInputStatus VoiceHookReader::GameStreamInputStatus() {
  VoiceHookGameStreamInputStatus out;
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  if (!ProtocolMatches(h)) {
    out.error = VoiceHookLookupError::kNotOpen;
    return out;
  }
  const fushi_voice_hook::GameStreamInputRequestSnapshot request =
      fushi_voice_hook::ReadGameStreamInputRequest(h);
  if (!request.valid) return out;
  out.request_seq = request.seq;
  out.target_hwnd = request.target_hwnd;
  out.transaction_id = request.transaction_id;
  out.deadline_tick_ms = request.deadline_tick_ms;
  out.active_buttons = request.active_buttons;
  for (int attempt = 0; attempt < 4; ++attempt) {
    const uint32_t before = fushi_voice_hook::AtomicLoadShared32(
        &h->game_stream_input_status_seq);
    if ((before & fushi_voice_hook::kGameStreamInputRequestWriteInProgress) !=
        0) {
      continue;
    }
    const uint32_t applied = fushi_voice_hook::AtomicLoadShared32(
        &h->game_stream_input_applied_seq);
    const uint32_t status = fushi_voice_hook::AtomicLoadShared32(
        &h->game_stream_input_status);
    const uint32_t observed = fushi_voice_hook::AtomicLoadShared32(
        &h->game_stream_input_observed_buttons);
    MemoryBarrier();
    const uint32_t after = fushi_voice_hook::AtomicLoadShared32(
        &h->game_stream_input_status_seq);
    if (before == 0 || before != after || applied != request.seq) {
      continue;
    }
    out.applied_seq = applied;
    out.status = status;
    out.observed_buttons = observed;
    break;
  }
  return out;
}

VoiceHookLookupGeometryStatus VoiceHookReader::LookupGeometryStatus() {
  VoiceHookLookupGeometryStatus out;
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  out.error = LookupGateLocked(h, false);
  if (out.error != VoiceHookLookupError::kNone) return out;
  lookup_geometry_snapshot::Identity identity;
  const bool sampled = lookup_geometry_snapshot::TryRead([h]() {
    lookup_geometry_snapshot::Identity sample;
    sample.generation = fushi_voice_hook::AtomicLoadPreview64(
        &h->lookup_geometry_generation);
    sample.provider_kind = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_geometry_active_kind);
    sample.provider_id = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_geometry_active_id);
    sample.provider_status = fushi_voice_hook::AtomicLoadShared32(
        &h->lookup_geometry_status);
    sample.text_generation = fushi_voice_hook::AtomicLoadPreview64(
        &h->lookup_geometry_text_generation);
    MemoryBarrier();
    return sample;
  }, &identity);
  if (!sampled) {
    out.error = VoiceHookLookupError::kGeometrySnapshotConflicted;
    return out;
  }
  out.provider_kind = identity.provider_kind;
  out.provider_id = identity.provider_id;
  out.provider_status = identity.provider_status;
  out.generation = identity.generation;
  out.text_generation = identity.text_generation;
  // Diagnostic bits may change on any input/render callback. They do not
  // invalidate an otherwise coherent provider ownership snapshot.
  out.lookup_diag = fushi_voice_hook::AtomicLoadShared32(&h->lookup_diag);
  return out;
}

bool VoiceHookReader::PollLookupHit(VoiceHookLookupHit* out) {
  if (out == nullptr) {
    return false;
  }
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  if (LookupGateLocked(h, false) != VoiceHookLookupError::kNone) {
    return false;
  }
  const uint64_t count =
      fushi_voice_hook::AtomicLoadPreview64(&h->lookup_hit_count);
  if (count == st.seg.lookup_hit_count) {
    return false;  // 计数没动 = 没有新命中，连槽都不必读
  }
  // 注意：**读成功之前绝不推进 st.seg.lookup_hit_count**。在这里先推进，一旦下面的
  // 撕裂重试用尽就等于把这条 hit 永久吞掉——下一拍会因为"计数没动"直接返回，
  // 用户点了字幕却什么都没发生，且没有任何痕迹。
  const fushi_voice_hook::LookupHitSlot* slot =
      fushi_voice_hook::LookupHitOf(h);
  if (slot == nullptr) {
    return false;
  }
  // 单槽 latest-wins：写者随时可能在我们读 payload 的中途发布下一条。读完复查 seq，
  // 变了就整条重读——手上那份可能是两次命中的拼接（前半行 A、后半行 B），拿去查词
  // 会得到一个谁都没说过的句子。四次仍不稳定就放弃，下一拍再来（16ms 后）。
  for (int attempt = 0; attempt < 4; attempt++) {
    const uint64_t active_geometry_before =
        fushi_voice_hook::AtomicLoadPreview64(
            &h->lookup_geometry_generation);
    const uint64_t seq = fushi_voice_hook::AtomicLoadPreview64(&slot->seq);
    if (seq == 0 || seq <= st.seg.lookup_hit_seq) {
      // 计数动了但 seq 没前进：注入侧的重复发布，不是新命中。这条路径上推进计数
      // 是安全的（没有待读的东西），省掉后面每一拍的无效重扫。
      st.seg.lookup_hit_count = count;
      return false;
    }
    VoiceHookLookupHit hit;
    hit.seq = seq;
    hit.provider_kind = slot->provider_kind;
    hit.provider_id = slot->provider_id;
    hit.char_index = slot->char_index;
    hit.source_length = slot->source_length;
    hit.char_count = slot->char_count;
    hit.text_generation = slot->text_generation;
    hit.geometry_generation = slot->geometry_generation;
    hit.coordinate_space = slot->coordinate_space;
    hit.writing_mode = slot->writing_mode;
    hit.glyph_x = slot->glyph_x;
    hit.glyph_y = slot->glyph_y;
    hit.glyph_w = slot->glyph_w;
    hit.glyph_h = slot->glyph_h;
    hit.view_w = slot->view_w;
    hit.view_h = slot->view_h;
    hit.submit = (slot->flags & fushi_voice_hook::kLookupHitFlagSubmit) != 0;
    hit.publish_qpc_us = slot->publish_qpc_us;
    const uint32_t line_bytes = slot->line_bytes;
    if (line_bytes == 0 || line_bytes > fushi_voice_hook::kLookupLineBytes) {
      continue;
    }
    hit.line_utf8.assign(reinterpret_cast<const char*>(slot->line_utf8),
                         line_bytes);
    const bool source_span_valid =
        lookup_hit_validation::ValidateUtf8SourceSpan(
            slot->line_utf8, line_bytes, hit.char_count, hit.char_index,
            hit.source_length);
    const bool provider_pair_valid =
        lookup_hit_validation::IsProductionProviderPair(hit.provider_kind,
                                                        hit.provider_id);
    const bool geometry_valid = lookup_hit_validation::IsGeometryRectSane(
        hit.glyph_x, hit.glyph_y, hit.glyph_w, hit.glyph_h, hit.view_w,
        hit.view_h);
    const uint64_t active_geometry_after =
        fushi_voice_hook::AtomicLoadPreview64(
            &h->lookup_geometry_generation);
    if (fushi_voice_hook::AtomicLoadPreview64(&slot->seq) != seq ||
        active_geometry_before == 0 ||
        active_geometry_before != active_geometry_after ||
        hit.geometry_generation != active_geometry_after ||
        hit.text_generation != fushi_voice_hook::AtomicLoadPreview64(
                                   &h->lookup_geometry_text_generation) ||
        hit.provider_kind != fushi_voice_hook::AtomicLoadShared32(
                                 &h->lookup_geometry_active_kind) ||
        hit.provider_id != fushi_voice_hook::AtomicLoadShared32(
                               &h->lookup_geometry_active_id) ||
        fushi_voice_hook::AtomicLoadShared32(&h->lookup_geometry_status) !=
            fushi_voice_hook::kLookupGeometryStatusActive ||
        !provider_pair_valid || !source_span_valid || !geometry_valid ||
        !fushi_voice_hook::IsLookupCardCoordinateSpaceResolved(
            hit.coordinate_space) ||
        hit.writing_mode != fushi_voice_hook::kLookupWritingModeHorizontal ||
        hit.text_generation == 0 || hit.geometry_generation == 0) {
      continue;
    }
    st.seg.lookup_hit_count = count;
    st.seg.lookup_hit_seq = seq;
    *out = std::move(hit);
    return true;
  }
  return false;  // 四次都撞上写者：游标原地不动，下一拍（16ms 后）重来
}

void VoiceHookReader::PollLookupInputs(
    std::vector<VoiceHookLookupInput>& out) {
  out.clear();
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  if (LookupGateLocked(h, false) != VoiceHookLookupError::kNone) {
    return;
  }
  const uint64_t count =
      fushi_voice_hook::AtomicLoadPreview64(&h->lookup_input_count);
  if (count <= st.seg.lookup_input_seq) {
    return;
  }
  const uint32_t slots = h->lookup_input_slot_count;
  const fushi_voice_hook::LookupInputSlot* base =
      fushi_voice_hook::LookupInputsOf(h);
  if (slots == 0 || base == nullptr) {
    return;
  }
  uint64_t from = st.seg.lookup_input_seq;
  if (count - from > slots) {
    // 落后超过一整圈：中间那段已被覆盖。**不补**——补出来的是别的事件的残骸，
    // 把它当成鼠标轨迹喂进 WebView2 只会让卡片乱跳。直接跳到还活着的最旧一条。
    from = count - slots;
  }
  for (uint64_t seq = from + 1; seq <= count; seq++) {
    const fushi_voice_hook::LookupInputSlot& slot =
        base[static_cast<size_t>((seq - 1) % slots)];
    if (fushi_voice_hook::AtomicLoadPreview64(&slot.seq) != seq) {
      continue;  // 半写槽或刚被下一圈覆盖
    }
    VoiceHookLookupInput input;
    input.seq = seq;
    input.x = slot.x;
    input.y = slot.y;
    input.kind = slot.kind;
    input.wheel = slot.wheel;
    input.keys = slot.keys;
    // 复查：读 payload 期间写者绕回来覆盖了这一槽，本条作废（同 hit 的纪律）。
    if (fushi_voice_hook::AtomicLoadPreview64(&slot.seq) != seq) {
      continue;
    }
    out.push_back(input);
  }
  st.seg.lookup_input_seq = count;
}

VoiceHookLookupWriteResult VoiceHookReader::WriteLookupFrame(
    const VoiceHookLookupPresent& meta, const uint8_t* bgra, uint32_t width,
    uint32_t height, uint32_t pitch) {
  VoiceHookLookupWriteResult out;
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  SharedHeader* h = st.header;
  out.error = LookupGateLocked(h, true);
  if (out.error != VoiceHookLookupError::kNone) {
    return out;
  }
  if (bgra == nullptr || width == 0 || height == 0 ||
      pitch < static_cast<uint64_t>(width) * 4u) {
    out.error = VoiceHookLookupError::kFrameRejected;
    return out;
  }
  const uint32_t budget = h->lookup_bitmap_bytes;
  if (pitch == 0 || pitch > budget) {
    // 一行都放不下：卡片宽得离谱（或 pitch 本身是坏值）。这不是"裁一裁就能投"的
    // 情形，裁行只会得到一张宽度错的图。
    out.error = VoiceHookLookupError::kFrameRejected;
    return out;
  }
  // 字节预算按**行**裁：位图是行优先的，裁尾部若干行既不改宽度也不动 pitch，
  // 是唯一不需要重排像素的钳制方式。裁过就一定要让上层知道（out.clamped）——
  // 静默投一张缺下半截的卡片，症状是"玄学缺字"，谁也查不出原因。
  uint32_t rows = height;
  const uint32_t max_rows = budget / pitch;
  if (rows > max_rows) {
    rows = max_rows;
    out.clamped = true;
  }
  if (rows == 0) {
    out.error = VoiceHookLookupError::kFrameRejected;
    return out;
  }
  // 🔴 槽下标是契约的一部分：元数据槽与像素块**同用** seq % lookup_frame_count
  // （voice_hook_ipc.h 的 LookupFrame 注释）。注入侧按这个下标读两边，用自己的轮转
  // 计数器放元数据就会全量拒帧——而"卡片永远不出现"与"host 压根没投帧"完全同形，
  // 真机上分不开。所以这里只算**一个** index，两处共用。
  // 下标用**发布序**（不是 hit seq）：同一次 hit 可能先 present 再 dismiss，用 hit seq
  // 算下标会让这两帧落进同一个槽、后者覆盖前者，双缓冲直接失效。
  const uint64_t publish_seq = ++st.lookup_publish_seq;
  const uint32_t index =
      static_cast<uint32_t>(publish_seq % h->lookup_frame_count);
  fushi_voice_hook::LookupFrame* frame =
      fushi_voice_hook::LookupFrameAt(h, index);
  uint8_t* dst = fushi_voice_hook::LookupBitmapAt(h, index);
  if (frame == nullptr || dst == nullptr) {
    out.error = VoiceHookLookupError::kNoRegion;
    return out;
  }
  // 先在**本地**组装并过 IsLookupFrameSane，再决定要不要动共享内存。反过来（先写
  // 进去再判断）等于把一张不合契约的帧短暂暴露给注入侧，而它那边正拿着 ready 位轮询。
  fushi_voice_hook::LookupFrame staged = {};
  staged.seq = publish_seq;   // 发布序：注入侧据此判新/去重/算槽
  staged.hit_seq = meta.seq;  // 这帧回应哪次 hit：注入侧据此判是否已被更新命中作废
  staged.flags = 0;
  staged.width = width;
  staged.height = rows;
  staged.pitch = pitch;
  staged.anchor_x = meta.anchor_x;
  staged.anchor_y = meta.anchor_y;
  staged.highlight_start = meta.highlight_start;
  staged.highlight_len = meta.highlight_len;
  staged.byte_len = pitch * rows;
  staged.ready = 1;
  if (!fushi_voice_hook::IsLookupFrameSane(h, &staged)) {
    out.error = VoiceHookLookupError::kFrameRejected;
    return out;
  }
  // ① ready=0：注入侧看到 0 就不拷这块缓冲，后面的像素写入不会被读到半截。
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 0);
  // ② 像素。
  memcpy(dst, bgra, staged.byte_len);
  // ③ 元数据（seq 之外）。
  frame->width = staged.width;
  frame->height = staged.height;
  frame->pitch = staged.pitch;
  frame->anchor_x = staged.anchor_x;
  frame->anchor_y = staged.anchor_y;
  frame->highlight_start = staged.highlight_start;
  frame->highlight_len = staged.highlight_len;
  frame->byte_len = staged.byte_len;
  frame->hit_seq = staged.hit_seq;
  frame->flags = staged.flags;
  frame->reserved = 0;
  frame->reserved2 = 0;
  // ④ seq：Interlocked，x86 上 64 位普通写会被拆成两次 32 位写而撕裂。
  fushi_voice_hook::AtomicStorePreview64(&frame->seq, publish_seq);
  // ⑤ ready=1 **最后**写：Interlocked 是全栅栏，把 ①-④ 一次性对注入侧公开。
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 1);
  // ⑥ 帧计数（注入侧/诊断据此判"有没有新帧"）。
  InterlockedIncrement64(
      reinterpret_cast<volatile LONGLONG*>(&h->lookup_frame_count_written));
  out.width = width;
  out.height = rows;
  out.pitch = pitch;
  return out;
}

VoiceHookLookupError VoiceHookReader::WriteLookupDirectSurface(
    const VoiceHookLookupPresent& meta) {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  SharedHeader* h = st.header;
  const VoiceHookLookupError gate = LookupGateLocked(h, true);
  if (gate != VoiceHookLookupError::kNone) {
    return gate;
  }
  // 与收卡同构的"无像素帧"，区别只在 flags 与它带着的高亮区间。
  const uint64_t publish_seq = ++st.lookup_publish_seq;
  const uint32_t index =
      static_cast<uint32_t>(publish_seq % h->lookup_frame_count);
  fushi_voice_hook::LookupFrame* frame =
      fushi_voice_hook::LookupFrameAt(h, index);
  if (frame == nullptr) {
    return VoiceHookLookupError::kNoRegion;
  }
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 0);
  frame->width = 0;
  frame->height = 0;
  frame->pitch = 0;
  frame->anchor_x = meta.anchor_x;
  frame->anchor_y = meta.anchor_y;
  frame->highlight_start = meta.highlight_start;
  frame->highlight_len = meta.highlight_len;
  frame->byte_len = 0;
  frame->hit_seq = meta.seq;
  frame->flags = fushi_voice_hook::kLookupFrameDirectSurface;
  frame->reserved = 0;
  frame->reserved2 = 0;
  fushi_voice_hook::AtomicStorePreview64(&frame->seq, publish_seq);
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 1);
  InterlockedIncrement64(
      reinterpret_cast<volatile LONGLONG*>(&h->lookup_frame_count_written));
  return VoiceHookLookupError::kNone;
}

VoiceHookLookupError VoiceHookReader::WriteLookupDismiss(uint64_t seq) {
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  SharedHeader* h = st.header;
  // require_enabled=false：收卡这条路在开关已经被关掉之后仍然必须走得通，否则
  // "关掉游戏内查词"会把最后一张卡片永久留在游戏画面上。
  const VoiceHookLookupError gate = LookupGateLocked(h, false);
  if (gate != VoiceHookLookupError::kNone) {
    return gate;
  }
  // 收卡是**普通一帧**：拿一个新的发布序，落进它自己的槽，靠 kLookupFrameDismiss 自述。
  //
  // 这里曾经是整条链上唯一不通的地方，根因是数据结构而不是漏了分支：`seq` 当时既当发布序
  // 又当"回应哪次 hit"，于是收卡帧只能复用被撤那张卡的 seq，而那个 seq 刚 present 过，
  // 被注入侧的 `seq <= presented_seq` 当陈旧帧扔掉——补 0×0 分支也救不回来，因为帧压根
  // 进不了候选。两个序号拆开之后收卡不需要任何特例。
  const uint64_t publish_seq = ++st.lookup_publish_seq;
  const uint32_t index =
      static_cast<uint32_t>(publish_seq % h->lookup_frame_count);
  fushi_voice_hook::LookupFrame* frame =
      fushi_voice_hook::LookupFrameAt(h, index);
  if (frame == nullptr) {
    return VoiceHookLookupError::kNoRegion;
  }
  // 收卡帧按定义没有像素，故不过 IsLookupFrameSane（那个函数守的是"按收到的尺寸盲拷"
  // 这条越界路径，按定义拒绝 0 宽高）。注入侧同样在 sane 校验**之前**按 flags 认掉。
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 0);
  frame->width = 0;
  frame->height = 0;
  frame->pitch = 0;
  frame->anchor_x = 0;
  frame->anchor_y = 0;
  frame->highlight_start = 0;
  frame->highlight_len = 0;
  frame->byte_len = 0;
  frame->hit_seq = seq;
  frame->flags = fushi_voice_hook::kLookupFrameDismiss;
  frame->reserved = 0;
  frame->reserved2 = 0;
  fushi_voice_hook::AtomicStorePreview64(&frame->seq, publish_seq);
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 1);
  InterlockedIncrement64(
      reinterpret_cast<volatile LONGLONG*>(&h->lookup_frame_count_written));
  return VoiceHookLookupError::kNone;
}

VoiceHookLookupPublishResult VoiceHookReader::WriteLookupCaptureSuppress(
    uint64_t seq) {
  VoiceHookLookupPublishResult out;
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  SharedHeader* h = st.header;
  // 与永久 dismiss 不同：临时抑制之后还要靠 full frame 恢复，因此要求查词消费者正在
  // 工作。lookup_enabled==0 时注入侧不会消费 suppress 帧，挂一个等待者只会超时。
  out.error = LookupGateLocked(h, true);
  if (out.error != VoiceHookLookupError::kNone) {
    return out;
  }
  if (seq == 0) {
    out.error = VoiceHookLookupError::kFrameRejected;
    return out;
  }
  const uint64_t publish_seq = ++st.lookup_publish_seq;
  const uint32_t index =
      static_cast<uint32_t>(publish_seq % h->lookup_frame_count);
  fushi_voice_hook::LookupFrame* frame =
      fushi_voice_hook::LookupFrameAt(h, index);
  if (frame == nullptr) {
    out.error = VoiceHookLookupError::kNoRegion;
    return out;
  }
  // capture-suppress 是第三种显式无像素控制帧，不能伪装成 0×0 dismiss：TJS 必须保留
  // route/submit fence，并在下一张 full frame 到来时恢复。
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 0);
  frame->width = 0;
  frame->height = 0;
  frame->pitch = 0;
  frame->anchor_x = 0;
  frame->anchor_y = 0;
  frame->highlight_start = 0;
  frame->highlight_len = 0;
  frame->byte_len = 0;
  frame->hit_seq = seq;
  frame->flags = fushi_voice_hook::kLookupFrameCaptureSuppress;
  frame->reserved = 0;
  frame->reserved2 = 0;
  fushi_voice_hook::AtomicStorePreview64(&frame->seq, publish_seq);
  InterlockedExchange(reinterpret_cast<volatile LONG*>(&frame->ready), 1);
  InterlockedIncrement64(
      reinterpret_cast<volatile LONGLONG*>(&h->lookup_frame_count_written));
  out.publish_seq = publish_seq;
  return out;
}

VoiceHookLookupError VoiceHookReader::ReadLookupFrameAppliedSeq(
    uint64_t* out) {
  if (out == nullptr) {
    return VoiceHookLookupError::kFrameRejected;
  }
  *out = 0;
  ReaderState& st = State();
  std::lock_guard<std::mutex> lock(st.mutex);
  const SharedHeader* h = st.header;
  const VoiceHookLookupError gate = LookupGateLocked(h, false);
  if (gate != VoiceHookLookupError::kNone) {
    return gate;
  }
  *out = fushi_voice_hook::AtomicLoadPreview64(
      &h->lookup_frame_applied_seq);
  return VoiceHookLookupError::kNone;
}

}  // namespace fushi
