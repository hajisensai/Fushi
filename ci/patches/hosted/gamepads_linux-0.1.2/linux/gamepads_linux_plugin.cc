#include "include/gamepads_linux/gamepads_linux_plugin.h"

#include <flutter_linux/flutter_linux.h>

#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <sstream>
#include <thread>

#include "connection_listener.h"
#include "gamepad.h"

#define GAMEPADS_LINUX_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), gamepads_linux_plugin_get_type(), \
                              GamepadsLinuxPlugin))

struct _GamepadsLinuxPlugin {
  GObject parent_instance;
};

G_DEFINE_TYPE(GamepadsLinuxPlugin, gamepads_linux_plugin, g_object_get_type())

static FlMethodChannel* channel;

bool keep_reading_events = false;

// Fushi patch (OnotMzNmJ-): the registry is touched by the connection-listener
// thread (connect / disconnect) and the main thread (listGamepads); upstream
// shared a bare std::map between them. Entries are shared-owned with their
// reader thread (see gamepad.h), so erasing one here never frees memory a
// reader is still using.
static std::mutex gamepads_mutex;
static std::map<std::string, std::shared_ptr<gamepad::GamepadInfo>> gamepads;

// A controller event copied off the reader thread, delivered on the main
// thread. Upstream called fl_method_channel_invoke_method straight from the
// reader thread; Flutter's Linux embedder (like every platform channel) must
// only be driven from the thread that runs the GLib main loop.
struct PendingGamepadEvent {
  std::string gamepad_id;
  int vendor_id;
  int product_id;
  uint32_t time;
  bool is_button;
  uint8_t number;
  int16_t value;
};

static gboolean deliver_gamepad_event(gpointer data) {
  auto* event = static_cast<PendingGamepadEvent*>(data);
  if (channel) {
    g_autoptr(FlValue) map = fl_value_new_map();
    fl_value_set_string(map, "gamepadId",
                        fl_value_new_string(event->gamepad_id.c_str()));
    fl_value_set_string(map, "time", fl_value_new_int(event->time));
    fl_value_set_string(
        map, "type", fl_value_new_string(event->is_button ? "button" : "analog"));
    fl_value_set_string(
        map, "key",
        fl_value_new_string(std::to_string(event->number).c_str()));
    fl_value_set_string(map, "value", fl_value_new_float(event->value));
    fl_value_set_string(map, "vendorId", fl_value_new_int(event->vendor_id));
    fl_value_set_string(map, "productId",
                        fl_value_new_int(event->product_id));
    fl_method_channel_invoke_method(channel, "onGamepadEvent", map, nullptr,
                                    nullptr, nullptr);
  }
  return G_SOURCE_REMOVE;
}

static void free_gamepad_event(gpointer data) {
  delete static_cast<PendingGamepadEvent*>(data);
}

// Runs on the reader thread. gamepad::listen only forwards JS_EVENT_BUTTON /
// JS_EVENT_AXIS events (upstream threw on anything else - on a detached
// thread, i.e. std::terminate).
static void emit_gamepad_event(const gamepad::GamepadInfo& gamepad,
                               const js_event& event) {
  auto* pending = new PendingGamepadEvent{
      gamepad.device_id,
      gamepad.vendor_id,
      gamepad.product_id,
      event.time,
      (event.type & ~JS_EVENT_INIT) == JS_EVENT_BUTTON,
      event.number,
      event.value,
  };
  g_main_context_invoke_full(nullptr, G_PRIORITY_DEFAULT,
                             deliver_gamepad_event, pending,
                             free_gamepad_event);
}

static void respond_not_found(FlMethodCall* method_call) {
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  fl_method_call_respond(method_call, response, nullptr);
}

static void respond(FlMethodCall* method_call, FlValue* value) {
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  fl_method_call_respond(method_call, response, nullptr);
}

