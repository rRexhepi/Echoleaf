#include <cassert>
#include <cstdio>
#include <string>
#include <vector>

#ifdef TEST_WINDOWS_HEADER
#include "../../windows/runner/window_geometry_math.h"
#else
#include "window_geometry_math.h"
#endif

namespace {

using echoleaf::CenterWindowInWorkArea;
using echoleaf::ClampWindowGeometryToMonitors;
using echoleaf::kDefaultWindowHeight;
using echoleaf::kDefaultWindowWidth;
using echoleaf::kMinWindowHeight;
using echoleaf::kMinWindowWidth;
using echoleaf::MonitorWorkArea;
using echoleaf::ParseWindowGeometryIni;
using echoleaf::SerializeWindowGeometryIni;
using echoleaf::WindowGeometry;

void TestSerializeAndParseRoundTrip() {
  WindowGeometry orig{};
  orig.width = 960;
  orig.height = 640;
  orig.x = 240;
  orig.y = 140;
  orig.has_position = true;
  orig.maximized = true;

  const std::string ini = SerializeWindowGeometryIni(orig);
  WindowGeometry parsed{};
  assert(ParseWindowGeometryIni(ini, &parsed));
  assert(parsed.width == 960);
  assert(parsed.height == 640);
  assert(parsed.x == 240);
  assert(parsed.y == 140);
  assert(parsed.has_position);
  assert(parsed.maximized);

  // Wayland-style geometry without position.
  orig.has_position = false;
  orig.maximized = false;
  const std::string no_pos_ini = SerializeWindowGeometryIni(orig);
  WindowGeometry no_pos_parsed{};
  assert(ParseWindowGeometryIni(no_pos_ini, &no_pos_parsed));
  assert(no_pos_parsed.width == 960);
  assert(no_pos_parsed.height == 640);
  assert(!no_pos_parsed.has_position);
  assert(!no_pos_parsed.maximized);
}

void TestParseNegativeMultiMonitorAndCrlf() {
  const std::string ini =
      "# comment\r\n"
      "[other]\r\n"
      "width = 9999\r\n"
      "[window]\r\n"
      "width = 1100\r\n"
      "height = 700\r\n"
      "x = -1280\r\n"
      "y = -120\r\n"
      "maximized = 0\r\n";
  WindowGeometry parsed{};
  assert(ParseWindowGeometryIni(ini, &parsed));
  assert(parsed.width == 1100);
  assert(parsed.height == 700);
  assert(parsed.has_position);
  assert(parsed.x == -1280);
  assert(parsed.y == -120);
  assert(!parsed.maximized);
}

void TestParseCorruptAndPartialInputs() {
  WindowGeometry out{};
  assert(!ParseWindowGeometryIni("", &out));
  assert(!ParseWindowGeometryIni("[window]\nwidth=900\n", &out));
  assert(!ParseWindowGeometryIni("[window]\nwidth=-10\nheight=600\n", &out));
  assert(!ParseWindowGeometryIni("[window]\nwidth=abc\nheight=600\n", &out));
  assert(!ParseWindowGeometryIni("[window]\nwidth=999999\nheight=600\n", &out));
  assert(out.width == kDefaultWindowWidth);
  assert(out.height == kDefaultWindowHeight);

  // Only x present (missing y) drops position while keeping size.
  WindowGeometry partial{};
  assert(ParseWindowGeometryIni("[window]\nwidth=800\nheight=600\nx=100\n",
                                &partial));
  assert(partial.width == 800);
  assert(partial.height == 600);
  assert(!partial.has_position);
}

void TestClampMinimumAndMaximumToMonitor() {
  std::vector<MonitorWorkArea> monitors = {
      MonitorWorkArea{0, 24, 1920, 1056},
  };

  // Below sensible minimum lifts to kMinWindowWidth x kMinWindowHeight.
  WindowGeometry tiny{};
  tiny.width = 260;
  tiny.height = 200;
  tiny.x = 100;
  tiny.y = 100;
  tiny.has_position = true;
  const WindowGeometry lifted = ClampWindowGeometryToMonitors(tiny, monitors);
  assert(lifted.width == kMinWindowWidth);
  assert(lifted.height == kMinWindowHeight);
  assert(lifted.x == 100);
  assert(lifted.y == 100);

  // DPI-scaled minimum (150% -> 780x720).
  const WindowGeometry lifted_dpi =
      ClampWindowGeometryToMonitors(tiny, monitors, 780, 720);
  assert(lifted_dpi.width == 780);
  assert(lifted_dpi.height == 720);

  // Oversized window clamps to monitor work area.
  WindowGeometry huge{};
  huge.width = 2600;
  huge.height = 1600;
  huge.x = 50;
  huge.y = 50;
  huge.has_position = true;
  const WindowGeometry fit = ClampWindowGeometryToMonitors(huge, monitors);
  assert(fit.width == 1920);
  assert(fit.height == 1056);
  assert(fit.x == 0);
  assert(fit.y == 24);
}

void TestClampDisconnectedAndMultiMonitor() {
  std::vector<MonitorWorkArea> monitors = {
      MonitorWorkArea{0, 0, 1920, 1040},
      MonitorWorkArea{-1920, 0, 1920, 1080},
  };

  // Window mostly on left negative-X monitor stays on left monitor.
  WindowGeometry on_left{};
  on_left.width = 1000;
  on_left.height = 700;
  on_left.x = -1600;
  on_left.y = 120;
  on_left.has_position = true;
  const WindowGeometry left_clamped =
      ClampWindowGeometryToMonitors(on_left, monitors);
  assert(left_clamped.x == -1600);
  assert(left_clamped.y == 120);
  assert(left_clamped.width == 1000);
  assert(left_clamped.height == 700);

  // Window on disconnected monitor far right returns to primary work area.
  WindowGeometry offscreen{};
  offscreen.width = 1000;
  offscreen.height = 700;
  offscreen.x = 4200;
  offscreen.y = 200;
  offscreen.has_position = true;
  const WindowGeometry rescued =
      ClampWindowGeometryToMonitors(offscreen, monitors);
  assert(rescued.x == 920);
  assert(rescued.y == 200);
  assert(rescued.width == 1000);
  assert(rescued.height == 700);
}

void TestTinyMonitorAndCentering() {
  std::vector<MonitorWorkArea> tiny_monitors = {
      MonitorWorkArea{0, 0, 400, 300},
  };
  WindowGeometry g{};
  const WindowGeometry clamped =
      ClampWindowGeometryToMonitors(g, tiny_monitors);
  assert(clamped.width == 400);
  assert(clamped.height == 300);

  MonitorWorkArea work{60, 40, 1860, 1040};
  WindowGeometry centered{};
  centered.width = 1280;
  centered.height = 720;
  CenterWindowInWorkArea(work, &centered);
  assert(centered.has_position);
  assert(centered.x == 60 + (1860 - 1280) / 2);
  assert(centered.y == 40 + (1040 - 720) / 2);
}

}  // namespace

int main() {
  TestSerializeAndParseRoundTrip();
  TestParseNegativeMultiMonitorAndCrlf();
  TestParseCorruptAndPartialInputs();
  TestClampMinimumAndMaximumToMonitor();
  TestClampDisconnectedAndMultiMonitor();
  TestTinyMonitorAndCentering();
  std::puts("window_geometry_math_test: ALL PASSED");
  return 0;
}
