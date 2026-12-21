// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

#include "gamepad.h"

#include <fcntl.h>
#include <linux/input.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <cerrno>
#include <cmath>
#include <initializer_list>

namespace {

bool IsArmadaGameMode() {
  const gchar* runtime = g_getenv("XDG_RUNTIME_DIR");
  if (!runtime) return false;
  g_autofree gchar* socket = g_build_filename(runtime, "gamescope-primary", nullptr);
  return g_file_test(socket, G_FILE_TEST_EXISTS);
}

class Gamepad {
 public:
  Gamepad(GtkWindow* window, FlBinaryMessenger* messenger) : window_(window) {
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    channel_ = fl_method_channel_new(messenger, "tsumiru/gamepad",
                                     FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(channel_, MethodCall, this, nullptr);
    timer_ = g_timeout_add(16, Poll, this);
  }

  ~Gamepad() {
    g_source_remove(timer_);
    if (fd_ >= 0) close(fd_);
    fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr, nullptr);
    g_object_unref(channel_);
  }

 private:
  GtkWindow* window_;
  const bool armada_game_mode_ = IsArmadaGameMode();
  bool had_focused_input_ = false;
  bool active_ = false;
  FlMethodChannel* channel_;
  guint timer_;
  int fd_ = -1;
  bool virtual_ = false;
  bool digital_left_trigger_ = false;
  bool digital_right_trigger_ = false;
  gint64 next_scan_ = 0;
  input_absinfo axes_[ABS_CNT]{};
  bool buttons_[KEY_CNT]{};
  gint64 repeat_[4]{};

  void SendConnected() {
    g_autoptr(FlValue) args = fl_value_new_bool(fd_ >= 0);
    fl_method_channel_invoke_method(channel_, "connected", args, nullptr, nullptr,
                                    nullptr);
  }

  void Scan() {
    if (fd_ >= 0 && virtual_) return;
    g_autoptr(GDir) dir = g_dir_open("/dev/input", 0, nullptr);
    if (!dir) return;
    while (const gchar* name = g_dir_read_name(dir)) {
      if (!g_str_has_prefix(name, "event")) continue;
      g_autofree gchar* sysfs = g_build_filename("/sys/class/input", name, nullptr);
      g_autofree gchar* link = g_file_read_link(sysfs, nullptr);
      const bool is_virtual = link && g_strstr_len(link, -1, "/virtual/");
      if (fd_ >= 0 && !is_virtual) continue;
      g_autofree gchar* path = g_build_filename("/dev/input", name, nullptr);
      const int candidate = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
      if (candidate < 0) continue;

      unsigned char bits[(KEY_CNT + 7) / 8]{};
      if (ioctl(candidate, EVIOCGBIT(EV_KEY, sizeof(bits)), bits) < 0 ||
          !(bits[BTN_SOUTH / 8] & (1 << (BTN_SOUTH % 8)))) {
        close(candidate);
        continue;
      }

      if (fd_ >= 0) close(fd_);
      fd_ = candidate;
      virtual_ = is_virtual;
      digital_left_trigger_ = bits[BTN_TL2 / 8] & (1 << (BTN_TL2 % 8));
      digital_right_trigger_ = bits[BTN_TR2 / 8] & (1 << (BTN_TR2 % 8));
      for (int code : {ABS_X, ABS_Y, ABS_RX, ABS_RY, ABS_Z, ABS_RZ,
                       ABS_HAT0X, ABS_HAT0Y}) {
        axes_[code] = {};
        ioctl(fd_, EVIOCGABS(code), &axes_[code]);
      }
      for (bool& button : buttons_) button = false;
      for (gint64& time : repeat_) time = 0;
      SendConnected();
      if (virtual_) return;
    }
  }

  static const char* Button(unsigned code) {
    switch (code) {
      case BTN_SOUTH: return "a";
      case BTN_EAST: return "b";
      case BTN_NORTH: return "x";
      case BTN_WEST: return "y";
      case BTN_TL: return "left1";
      case BTN_TR: return "right1";
      case BTN_TL2: return "left2";
      case BTN_TR2: return "right2";
      case BTN_START: return "start";
      case BTN_SELECT: return "select";
      default: return nullptr;
    }
  }

  double Axis(unsigned code) const {
    const auto& axis = axes_[code];
    const double span = static_cast<double>(axis.maximum) - axis.minimum;
    if (span <= 0) return 0;
    return (axis.value - static_cast<double>(axis.minimum)) / span * 2 - 1;
  }

  void SendButton(const char* name) {
    had_focused_input_ |= active_;
    g_autoptr(FlValue) args = fl_value_new_string(name);
    fl_method_channel_invoke_method(channel_, "key", args, nullptr, nullptr,
                                    nullptr);
  }

