// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

#include "dual_screen.h"

#include <cmath>
#include <map>
#include <string>

namespace {
constexpr char kChannel[] = "tsumiru/dual_screen";

struct Monitors {
  int primary = -1;
  int companion = -1;
};

bool DualScreenEnabled() {
  return g_strcmp0(g_getenv("TSUMIRU_LINUX_DUAL_SCREEN"), "1") == 0;
}

Monitors SelectMonitors(GdkDisplay* display) {
  const int count = gdk_display_get_n_monitors(display);
  if (count < 2) return {};

  int wide = -1;
  int compact = -1;
  int top = 0;
  GdkRectangle top_geometry{};
  GdkMonitor* preferred = gdk_display_get_primary_monitor(display);
  for (int i = 0; i < count; ++i) {
    GdkMonitor* monitor = gdk_display_get_monitor(display, i);
    GdkRectangle geometry{};
    gdk_monitor_get_geometry(monitor, &geometry);
    if (i == 0 || geometry.y < top_geometry.y ||
        (geometry.y == top_geometry.y && monitor == preferred)) {
      top = i;
      top_geometry = geometry;
    }
    const int short_side = MIN(geometry.width, geometry.height);
    if (short_side > 0) {
      const double ratio =
          static_cast<double>(MAX(geometry.width, geometry.height)) / short_side;
      if (std::abs(ratio - 1920.0 / 1080) < .03) wide = i;
      if (std::abs(ratio - 1240.0 / 1080) < .03) compact = i;
    }
  }

  // The Thor's panels can be arranged side by side or enumerated bottom first.
  // Match their aspect ratios regardless of output rotation and scale.
  if (count == 2 && wide >= 0 && compact >= 0) return {wide, compact};
  return {top, top == 0 ? 1 : 0};
}

class DualScreen {
 public:
  DualScreen(GtkWindow* primary, FlBinaryMessenger* messenger)
      : primary_(primary), display_(gtk_widget_get_display(GTK_WIDGET(primary))) {
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    primary_channel_ = fl_method_channel_new(messenger, kChannel, FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(primary_channel_, HandlePrimary, this, nullptr);
    g_signal_connect(display_, "monitor-added", G_CALLBACK(MonitorsChanged), this);
    g_signal_connect(display_, "monitor-removed", G_CALLBACK(MonitorsChanged), this);
  }

  ~DualScreen() {
    g_signal_handlers_disconnect_by_data(display_, this);
    fl_method_channel_set_method_call_handler(primary_channel_, nullptr, nullptr, nullptr);
    if (companion_channel_) {
      fl_method_channel_set_method_call_handler(companion_channel_, nullptr, nullptr, nullptr);
    }
    if (window_) {
      gtk_widget_destroy(GTK_WIDGET(window_));
      g_object_unref(window_);
    }
    g_clear_object(&companion_channel_);
    g_clear_object(&primary_channel_);
    for (auto& entry : states_) fl_value_unref(entry.second);
  }

 private:
  GtkWindow* primary_;
  GdkDisplay* display_;
  GtkWindow* window_ = nullptr;
  FlMethodChannel* primary_channel_ = nullptr;
  FlMethodChannel* companion_channel_ = nullptr;
  std::map<std::string, FlValue*> states_;
  std::string mode_ = "library";
  bool active_ = false;
  bool ready_ = false;

  int fullscreen_primary_ = -1;
  bool restore_windowed_ = false;

  bool RefreshWindow() {
    const auto monitors = SelectMonitors(display_);
    if (!active_ || monitors.companion < 0) {
      if (window_) gtk_widget_hide(GTK_WIDGET(window_));
      if (fullscreen_primary_ >= 0 && restore_windowed_) {
        gtk_window_unfullscreen(primary_);
      }
      fullscreen_primary_ = -1;
      return false;
    }

    GdkScreen* screen = gdk_display_get_default_screen(display_);
    if (fullscreen_primary_ < 0) {
      GdkWindow* surface = gtk_widget_get_window(GTK_WIDGET(primary_));
      restore_windowed_ = !surface ||
          !(gdk_window_get_state(surface) & GDK_WINDOW_STATE_FULLSCREEN);
    }
    // Wayland clients cannot move ordinary windows to a chosen output.
    // A monitor-specific fullscreen request works even if the compositor
    // initially mapped the primary window on the companion's screen.
    if (fullscreen_primary_ != monitors.primary) {
      gtk_window_fullscreen_on_monitor(primary_, screen, monitors.primary);
      fullscreen_primary_ = monitors.primary;
    }
    if (!window_) CreateWindow();
    gtk_window_fullscreen_on_monitor(window_, screen, monitors.companion);
    gtk_widget_show(GTK_WIDGET(window_));
    return true;
  }

  void CreateWindow() {
    window_ = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
    g_object_ref_sink(window_);
    gtk_window_set_title(window_, "Tsumiru — second display");
    gtk_window_set_decorated(window_, FALSE);
    gtk_window_set_accept_focus(window_, FALSE);
    gtk_window_set_focus_on_map(window_, FALSE);
    g_signal_connect(window_, "delete-event", G_CALLBACK(CloseWindow), this);

    g_autoptr(FlDartProject) project = fl_dart_project_new();
    gchar command[] = "--dual-screen-companion";
    gchar* arguments[] = {command, nullptr};
    fl_dart_project_set_dart_entrypoint_arguments(project, arguments);
    FlView* view = fl_view_new(project);
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    companion_channel_ = fl_method_channel_new(
        fl_engine_get_binary_messenger(fl_view_get_engine(view)),
        kChannel, FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(companion_channel_, HandleCompanion, this, nullptr);
    gtk_container_add(GTK_CONTAINER(window_), GTK_WIDGET(view));
    gtk_widget_show(GTK_WIDGET(view));
  }

  void SendMode() {
    if (!ready_) return;
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "mode", fl_value_new_string(mode_.c_str()));
    Send(companion_channel_, "setMode", args);
  }

  void SendAvailability(bool available) {
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "available", fl_value_new_bool(available));
    Send(primary_channel_, "onDisplayAvailabilityChanged", args);
  }

