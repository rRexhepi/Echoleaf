#include "window_chrome.h"

#include <cstdio>
#include <string.h>

const gchar* const kDesktopWindowChromeChannelName =
    "com.rexhep.inkandecho/desktop_window_chrome";
const gchar* const kDesktopWindowChromeMethodSet = "setChrome";
const gchar* const kDesktopWindowChromeMethodReset = "resetChrome";

#define ECHOLEAF_READING_WINDOW_CLASS "echoleaf-reading-window"
#define ECHOLEAF_READING_HEADERBAR_CLASS "echoleaf-reading-headerbar"
#define ECHOLEAF_HEADERBAR_SEL \
  "window." ECHOLEAF_READING_WINDOW_CLASS " headerbar." ECHOLEAF_READING_HEADERBAR_CLASS
#define ECHOLEAF_TITLEBAR_SEL \
  "window." ECHOLEAF_READING_WINDOW_CLASS " headerbar.titlebar." ECHOLEAF_READING_HEADERBAR_CLASS

namespace {

struct ChromePalette {
  uint32_t background_rgb24;
  uint32_t foreground_rgb24;
  uint32_t border_rgb24;
  gboolean is_dark;
};

}  // namespace

struct _DesktopWindowChrome {
  FlMethodChannel* channel;
  GtkWindow* window;
  GtkHeaderBar* header_bar;
  GdkScreen* css_screen;
  GtkCssProvider* css_provider;
  GtkSettings* observed_settings;
  gulong theme_notify_handler_id;
  gboolean has_requested_palette;
  ChromePalette requested_palette;
};

static gboolean parse_rgb24_field(FlValue* map,
                                  const gchar* key,
                                  uint32_t* out_rgb24) {
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_INT) {
    return FALSE;
  }
  const int64_t raw = fl_value_get_int(value);
  if (raw < 0 || raw > 0xFFFFFF) {
    return FALSE;
  }
  *out_rgb24 = static_cast<uint32_t>(raw);
  return TRUE;
}

static gboolean parse_chrome_palette(FlValue* value, ChromePalette* out) {
  if (value == nullptr || out == nullptr ||
      fl_value_get_type(value) != FL_VALUE_TYPE_MAP) {
    return FALSE;
  }
  *out = ChromePalette{};
  if (!parse_rgb24_field(value, "background", &out->background_rgb24) ||
      !parse_rgb24_field(value, "foreground", &out->foreground_rgb24)) {
    return FALSE;
  }
  if (!parse_rgb24_field(value, "border", &out->border_rgb24)) {
    out->border_rgb24 = out->background_rgb24;
  }
  FlValue* dark_val = fl_value_lookup_string(value, "isDark");
  if (dark_val != nullptr &&
      fl_value_get_type(dark_val) == FL_VALUE_TYPE_BOOL) {
    out->is_dark = fl_value_get_bool(dark_val);
  }
  return TRUE;
}

gboolean desktop_window_chrome_is_high_contrast_theme_name(
    const gchar* theme_name) {
  if (theme_name == nullptr || theme_name[0] == '\0') {
    return FALSE;
  }
  g_autofree gchar* lowered = g_ascii_strdown(theme_name, -1);
  return strstr(lowered, "highcontrast") != nullptr ||
         strstr(lowered, "high-contrast") != nullptr;
}

static gboolean is_system_high_contrast(DesktopWindowChrome* chrome) {
  GtkSettings* settings = chrome->observed_settings;
  if (settings == nullptr) {
    settings = gtk_settings_get_default();
  }
  if (settings == nullptr) {
    return FALSE;
  }
  g_autofree gchar* theme_name = nullptr;
  g_object_get(settings, "gtk-theme-name", &theme_name, nullptr);
  return desktop_window_chrome_is_high_contrast_theme_name(theme_name);
}

static void clear_applied_css(DesktopWindowChrome* chrome) {
  if (chrome->window != nullptr && GTK_IS_WIDGET(chrome->window)) {
    GtkStyleContext* window_ctx =
        gtk_widget_get_style_context(GTK_WIDGET(chrome->window));
    gtk_style_context_remove_class(window_ctx, ECHOLEAF_READING_WINDOW_CLASS);
  }
  if (chrome->header_bar != nullptr && GTK_IS_WIDGET(chrome->header_bar)) {
    GtkStyleContext* header_ctx =
        gtk_widget_get_style_context(GTK_WIDGET(chrome->header_bar));
    gtk_style_context_remove_class(header_ctx,
                                   ECHOLEAF_READING_HEADERBAR_CLASS);
  }
  if (chrome->css_provider != nullptr) {
    if (chrome->css_screen != nullptr) {
      gtk_style_context_remove_provider_for_screen(
          chrome->css_screen, GTK_STYLE_PROVIDER(chrome->css_provider));
      g_clear_object(&chrome->css_screen);
    }
    g_clear_object(&chrome->css_provider);
  }
}

