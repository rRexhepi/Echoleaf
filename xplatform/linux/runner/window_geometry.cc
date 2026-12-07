#include "window_geometry.h"

#include <gdk/gdkkeysyms.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include <string>
#include <vector>

#include "window_geometry_math.h"

namespace {

constexpr guint kGeometrySaveDebounceMs = 150;

std::string GetGeometryFilePath() {
  g_autofree gchar* path = g_build_filename(
      g_get_user_config_dir(), APPLICATION_ID, "window_geometry.ini", nullptr);
  return path != nullptr ? std::string(path) : std::string();
}

bool IsX11Window(GtkWindow* window) {
#ifdef GDK_WINDOWING_X11
  if (window == nullptr) {
    return false;
  }
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  return display != nullptr && GDK_IS_X11_DISPLAY(display);
#else
  (void)window;
  return false;
#endif
}

std::vector<echoleaf::MonitorWorkArea> CollectMonitorWorkAreas(
    GtkWindow* window) {
  std::vector<echoleaf::MonitorWorkArea> monitors;
  if (window == nullptr) {
    return monitors;
  }
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  if (display == nullptr) {
    return monitors;
  }
  const int n_monitors = gdk_display_get_n_monitors(display);
  GdkMonitor* primary = gdk_display_get_primary_monitor(display);

  auto append_monitor = [&monitors](GdkMonitor* monitor) {
    if (monitor == nullptr) {
      return;
    }
    GdkRectangle rect{};
    gdk_monitor_get_workarea(monitor, &rect);
    if (rect.width <= 0 || rect.height <= 0) {
      gdk_monitor_get_geometry(monitor, &rect);
    }
    if (rect.width > 0 && rect.height > 0) {
      echoleaf::MonitorWorkArea area{};
      area.x = rect.x;
      area.y = rect.y;
      area.width = rect.width;
      area.height = rect.height;
      monitors.push_back(area);
    }
  };

  if (primary != nullptr) {
    append_monitor(primary);
  }
  for (int i = 0; i < n_monitors; ++i) {
    GdkMonitor* monitor = gdk_display_get_monitor(display, i);
    if (monitor != nullptr && monitor != primary) {
      append_monitor(monitor);
    }
  }
  return monitors;
}

bool LoadPersistedGeometry(const std::string& path,
                           echoleaf::WindowGeometry* out) {
  if (path.empty() || out == nullptr) {
    return false;
  }
  g_autofree gchar* contents = nullptr;
  gsize length = 0;
  if (!g_file_get_contents(path.c_str(), &contents, &length, nullptr)) {
    return false;
  }
  if (contents == nullptr || length == 0 || length > 8192) {
    return false;
  }
  return echoleaf::ParseWindowGeometryIni(std::string(contents, length), out);
}

void SavePersistedGeometry(const std::string& path,
                           const echoleaf::WindowGeometry& geom) {
  if (path.empty()) {
    return;
  }
  g_autofree gchar* dir = g_path_get_dirname(path.c_str());
  if (dir == nullptr || g_mkdir_with_parents(dir, 0700) != 0) {
    return;
  }
  const std::string serialized = echoleaf::SerializeWindowGeometryIni(geom);
  g_autoptr(GError) error = nullptr;
  if (!g_file_set_contents(path.c_str(), serialized.data(),
                           static_cast<gssize>(serialized.size()), &error)) {
    g_warning("Failed to save window geometry: %s",
              error != nullptr ? error->message : "unknown error");
  }
}

bool IsNonNormalState(GdkWindowState state) {
  return (state & (GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_FULLSCREEN |
                   GDK_WINDOW_STATE_ICONIFIED)) != 0;
}

}  // namespace

struct _DesktopWindowGeometry {
  GtkWindow* window;
  std::string storage_path;
  echoleaf::WindowGeometry saved;
  bool mapped;
  bool is_maximized;
  bool is_fullscreen;
  bool is_iconified;
  bool f11_held;
  bool has_f11_release_time;
  guint32 f11_last_release_time;
  bool dirty;
  guint save_timer_id;
  gulong map_handler_id;
  gulong configure_handler_id;
  gulong state_handler_id;
  gulong delete_handler_id;
  gulong key_press_handler_id;
  gulong key_release_handler_id;
  gulong focus_out_handler_id;
};