  static void Send(FlMethodChannel* channel, const char* method, FlValue* args) {
    fl_method_channel_invoke_method(channel, method, args, nullptr, nullptr, nullptr);
  }

  static void MonitorsChanged(GdkDisplay*, GdkMonitor*, DualScreen* self) {
    self->SendAvailability(self->RefreshWindow());
  }

  static gboolean CloseWindow(GtkWidget*, GdkEvent*, DualScreen* self) {
    self->active_ = false;
    self->RefreshWindow();
    self->SendAvailability(false);
    return TRUE;
  }

  static void HandlePrimary(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    auto* self = static_cast<DualScreen*>(data);
    const std::string method = fl_method_call_get_name(call);
    if (HandleReaderDimPreference(method, call)) return;
    FlValue* args = fl_method_call_get_args(call);
    if (method == "isAvailable" || method == "activate") {
      if (method == "activate") self->active_ = true;
      g_autoptr(FlValue) available = fl_value_new_bool(
          method == "activate" ? self->RefreshWindow() : SelectMonitors(self->display_).companion >= 0);
      fl_method_call_respond_success(call, available, nullptr);
      return;
    }
    if (method == "deactivate") {
      self->active_ = false;
      self->RefreshWindow();
    } else if (method == "setMode") {
      self->mode_ = fl_value_get_string(fl_value_lookup_string(args, "mode"));
      self->SendMode();
    } else if (method == "updateState" || method == "updateWebtoonSplit" ||
               method == "updateLibraryState" || method == "updateDetailsState") {
      FlValue*& state = self->states_[method];
      if (state) fl_value_unref(state);
      state = fl_value_ref(args);
      FlValue* activate_mode = fl_value_lookup_string(args, "activateMode");
      if (activate_mode && fl_value_get_bool(activate_mode)) {
        self->mode_ = method == "updateLibraryState" ? "library" : "details";
      }
      if (self->ready_) Send(self->companion_channel_, method.c_str(), args);
      self->SendMode();
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
  }

  static bool HandleReaderDimPreference(const std::string& method,
                                        FlMethodCall* call) {
    if (method != "getReaderDimmed" && method != "setReaderDimmed") return false;
    g_autofree gchar* path = g_build_filename(g_get_user_config_dir(), APPLICATION_ID,
                                              "bottom-reader-dimmed", nullptr);
    if (method == "getReaderDimmed") {
      g_autofree gchar* contents = nullptr;
      const bool dimmed = g_file_get_contents(path, &contents, nullptr, nullptr) &&
                          g_strcmp0(contents, "1") == 0;
      g_autoptr(FlValue) result = fl_value_new_bool(dimmed);
      fl_method_call_respond_success(call, result, nullptr);
    } else {
      FlValue* args = fl_method_call_get_args(call);
      if (fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
        g_autofree gchar* directory = g_path_get_dirname(path);
        if (g_mkdir_with_parents(directory, 0700) == 0) {
          g_file_set_contents(path, fl_value_get_bool(args) ? "1" : "0", 1,
                              nullptr);
        }
      }
      fl_method_call_respond_success(call, nullptr, nullptr);
    }
    return true;
  }

  static void HandleCompanion(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    auto* self = static_cast<DualScreen*>(data);
    const std::string method = fl_method_call_get_name(call);
    if (method == "ready") {
      self->ready_ = true;
      for (const auto& entry : self->states_) {
        Send(self->companion_channel_, entry.first.c_str(), entry.second);
      }
      self->SendMode();
    } else if (HandleReaderDimPreference(method, call)) {
      return;
    } else if (method.rfind("on", 0) == 0) {
      Send(self->primary_channel_, method.c_str(), fl_method_call_get_args(call));
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
  }
};
}  // namespace

void place_dual_screen_primary(GtkWindow* primary) {
  if (!DualScreenEnabled()) return;
  const auto monitors = SelectMonitors(gtk_widget_get_display(GTK_WIDGET(primary)));
  if (monitors.primary < 0) {
    // Armada uses a separate compositor for each display in Game Mode.
    const gchar* runtime = g_getenv("XDG_RUNTIME_DIR");
    if (runtime != nullptr) {
      g_autofree gchar* primary_socket =
          g_build_filename(runtime, "gamescope-primary", nullptr);
      if (g_file_test(primary_socket, G_FILE_TEST_EXISTS)) {
        gtk_window_fullscreen(primary);
      }
    }
    return;
  }

  // First-run screens can appear before Flutter activates the companion.
  gtk_window_fullscreen_on_monitor(primary, gtk_window_get_screen(primary),
                                  monitors.primary);
}

void register_dual_screen(GtkWindow* primary, FlBinaryMessenger* messenger) {
  if (!DualScreenEnabled()) return;
  g_object_set_data_full(G_OBJECT(primary), "tsumiru-dual-screen",
      new DualScreen(primary, messenger),
      [](gpointer data) { delete static_cast<DualScreen*>(data); });
}
