#include <fcntl.h>
#include <linux/joystick.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <cerrno>
#include <cstdio>

#include <cstring>
#include <fstream>
#include <functional>
#include <iostream>
#include <map>
#include <string>
#include <utility>

#include "gamepad.h"
#include "gamepad_filter.h"
#include "utils.h"

using namespace gamepad;

static int read_sysfs_hex(const std::string& path) {
  std::ifstream file(path);
  if (!file.is_open()) {
    return 0;
  }
  int value = 0;
  file >> std::hex >> value;
  return value;
}

static std::string extract_js_name(const std::string& device_id) {
  // Extract "js0" from "/dev/input/js0"
  auto pos = device_id.rfind('/');
  if (pos == std::string::npos) {
    return device_id;
  }
  return device_id.substr(pos + 1);
}

// A driver that does not answer keeps its device: only a node known to be a
// pointer is left alone.
static bool is_pointer(int file_descriptor) {
  uint8_t count = 0;
  uint16_t buttons[KEY_MAX - BTN_MISC + 1] = {};
  if (ioctl(file_descriptor, JSIOCGBUTTONS, &count) < 0 ||
      ioctl(file_descriptor, JSIOCGBTNMAP, buttons) < 0) {
    return false;
  }
  return !gamepad::is_controller(buttons, count);
}

namespace gamepad {
std::shared_ptr<GamepadInfo> open_gamepad(const std::string& device_id) {
  int file_descriptor = open(device_id.c_str(), O_RDONLY);
  if (file_descriptor == -1) {
    std::cerr << "Could not open joystick " << device_id << ": "
              << strerror(errno) << std::endl;
    return nullptr;
  }

  char name[128];
  if (ioctl(file_descriptor, JSIOCGNAME(sizeof(name)), name) < 0) {
    std::cerr << "Failed to get joystick name: " << strerror(errno)
              << std::endl;
    strcpy(name, "Unknown");
  }

  if (is_pointer(file_descriptor)) {
    std::cout << "Not a gamepad (absolute pointer): " << device_id << " - "
              << name << std::endl;
    close(file_descriptor);
    return nullptr;
  }

  std::string js_name = extract_js_name(device_id);
  std::string sysfs_base = "/sys/class/input/" + js_name + "/device/id/";

  auto info = std::make_shared<GamepadInfo>();
  info->device_id = device_id;
  info->name = name;
  info->file_descriptor = file_descriptor;
  info->vendor_id = read_sysfs_hex(sysfs_base + "vendor");
  info->product_id = read_sysfs_hex(sysfs_base + "product");
  return info;
}

void listen(std::shared_ptr<GamepadInfo> gamepad,
            const std::function<void(const js_event&)>& event_consumer) {
  std::cout << "Listening to gamepad " << gamepad->device_id << std::endl;

  using InputKey = std::pair<uint8_t, uint8_t>;  // (JS_EVENT_* kind, number)
  // Rest value of each axis, from the JS_EVENT_INIT burst the driver sends on
  // open (a trigger rests at its minimum, not at 0). Buttons rest at 0.
  std::map<InputKey, int16_t> rest;
  // Inputs currently away from rest, i.e. what a disconnect must release.
  std::map<InputKey, int16_t> held;
  uint32_t last_time = 0;

  const auto rest_of = [&rest](const InputKey& key) -> int16_t {
    auto it = rest.find(key);
    return it == rest.end() ? 0 : it->second;
  };

  while (gamepad->alive.load()) {
    struct js_event event;
    ssize_t bytes = read(gamepad->file_descriptor, &event, sizeof(event));
    if (bytes != static_cast<ssize_t>(sizeof(event))) {
      if (bytes < 0 && errno == EINTR) {
        continue;
      }
      // ENODEV (device gone) or a short read. Upstream ignored the result and
      // forwarded the never-filled struct anyway, in a tight loop: garbage
      // presses, and a throw from the event-type parser on a detached thread
      // (std::terminate). The device is gone; stop reading it.
      break;
    }
    const uint8_t kind = event.type & ~JS_EVENT_INIT;
    if (kind != JS_EVENT_BUTTON && kind != JS_EVENT_AXIS) {
      continue;
    }
    const InputKey key{kind, event.number};
    if (kind == JS_EVENT_AXIS && (event.type & JS_EVENT_INIT) != 0) {
      rest[key] = event.value;
    }
    if (event.value == rest_of(key)) {
      held.erase(key);
    } else {
      held[key] = event.value;
    }
    last_time = event.time;
    event_consumer(event);
  }

  for (const auto& entry : held) {
    struct js_event release = {};
    release.time = last_time;
    release.type = entry.first.first;
    release.number = entry.first.second;
    release.value = rest_of(entry.first);
    event_consumer(release);
  }

  std::cout << "Stopped listening for events: " << gamepad->device_id
            << std::endl;
  close(gamepad->file_descriptor);
  gamepad->file_descriptor = -1;
}
}  // namespace gamepad
