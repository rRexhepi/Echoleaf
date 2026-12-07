#include "reader_color_picker.h"

#include <cmath>
#include <cstdio>

const gchar* const kReaderColorPickerChannelName =
    "com.rexhep.inkandecho/reader_color_picker";
const gchar* const kReaderColorPickerMethodPickColor = "pickColor";

struct _ReaderColorPicker {
  FlMethodChannel* channel;
  GtkWindow* parent_window;
  GtkWidget* active_dialog;
};

struct PickerDialogContext {
  ReaderColorPicker* picker;
  FlMethodCall* method_call;
  gboolean restore_dark_theme;
  gboolean prev_dark_theme;
  GdkScreen* css_screen;
  GtkCssProvider* css_provider;
};

struct PickerRequest {
  uint32_t initial_rgb24;
  gboolean has_dark_preference;
  gboolean prefer_dark;
  gboolean has_accent;
  uint32_t accent_rgb24;
  gboolean has_on_accent;
  uint32_t on_accent_rgb24;
};

static gboolean parse_picker_request(FlValue* value, PickerRequest* out) {
  if (value == nullptr || out == nullptr) {
    return FALSE;
  }
  *out = PickerRequest{};
  if (fl_value_get_type(value) == FL_VALUE_TYPE_INT) {
    return reader_color_picker_parse_rgb24(value, &out->initial_rgb24);
  }
  if (fl_value_get_type(value) != FL_VALUE_TYPE_MAP) {
    return FALSE;
  }
  FlValue* color_val = fl_value_lookup_string(value, "color");
  if (!reader_color_picker_parse_rgb24(color_val, &out->initial_rgb24)) {
    return FALSE;
  }
  FlValue* dark_val = fl_value_lookup_string(value, "isDark");
  if (dark_val != nullptr && fl_value_get_type(dark_val) == FL_VALUE_TYPE_BOOL) {
    out->has_dark_preference = TRUE;
    out->prefer_dark = fl_value_get_bool(dark_val);
  }
  FlValue* accent_val = fl_value_lookup_string(value, "accent");
  if (reader_color_picker_parse_rgb24(accent_val, &out->accent_rgb24)) {
    out->has_accent = TRUE;
  }
  FlValue* on_accent_val = fl_value_lookup_string(value, "onAccent");
  if (reader_color_picker_parse_rgb24(on_accent_val, &out->on_accent_rgb24)) {
    out->has_on_accent = TRUE;
  }
  return TRUE;
}

static uint32_t clamp_channel_to_byte(gdouble channel) {
  if (!(channel > 0.0)) {
    return 0;
  }
  if (channel >= 1.0) {
    return 255;
  }
  return static_cast<uint32_t>(std::lround(channel * 255.0));
}

static void respond_cancel(FlMethodCall* method_call) {
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_success(method_call, nullptr, &error)) {
    g_warning("Failed to send color picker cancellation: %s", error->message);
  }
}

static void on_dialog_response(GtkDialog* dialog,
                               gint response_id,
                               gpointer user_data) {
  PickerDialogContext* ctx = static_cast<PickerDialogContext*>(user_data);
  FlMethodCall* call = ctx->method_call;
  ctx->method_call = nullptr;

  if (call != nullptr) {
    if (response_id == GTK_RESPONSE_OK) {
      GdkRGBA selected_rgba = {0.0, 0.0, 0.0, 1.0};
      gtk_color_chooser_get_rgba(GTK_COLOR_CHOOSER(dialog), &selected_rgba);
      g_autoptr(FlValue) result =
          fl_value_new_int(reader_color_picker_rgba_to_rgb24(&selected_rgba));
      g_autoptr(GError) error = nullptr;
      if (!fl_method_call_respond_success(call, result, &error)) {
        g_warning("Failed to send color picker result: %s", error->message);
      }
    } else {
      respond_cancel(call);
    }
    g_object_unref(call);
  }

  gtk_widget_destroy(GTK_WIDGET(dialog));
}

