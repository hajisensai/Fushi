#include <algorithm>
#include <ppl.h>
#include <vector>
#include <concrt.h>
#include <winerror.h>

#include "gamepad.h"
#include "utils.h"
#include <GameInput.h>
#include <iomanip>
#include <sstream>
#pragma comment(lib, "GameInput.lib")

Gamepads gamepads;

// ~Gamepads() 在进程退出路径上等 reaper 收尾的上界（BUG-2167）。reaper 被
// notify 后立刻返回，正常是毫秒级；这个值只是「绝不卡住退出」的兜底。
static constexpr DWORD kExitReaperJoinTimeoutMs = 1000;

// XInput source cadence (OnotMzNmJ-). A connected slot is read every
// kXInputPollIntervalMs (same cadence as the GameInput polling threads). An
// EMPTY slot is only re-probed every kXInputProbeIntervalMs: XInputGetState on
// a slot with nothing in it is the documented slow path, and presence is all
// it can tell us there — a controller that appears is picked up within a
// second, without any connect callback that could be lost.
static constexpr DWORD kXInputPollIntervalMs = 8;
static constexpr ULONGLONG kXInputProbeIntervalMs = 1000;
// Gamepads::xinput_stop values.
static constexpr int kXInputRun = 0;
static constexpr int kXInputStopRelease = 1;
static constexpr int kXInputStopExit = 2;

// Resolved once by Gamepads::xinput_start() (only the XInput thread calls
// them). XInput is loaded dynamically rather than linked so a missing DLL can
// never take the process down; xinput1_4.dll is in-box on every supported
// Windows, xinput9_1_0.dll is the fallback.
typedef DWORD(WINAPI* XInputGetStateFn)(DWORD user_index, XINPUT_STATE* state);
// xinput1_4.dll ordinal 108 ("XInputGetCapabilitiesEx"), undocumented but
// stable since Windows 8 and what SDL uses to learn a slot's USB vendor /
// product id. Needed to tell which GameInput entry is the same controller.
struct XInputCapabilitiesEx {
  XINPUT_CAPABILITIES capabilities;
  WORD vendor_id;
  WORD product_id;
  WORD product_version;
  WORD reserved0;
  DWORD reserved1;
};
typedef DWORD(WINAPI* XInputGetCapabilitiesExFn)(DWORD must_be_one,
                                                 DWORD user_index,
                                                 DWORD flags,
                                                 XInputCapabilitiesEx* caps);
static XInputGetStateFn g_xinput_get_state = nullptr;
static XInputGetCapabilitiesExFn g_xinput_get_capabilities_ex = nullptr;

static IGameInput* g_gameInput = nullptr;
static IGameInputDevice* g_gamepad = nullptr;

std::string get_button_name(uint32_t button) {
  switch (button) {
    case GameInputGamepadMenu:
      return "menu";
    case GameInputGamepadView:
      return "view";
    case GameInputGamepadA:
      return "a";
    case GameInputGamepadB:
      return "b";
    case GameInputGamepadX:
      return "x";
    case GameInputGamepadY:
      return "y";
    case GameInputGamepadDPadUp:
      return "dpadUp";
    case GameInputGamepadDPadDown:
      return "dpadDown";
    case GameInputGamepadDPadLeft:
      return "dpadLeft";
    case GameInputGamepadDPadRight:
      return "dpadRight";
    case GameInputGamepadLeftShoulder:
      return "leftShoulder";
    case GameInputGamepadRightShoulder:
      return "rightShoulder";
    case GameInputGamepadLeftThumbstick:
      return "leftThumbstick";
    case GameInputGamepadRightThumbstick:
      return "rightThumbstick";
  }
  return "button-" + std::to_string(button);
}

std::string AppLocalDeviceIdToString(const APP_LOCAL_DEVICE_ID& id) {
  std::ostringstream oss;
  oss << std::hex << std::setfill('0');
  for (size_t i = 0; i < APP_LOCAL_DEVICE_ID_SIZE; ++i) {
    oss << std::setw(2) << static_cast<int>(id.value[i]);
  }
  return oss.str();
}

