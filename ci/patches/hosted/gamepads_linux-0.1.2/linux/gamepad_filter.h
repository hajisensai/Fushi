#pragma once

#include <linux/input-event-codes.h>

#include <cstddef>
#include <cstdint>

namespace gamepad {
// Fushi patch (BUG-7019): whether a /dev/input/jsN node is a controller,
// from the key codes of its buttons (JSIOCGBTNMAP).
//
// The kernel's joydev gives a jsN to every device that reports absolute X / Y,
// which includes absolute pointers: the USB tablet of a QEMU / VirtualBox
// guest and some graphics tablets. Their pointer position then arrived as a
// left stick held in a corner. Those devices have mouse or pen buttons and not
// a single joystick / gamepad one. Anything else stays a controller, with or
// without buttons: wheels, pedals and home-made pads must not be lost.
inline bool is_controller(const uint16_t* buttons, size_t count) {
  bool pointer = false;
  for (size_t i = 0; i < count; i++) {
    const uint16_t code = buttons[i];
    if ((code >= BTN_JOYSTICK && code < BTN_DIGI) ||
        (code >= BTN_DPAD_UP && code <= BTN_DPAD_RIGHT) ||
        (code >= BTN_TRIGGER_HAPPY && code <= BTN_TRIGGER_HAPPY40)) {
      return true;
    }
    if ((code >= BTN_MOUSE && code < BTN_JOYSTICK) ||
        (code >= BTN_DIGI && code < BTN_WHEEL)) {
      pointer = true;
    }
  }
  return !pointer;
}
}  // namespace gamepad
