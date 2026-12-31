#include <fcntl.h>
#include <linux/joystick.h>
#include <unistd.h>

#include <atomic>
#include <functional>
#include <memory>
#include <optional>
#include <string>

#include "utils.h"

namespace gamepad {
// Fushi patch (OnotMzNmJ-): one joystick device node's bookkeeping.
//
// Upstream kept these by value in a std::map and handed the reader thread a
// raw pointer into the map; a disconnect then `erase`d the entry while the
// thread was still reading it (use-after-free), and `alive` was a plain bool
// shared across threads. The entry is now shared-owned: the registry and the
// reader thread each hold a reference, so whichever lets go last frees it.
struct GamepadInfo {
  std::string device_id;
  std::string name;
  int file_descriptor = -1;
  std::atomic<bool> alive{true};
  int vendor_id = 0;
  int product_id = 0;
};

// Opens [device] (e.g. /dev/input/js0). nullptr when it cannot be opened yet
// (udev may still be fixing the node's permissions; the IN_ATTRIB that follows
// retries).
// Also nullptr for a node that is not a controller (gamepad_filter.h).
std::shared_ptr<GamepadInfo> open_gamepad(const std::string& device);

// Reads [gamepad] until it disappears (read() fails: ENODEV once the device is
// unplugged / powered off) or is marked not alive, forwarding every complete
// event. Before returning it reports a release for every button / axis still
// away from its rest value: a controller that vanishes mid-press never sends
// that frame itself, and without it the Dart-side frame state latches the
// input (stuck auto-repeat, stick pinned) even after the pad comes back.
void listen(std::shared_ptr<GamepadInfo> gamepad,
            const std::function<void(const js_event&)>& event_consumer);
}  // namespace gamepad