static void on_dialog_destroy(GtkWidget* dialog, gpointer user_data) {
  PickerDialogContext* ctx = static_cast<PickerDialogContext*>(user_data);
  if (ctx->picker != nullptr && ctx->picker->active_dialog == dialog) {
    ctx->picker->active_dialog = nullptr;
  }
  if (ctx->css_provider != nullptr) {
    if (ctx->css_screen != nullptr) {
      gtk_style_context_remove_provider_for_screen(
          ctx->css_screen, GTK_STYLE_PROVIDER(ctx->css_provider));
      g_object_unref(ctx->css_screen);
      ctx->css_screen = nullptr;
    }
    g_object_unref(ctx->css_provider);
    ctx->css_provider = nullptr;
  }
  if (ctx->restore_dark_theme) {
    GtkSettings* settings = gtk_settings_get_default();
    if (settings != nullptr) {
      g_object_set(settings, "gtk-application-prefer-dark-theme",
                   ctx->prev_dark_theme, nullptr);
    }
    ctx->restore_dark_theme = FALSE;
  }
  if (ctx->method_call != nullptr) {
    FlMethodCall* call = ctx->method_call;
    ctx->method_call = nullptr;
    respond_cancel(call);
    g_object_unref(call);
  }
  g_free(ctx);
}

static void method_call_cb(FlMethodChannel* /*channel*/,
                           FlMethodCall* method_call,
                           gpointer user_data) {
  ReaderColorPicker* picker = static_cast<ReaderColorPicker*>(user_data);
  const gchar* method = fl_method_call_get_name(method_call);

  if (g_strcmp0(method, kReaderColorPickerMethodPickColor) != 0) {
    g_autoptr(GError) error = nullptr;
    if (!fl_method_call_respond_not_implemented(method_call, &error)) {
      g_warning("Failed to send not implemented response: %s", error->message);
    }
    return;
  }

  PickerRequest request{};
  if (!parse_picker_request(fl_method_call_get_args(method_call), &request)) {
    g_autoptr(GError) error = nullptr;
    if (!fl_method_call_respond_error(
            method_call, "invalid_args",
            "Expected an integer 0xRRGGBB color or map with color in range "
            "0x000000..0xFFFFFF.",
            nullptr, &error)) {
      g_warning("Failed to send invalid_args response: %s", error->message);
    }
    return;
  }

  if (picker->active_dialog != nullptr) {
    g_autoptr(GError) error = nullptr;
    if (!fl_method_call_respond_error(
            method_call, "already_active",
            "A color picker dialog is already open.", nullptr, &error)) {
      g_warning("Failed to send already_active response: %s", error->message);
    }
    return;
  }

  if (picker->parent_window == nullptr ||
      !GTK_IS_WINDOW(picker->parent_window)) {
    g_autoptr(GError) error = nullptr;
    if (!fl_method_call_respond_error(
            method_call, "no_window", "No active Flutter window is available.",
            nullptr, &error)) {
      g_warning("Failed to send no_window response: %s", error->message);
    }
    return;
  }

  gboolean restore_dark_theme = FALSE;
  gboolean prev_dark_theme = FALSE;
  if (request.has_dark_preference) {
    GtkSettings* settings = gtk_settings_get_default();
    if (settings != nullptr) {
      g_object_get(settings, "gtk-application-prefer-dark-theme",
                   &prev_dark_theme, nullptr);
      g_object_set(settings, "gtk-application-prefer-dark-theme",
                   request.prefer_dark, nullptr);
      restore_dark_theme = TRUE;
    }
  }

  GtkWidget* dialog =
      gtk_color_chooser_dialog_new(nullptr, picker->parent_window);
  if (dialog == nullptr) {
    if (restore_dark_theme) {
      GtkSettings* settings = gtk_settings_get_default();
      if (settings != nullptr) {
        g_object_set(settings, "gtk-application-prefer-dark-theme",
                     prev_dark_theme, nullptr);
      }
    }
    g_autoptr(GError) error = nullptr;
    if (!fl_method_call_respond_error(
            method_call, "picker_failed",
            "Failed to create GTK color chooser dialog.", nullptr, &error)) {
      g_warning("Failed to send picker_failed response: %s", error->message);
    }
    return;
  }

  gtk_window_set_modal(GTK_WINDOW(dialog), TRUE);
  gtk_window_set_destroy_with_parent(GTK_WINDOW(dialog), TRUE);
  gtk_color_chooser_set_use_alpha(GTK_COLOR_CHOOSER(dialog), FALSE);

  GdkRGBA initial_rgba = {0.0, 0.0, 0.0, 1.0};
  reader_color_picker_rgb24_to_rgba(request.initial_rgb24, &initial_rgba);
  gtk_color_chooser_set_rgba(GTK_COLOR_CHOOSER(dialog), &initial_rgba);

  PickerDialogContext* ctx = g_new0(PickerDialogContext, 1);
  ctx->picker = picker;
  ctx->method_call = FL_METHOD_CALL(g_object_ref(method_call));
  ctx->restore_dark_theme = restore_dark_theme;
  ctx->prev_dark_theme = prev_dark_theme;

  if (request.has_accent) {
    GtkStyleContext* style_ctx = gtk_widget_get_style_context(dialog);
    gtk_style_context_add_class(style_ctx, "echoleaf-reader-color-picker");
    GdkScreen* screen = gtk_widget_get_screen(dialog);
    if (screen != nullptr) {
      gchar css[512];
      const uint32_t accent = request.accent_rgb24 & 0xFFFFFF;
      const uint32_t on_accent =
          request.has_on_accent
              ? (request.on_accent_rgb24 & 0xFFFFFF)
              : (request.prefer_dark ? 0x141210 : 0xFFFFFF);
      std::snprintf(
          css, sizeof(css),
          ".echoleaf-reader-color-picker button.suggested-action {"
          " background-image: none;"
          " background-color: #%06X;"
          " border-color: #%06X;"
          " color: #%06X;"
          "}"
          ".echoleaf-reader-color-picker entry:focus {"
          " border-color: #%06X;"
          "}"
          ".echoleaf-reader-color-picker scale highlight {"
          " background-color: #%06X;"
          "}",
          accent, accent, on_accent, accent, accent);
      GtkCssProvider* provider = gtk_css_provider_new();
      if (gtk_css_provider_load_from_data(provider, css, -1, nullptr)) {
        gtk_style_context_add_provider_for_screen(
            screen, GTK_STYLE_PROVIDER(provider),
            GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        ctx->css_screen = GDK_SCREEN(g_object_ref(screen));
        ctx->css_provider = provider;
      } else {
        g_object_unref(provider);
      }
    }
  }

  picker->active_dialog = dialog;

  g_signal_connect(dialog, "response", G_CALLBACK(on_dialog_response), ctx);
  g_signal_connect(dialog, "destroy", G_CALLBACK(on_dialog_destroy), ctx);

  gtk_window_present(GTK_WINDOW(dialog));
}

gboolean reader_color_picker_parse_rgb24(FlValue* value, uint32_t* out_rgb24) {
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_INT) {
    return FALSE;
  }
  const int64_t raw = fl_value_get_int(value);
  if (raw < 0 || raw > 0xFFFFFF) {
    return FALSE;
  }
  if (out_rgb24 != nullptr) {
    *out_rgb24 = static_cast<uint32_t>(raw);
  }
  return TRUE;
}

