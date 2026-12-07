#include <cassert>
#include <cstdio>
#include <string>
#include <vector>

#include "window_geometry_math.h"

namespace {

using echoleaf::CenterWindowInWorkArea;
using echoleaf::ClampMinTrackSizeToWorkArea;
using echoleaf::ClampWindowGeometryToMonitors;
using echoleaf::kDefaultWindowHeight;
using echoleaf::kDefaultWindowWidth;
using echoleaf::kMinWindowHeight;
using echoleaf::kMinWindowWidth;
using echoleaf::MonitorWorkArea;
using echoleaf::ParseWindowGeometryIni;
using echoleaf::ScaleExtentBetweenDpis;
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

void TestWinLeftSnappedAndSpanningRestoreExactly() {
  // Review item 1: Win+Left snapped window with Windows invisible resize
  // borders (-7, 0, 974x1047) on a 1920x1040 work area must restore verbatim.
  std::vector<MonitorWorkArea> single = {
      MonitorWorkArea{0, 0, 1920, 1040},
  };
  WindowGeometry snapped_left{};
  snapped_left.x = -7;
  snapped_left.y = 0;
  snapped_left.width = 974;
  snapped_left.height = 1047;
  snapped_left.has_position = true;
  const WindowGeometry restored_left =
      ClampWindowGeometryToMonitors(snapped_left, single);
  assert(restored_left.x == -7);
  assert(restored_left.y == 0);
  assert(restored_left.width == 974);
  assert(restored_left.height == 1047);

  // Edge-flush right snap with invisible borders.
  WindowGeometry snapped_right{};
  snapped_right.x = 953;
  snapped_right.y = 0;
  snapped_right.width = 974;
  snapped_right.height = 1047;
  snapped_right.has_position = true;
  const WindowGeometry restored_right =
      ClampWindowGeometryToMonitors(snapped_right, single);
  assert(restored_right.x == 953);
  assert(restored_right.y == 0);
  assert(restored_right.width == 974);
  assert(restored_right.height == 1047);

  // Window spanning two side-by-side monitors must not be shrunk to one.
  std::vector<MonitorWorkArea> dual = {
      MonitorWorkArea{0, 0, 1920, 1040},
      MonitorWorkArea{1920, 0, 1920, 1040},
  };
  WindowGeometry spanning{};
  spanning.x = 1200;
  spanning.y = 80;
  spanning.width = 2200;
  spanning.height = 860;
  spanning.has_position = true;
  const WindowGeometry restored_span =
      ClampWindowGeometryToMonitors(spanning, dual);
  assert(restored_span.x == 1200);
  assert(restored_span.y == 80);
  assert(restored_span.width == 2200);
  assert(restored_span.height == 860);
}

void TestWaylandNoPositionDoesNotShrinkToFirstMonitor() {
  // Review item 2: on Wayland there is no saved position or primary monitor;
  // a 2400x1300 window from an external screen must not be shrunk to an
  // unrelated smaller first monitor (1920x1080) when a larger monitor exists.
  std::vector<MonitorWorkArea> mixed = {
      MonitorWorkArea{0, 0, 1920, 1080},
      MonitorWorkArea{1920, 0, 3840, 2160},
  };
  WindowGeometry wayland_large{};
  wayland_large.width = 2400;
  wayland_large.height = 1300;
  wayland_large.has_position = false;
  const WindowGeometry restored =
      ClampWindowGeometryToMonitors(wayland_large, mixed);
  assert(!restored.has_position);
  assert(restored.width == 2400);
  assert(restored.height == 1300);

  // When the external monitor is disconnected leaving only 1920x1080, clamp to
  // the remaining display.
  std::vector<MonitorWorkArea> laptop_only = {
      MonitorWorkArea{0, 0, 1920, 1080},
  };
  const WindowGeometry clamped =
      ClampWindowGeometryToMonitors(wayland_large, laptop_only);
  assert(!clamped.has_position);
  assert(clamped.width == 1920);
  assert(clamped.height == 1080);
}

void TestMinTrackSizeCappedToWorkArea() {
  // Review item 6: 1280x800 display at 200% DPI scales 520x480 to 1040x960,
  // which must be capped to the monitor work area height (e.g. 720 or 800) so
  // WM_GETMINMAXINFO never forces a window taller than the screen.
  MonitorWorkArea scaled_display{0, 0, 1280, 720};
  int min_w = 0;
  int min_h = 0;
  ClampMinTrackSizeToWorkArea(1040, 960, scaled_display, &min_w, &min_h);
  assert(min_w == 1040);
  assert(min_h == 720);

  MonitorWorkArea tiny_display{0, 0, 400, 300};
  ClampMinTrackSizeToWorkArea(520, 480, tiny_display, &min_w, &min_h);
  assert(min_w == 400);
  assert(min_h == 300);

  MonitorWorkArea normal_display{0, 0, 1920, 1040};
  ClampMinTrackSizeToWorkArea(520, 480, normal_display, &min_w, &min_h);
  assert(min_w == 520);
  assert(min_h == 480);
}

void TestClampMinimumOversizedAndUnreachable() {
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

  // Oversized window larger than the monitor clamps to monitor work area.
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

  // Title bar shoved completely above the top of the monitor is unreachable
  // and must be brought back into the work area.
  WindowGeometry above_top{};
  above_top.width = 1000;
  above_top.height = 700;
  above_top.x = 200;
  above_top.y = -200;
  above_top.has_position = true;
  const WindowGeometry rescued_top =
      ClampWindowGeometryToMonitors(above_top, monitors);
  assert(rescued_top.x == 200);
  assert(rescued_top.y == 24);
  assert(rescued_top.width == 1000);
  assert(rescued_top.height == 700);
}

void TestClampDisconnectedAndMultiMonitor() {
  std::vector<MonitorWorkArea> monitors = {
      MonitorWorkArea{0, 0, 1920, 1040},
      MonitorWorkArea{-1920, 0, 1920, 1080},
  };

  // Window on left negative-X monitor restores verbatim.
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

void TestScaleExtentBetweenDpis() {
  // Moving a maximized window from a 150% monitor (144 DPI) to a 100% monitor
  // (96 DPI) must rescale its 1440x960 normal restore size to 960x640 rather
  // than restoring 1.5x too large.
  assert(ScaleExtentBetweenDpis(1440, 144, 96) == 960);
  assert(ScaleExtentBetweenDpis(960, 144, 96) == 640);

  // Reverse direction (100% -> 150%) and mixed fractional scales (125% -> 150%).
  assert(ScaleExtentBetweenDpis(960, 96, 144) == 1440);
  assert(ScaleExtentBetweenDpis(640, 96, 144) == 960);
  assert(ScaleExtentBetweenDpis(1200, 120, 144) == 1440);
  assert(ScaleExtentBetweenDpis(800, 120, 144) == 960);

  // Equal or invalid DPI leaves the extent unchanged.
  assert(ScaleExtentBetweenDpis(1000, 96, 96) == 1000);
  assert(ScaleExtentBetweenDpis(1000, 0, 96) == 1000);
  assert(ScaleExtentBetweenDpis(1000, 96, 0) == 1000);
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
  TestWinLeftSnappedAndSpanningRestoreExactly();
  TestWaylandNoPositionDoesNotShrinkToFirstMonitor();
  TestMinTrackSizeCappedToWorkArea();
  TestClampMinimumOversizedAndUnreachable();
  TestClampDisconnectedAndMultiMonitor();
  TestScaleExtentBetweenDpis();
  TestTinyMonitorAndCentering();
  std::puts("window_geometry_math_test: ALL PASSED");
  return 0;
}