std::list<Event> diff_states(const GameInputGamepadState& old,
                             const GameInputGamepadState& current) {
  std::time_t now = std::time(nullptr);
  int time = static_cast<int>(now);

  std::list<Event> events;
  if (old.leftThumbstickX != current.leftThumbstickX) {
    events.push_back(
        {time, "analog", "leftThumbstickX", current.leftThumbstickX});
  }
  if (old.leftThumbstickY != current.leftThumbstickY) {
    events.push_back(
        {time, "analog", "leftThumbstickY", current.leftThumbstickY});
  }
  if (old.rightThumbstickX != current.rightThumbstickX) {
    events.push_back(
        {time, "analog", "rightThumbstickX", current.rightThumbstickX});
  }
  if (old.rightThumbstickY != current.rightThumbstickY) {
    events.push_back(
        {time, "analog", "rightThumbstickY", current.rightThumbstickY});
  }
  if (old.leftTrigger != current.leftTrigger) {
    events.push_back({time, "analog", "leftTrigger", current.leftTrigger});
  }
  if (old.rightTrigger != current.rightTrigger) {
    events.push_back({time, "analog", "rightTrigger", current.rightTrigger});
  }
  if (old.buttons != current.buttons) {
    // While GameInputDeviceInfo.controllerButtonCount often gives 14,
    // if you install GameInput v3 redistributable, the reported
    // button count drops to zero. Button input is still reported.
    for (uint32_t i = 0; i < 14; ++i) {
      bool was_pressed = old.buttons & (1 << i);
      bool is_pressed = current.buttons & (1 << i);
      if (was_pressed != is_pressed) {
        double value = is_pressed ? 1.0 : 0.0;
        auto key = get_button_name(1 << i);
        events.push_back({time, "button", key, value});
      }
    }
  }
  return events;
}

bool are_states_different(const GameInputGamepadState& a,
                          const GameInputGamepadState& b) {
  return a.leftThumbstickX != b.leftThumbstickX ||
         a.leftThumbstickY != b.leftThumbstickY ||
         a.leftTrigger != b.leftTrigger ||
         a.rightThumbstickX != b.rightThumbstickX ||
         a.rightThumbstickY != b.rightThumbstickY ||
         a.rightTrigger != b.rightTrigger || a.buttons != b.buttons;
}

void Gamepads::init() {
  // OnotMzNmJ-: XInput first and unconditionally — it needs neither
  // GameInput.dll nor the GameInput service (see the XInput section in
  // gamepad.h), so Xbox-compatible controllers work even when the probe below
  // finds no GameInput at all.
  xinput_start();

  // GameInput.dll is delay-loaded (see CMakeLists.txt /DELAYLOAD): it is not
  // installed on every Windows machine (no Gaming Services / older Windows 10
  // without the GameInput redistributable), and a static import would kill the
  // whole process at load time before main() runs (TODO-1223). Probe for the
  // DLL before the first GameInput call - calling a delay-loaded import whose
  // DLL is missing raises an SEH exception instead of returning an error. The
  // module handle is intentionally kept for the process lifetime so the
  // delay-load helper's own LoadLibrary always succeeds after this probe.
  if (::LoadLibraryW(L"GameInput.dll") == nullptr) {
    std::cerr << "GameInput.dll not available; GameInput gamepad support "
                 "disabled (XInput controllers still work)"
              << std::endl;
    // game_input_available stays false: the plugin reports this over the
    // gameInputAvailable channel method so Dart can hint the user (TODO-1223).
    return;
  }
  // The DLL is present: mark the backend available so a gamepad-related surface
  // (shortcut settings) does NOT nag the user with the "install Gaming
  // Services" hint (TODO-1223).
  game_input_available = true;

  GameInputCreate(&g_gameInput);

  if (g_gameInput != nullptr) {
    // BUG-1541: the reaper must be running BEFORE the device callback is
    // registered - from that moment on, on_gamepad_disconnected can only hand
    // entries over to it (it must never join on GameInput's callback thread).
    {
      std::lock_guard<std::mutex> lock(reaper_mutex);
      reaper_stop = false;
    }
    if (!reaper_thread.joinable()) {
      reaper_thread = std::thread([this]() { reap_loop(); });
    }
    // Register listener for gamepad events. Pass &deviceCallbackToken (a value
    // member) as the out-token — the upstream code passed an uninitialized raw
    // pointer here, so GameInput wrote the token to a wild address (BUG-116).
    g_gameInput->RegisterDeviceCallback(
        nullptr,  // All devices
        GameInputKindGamepad, GameInputDeviceConnected,
        GameInputAsyncEnumeration, static_cast<void*>(this),
        [](_In_ GameInputCallbackToken callbackToken, _In_ void* context,
           _In_ IGameInputDevice* device, _In_ uint64_t timestamp,
           _In_ GameInputDeviceStatus currentStatus,
           _In_ GameInputDeviceStatus previousStatus) {
          auto* self = static_cast<Gamepads*>(context);
          if (currentStatus & GameInputDeviceConnected) {
            self->on_gamepad_connected(device);
          } else {
            self->on_gamepad_disconnected(device);
          }
        },
        &this->deviceCallbackToken);
  }
}