void reader_color_picker_rgb24_to_rgba(uint32_t rgb24, GdkRGBA* out_rgba) {
  out_rgba->red = static_cast<gdouble>((rgb24 >> 16) & 0xFF) / 255.0;
  out_rgba->green = static_cast<gdouble>((rgb24 >> 8) & 0xFF) / 255.0;
  out_rgba->blue = static_cast<gdouble>(rgb24 & 0xFF) / 255.0;
  out_rgba->alpha = 1.0;
}

int64_t reader_color_picker_rgba_to_rgb24(const GdkRGBA* rgba) {
  const uint32_t r = clamp_channel_to_byte(rgba->red);
  const uint32_t g = clamp_channel_to_byte(rgba->green);
  const uint32_t b = clamp_channel_to_byte(rgba->blue);
  return static_cast<int64_t>((r << 16) | (g << 8) | b);
}

ReaderColorPicker* reader_color_picker_new(FlBinaryMessenger* messenger,
                                           GtkWindow* parent_window) {
  ReaderColorPicker* picker = g_new0(ReaderColorPicker, 1);
  picker->parent_window = parent_window;
  if (picker->parent_window != nullptr) {
    g_object_add_weak_pointer(
        G_OBJECT(picker->parent_window),
        reinterpret_cast<gpointer*>(&picker->parent_window));
  }

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  picker->channel = fl_method_channel_new(
      messenger, kReaderColorPickerChannelName, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(picker->channel, method_call_cb,
                                            picker, nullptr);
  return picker;
}

void reader_color_picker_free(ReaderColorPicker* picker) {
  if (picker == nullptr) {
    return;
  }
  if (picker->channel != nullptr) {
    fl_method_channel_set_method_call_handler(picker->channel, nullptr, nullptr,
                                              nullptr);
    g_clear_object(&picker->channel);
  }
  if (picker->active_dialog != nullptr) {
    GtkWidget* dialog = picker->active_dialog;
    gtk_widget_destroy(dialog);
  }
  if (picker->parent_window != nullptr) {
    g_object_remove_weak_pointer(
        G_OBJECT(picker->parent_window),
        reinterpret_cast<gpointer*>(&picker->parent_window));
    picker->parent_window = nullptr;
  }
  g_free(picker);
}