static GdkWindowState CurrentGdkWindowState(DesktopWindowGeometry* self) {
  if (self == nullptr || self->window == nullptr ||
      !GTK_IS_WIDGET(self->window)) {
    return static_cast<GdkWindowState>(0);
  }
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (gdk_window == nullptr) {
    return static_cast<GdkWindowState>(0);
  }
  return gdk_window_get_state(gdk_window);
}

static void CaptureLiveGeometry(DesktopWindowGeometry* self) {
  if (self == nullptr || self->window == nullptr ||
      !GTK_IS_WINDOW(self->window) || !self->mapped) {
    return;
  }
  const GdkWindowState gdk_state = CurrentGdkWindowState(self);
  const bool maximized =
      self->is_maximized || ((gdk_state & GDK_WINDOW_STATE_MAXIMIZED) != 0) ||
      gtk_window_is_maximized(self->window);
  const bool fullscreen =
      self->is_fullscreen || ((gdk_state & GDK_WINDOW_STATE_FULLSCREEN) != 0);
  const bool iconified =
      self->is_iconified || ((gdk_state & GDK_WINDOW_STATE_ICONIFIED) != 0);

  if (fullscreen || iconified) {
    return;
  }

  if (maximized) {
    if (!self->saved.maximized) {
      self->saved.maximized = true;
      self->dirty = true;
    }
    return;
  }

  int width = 0;
  int height = 0;
  gtk_window_get_size(self->window, &width, &height);
  if (width >= echoleaf::kMinWindowWidth &&
      height >= echoleaf::kMinWindowHeight &&
      width <= echoleaf::kMaxWindowExtent &&
      height <= echoleaf::kMaxWindowExtent) {
    if (self->saved.width != width || self->saved.height != height) {
      self->saved.width = width;
      self->saved.height = height;
      self->dirty = true;
    }
  }

  if (IsX11Window(self->window)) {
    int x = 0;
    int y = 0;
    gtk_window_get_position(self->window, &x, &y);
    if (!self->saved.has_position || self->saved.x != x || self->saved.y != y) {
      self->saved.x = x;
      self->saved.y = y;
      self->saved.has_position = true;
      self->dirty = true;
    }
  }

  if (self->saved.maximized) {
    self->saved.maximized = false;
    self->dirty = true;
  }
}

static void FlushGeometryToDisk(DesktopWindowGeometry* self) {
  if (self == nullptr) {
    return;
  }
  if (self->save_timer_id != 0) {
    g_source_remove(self->save_timer_id);
    self->save_timer_id = 0;
  }
  if (!self->dirty) {
    return;
  }
  SavePersistedGeometry(self->storage_path, self->saved);
  self->dirty = false;
}

static gboolean OnSaveDebounceTimeout(gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self == nullptr) {
    return G_SOURCE_REMOVE;
  }
  self->save_timer_id = 0;
  CaptureLiveGeometry(self);
  FlushGeometryToDisk(self);
  return G_SOURCE_REMOVE;
}

static void ScheduleGeometrySave(DesktopWindowGeometry* self) {
  if (self == nullptr || !self->mapped) {
    return;
  }
  if (self->save_timer_id != 0) {
    g_source_remove(self->save_timer_id);
  }
  self->save_timer_id = g_timeout_add(kGeometrySaveDebounceMs,
                                      OnSaveDebounceTimeout, self);
}

static gboolean OnMapEvent(GtkWidget* /*widget*/,
                           GdkEvent* /*event*/,
                           gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self != nullptr) {
    self->mapped = true;
  }
  return FALSE;
}

