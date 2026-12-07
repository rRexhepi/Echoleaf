#ifndef FLUTTER_WINDOW_GEOMETRY_H_
#define FLUTTER_WINDOW_GEOMETRY_H_

#include <gtk/gtk.h>

typedef struct _DesktopWindowGeometry DesktopWindowGeometry;

/**
 * desktop_window_geometry_attach:
 * @window: The application's top-level #GtkWindow.
 *
 * Enforces a sensible minimum size without capping maximum size, restores
 * persisted window size/position/maximized state (clamped to current monitor
 * work areas), persists geometry changes across launches, and handles F11
 * fullscreen toggling.
 *
 * Returns: (transfer full): A new #DesktopWindowGeometry instance.
 */
DesktopWindowGeometry* desktop_window_geometry_attach(GtkWindow* window);

/**
 * desktop_window_geometry_free:
 * @geometry: (nullable): The #DesktopWindowGeometry instance to free.
 *
 * Flushes any pending geometry state and disconnects all signal handlers.
 */
void desktop_window_geometry_free(DesktopWindowGeometry* geometry);

#endif  // FLUTTER_WINDOW_GEOMETRY_H_
