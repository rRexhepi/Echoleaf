#ifndef RUNNER_WINDOW_GEOMETRY_H_
#define RUNNER_WINDOW_GEOMETRY_H_

#include <windows.h>

#include <string>
#include <vector>

#include "window_geometry_math.h"

namespace echoleaf {

// Scales a logical pixel length (at 96 DPI) to physical pixels for |dpi|.
int ScaleForDpi(int logical_px, UINT dpi);

// Returns the effective DPI for |monitor|, defaulting to 96 if unavailable.
int GetMonitorDpi(HMONITOR monitor);

// Queries the work area of |monitor| in virtual-screen coordinates.
bool GetMonitorWorkArea(HMONITOR monitor, MonitorWorkArea* out);

// Computes the DPI-scaled minimum track size for |monitor|, capped to the
// monitor's work area so high-DPI small screens never force a window larger
// than the display.
void ComputeCappedMinTrackSize(HMONITOR monitor,
                               int* out_min_w,
                               int* out_min_h);

// Returns the full path to `%APPDATA%\com.rexhep\ink_and_echo\window_geometry.ini`,
// or an empty string if the roaming app-data folder cannot be queried.
std::wstring GetWindowGeometryFilePath();

// Enumerates active monitor work areas in virtual-screen coordinates with the
// primary monitor placed at index 0.
std::vector<MonitorWorkArea> EnumerateMonitorWorkAreas();

// Loads persisted window geometry from disk. Returns false if absent or corrupt.
bool LoadWindowGeometry(WindowGeometry* out);

// Atomically persists |geom| to disk. Returns true on success.
bool SaveWindowGeometry(const WindowGeometry& geom);

// Resolves initial physical virtual-screen bounds (and maximized flag) for the
// top-level window, falling back to a DPI-scaled centered 1280x720 default and
// clamping saved bounds to active monitor work areas and DPI-scaled minimums.
WindowGeometry ResolveInitialWindowGeometry();

}  // namespace echoleaf

#endif  // RUNNER_WINDOW_GEOMETRY_H_