void Gamepads::join_and_destroy(GamepadData* gamepad) {
  // The polling thread observes stop_thread and returns; join it so we never
  // tear down (or free) while it is still inside GetCurrentReading. This is the
  // teardown use-after-free fix (BUG-116): the thread is owned + joined here,
  // never detached + self-deleted.
  gamepad->stop_thread.store(true);
  if (gamepad->thread.joinable()) {
    gamepad->thread.join();
  }
  if (gamepad->device != nullptr) {
    gamepad->device->Release();
    gamepad->device = nullptr;
  }
  delete gamepad;
}

void Gamepads::retire(GamepadData* gamepad) {
  // Runs on the GameInput device-callback thread (disconnect / stale replace)
  // and on the platform thread (stop). Must not block: see the reaper comment
  // in gamepad.h (BUG-1541).
  gamepad->stop_thread.store(true);
  {
    std::lock_guard<std::mutex> lock(reaper_mutex);
    retired.push_back(gamepad);
  }
  reaper_cv.notify_one();
}

void Gamepads::reap_loop() {
  for (;;) {
    std::list<GamepadData*> batch;
    {
      std::unique_lock<std::mutex> lock(reaper_mutex);
      reaper_cv.wait(lock,
                     [this]() { return !retired.empty() || reaper_stop; });
      batch.swap(retired);
    }
    // Woken with nothing left to reap: stop() is asking us to finish. Anything
    // queued before that flag was set has already been drained by an earlier
    // iteration, so exiting here cannot leak a thread.
    if (batch.empty()) {
      return;
    }
    for (auto gp : batch) {
      join_and_destroy(gp);
    }
  }
}

void Gamepads::drain_retired() {
  std::list<GamepadData*> batch;
  {
    std::lock_guard<std::mutex> lock(reaper_mutex);
    batch.swap(retired);
  }
  for (auto gp : batch) {
    join_and_destroy(gp);
  }
}

void Gamepads::stop() {
  // Unregister FIRST so no new connect/disconnect callbacks (and thus no new
  // polling threads) can race with teardown. UnregisterCallback waits for any
  // in-flight callback to finish (5s timeout).
  if (g_gameInput != nullptr && deviceCallbackToken != 0) {
    g_gameInput->UnregisterCallback(deviceCallbackToken, 5000);
    deviceCallbackToken = 0;
  }

  // Drain the registry under the lock, then stop/join the threads outside it
  // (a thread must not be waited on while holding a lock it might need).
  std::list<GamepadData*> pending;
  {
    std::lock_guard<std::mutex> lock(gamepads_mutex);
    pending.swap(this->gamepads);
  }
  for (auto gp : pending) {
    retire(gp);
  }

  // Let the reaper finish the queue it already owns, then wind it down. This
  // runs on the platform thread, so blocking here is fine (unlike the device
  // callback thread - BUG-1541).
  {
    std::lock_guard<std::mutex> lock(reaper_mutex);
    reaper_stop = true;
  }
  reaper_cv.notify_all();
  if (reaper_thread.joinable()) {
    reaper_thread.join();
  }
  // Fallback for the case where the reaper never started (init() found no
  // GameInput): nothing may outlive stop() unjoined.
  drain_retired();

  // XInput last among the threads: it releases whatever its slots hold. Doing
  // it before the GameInput threads were joined would un-cover their entries
  // and let them read GameInput again for the few ms until they are retired.
  xinput_shutdown();

  // Only now, with every polling thread joined, is it safe to release the COM
  // object — and we null it so nothing can ever touch a released pointer.
  if (g_gamepad != nullptr) {
    g_gamepad->Release();
    g_gamepad = nullptr;
  }
  if (g_gameInput != nullptr) {
    g_gameInput->Release();
    g_gameInput = nullptr;
  }
}