  void HandleEvent(const input_event& event, bool focused) {
    if (event.type == EV_KEY && event.code < KEY_CNT) {
      buttons_[event.code] = event.value != 0;
      if (focused && event.value == 1) {
        if (const char* button = Button(event.code)) SendButton(button);
      }
    } else if (event.type == EV_ABS && event.code < ABS_CNT) {
      const double previous = Axis(event.code);
      axes_[event.code].value = event.value;
      if (focused && previous <= .2 && Axis(event.code) > .2) {
        if (event.code == ABS_Z && !digital_left_trigger_) SendButton("left2");
        if (event.code == ABS_RZ && !digital_right_trigger_) SendButton("right2");
      }
    }
  }

  void Directions(gint64 now) {
    const double horizontal = Axis(ABS_X);
    const double vertical = Axis(ABS_Y);
    const double hat_x = Axis(ABS_HAT0X);
    const double hat_y = Axis(ABS_HAT0Y);
    const bool down[] = {
        horizontal < -.55 || hat_x < -.55 || buttons_[BTN_DPAD_LEFT],
        horizontal > .55 || hat_x > .55 || buttons_[BTN_DPAD_RIGHT],
        vertical < -.55 || hat_y < -.55 || buttons_[BTN_DPAD_UP],
        vertical > .55 || hat_y > .55 || buttons_[BTN_DPAD_DOWN],
    };
    const char* names[] = {"left", "right", "up", "down"};
    for (unsigned i = 0; i < G_N_ELEMENTS(down); ++i) {
      if (!down[i]) {
        repeat_[i] = 0;
      } else if (now >= repeat_[i]) {
        SendButton(names[i]);
        repeat_[i] = now + (repeat_[i] == 0 ? 320000 : 100000);
      }
    }

    const double dx = Axis(ABS_RX);
    const double dy = Axis(ABS_RY);
    if (std::abs(dx) > .2 || std::abs(dy) > .2) {
      had_focused_input_ |= active_;
      g_autoptr(FlValue) args = fl_value_new_map();
      fl_value_set_string_take(args, "dx", fl_value_new_float(std::abs(dx) > .2 ? dx : 0));
      fl_value_set_string_take(args, "dy", fl_value_new_float(std::abs(dy) > .2 ? dy : 0));
      fl_method_channel_invoke_method(channel_, "rightStick", args, nullptr,
                                      nullptr, nullptr);
    }
  }

  static gboolean Poll(gpointer data) {
    auto* self = static_cast<Gamepad*>(data);
    const gint64 now = g_get_monotonic_time();
    if (now >= self->next_scan_) {
      self->Scan();
      self->next_scan_ = now + G_USEC_PER_SEC;
    }
    if (self->fd_ < 0) return G_SOURCE_CONTINUE;

    self->active_ = gtk_window_is_active(self->window_);
    GtkWidget* widget = GTK_WIDGET(self->window_);
    GdkWindow* surface = gtk_widget_get_window(widget);
    // Gamescope may delay GTK activation until the first input. Accept input
    // on the initially visible game window, then honor normal focus changes.
    const bool startup = self->armada_game_mode_ && !self->had_focused_input_ &&
                         gtk_widget_get_mapped(widget) && surface &&
                         !(gdk_window_get_state(surface) &
                           (GDK_WINDOW_STATE_ICONIFIED | GDK_WINDOW_STATE_WITHDRAWN));
    const bool focused = self->active_ || startup;
    input_event events[32];
    ssize_t count = read(self->fd_, events, sizeof(events));
    if (count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR)) {
      close(self->fd_);
      self->fd_ = -1;
      self->SendConnected();
      return G_SOURCE_CONTINUE;
    }
    for (ssize_t i = 0; i < count / static_cast<ssize_t>(sizeof(input_event)); ++i) {
      self->HandleEvent(events[i], focused);
    }
    if (focused) self->Directions(now);
    return G_SOURCE_CONTINUE;
  }

  static void MethodCall(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    auto* self = static_cast<Gamepad*>(data);
    if (g_strcmp0(fl_method_call_get_name(call), "hasConnectedGamepad") == 0) {
      self->Scan();
      g_autoptr(FlValue) connected = fl_value_new_bool(self->fd_ >= 0);
      fl_method_call_respond_success(call, connected, nullptr);
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
    }
  }
};

}  // namespace

void register_gamepad(GtkWindow* window, FlBinaryMessenger* messenger) {
  g_object_set_data_full(G_OBJECT(window), "tsumiru-gamepad",
      new Gamepad(window, messenger),
      [](gpointer data) { delete static_cast<Gamepad*>(data); });
}
