#ifndef RUNNER_READER_COLOR_PICKER_H_
#define RUNNER_READER_COLOR_PICKER_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <stdint.h>

// Native GTK color chooser MethodChannel bridge for Echoleaf's Custom reader
// theme.
typedef struct _ReaderColorPicker ReaderColorPicker;

extern const gchar* const kReaderColorPickerChannelName;
extern const gchar* const kReaderColorPickerMethodPickColor;

// Registers the `com.rexhep.inkandecho/reader_color_picker` MethodChannel on
// |messenger| and parents color chooser dialogs to |parent_window|.
ReaderColorPicker* reader_color_picker_new(FlBinaryMessenger* messenger,
                                           GtkWindow* parent_window);

// Unregisters the channel handler, closes any active dialog, and releases all
// resources owned by |picker|. Safe to call with nullptr.
void reader_color_picker_free(ReaderColorPicker* picker);

// Parses a direct 0xRRGGBB integer argument in range [0x000000, 0xFFFFFF].
gboolean reader_color_picker_parse_rgb24(FlValue* value, uint32_t* out_rgb24);

// Converts between 0xRRGGBB and opaque GdkRGBA.
void reader_color_picker_rgb24_to_rgba(uint32_t rgb24, GdkRGBA* out_rgba);
int64_t reader_color_picker_rgba_to_rgb24(const GdkRGBA* rgba);

#endif  // RUNNER_READER_COLOR_PICKER_H_
