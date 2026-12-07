#ifndef ECHOLEAF_DESKTOP_WINDOW_GEOMETRY_MATH_H_
#define ECHOLEAF_DESKTOP_WINDOW_GEOMETRY_MATH_H_

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <limits>
#include <string>
#include <vector>

namespace echoleaf {

constexpr int kDefaultWindowWidth = 1280;
constexpr int kDefaultWindowHeight = 720;
constexpr int kMinWindowWidth = 520;
constexpr int kMinWindowHeight = 480;
constexpr int kMaxWindowExtent = 32768;

// Invisible window frame resize borders (e.g. Win10/11 DWM ~7 px at 100% DPI,
// ~14 px at 200% DPI) legitimately extend slightly outside a monitor's work
// area when snapped or edge-flush. Allow this margin before treating a rect as
// larger than the spanned monitors.
constexpr int kFrameBorderTolerance = 24;
constexpr int kTitleBarGrabHeight = 48;
constexpr int kMinVisibleTitleWidth = 100;
constexpr int kMinVisibleTitleHeight = 24;

struct MonitorWorkArea {
  int x = 0;
  int y = 0;
  int width = 0;
  int height = 0;
};

struct WindowGeometry {
  int width = kDefaultWindowWidth;
  int height = kDefaultWindowHeight;
  int x = 0;
  int y = 0;
  bool has_position = false;
  bool maximized = false;
};

inline void ClampMinTrackSizeToWorkArea(int desired_min_w,
                                        int desired_min_h,
                                        const MonitorWorkArea& work_area,
                                        int* out_min_w,
                                        int* out_min_h) {
  int min_w = std::max(1, desired_min_w);
  int min_h = std::max(1, desired_min_h);
  if (work_area.width > 0) {
    min_w = std::min(min_w, work_area.width);
  }
  if (work_area.height > 0) {
    min_h = std::min(min_h, work_area.height);
  }
  if (out_min_w != nullptr) {
    *out_min_w = min_w;
  }
  if (out_min_h != nullptr) {
    *out_min_h = min_h;
  }
}

inline int ScaleExtentBetweenDpis(int extent, int from_dpi, int to_dpi) {
  if (extent <= 0 || from_dpi <= 0 || to_dpi <= 0 || from_dpi == to_dpi) {
    return extent;
  }
  const int64_t scaled =
      (static_cast<int64_t>(extent) * static_cast<int64_t>(to_dpi) +
       static_cast<int64_t>(from_dpi) / 2) /
      static_cast<int64_t>(from_dpi);
  if (scaled < 1) {
    return 1;
  }
  if (scaled > kMaxWindowExtent) {
    return kMaxWindowExtent;
  }
  return static_cast<int>(scaled);
}

inline std::string TrimAsciiWhitespace(const std::string& input) {
  size_t start = 0;
  while (start < input.size() &&
         std::isspace(static_cast<unsigned char>(input[start]))) {
    ++start;
  }
  size_t end = input.size();
  while (end > start &&
         std::isspace(static_cast<unsigned char>(input[end - 1]))) {
    --end;
  }
  return input.substr(start, end - start);
}

inline bool ParseStrictInt(const std::string& text, int* out) {
  if (text.empty() || out == nullptr) {
    return false;
  }
  if (std::isspace(static_cast<unsigned char>(text[0]))) {
    return false;
  }
  errno = 0;
  char* end = nullptr;
  const long value = std::strtol(text.c_str(), &end, 10);
  if (errno != 0 || end == text.c_str() || *end != '\0') {
    return false;
  }
  if (value < std::numeric_limits<int>::min() ||
      value > std::numeric_limits<int>::max()) {
    return false;
  }
  *out = static_cast<int>(value);
  return true;
}

inline bool ParseStrictBool(const std::string& text, bool* out) {
  if (out == nullptr) {
    return false;
  }
  std::string lowered;
  lowered.reserve(text.size());
  for (size_t i = 0; i < text.size(); ++i) {
    lowered.push_back(
        static_cast<char>(std::tolower(static_cast<unsigned char>(text[i]))));
  }
  if (lowered == "true" || lowered == "1") {
    *out = true;
    return true;
  }
  if (lowered == "false" || lowered == "0") {
    *out = false;
    return true;
  }
  return false;
}

inline bool ParseWindowGeometryIni(const std::string& content,
                                   WindowGeometry* out) {
  if (out == nullptr) {
    return false;
  }
  WindowGeometry parsed{};
  bool has_width = false;
  bool has_height = false;
  bool has_x = false;
  bool has_y = false;
  bool in_window_section = false;
  bool saw_any_section = false;

  size_t line_start = 0;
  while (line_start <= content.size()) {
    const size_t newline = content.find('\n', line_start);
    const std::string raw_line =
        (newline == std::string::npos)
            ? content.substr(line_start)
            : content.substr(line_start, newline - line_start);
    if (newline == std::string::npos) {
      line_start = content.size() + 1;
    } else {
      line_start = newline + 1;
    }

    const std::string trimmed = TrimAsciiWhitespace(raw_line);
    if (trimmed.empty() || trimmed[0] == '#' || trimmed[0] == ';') {
      continue;
    }
    if (trimmed.front() == '[' && trimmed.back() == ']') {
      saw_any_section = true;
      const std::string section =
          TrimAsciiWhitespace(trimmed.substr(1, trimmed.size() - 2));
      in_window_section = (section == "window");
      continue;
    }
    if (saw_any_section && !in_window_section) {
      continue;
    }
    const size_t eq = trimmed.find('=');
    if (eq == std::string::npos) {
      continue;
    }
    const std::string key = TrimAsciiWhitespace(trimmed.substr(0, eq));
    const std::string val = TrimAsciiWhitespace(trimmed.substr(eq + 1));

    int int_val = 0;
    bool bool_val = false;
    if (key == "width") {
      if (ParseStrictInt(val, &int_val) && int_val > 0 &&
          int_val <= kMaxWindowExtent) {
        parsed.width = int_val;
        has_width = true;
      }
    } else if (key == "height") {
      if (ParseStrictInt(val, &int_val) && int_val > 0 &&
          int_val <= kMaxWindowExtent) {
        parsed.height = int_val;
        has_height = true;
      }
    } else if (key == "x") {
      if (ParseStrictInt(val, &int_val) && int_val >= -kMaxWindowExtent &&
          int_val <= kMaxWindowExtent) {
        parsed.x = int_val;
        has_x = true;
      }
    } else if (key == "y") {
      if (ParseStrictInt(val, &int_val) && int_val >= -kMaxWindowExtent &&
          int_val <= kMaxWindowExtent) {
        parsed.y = int_val;
        has_y = true;
      }
    } else if (key == "maximized") {
      if (ParseStrictBool(val, &bool_val)) {
        parsed.maximized = bool_val;
      }
    }
  }

  if (!has_width || !has_height) {
    *out = WindowGeometry{};
    return false;
  }
  parsed.has_position = has_x && has_y;
  if (!parsed.has_position) {
    parsed.x = 0;
    parsed.y = 0;
  }
  *out = parsed;
  return true;
}

inline std::string SerializeWindowGeometryIni(const WindowGeometry& geom) {
  std::string out;
  out.reserve(96);
  out += "[window]\n";
  out += "width=" + std::to_string(geom.width) + "\n";
  out += "height=" + std::to_string(geom.height) + "\n";
  if (geom.has_position) {
    out += "x=" + std::to_string(geom.x) + "\n";
    out += "y=" + std::to_string(geom.y) + "\n";
  }
  out += std::string("maximized=") + (geom.maximized ? "true\n" : "false\n");
  return out;
}

inline WindowGeometry ClampWindowGeometryToMonitors(
    const WindowGeometry& input,
    const std::vector<MonitorWorkArea>& monitors,
    int min_width = kMinWindowWidth,
    int min_height = kMinWindowHeight) {
  WindowGeometry result = input;
  if (result.width <= 0) {
    result.width = kDefaultWindowWidth;
  }
  if (result.height <= 0) {
    result.height = kDefaultWindowHeight;
  }
  const int safe_min_w = std::max(1, min_width);
  const int safe_min_h = std::max(1, min_height);
  result.width = std::max(result.width, safe_min_w);
  result.height = std::max(result.height, safe_min_h);

  std::vector<MonitorWorkArea> valid_monitors;
  for (size_t i = 0; i < monitors.size(); ++i) {
    if (monitors[i].width > 0 && monitors[i].height > 0) {
      valid_monitors.push_back(monitors[i]);
    }
  }
  if (valid_monitors.empty()) {
    return result;
  }

  // Without a saved position (e.g. Wayland), we cannot know which monitor the
  // compositor will place the window on. Only clamp against the largest active
  // monitor dimensions so a window from a larger screen is not shrunk to fit
  // an unrelated smaller monitor.
  if (!result.has_position) {
    int max_mon_w = 0;
    int max_mon_h = 0;
    for (size_t i = 0; i < valid_monitors.size(); ++i) {
      max_mon_w = std::max(max_mon_w, valid_monitors[i].width);
      max_mon_h = std::max(max_mon_h, valid_monitors[i].height);
    }
    const int effective_min_w = std::min(safe_min_w, max_mon_w);
    const int effective_min_h = std::min(safe_min_h, max_mon_h);
    result.width = std::max(effective_min_w, std::min(result.width, max_mon_w));
    result.height =
        std::max(effective_min_h, std::min(result.height, max_mon_h));
    return result;
  }

  const int64_t r_left = result.x;
  const int64_t r_top = result.y;
  const int64_t r_right = r_left + result.width;
  const int64_t r_bottom = r_top + result.height;
  const int64_t grab_bottom =
      r_top + std::min(result.height, kTitleBarGrabHeight);
  const int64_t center_x = r_left + result.width / 2;
  const int64_t center_y = r_top + result.height / 2;

  MonitorWorkArea target = valid_monitors[0];
  int64_t best_area = 0;
  bool found_intersect = false;
  int64_t best_dist_sq = std::numeric_limits<int64_t>::max();

  int64_t hit_min_x = std::numeric_limits<int64_t>::max();
  int64_t hit_min_y = std::numeric_limits<int64_t>::max();
  int64_t hit_max_x = std::numeric_limits<int64_t>::min();
  int64_t hit_max_y = std::numeric_limits<int64_t>::min();
  bool title_bar_reachable = false;

  for (size_t i = 0; i < valid_monitors.size(); ++i) {
    const MonitorWorkArea& m = valid_monitors[i];
    const int64_t m_left = m.x;
    const int64_t m_top = m.y;
    const int64_t m_right = m_left + m.width;
    const int64_t m_bottom = m_top + m.height;

    const int64_t ix_left = std::max(r_left, m_left);
    const int64_t ix_top = std::max(r_top, m_top);
    const int64_t ix_right = std::min(r_right, m_right);
    const int64_t ix_bottom = std::min(r_bottom, m_bottom);
    if (ix_right > ix_left && ix_bottom > ix_top) {
      const int64_t area = (ix_right - ix_left) * (ix_bottom - ix_top);
      if (!found_intersect || area > best_area) {
        found_intersect = true;
        best_area = area;
        target = m;
      }
      hit_min_x = std::min(hit_min_x, m_left);
      hit_min_y = std::min(hit_min_y, m_top);
      hit_max_x = std::max(hit_max_x, m_right);
      hit_max_y = std::max(hit_max_y, m_bottom);

      const int64_t grab_top = std::max(r_top, m_top);
      const int64_t grab_bot = std::min(grab_bottom, m_bottom);
      const int64_t required_w =
          std::min(kMinVisibleTitleWidth, std::min(result.width, m.width));
      const int64_t required_h =
          std::min(kMinVisibleTitleHeight, std::min(result.height, m.height));
      if ((ix_right - ix_left) >= required_w &&
          (grab_bot - grab_top) >= required_h) {
        title_bar_reachable = true;
      }
    } else if (!found_intersect) {
      const int64_t clamped_x = std::max(m_left, std::min(center_x, m_right));
      const int64_t clamped_y = std::max(m_top, std::min(center_y, m_bottom));
      const int64_t dx = center_x - clamped_x;
      const int64_t dy = center_y - clamped_y;
      const int64_t dist_sq = dx * dx + dy * dy;
      if (dist_sq < best_dist_sq) {
        best_dist_sq = dist_sq;
        target = m;
      }
    }
  }

  // Preserve exact coordinates and dimensions whenever the window's title bar
  // is reachable on screen and the window fits within the monitor(s) it spans
  // (allowing for invisible frame borders on snapped / edge-flush windows and
  // windows intentionally spanning multiple monitors).
  if (found_intersect && title_bar_reachable) {
    const int64_t spanned_w = hit_max_x - hit_min_x;
    const int64_t spanned_h = hit_max_y - hit_min_y;
    const bool fits_spanned =
        static_cast<int64_t>(result.width) <=
            spanned_w + 2 * kFrameBorderTolerance &&
        static_cast<int64_t>(result.height) <=
            spanned_h + 2 * kFrameBorderTolerance;
    if (fits_spanned) {
      return result;
    }
  }

  const int effective_min_w = std::min(safe_min_w, target.width);
  const int effective_min_h = std::min(safe_min_h, target.height);
  result.width = std::max(effective_min_w, std::min(result.width, target.width));
  result.height =
      std::max(effective_min_h, std::min(result.height, target.height));

  const int max_x = target.x + target.width - result.width;
  const int max_y = target.y + target.height - result.height;
  result.x = std::max(target.x, std::min(result.x, max_x));
  result.y = std::max(target.y, std::min(result.y, max_y));

  return result;
}

inline void CenterWindowInWorkArea(const MonitorWorkArea& work_area,
                                   WindowGeometry* geom) {
  if (geom == nullptr || work_area.width <= 0 || work_area.height <= 0) {
    return;
  }
  const int avail_w = std::max(0, work_area.width - geom->width);
  const int avail_h = std::max(0, work_area.height - geom->height);
  geom->x = work_area.x + avail_w / 2;
  geom->y = work_area.y + avail_h / 2;
  geom->has_position = true;
}

}  // namespace echoleaf

#endif  // ECHOLEAF_DESKTOP_WINDOW_GEOMETRY_MATH_H_