std::vector<GamepadSnapshot> Gamepads::get_gamepads() {
  std::vector<GamepadSnapshot> listed;
  {
    std::lock_guard<std::mutex> lock(xinput_mutex);
    for (const auto& slot : xinput_slots) {
      if (slot.connected) {
        listed.push_back({slot.data.id, slot.data.name, slot.data.vendor_id,
                          slot.data.product_id});
      }
    }
  }
  // Copy the GameInput entries' identity under gamepads_mutex (the reaper may
  // free an entry the moment the lock is released), then drop the ones XInput
  // covers outside it, so the two locks are never nested. A covered entry is
  // the same controller as one of the slots above: list it once.
  struct GameInputIdentity {
    GamepadSnapshot snapshot;
    int family;
  };
  std::vector<GameInputIdentity> game_input_pads;
  {
    std::lock_guard<std::mutex> lock(gamepads_mutex);
    for (auto gp : this->gamepads) {
      game_input_pads.push_back(
          {{gp->id, gp->name, gp->vendor_id, gp->product_id}, gp->family});
    }
  }
  for (const auto& pad : game_input_pads) {
    if (!xinput_covers(pad.snapshot.vendor_id, pad.snapshot.product_id,
                       pad.family)) {
      listed.push_back(pad.snapshot);
    }
  }
  return listed;
}

// BUG-2167：只在进程退出时执行，见 gamepad.h 的声明注释。目标只有一个 ——
// 让 reaper_thread 在被 std::thread 的析构函数看到之前不再 joinable。
//
// 这里**刻意不调用 stop()**。stop() 是给插件析构（正常 teardown）准备的：它要
// `UnregisterCallback(..., 5000)` 并 join 每一个轮询线程，而轮询线程可能正停在
// GameInput 自己的锁里（见 read_gamepad 里 BUG-1541 的注释）。在退出路径上阻塞
// 等它返回，等于把「崩溃」换成「卡死」—— 对上面那条更新交接链没有任何改善，
// 因为它等的同样是这个进程消失。
//
// 也**刻意不动轮询线程**：它们的 GamepadData 是裸指针，本就不随本对象析构；给
// 它们置停止位反而会让它们在 CRT 已开始拆解的时刻去跑 neutralize_inputs /
// std::cout。马上就要 ExitProcess，由 OS 统一回收才是最短也最安全的路径。
//
// reaper 不同：它只等在 reaper_cv 上，被唤醒后立刻从 reap_loop 返回（毫秒级），
// 收尾过程不碰 GameInput。所以这里给它一个**有界**的等待：等到了就 join（干净
// 收尾），等不到就 detach —— 析构函数因此既不会 terminate，也不会卡死。
//
// XInput 线程（OnotMzNmJ-）同理：它也是本对象的 std::thread 成员，只要 init()
// 跑过就一定 joinable（它不依赖 GameInput.dll）。给它置 kXInputStopExit ——
// 这一档让它**不补发松开、不碰 event_emitter / std::cout** 直接返回（理由同上：
// CRT 已在拆解），它每 8ms 看一次停止位，同样是毫秒级。
Gamepads::~Gamepads() {
  // std::thread 没有带超时的 join；用底层句柄等，等到了再 join（此时立即返回），
  // 等不到就 detach —— 绝不把 joinable 的线程留给 std::thread 的析构函数。
  const auto join_bounded = [](std::thread& thread) {
    const HANDLE handle = static_cast<HANDLE>(thread.native_handle());
    if (handle != nullptr &&
        ::WaitForSingleObject(handle, kExitReaperJoinTimeoutMs) ==
            WAIT_OBJECT_0) {
      thread.join();
    } else {
      thread.detach();
    }
  };

  if (xinput_thread.joinable()) {
    xinput_stop.store(kXInputStopExit);
    join_bounded(xinput_thread);
  }

  if (reaper_thread.joinable()) {
    {
      std::lock_guard<std::mutex> lock(reaper_mutex);
      reaper_stop = true;
    }
    reaper_cv.notify_all();
    join_bounded(reaper_thread);
  }
}