static gboolean OnConfigureEvent(GtkWidget* /*widget*/,
                                 GdkEventConfigure* /*event*/,
                                 gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self == nullptr || !self->mapped) {
    return FALSE;
  }
  const GdkWindowState gdk_state = CurrentGdkWindowState(self);
  if (!self->is_maximized && !self->is_fullscreen && !self->is_iconified &&
      !IsNonNormalState(gdk_state)) {
    ScheduleGeometrySave(self);
  }
  return FALSE;
}

static gboolean OnWindowStateEvent(GtkWidget* /*widget*/,
                                   GdkEventWindowState* event,
                                   gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self == nullptr || event == nullptr) {
    return FALSE;
  }
  self->is_maximized =
      (event->new_window_state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  self->is_fullscreen =
      (event->new_window_state & GDK_WINDOW_STATE_FULLSCREEN) != 0;
  self->is_iconified =
      (event->new_window_state & GDK_WINDOW_STATE_ICONIFIED) != 0;

  if (self->mapped && !self->is_fullscreen && !self->is_iconified) {
    if (self->saved.maximized != self->is_maximized) {
      self->saved.maximized = self->is_maximized;
      self->dirty = true;
    }
    ScheduleGeometrySave(self);
  }
  return FALSE;
}

static gboolean OnDeleteEvent(GtkWidget* /*widget*/,
                              GdkEvent* /*event*/,
                              gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self != nullptr) {
    CaptureLiveGeometry(self);
    self->dirty = true;
    FlushGeometryToDisk(self);
  }
  return FALSE;
}

static gboolean OnKeyPressEvent(GtkWidget* /*widget*/,
                                GdkEventKey* event,
                                gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self == nullptr || event == nullptr || self->window == nullptr ||
      !GTK_IS_WINDOW(self->window)) {
    return FALSE;
  }
  const guint modifiers = event->state & gtk_accelerator_get_default_mod_mask();
  if (event->keyval == GDK_KEY_F11 && modifiers == 0) {
    // Ignore held-key auto-repeat under both detectable auto-repeat (repeated
    // KeyPress while f11_held is true) and legacy X11 synthetic pairs
    // (KeyRelease + KeyPress sharing the exact same X11 timestamp).
    if (self->f11_held ||
        (self->has_f11_release_time &&
         event->time == self->f11_last_release_time)) {
      self->f11_held = true;
      return TRUE;
    }
    self->f11_held = true;
    if (self->is_fullscreen) {
      gtk_window_unfullscreen(self->window);
    } else {
      gtk_window_fullscreen(self->window);
    }
    return TRUE;
  }
  return FALSE;
}

static gboolean OnKeyReleaseEvent(GtkWidget* /*widget*/,
                                  GdkEventKey* event,
                                  gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self != nullptr && event != nullptr && event->keyval == GDK_KEY_F11) {
    self->f11_held = false;
    self->f11_last_release_time = event->time;
    self->has_f11_release_time = true;
  }
  return FALSE;
}

static gboolean OnFocusOutEvent(GtkWidget* /*widget*/,
                                GdkEventFocus* /*event*/,
                                gpointer user_data) {
  DesktopWindowGeometry* self =
      static_cast<DesktopWindowGeometry*>(user_data);
  if (self != nullptr) {
    self->f11_held = false;
  }
  return FALSE;
}