static gboolean apply_requested_css(DesktopWindowChrome* chrome) {
  if (chrome->window == nullptr || !GTK_IS_WINDOW(chrome->window) ||
      chrome->header_bar == nullptr || !GTK_IS_HEADER_BAR(chrome->header_bar)) {
    return FALSE;
  }
  if (!chrome->has_requested_palette || is_system_high_contrast(chrome)) {
    clear_applied_css(chrome);
    return FALSE;
  }

  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(chrome->window));
  if (screen == nullptr) {
    clear_applied_css(chrome);
    return FALSE;
  }

  const uint32_t bg = chrome->requested_palette.background_rgb24 & 0xFFFFFF;
  const uint32_t fg = chrome->requested_palette.foreground_rgb24 & 0xFFFFFF;
  const uint32_t border = chrome->requested_palette.border_rgb24 & 0xFFFFFF;
  const unsigned int fg_r = (fg >> 16) & 0xFF;
  const unsigned int fg_g = (fg >> 8) & 0xFF;
  const unsigned int fg_b = fg & 0xFF;

  char bg_hex[8];
  char fg_hex[8];
  char border_hex[8];
  char fg_backdrop[32];
  char fg_hover[32];
  char fg_active[32];
  std::snprintf(bg_hex, sizeof(bg_hex), "#%06X", bg);
  std::snprintf(fg_hex, sizeof(fg_hex), "#%06X", fg);
  std::snprintf(border_hex, sizeof(border_hex), "#%06X", border);
  std::snprintf(fg_backdrop, sizeof(fg_backdrop), "rgba(%u, %u, %u, 0.72)",
                fg_r, fg_g, fg_b);
  std::snprintf(fg_hover, sizeof(fg_hover), "rgba(%u, %u, %u, 0.14)", fg_r,
                fg_g, fg_b);
  std::snprintf(fg_active, sizeof(fg_active), "rgba(%u, %u, %u, 0.24)", fg_r,
                fg_g, fg_b);

  g_autofree gchar* css = g_strdup_printf(
      ECHOLEAF_HEADERBAR_SEL ","
      ECHOLEAF_TITLEBAR_SEL " {"
      " background-image: none;"
      " background-color: %s;"
      " color: %s;"
      " border-color: %s;"
      " border-bottom-color: %s;"
      " box-shadow: none;"
      " text-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL ":backdrop,"
      ECHOLEAF_TITLEBAR_SEL ":backdrop {"
      " background-image: none;"
      " background-color: %s;"
      " color: %s;"
      " border-color: %s;"
      " border-bottom-color: %s;"
      " box-shadow: none;"
      " text-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL " .title,"
      ECHOLEAF_HEADERBAR_SEL " .subtitle,"
      ECHOLEAF_HEADERBAR_SEL " label {"
      " color: %s;"
      " text-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL ":backdrop .title,"
      ECHOLEAF_HEADERBAR_SEL ":backdrop .subtitle,"
      ECHOLEAF_HEADERBAR_SEL ":backdrop label {"
      " color: %s;"
      " text-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL " button.titlebutton,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton.close {"
      " background-image: none;"
      " background-color: transparent;"
      " color: %s;"
      " border-color: transparent;"
      " box-shadow: none;"
      " text-shadow: none;"
      " -gtk-icon-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL " button.titlebutton:hover,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton:hover,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton.close:hover {"
      " background-image: none;"
      " background-color: %s;"
      " color: %s;"
      " border-color: transparent;"
      " box-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL " button.titlebutton:active,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton:active,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton.close:active {"
      " background-image: none;"
      " background-color: %s;"
      " color: %s;"
      " border-color: transparent;"
      " box-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL " button.titlebutton:backdrop,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton:backdrop,"
      ECHOLEAF_TITLEBAR_SEL " button.titlebutton.close:backdrop {"
      " background-image: none;"
      " background-color: transparent;"
      " color: %s;"
      " border-color: transparent;"
      " box-shadow: none;"
      "}"
      ECHOLEAF_HEADERBAR_SEL " button.titlebutton image {"
      " color: inherit;"
      " -gtk-icon-shadow: none;"
      "}",
      bg_hex, fg_hex, border_hex, border_hex,
      bg_hex, fg_backdrop, border_hex, border_hex,
      fg_hex,
      fg_backdrop,
      fg_hex,
      fg_hover, fg_hex,
      fg_active, fg_hex,
      fg_backdrop);

  if (chrome->css_provider == nullptr) {
    chrome->css_provider = gtk_css_provider_new();
  }
  g_autoptr(GError) css_error = nullptr;
  if (!gtk_css_provider_load_from_data(chrome->css_provider, css, -1,
                                       &css_error)) {
    g_warning("Failed to load desktop window chrome CSS: %s",
              css_error != nullptr ? css_error->message : "unknown error");
    clear_applied_css(chrome);
    return FALSE;
  }

  if (chrome->css_screen != screen) {
    if (chrome->css_screen != nullptr) {
      gtk_style_context_remove_provider_for_screen(
          chrome->css_screen, GTK_STYLE_PROVIDER(chrome->css_provider));
      g_clear_object(&chrome->css_screen);
    }
    gtk_style_context_add_provider_for_screen(
        screen, GTK_STYLE_PROVIDER(chrome->css_provider),
        GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    chrome->css_screen = GDK_SCREEN(g_object_ref(screen));
  }

  GtkStyleContext* window_ctx =
      gtk_widget_get_style_context(GTK_WIDGET(chrome->window));
  gtk_style_context_add_class(window_ctx, ECHOLEAF_READING_WINDOW_CLASS);
  GtkStyleContext* header_ctx =
      gtk_widget_get_style_context(GTK_WIDGET(chrome->header_bar));
  gtk_style_context_add_class(header_ctx, ECHOLEAF_READING_HEADERBAR_CLASS);
  return TRUE;
}

static void on_gtk_theme_name_changed(GObject* /*settings*/,
                                      GParamSpec* /*pspec*/,
                                      gpointer user_data) {
  DesktopWindowChrome* chrome = static_cast<DesktopWindowChrome*>(user_data);
  if (chrome == nullptr || !chrome->has_requested_palette) {
    return;
  }
  apply_requested_css(chrome);
}

static void respond_bool(FlMethodCall* method_call, gboolean value) {
  g_autoptr(FlValue) result = fl_value_new_bool(value);
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_success(method_call, result, &error)) {
    g_warning("Failed to send window chrome response: %s", error->message);
  }
}

static void method_call_cb(FlMethodChannel* /*channel*/,
                           FlMethodCall* method_call,
                           gpointer user_data) {
  DesktopWindowChrome* chrome = static_cast<DesktopWindowChrome*>(user_data);
  const gchar* method = fl_method_call_get_name(method_call);

  if (g_strcmp0(method, kDesktopWindowChromeMethodSet) == 0) {
    ChromePalette palette{};
    if (!parse_chrome_palette(fl_method_call_get_args(method_call), &palette)) {
      g_autoptr(GError) error = nullptr;
      if (!fl_method_call_respond_error(
              method_call, "invalid_args",
              "Expected a map with 0xRRGGBB background and foreground colors.",
              nullptr, &error)) {
        g_warning("Failed to send invalid_args response: %s", error->message);
      }
      return;
    }
    chrome->has_requested_palette = TRUE;
    chrome->requested_palette = palette;
    const gboolean applied = apply_requested_css(chrome);
    respond_bool(method_call, applied);
    return;
  }

  if (g_strcmp0(method, kDesktopWindowChromeMethodReset) == 0) {
    chrome->has_requested_palette = FALSE;
    clear_applied_css(chrome);
    respond_bool(method_call, chrome->header_bar != nullptr);
    return;
  }

  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_not_implemented(method_call, &error)) {
    g_warning("Failed to send not implemented response: %s", error->message);
  }
}

DesktopWindowChrome* desktop_window_chrome_new(FlBinaryMessenger* messenger,
                                               GtkWindow* window,
                                               GtkHeaderBar* header_bar) {
  DesktopWindowChrome* chrome = g_new0(DesktopWindowChrome, 1);
  chrome->window = window;
  if (chrome->window != nullptr) {
    g_object_add_weak_pointer(G_OBJECT(chrome->window),
                              reinterpret_cast<gpointer*>(&chrome->window));
  }
  chrome->header_bar = header_bar;
  if (chrome->header_bar != nullptr) {
    g_object_add_weak_pointer(
        G_OBJECT(chrome->header_bar),
        reinterpret_cast<gpointer*>(&chrome->header_bar));
  }

  GtkSettings* settings = gtk_settings_get_default();
  if (settings != nullptr) {
    chrome->observed_settings = GTK_SETTINGS(g_object_ref(settings));
    chrome->theme_notify_handler_id = g_signal_connect(
        settings, "notify::gtk-theme-name",
        G_CALLBACK(on_gtk_theme_name_changed), chrome);
  }

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  chrome->channel = fl_method_channel_new(
      messenger, kDesktopWindowChromeChannelName, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(chrome->channel, method_call_cb,
                                            chrome, nullptr);
  return chrome;
}

void desktop_window_chrome_free(DesktopWindowChrome* chrome) {
  if (chrome == nullptr) {
    return;
  }
  if (chrome->channel != nullptr) {
    fl_method_channel_set_method_call_handler(chrome->channel, nullptr, nullptr,
                                              nullptr);
    g_clear_object(&chrome->channel);
  }
  if (chrome->observed_settings != nullptr) {
    if (chrome->theme_notify_handler_id != 0) {
      g_signal_handler_disconnect(chrome->observed_settings,
                                  chrome->theme_notify_handler_id);
      chrome->theme_notify_handler_id = 0;
    }
    g_clear_object(&chrome->observed_settings);
  }
  clear_applied_css(chrome);
  if (chrome->header_bar != nullptr) {
    g_object_remove_weak_pointer(
        G_OBJECT(chrome->header_bar),
        reinterpret_cast<gpointer*>(&chrome->header_bar));
    chrome->header_bar = nullptr;
  }
  if (chrome->window != nullptr) {
    g_object_remove_weak_pointer(G_OBJECT(chrome->window),
                                 reinterpret_cast<gpointer*>(&chrome->window));
    chrome->window = nullptr;
  }
  g_free(chrome);
}