void Gamepads::on_gamepad_connected(IGameInputDevice* device) {
  auto info = device->GetDeviceInfo();
  if (info == nullptr) {
    std::cerr << "Gamepad connected but failed to read info" << std::endl;
    return;
  }
  auto gp = new GamepadData();
  gp->id = AppLocalDeviceIdToString(info->deviceId);
  gp->name = info->displayName != nullptr && info->displayName->data != nullptr
                 ? info->displayName->data
                 : "";
  gp->num_buttons = info->controllerButtonCount;
  gp->vendor_id = static_cast<int>(info->vendorId);
  gp->product_id = static_cast<int>(info->productId);
  gp->family = static_cast<int>(info->deviceFamily);
  // Keep the device alive for the polling thread's whole lifetime, so a
  // disconnect/teardown cannot release it while GetCurrentReading runs.
  device->AddRef();
  gp->device = device;

  std::cout << "Gamepad connected: " << gp->id << " : " << gp->name
            << std::endl;

  // BUG-1541: a Bluetooth pad that idles out and wakes up can hand us a
  // "connected" callback without a matching "disconnected" one (dropped, or
  // bailed out because GetDeviceInfo returned null). Without this sweep the old
  // entry - and its thread, still polling a device object the system already
  // tore down - would linger forever next to the new one. Same deviceId or same
  // device object means the same physical controller: retire the old entry.
  std::list<GamepadData*> stale;
  {
    std::lock_guard<std::mutex> lock(gamepads_mutex);
    for (auto it = this->gamepads.begin(); it != this->gamepads.end();) {
      if ((*it)->id == gp->id || (*it)->device == device) {
        stale.push_back(*it);
        it = this->gamepads.erase(it);
      } else {
        ++it;
      }
    }
    // Own the thread handle (no detach) so it can be joined on disconnect/stop.
    // Started under the lock so a disconnect callback can never observe (and
    // free) this entry before its thread handle exists.
    gp->thread = std::thread([this, gp, device]() { read_gamepad(gp, device); });
    this->gamepads.push_back(gp);
  }
  for (auto stale_gp : stale) {
    retire(stale_gp);
  }
}

void Gamepads::on_gamepad_disconnected(IGameInputDevice* device) {
  auto info = device->GetDeviceInfo();
  // BUG-1541: GetDeviceInfo can fail once the system has torn the device down,
  // which is precisely the Bluetooth-idle case. Bailing out here (the old
  // behaviour) left the entry and its polling thread in the registry forever,
  // spinning on a dead device object. Fall back to matching the device pointer
  // we AddRef'd at connect time so a removal can never be dropped.
  std::string removeId;
  if (info != nullptr) {
    removeId = AppLocalDeviceIdToString(info->deviceId);
    std::cout << "Gamepad disconnected: " << removeId << std::endl;
  } else {
    std::cerr << "Gamepad disconnected but failed to read info; matching by "
                 "device pointer"
              << std::endl;
  }

  std::list<GamepadData*> removed;
  {
    std::lock_guard<std::mutex> lock(gamepads_mutex);
    for (auto it = this->gamepads.begin(); it != this->gamepads.end();) {
      const bool matches = (*it)->device == device ||
                           (!removeId.empty() && (*it)->id == removeId);
      if (matches) {
        removed.push_back(*it);
        it = this->gamepads.erase(it);
      } else {
        ++it;
      }
    }
  }
  // We are on GameInput's device-callback thread. Hand the join off to the
  // reaper - joining here parks this thread on a polling thread that is itself
  // inside g_gameInput->GetCurrentReading(), which stalls GameInput's callback
  // dispatch and swallows the "connected" callback the pad fires when it wakes
  // back up (BUG-1541: pad dead until the app restarts).
  for (auto gp : removed) {
    retire(gp);
  }
}

