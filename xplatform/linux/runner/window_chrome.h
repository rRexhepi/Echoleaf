#ifndef RUNNER_WINDOW_CHROME_H_
#define RUNNER_WINDOW_CHROME_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <stdint.h>

// Per-window GTK headerbar MethodChannel bridge for Echoleaf's Match reading
// theme mode on GNOME/Wayland. Leaves ordinary non-GNOME X11 window-manager
// chrome, dialogs, file pickers, and global GTK settings untouched.
typedef struct _DesktopWindowChrome DesktopWindowChrome;

extern const gchar* const kDesktopWindowChromeChannelName;
extern const gchar* const kDesktopWindowChromeMethodSet;
extern const gchar* const kDesktopWindowChromeMethodReset;

// Registers `com.rexhep.inkandecho/desktop_window_chrome` on |messenger|.
// When |header_bar| is nullptr (e.g. non-GNOME X11 window manager), channel
// calls succeed as no-ops so OS-managed window decorations stay untouched.
DesktopWindowChrome* desktop_window_chrome_new(FlBinaryMessenger* messenger,
                                               GtkWindow* window,
                                               GtkHeaderBar* header_bar);

// Unregisters the channel handler, removes any per-window CSS, disconnects
// theme-change observers, and releases all resources. Safe to call with
// nullptr.
void desktop_window_chrome_free(DesktopWindowChrome* chrome);

// Returns TRUE if |theme_name| names a GTK High Contrast theme.
gboolean desktop_window_chrome_is_high_contrast_theme_name(
    const gchar* theme_name);

#endif  // RUNNER_WINDOW_CHROME_H_
