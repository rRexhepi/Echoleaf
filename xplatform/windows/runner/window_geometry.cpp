#include "window_geometry.h"

#include <flutter_windows.h>
#include <objbase.h>
#include <shlobj.h>

#include <cmath>
#include <string>
#include <vector>

namespace echoleaf {

namespace {

constexpr DWORD kMaxGeometryFileBytes = 8192;

BOOL CALLBACK CollectMonitorProc(HMONITOR monitor,
                                 HDC /*hdc*/,
                                 LPRECT /*rect*/,
                                 LPARAM user_data) {
  auto* monitors = reinterpret_cast<std::vector<MonitorWorkArea>*>(user_data);
  if (monitors == nullptr) {
    return FALSE;
  }
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (::GetMonitorInfoW(monitor, &info) == FALSE) {
    return TRUE;
  }
  MonitorWorkArea area{};
  area.x = static_cast<int>(info.rcWork.left);
  area.y = static_cast<int>(info.rcWork.top);
  area.width = static_cast<int>(info.rcWork.right - info.rcWork.left);
  area.height = static_cast<int>(info.rcWork.bottom - info.rcWork.top);
  if (area.width <= 0 || area.height <= 0) {
    return TRUE;
  }
  if ((info.dwFlags & MONITORINFOF_PRIMARY) != 0) {
    monitors->insert(monitors->begin(), area);
  } else {
    monitors->push_back(area);
  }
  return TRUE;
}

bool EnsureDirectoryExists(const std::wstring& dir) {
  if (dir.empty()) {
    return false;
  }
  if (::CreateDirectoryW(dir.c_str(), nullptr) != FALSE) {
    return true;
  }
  return ::GetLastError() == ERROR_ALREADY_EXISTS;
}

UINT QueryDpiForMonitor(HMONITOR monitor) {
  if (monitor == nullptr) {
    return 96;
  }
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  return dpi > 0 ? dpi : 96;
}

}  // namespace

int ScaleForDpi(int logical_px, UINT dpi) {
  const UINT safe_dpi = dpi > 0 ? dpi : 96;
  return static_cast<int>(
      std::lround(logical_px * (static_cast<double>(safe_dpi) / 96.0)));
}

int GetMonitorDpi(HMONITOR monitor) {
  return static_cast<int>(QueryDpiForMonitor(monitor));
}

bool GetMonitorWorkArea(HMONITOR monitor, MonitorWorkArea* out) {
  if (monitor == nullptr || out == nullptr) {
    return false;
  }
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (::GetMonitorInfoW(monitor, &info) == FALSE) {
    return false;
  }
  MonitorWorkArea area{};
  area.x = static_cast<int>(info.rcWork.left);
  area.y = static_cast<int>(info.rcWork.top);
  area.width = static_cast<int>(info.rcWork.right - info.rcWork.left);
  area.height = static_cast<int>(info.rcWork.bottom - info.rcWork.top);
  if (area.width <= 0 || area.height <= 0) {
    return false;
  }
  *out = area;
  return true;
}

void ComputeCappedMinTrackSize(HMONITOR monitor,
                               int* out_min_w,
                               int* out_min_h) {
  const UINT dpi = QueryDpiForMonitor(monitor);
  const int desired_w = ScaleForDpi(kMinWindowWidth, dpi);
  const int desired_h = ScaleForDpi(kMinWindowHeight, dpi);
  MonitorWorkArea work_area{};
  (void)GetMonitorWorkArea(monitor, &work_area);
  ClampMinTrackSizeToWorkArea(desired_w, desired_h, work_area, out_min_w,
                              out_min_h);
}

std::wstring GetWindowGeometryFilePath() {
  PWSTR raw_path = nullptr;
  const HRESULT hr = ::SHGetKnownFolderPath(
      FOLDERID_RoamingAppData, KF_FLAG_CREATE, nullptr, &raw_path);
  if (FAILED(hr) || raw_path == nullptr) {
    if (raw_path != nullptr) {
      ::CoTaskMemFree(raw_path);
    }
    return std::wstring();
  }
  std::wstring base(raw_path);
  ::CoTaskMemFree(raw_path);
  if (base.empty()) {
    return std::wstring();
  }
  return base + L"\\com.rexhep\\ink_and_echo\\window_geometry.ini";
}

std::vector<MonitorWorkArea> EnumerateMonitorWorkAreas() {
  std::vector<MonitorWorkArea> monitors;
  ::EnumDisplayMonitors(nullptr, nullptr, CollectMonitorProc,
                        reinterpret_cast<LPARAM>(&monitors));
  return monitors;
}

bool LoadWindowGeometry(WindowGeometry* out) {
  if (out == nullptr) {
    return false;
  }
  const std::wstring path = GetWindowGeometryFilePath();
  if (path.empty()) {
    return false;
  }

  HANDLE file = ::CreateFileW(
      path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }

  LARGE_INTEGER size{};
  if (::GetFileSizeEx(file, &size) == FALSE || size.QuadPart <= 0 ||
      size.QuadPart > static_cast<LONGLONG>(kMaxGeometryFileBytes)) {
    ::CloseHandle(file);
    return false;
  }

  const DWORD expected = static_cast<DWORD>(size.QuadPart);
  std::string buffer(expected, '\0');
  DWORD total_read = 0;
  while (total_read < expected) {
    DWORD chunk = 0;
    if (::ReadFile(file, &buffer[total_read], expected - total_read, &chunk,
                   nullptr) == FALSE ||
        chunk == 0) {
      break;
    }
    total_read += chunk;
  }
  ::CloseHandle(file);

  if (total_read == 0) {
    return false;
  }
  buffer.resize(total_read);
  return ParseWindowGeometryIni(buffer, out);
}

bool SaveWindowGeometry(const WindowGeometry& geom) {
  const std::wstring path = GetWindowGeometryFilePath();
  if (path.empty()) {
    return false;
  }

  const size_t last_sep = path.find_last_of(L"\\/");
  if (last_sep == std::wstring::npos) {
    return false;
  }
  const std::wstring app_dir = path.substr(0, last_sep);
  const size_t parent_sep = app_dir.find_last_of(L"\\/");
  if (parent_sep != std::wstring::npos) {
    if (!EnsureDirectoryExists(app_dir.substr(0, parent_sep))) {
      return false;
    }
  }
  if (!EnsureDirectoryExists(app_dir)) {
    return false;
  }

  const std::string serialized = SerializeWindowGeometryIni(geom);
  const std::wstring tmp_path = path + L".tmp";

  HANDLE file = ::CreateFileW(tmp_path.c_str(), GENERIC_WRITE, 0, nullptr,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }

  const DWORD total = static_cast<DWORD>(serialized.size());
  DWORD written_total = 0;
  bool write_ok = true;
  while (written_total < total) {
    DWORD chunk = 0;
    if (::WriteFile(file, serialized.data() + written_total,
                    total - written_total, &chunk, nullptr) == FALSE ||
        chunk == 0) {
      write_ok = false;
      break;
    }
    written_total += chunk;
  }
  if (write_ok) {
    (void)::FlushFileBuffers(file);
  }
  ::CloseHandle(file);

  if (!write_ok) {
    ::DeleteFileW(tmp_path.c_str());
    return false;
  }

  if (::MoveFileExW(tmp_path.c_str(), path.c_str(),
                    MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) ==
      FALSE) {
    ::DeleteFileW(tmp_path.c_str());
    return false;
  }
  return true;
}

WindowGeometry ResolveInitialWindowGeometry() {
  const std::vector<MonitorWorkArea> monitors = EnumerateMonitorWorkAreas();
  const POINT origin_pt{0, 0};
  HMONITOR primary_monitor =
      ::MonitorFromPoint(origin_pt, MONITOR_DEFAULTTOPRIMARY);

  WindowGeometry loaded{};
  if (LoadWindowGeometry(&loaded)) {
    HMONITOR target_monitor = primary_monitor;
    if (loaded.has_position) {
      RECT saved_rect{};
      saved_rect.left = loaded.x;
      saved_rect.top = loaded.y;
      saved_rect.right = loaded.x + loaded.width;
      saved_rect.bottom = loaded.y + loaded.height;
      target_monitor = ::MonitorFromRect(&saved_rect, MONITOR_DEFAULTTONEAREST);
    }
    int min_w = 0;
    int min_h = 0;
    ComputeCappedMinTrackSize(target_monitor, &min_w, &min_h);
    WindowGeometry clamped =
        ClampWindowGeometryToMonitors(loaded, monitors, min_w, min_h);
    if (!clamped.has_position && !monitors.empty()) {
      CenterWindowInWorkArea(monitors[0], &clamped);
    }
    return clamped;
  }

  const UINT dpi = QueryDpiForMonitor(primary_monitor);
  WindowGeometry defaults{};
  defaults.width = ScaleForDpi(kDefaultWindowWidth, dpi);
  defaults.height = ScaleForDpi(kDefaultWindowHeight, dpi);
  defaults.has_position = false;
  defaults.maximized = false;

  int min_w = 0;
  int min_h = 0;
  ComputeCappedMinTrackSize(primary_monitor, &min_w, &min_h);
  std::vector<MonitorWorkArea> primary_only;
  if (!monitors.empty()) {
    primary_only.push_back(monitors[0]);
  }
  WindowGeometry clamped =
      ClampWindowGeometryToMonitors(defaults, primary_only, min_w, min_h);
  if (!monitors.empty()) {
    CenterWindowInWorkArea(monitors[0], &clamped);
  } else {
    clamped.x = ScaleForDpi(10, dpi);
    clamped.y = ScaleForDpi(10, dpi);
    clamped.has_position = true;
  }
  return clamped;
}

}  // namespace echoleaf