DesktopWindowGeometry* desktop_window_geometry_attach(GtkWindow* window) {
  DesktopWindowGeometry* self = new DesktopWindowGeometry{};
  self->window = window;
  self->storage_path = GetGeometryFilePath();
  self->saved = echoleaf::WindowGeometry{};

  if (window == nullptr) {
    return self;
  }

  g_object_add_weak_pointer(G_OBJECT(self->window),
                            reinterpret_cast<gpointer*>(&self->window));

  const std::vector<echoleaf::MonitorWorkArea> monitors =
      CollectMonitorWorkAreas(window);

  // Enforce a sensible minimum size (capped to the largest monitor work area on
  // tiny displays) while leaving maximum size unrestricted so the window
  // resizes freely up to maximized and full screen.
  int min_w = echoleaf::kMinWindowWidth;
  int min_h = echoleaf::kMinWindowHeight;
  if (!monitors.empty()) {
    echoleaf::MonitorWorkArea largest{0, 0, 0, 0};
    for (size_t i = 0; i < monitors.size(); ++i) {
      largest.width = std::max(largest.width, monitors[i].width);
      largest.height = std::max(largest.height, monitors[i].height);
    }
    echoleaf::ClampMinTrackSizeToWorkArea(min_w, min_h, largest, &min_w,
                                          &min_h);
  }
  GdkGeometry min_hints{};
  min_hints.min_width = min_w;
  min_hints.min_height = min_h;
  gtk_window_set_geometry_hints(window, nullptr, &min_hints, GDK_HINT_MIN_SIZE);
  gtk_window_set_resizable(window, TRUE);

  echoleaf::WindowGeometry loaded{};
  const bool has_saved = LoadPersistedGeometry(self->storage_path, &loaded);
  echoleaf::WindowGeometry candidate =
      has_saved ? loaded : echoleaf::WindowGeometry{};
  if (!IsX11Window(window)) {
    candidate.has_position = false;
  }
  echoleaf::WindowGeometry initial = echoleaf::ClampWindowGeometryToMonitors(
      candidate, monitors, min_w, min_h);

  self->saved = initial;
  self->is_maximized = initial.maximized;

  gtk_window_set_default_size(window, initial.width, initial.height);
  if (initial.has_position) {
    gtk_window_move(window, initial.x, initial.y);
  }
  if (initial.maximized) {
    gtk_window_maximize(window);
  }

  self->map_handler_id = g_signal_connect(window, "map-event",
                                          G_CALLBACK(OnMapEvent), self);
  self->configure_handler_id = g_signal_connect(
      window, "configure-event", G_CALLBACK(OnConfigureEvent), self);
  self->state_handler_id = g_signal_connect(
      window, "window-state-event", G_CALLBACK(OnWindowStateEvent), self);
  self->delete_handler_id = g_signal_connect(
      window, "delete-event", G_CALLBACK(OnDeleteEvent), self);
  self->key_press_handler_id = g_signal_connect(
      window, "key-press-event", G_CALLBACK(OnKeyPressEvent), self);
  self->key_release_handler_id = g_signal_connect(
      window, "key-release-event", G_CALLBACK(OnKeyReleaseEvent), self);
  self->focus_out_handler_id = g_signal_connect(
      window, "focus-out-event", G_CALLBACK(OnFocusOutEvent), self);

  return self;
}

void desktop_window_geometry_free(DesktopWindowGeometry* self) {
  if (self == nullptr) {
    return;
  }
  if (self->save_timer_id != 0) {
    g_source_remove(self->save_timer_id);
    self->save_timer_id = 0;
  }
  if (self->dirty) {
    SavePersistedGeometry(self->storage_path, self->saved);
    self->dirty = false;
  }
  if (self->window != nullptr) {
    if (self->map_handler_id != 0) {
      g_signal_handler_disconnect(self->window, self->map_handler_id);
    }
    if (self->configure_handler_id != 0) {
      g_signal_handler_disconnect(self->window, self->configure_handler_id);
    }
    if (self->state_handler_id != 0) {
      g_signal_handler_disconnect(self->window, self->state_handler_id);
    }
    if (self->delete_handler_id != 0) {
      g_signal_handler_disconnect(self->window, self->delete_handler_id);
    }
    if (self->key_press_handler_id != 0) {
      g_signal_handler_disconnect(self->window, self->key_press_handler_id);
    }
    if (self->key_release_handler_id != 0) {
      g_signal_handler_disconnect(self->window, self->key_release_handler_id);
    }
    if (self->focus_out_handler_id != 0) {
      g_signal_handler_disconnect(self->window, self->focus_out_handler_id);
    }
    g_object_remove_weak_pointer(G_OBJECT(self->window),
                                 reinterpret_cast<gpointer*>(&self->window));
    self->window = nullptr;
  }
  delete self;
}