void Gamepads::neutralize_inputs(GamepadData* gamepad,
                                 GameInputGamepadState& state) {
  const GameInputGamepadState neutral = {
      GameInputGamepadNone, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
  if (!are_states_different(state, neutral)) {
    return;
  }
  // BUG-1541: a controller that vanishes mid-press never delivers the release
  // frame, so the Dart-side GamepadFrameState would keep the button latched
  // (endless auto-repeat / stick pinned to an edge) even after a clean
  // reconnect. Synthesize the missing releases so every press still has one.
  for (const auto& event : diff_states(state, neutral)) {
    if (event_emitter.has_value()) {
      (*event_emitter)(gamepad, event);
    }
  }
  state = neutral;
}

void Gamepads::read_gamepad(GamepadData* gamepad, IGameInputDevice* device) {
  GameInputGamepadState previous_state = {
      GameInputGamepadNone, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
  // g_gameInput stays valid for this thread's whole life: stop()/disconnect set
  // stop_thread then join() before releasing it, so we never poll a released
  // object. The device is AddRef'd by the owner for the same reason.
  while (!gamepad->stop_thread.load()) {
    // BUG-1541: a Bluetooth pad going idle drops the device out of the
    // Connected state. Keeping GetCurrentReading pointed at a device the system
    // is tearing down burns a core for nothing and is the one call that can
    // park this thread inside GameInput's own locks - which used to wedge the
    // callback thread that was joining us. Release whatever was held and idle
    // down instead; if the same device object comes back, polling resumes with
    // no bookkeeping at all.
    if ((device->GetDeviceStatus() & GameInputDeviceConnected) ==
        GameInputDeviceNoStatus) {
      neutralize_inputs(gamepad, previous_state);
      Sleep(64);
      continue;
    }

    // OnotMzNmJ-: XInput reads this controller (see the XInput section in
    // gamepad.h) — it is the only source for it. Release what this thread
    // reported and stop asking GameInput for readings, which is also what
    // keeps a wedged GameInput service from mattering for an Xbox-compatible
    // pad. Resumes on its own once the XInput slot disappears.
    if (xinput_covers(gamepad->vendor_id, gamepad->product_id,
                      gamepad->family)) {
      neutralize_inputs(gamepad, previous_state);
      Sleep(64);
      continue;
    }

    IGameInputReading* reading = nullptr;
    GameInputGamepadState state;
    g_gameInput->GetCurrentReading(GameInputKindGamepad, device, &reading);
    if (reading != nullptr) {
      if (reading->GetGamepadState(&state)) {
        if (are_states_different(previous_state, state)) {
          auto events = diff_states(previous_state, state);
          for (auto event : events) {
            if (event_emitter.has_value()) {
              (*event_emitter)(gamepad, event);
            }
          }
        }
        previous_state = state;
      }
      reading->Release();
    }

    Sleep(8);
  }

  // Teardown/disconnect: same missing-release problem as the idle branch above.
  neutralize_inputs(gamepad, previous_state);

  std::cout << "Gamepad thread exit " << gamepad->id << std::endl;
  // NOTE: the thread no longer frees `gamepad` — the owner joins this thread
  // and frees it in join_and_destroy(), so there is exactly one owner.
}

// ---- XInput source (OnotMzNmJ-) -------------------------------------------
// Why it exists and how it shares controllers with GameInput: see the XInput
// section in gamepad.h.

// XINPUT_GAMEPAD -> the GameInputGamepadState shape diff_states() and
// neutralize_inputs() already speak, so both sources emit the exact same
// keys / ranges (sticks -1..1 with +Y up, triggers 0..1) to the Dart mapping.
static GameInputGamepadState xinput_to_gameinput(const XINPUT_GAMEPAD& pad) {
  static constexpr struct {
    WORD xinput;
    GameInputGamepadButtons game_input;
  } kButtons[] = {
      {XINPUT_GAMEPAD_START, GameInputGamepadMenu},
      {XINPUT_GAMEPAD_BACK, GameInputGamepadView},
      {XINPUT_GAMEPAD_A, GameInputGamepadA},
      {XINPUT_GAMEPAD_B, GameInputGamepadB},
      {XINPUT_GAMEPAD_X, GameInputGamepadX},
      {XINPUT_GAMEPAD_Y, GameInputGamepadY},
      {XINPUT_GAMEPAD_DPAD_UP, GameInputGamepadDPadUp},
      {XINPUT_GAMEPAD_DPAD_DOWN, GameInputGamepadDPadDown},
      {XINPUT_GAMEPAD_DPAD_LEFT, GameInputGamepadDPadLeft},
      {XINPUT_GAMEPAD_DPAD_RIGHT, GameInputGamepadDPadRight},
      {XINPUT_GAMEPAD_LEFT_SHOULDER, GameInputGamepadLeftShoulder},
      {XINPUT_GAMEPAD_RIGHT_SHOULDER, GameInputGamepadRightShoulder},
      {XINPUT_GAMEPAD_LEFT_THUMB, GameInputGamepadLeftThumbstick},
      {XINPUT_GAMEPAD_RIGHT_THUMB, GameInputGamepadRightThumbstick},
  };
  const auto stick = [](SHORT value) -> float {
    // -32768..32767 -> -1..1 (the one extra negative step clamps to -1).
    return (std::max)(-1.0f, static_cast<float>(value) / 32767.0f);
  };
  GameInputGamepadState state = {GameInputGamepadNone, 0.0f, 0.0f, 0.0f,
                                 0.0f, 0.0f, 0.0f};
  uint32_t buttons = GameInputGamepadNone;
  for (const auto& mapping : kButtons) {
    if (pad.wButtons & mapping.xinput) {
      buttons |= mapping.game_input;
    }
  }
  state.buttons = static_cast<GameInputGamepadButtons>(buttons);
  state.leftTrigger = static_cast<float>(pad.bLeftTrigger) / 255.0f;
  state.rightTrigger = static_cast<float>(pad.bRightTrigger) / 255.0f;
  state.leftThumbstickX = stick(pad.sThumbLX);
  state.leftThumbstickY = stick(pad.sThumbLY);
  state.rightThumbstickX = stick(pad.sThumbRX);
  state.rightThumbstickY = stick(pad.sThumbRY);
  return state;
}

void Gamepads::xinput_start() {
  if (xinput_thread.joinable()) {
    return;
  }
  // Module handles are kept for the process lifetime (the thread may be
  // detached at exit, see ~Gamepads, and must never call into an unloaded DLL).
  HMODULE module = ::LoadLibraryW(L"xinput1_4.dll");
  if (module == nullptr) {
    module = ::LoadLibraryW(L"xinput9_1_0.dll");
  }
  if (module == nullptr) {
    std::cerr << "XInput not available; Xbox-compatible controllers are read "
                 "through GameInput only"
              << std::endl;
    return;
  }
  g_xinput_get_state = reinterpret_cast<XInputGetStateFn>(
      ::GetProcAddress(module, "XInputGetState"));
  g_xinput_get_capabilities_ex = reinterpret_cast<XInputGetCapabilitiesExFn>(
      ::GetProcAddress(module, MAKEINTRESOURCEA(108)));
  if (g_xinput_get_state == nullptr) {
    std::cerr << "XInputGetState missing; XInput source disabled" << std::endl;
    return;
  }
  xinput_stop.store(kXInputRun);
  xinput_thread = std::thread([this]() { xinput_loop(); });
}

void Gamepads::xinput_shutdown() {
  if (!xinput_thread.joinable()) {
    return;
  }
  xinput_stop.store(kXInputStopRelease);
  xinput_thread.join();
}

void Gamepads::xinput_on_connected(DWORD slot_index) {
  XInputSlot& slot = xinput_slots[slot_index];
  int vendor_id = 0;
  int product_id = 0;
  if (g_xinput_get_capabilities_ex != nullptr) {
    XInputCapabilitiesEx caps = {};
    if (g_xinput_get_capabilities_ex(1, slot_index, 0, &caps) ==
        ERROR_SUCCESS) {
      vendor_id = caps.vendor_id;
      product_id = caps.product_id;
    }
  }
  {
    std::lock_guard<std::mutex> lock(xinput_mutex);
    slot.data.id = "xinput-" + std::to_string(slot_index);
    slot.data.name = "XInput Controller " + std::to_string(slot_index + 1);
    slot.data.vendor_id = vendor_id;
    slot.data.product_id = product_id;
    slot.connected = true;
  }
  slot.has_packet = false;
  slot.state = {GameInputGamepadNone, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f};
  std::cout << "Gamepad connected: " << slot.data.id << " : "
            << slot.data.name << std::endl;
}

void Gamepads::xinput_on_disconnected(DWORD slot_index) {
  XInputSlot& slot = xinput_slots[slot_index];
  // The pad is gone mid-whatever: its last frame never had a release in it.
  // Same contract as the GameInput source (BUG-1541): every press reported to
  // Dart gets its release.
  neutralize_inputs(&slot.data, slot.state);
  {
    std::lock_guard<std::mutex> lock(xinput_mutex);
    slot.connected = false;
  }
  slot.has_packet = false;
  std::cout << "Gamepad disconnected: " << slot.data.id << std::endl;
}

bool Gamepads::xinput_covers(int vendor_id, int product_id, int family) {
  std::lock_guard<std::mutex> lock(xinput_mutex);
  bool any_connected = false;
  for (const auto& slot : xinput_slots) {
    if (!slot.connected) {
      continue;
    }
    any_connected = true;
    // Identity unknown (no XInputGetCapabilitiesEx on this system): we cannot
    // tell which GameInput entry this slot is, so XInput wins outright rather
    // than risk one controller feeding Dart twice.
    if (slot.data.vendor_id == 0 && slot.data.product_id == 0) {
      return true;
    }
    if (slot.data.vendor_id == vendor_id &&
        slot.data.product_id == product_id) {
      return true;
    }
  }
  // Xbox One (GIP) and Xbox 360 (XUSB) family devices are XInput devices by
  // construction; their USB ids can differ between the two APIs (e.g. a 360
  // wireless receiver), so the family alone decides once XInput sees a pad.
  return any_connected && (family == GameInputFamilyXboxOne ||
                           family == GameInputFamilyXbox360);
}

void Gamepads::xinput_loop() {
  for (;;) {
    const int stop = xinput_stop.load();
    if (stop == kXInputStopExit) {
      // Process exit (~Gamepads): the CRT is tearing down, emit nothing.
      return;
    }
    if (stop == kXInputStopRelease) {
      for (DWORD i = 0; i < kXInputSlotCount; ++i) {
        if (xinput_slots[i].connected) {
          xinput_on_disconnected(i);
        }
      }
      return;
    }

    const ULONGLONG now = ::GetTickCount64();
    for (DWORD i = 0; i < kXInputSlotCount; ++i) {
      XInputSlot& slot = xinput_slots[i];
      if (!slot.connected && now < slot.next_probe_ms) {
        continue;
      }
      XINPUT_STATE raw = {};
      if (g_xinput_get_state(i, &raw) != ERROR_SUCCESS) {
        // ERROR_DEVICE_NOT_CONNECTED: presence IS this return code, so a pad
        // that powers off is noticed on the very next poll.
        if (slot.connected) {
          xinput_on_disconnected(i);
        }
        slot.next_probe_ms = now + kXInputProbeIntervalMs;
        continue;
      }
      if (!slot.connected) {
        xinput_on_connected(i);
      }
      if (slot.has_packet && raw.dwPacketNumber == slot.last_packet) {
        continue;  // nothing changed since the last read
      }
      slot.has_packet = true;
      slot.last_packet = raw.dwPacketNumber;
      const GameInputGamepadState current = xinput_to_gameinput(raw.Gamepad);
      if (are_states_different(slot.state, current)) {
        for (const auto& event : diff_states(slot.state, current)) {
          if (event_emitter.has_value()) {
            (*event_emitter)(&slot.data, event);
          }
        }
        slot.state = current;
      }
    }
    ::Sleep(kXInputPollIntervalMs);
  }
}