static void gamepads_linux_plugin_handle_method_call(
    GamepadsLinuxPlugin* self,
    FlMethodCall* method_call) {
  const gchar* method = fl_method_call_get_name(method_call);

  if (strcmp(method, "listGamepads") == 0) {
    g_autoptr(FlValue) list = fl_value_new_list();
    std::lock_guard<std::mutex> lock(gamepads_mutex);
    for (const auto& [device_id, gamepad] : gamepads) {
      g_autoptr(FlValue) map = fl_value_new_map();
      fl_value_set(map, fl_value_new_string("id"),
                   fl_value_new_string(device_id.c_str()));
      fl_value_set(map, fl_value_new_string("name"),
                   fl_value_new_string(gamepad->name.c_str()));
      fl_value_append(list, map);
    }
    respond(method_call, list);
  } else {
    respond_not_found(method_call);
  }
}

static void method_call_cb([[maybe_unused]] FlMethodChannel* flutter_channel,
                           FlMethodCall* method_call,
                           gpointer user_data) {
  GamepadsLinuxPlugin* plugin = GAMEPADS_LINUX_PLUGIN(user_data);
  gamepads_linux_plugin_handle_method_call(plugin, method_call);
}

void gamepads_linux_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  GamepadsLinuxPlugin* plugin = GAMEPADS_LINUX_PLUGIN(
      g_object_new(gamepads_linux_plugin_get_type(), nullptr));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel = fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                                  "xyz.luan/gamepads", FL_METHOD_CODEC(codec));

  fl_method_channel_set_method_call_handler(
      channel, method_call_cb, g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}

void event_loop_listen();

static void read_gamepad(std::shared_ptr<gamepad::GamepadInfo> gamepad) {
  gamepad::listen(gamepad, [gamepad](const js_event& value) {
    emit_gamepad_event(*gamepad, value);
  });
}

void event_loop_start() {
  // Fushi patch: this runs on a detached std::thread. Upstream lets
  // connection_listener::listen throw std::runtime_error when /dev/input is
  // missing or unreadable (containers, Flatpak/Snap sandboxes, users without
  // input-device access), and an exception escaping a thread entry calls
  // std::terminate -- the whole app aborts at startup just because gamepads
  // can't be enumerated. Catch it here and run without gamepad support.
  try {
    event_loop_listen();
  } catch (const std::exception& e) {
    std::cerr << "Gamepad support disabled: " << e.what() << std::endl;
  }
}

void event_loop_listen() {
  connection_listener::listen(
      &keep_reading_events,
      [](const connection_listener::ConnectionEvent& event) {
        const std::string& key = event.device_id;
        if (event.type == connection_listener::ConnectionEventType::CONNECTED) {
          {
            // IN_ATTRIB fires repeatedly for a live node (udev permission
            // fix-ups): only a node without a live reader is (re)opened.
            // Upstream's `gamepads[key]` here inserted an empty entry on every
            // lookup.
            std::lock_guard<std::mutex> lock(gamepads_mutex);
            auto it = gamepads.find(key);
            if (it != gamepads.end() && it->second->alive.load()) {
              return;
            }
          }

          std::shared_ptr<gamepad::GamepadInfo> info =
              gamepad::open_gamepad(key);
          if (!info) {
            std::cerr << "Unable to open joystick for reading " << key
                      << std::endl;
            return;
          }

          std::cout << "Gamepad connected " << key << " - " << info->name
                    << std::endl;
          {
            std::lock_guard<std::mutex> lock(gamepads_mutex);
            gamepads[key] = info;
          }
          // The thread owns its own reference: a disconnect erasing the
          // registry entry can no longer free what the reader is using.
          std::thread input_thread(read_gamepad, info);
          input_thread.detach();
        } else {
          std::cout << "Gamepad disconnected " << key << std::endl;
          std::lock_guard<std::mutex> lock(gamepads_mutex);
          auto it = gamepads.find(key);
          if (it != gamepads.end()) {
            // The reader is normally already out (read() fails with ENODEV as
            // the node goes away) and has released whatever was held.
            it->second->alive.store(false);
            gamepads.erase(it);
          }
        }
      });
}

static void gamepads_linux_plugin_dispose(GObject* object) {
  keep_reading_events = false;
  G_OBJECT_CLASS(gamepads_linux_plugin_parent_class)->dispose(object);
}

static void gamepads_linux_plugin_class_init(GamepadsLinuxPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = gamepads_linux_plugin_dispose;
}

static void gamepads_linux_plugin_init(GamepadsLinuxPlugin* self) {
  keep_reading_events = true;

  std::thread event_loop_thread(event_loop_start);
  event_loop_thread.detach();
}
