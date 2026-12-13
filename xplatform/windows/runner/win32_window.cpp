#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

// Defined only when the build targets Windows 10 1703 or later.
#ifndef WM_DPICHANGED_BEFOREPARENT
#define WM_DPICHANGED_BEFOREPARENT 0x02E2
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();
  geometry_persistence_enabled_ = false;
  is_shown_ = false;
  initial_maximized_ = false;
  in_size_move_ = false;
  geometry_saved_on_close_ = false;
  is_fullscreen_ = false;

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      Scale(size.width, scale_factor), Scale(size.height, scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::CreateWithSavedGeometry(const std::wstring& title) {
  Destroy();
  is_shown_ = false;
  in_size_move_ = false;
  geometry_saved_on_close_ = false;
  is_fullscreen_ = false;

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const echoleaf::WindowGeometry initial =
      echoleaf::ResolveInitialWindowGeometry();
  last_normal_geometry_ = initial;
  initial_maximized_ = initial.maximized;
  geometry_persistence_enabled_ = true;

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
      initial.x, initial.y, initial.width, initial.height,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    geometry_persistence_enabled_ = false;
    return false;
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  const int show_cmd = initial_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
  initial_maximized_ = false;
  const bool result = ShowWindow(window_handle_, show_cmd) != FALSE;
  is_shown_ = true;
  return result;
}

void Win32Window::ToggleFullscreen() {
  if (window_handle_ == nullptr || ::IsWindow(window_handle_) == FALSE) {
    return;
  }
  if (!is_fullscreen_) {
    CaptureAndSaveGeometry(window_handle_, /*save=*/false);
    pre_fullscreen_style_ = ::GetWindowLongPtr(window_handle_, GWL_STYLE);
    pre_fullscreen_ex_style_ = ::GetWindowLongPtr(window_handle_, GWL_EXSTYLE);
    pre_fullscreen_placement_ = WINDOWPLACEMENT{};
    pre_fullscreen_placement_.length = sizeof(WINDOWPLACEMENT);
    ::GetWindowPlacement(window_handle_, &pre_fullscreen_placement_);

    HMONITOR monitor =
        ::MonitorFromWindow(window_handle_, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (::GetMonitorInfoW(monitor, &mi) == FALSE) {
      return;
    }

    is_fullscreen_ = true;
    ::SetWindowLongPtr(
        window_handle_, GWL_STYLE,
        pre_fullscreen_style_ &
            ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW | WS_MAXIMIZE));
    ::SetWindowLongPtr(
        window_handle_, GWL_EXSTYLE,
        pre_fullscreen_ex_style_ &
            ~static_cast<LONG_PTR>(WS_EX_DLGMODALFRAME | WS_EX_WINDOWEDGE |
                                   WS_EX_CLIENTEDGE | WS_EX_STATICEDGE));
    ::SetWindowPos(window_handle_, HWND_TOP, mi.rcMonitor.left,
                   mi.rcMonitor.top, mi.rcMonitor.right - mi.rcMonitor.left,
                   mi.rcMonitor.bottom - mi.rcMonitor.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    ::SetWindowLongPtr(
        window_handle_, GWL_STYLE,
        pre_fullscreen_style_ & ~static_cast<LONG_PTR>(WS_MAXIMIZE));
    ::SetWindowLongPtr(window_handle_, GWL_EXSTYLE, pre_fullscreen_ex_style_);
    ::SetWindowPlacement(window_handle_, &pre_fullscreen_placement_);
    ::SetWindowPos(window_handle_, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                       SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
}

void Win32Window::CaptureAndSaveGeometry(HWND hwnd, bool save) {
  if (!geometry_persistence_enabled_ || hwnd == nullptr ||
      ::IsWindow(hwnd) == FALSE) {
    return;
  }
  if (is_fullscreen_ || ::IsIconic(hwnd) != FALSE) {
    if (save) {
      SaveGeometryIfEnabled();
    }
    return;
  }
  if (::IsZoomed(hwnd) != FALSE) {
    bool monitor_changed = false;
    HMONITOR current_monitor =
        ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    if (current_monitor != nullptr) {
      HMONITOR saved_monitor = nullptr;
      if (last_normal_geometry_.has_position) {
        RECT saved_rect{};
        saved_rect.left = last_normal_geometry_.x;
        saved_rect.top = last_normal_geometry_.y;
        saved_rect.right =
            last_normal_geometry_.x + last_normal_geometry_.width;
        saved_rect.bottom =
            last_normal_geometry_.y + last_normal_geometry_.height;
        saved_monitor =
            ::MonitorFromRect(&saved_rect, MONITOR_DEFAULTTONEAREST);
      }
      if (!last_normal_geometry_.has_position ||
          saved_monitor != current_monitor) {
        echoleaf::MonitorWorkArea work_area{};
        if (echoleaf::GetMonitorWorkArea(current_monitor, &work_area)) {
          int min_w = 0;
          int min_h = 0;
          echoleaf::ComputeCappedMinTrackSize(current_monitor, &min_w, &min_h);
          const int from_dpi = saved_monitor != nullptr
                                   ? echoleaf::GetMonitorDpi(saved_monitor)
                                   : echoleaf::GetMonitorDpi(current_monitor);
          const int to_dpi = echoleaf::GetMonitorDpi(current_monitor);
          echoleaf::WindowGeometry relocated = last_normal_geometry_;
          relocated.width = echoleaf::ScaleExtentBetweenDpis(
              relocated.width, from_dpi, to_dpi);
          relocated.height = echoleaf::ScaleExtentBetweenDpis(
              relocated.height, from_dpi, to_dpi);
          relocated.has_position = false;
          relocated = echoleaf::ClampWindowGeometryToMonitors(
              relocated, {work_area}, min_w, min_h);
          echoleaf::CenterWindowInWorkArea(work_area, &relocated);
          relocated.maximized = true;
          last_normal_geometry_ = relocated;
          monitor_changed = true;
        }
      }
    }
    last_normal_geometry_.maximized = true;
    if (save || monitor_changed) {
      SaveGeometryIfEnabled();
    }
    return;
  }

  RECT rect{};
  if (::GetWindowRect(hwnd, &rect) != FALSE) {
    const int width = static_cast<int>(rect.right - rect.left);
    const int height = static_cast<int>(rect.bottom - rect.top);
    if (width > 0 && height > 0) {
      last_normal_geometry_.x = static_cast<int>(rect.left);
      last_normal_geometry_.y = static_cast<int>(rect.top);
      last_normal_geometry_.width = width;
      last_normal_geometry_.height = height;
      last_normal_geometry_.has_position = true;
      last_normal_geometry_.maximized = false;
    }
  }
  if (save) {
    SaveGeometryIfEnabled();
  }
}

void Win32Window::SaveGeometryIfEnabled() {
  if (!geometry_persistence_enabled_) {
    return;
  }
  echoleaf::SaveWindowGeometry(last_normal_geometry_);
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_GETMINMAXINFO: {
      if (!is_fullscreen_ && lparam != 0) {
        auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
        HMONITOR monitor =
            ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        int min_w = 0;
        int min_h = 0;
        echoleaf::ComputeCappedMinTrackSize(monitor, &min_w, &min_h);
        mmi->ptMinTrackSize.x = min_w;
        mmi->ptMinTrackSize.y = min_h;
        return 0;
      }
      break;
    }

    case WM_ENTERSIZEMOVE:
      in_size_move_ = true;
      break;

    case WM_EXITSIZEMOVE:
      in_size_move_ = false;
      CaptureAndSaveGeometry(hwnd, /*save=*/true);
      break;

    case WM_MOVE:
      if (is_shown_ && !is_fullscreen_) {
        CaptureAndSaveGeometry(hwnd, /*save=*/false);
      }
      break;

    case WM_CLOSE:
      CaptureAndSaveGeometry(hwnd, /*save=*/true);
      geometry_saved_on_close_ = true;
      break;

    case WM_DESTROY:
      if (!geometry_saved_on_close_) {
        SaveGeometryIfEnabled();
      }
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      if (is_fullscreen_) {
        HMONITOR monitor =
            ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO mi{};
        mi.cbSize = sizeof(mi);
        if (::GetMonitorInfoW(monitor, &mi) != FALSE) {
          SetWindowPos(hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
                       mi.rcMonitor.right - mi.rcMonitor.left,
                       mi.rcMonitor.bottom - mi.rcMonitor.top,
                       SWP_NOOWNERZORDER | SWP_NOACTIVATE);
          return 0;
        }
      }
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      if (is_shown_ && !is_fullscreen_) {
        if (wparam == SIZE_MAXIMIZED) {
          CaptureAndSaveGeometry(hwnd, /*save=*/true);
        } else if (wparam == SIZE_RESTORED) {
          CaptureAndSaveGeometry(hwnd, /*save=*/!in_size_move_);
        }
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  // The engine starts the view at the primary monitor's scale and reads the
  // view's own DPI only on this message, which Windows does not send to a window
  // created directly on another monitor. The size is unchanged, so WM_SIZE is
  // sent by hand to publish the new scale.
  SendMessage(content, WM_DPICHANGED_BEFOREPARENT, 0, 0);
  SendMessage(content, WM_SIZE, SIZE_RESTORED,
              MAKELPARAM(frame.right - frame.left, frame.bottom - frame.top));

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode = 1;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  BOOL enable_dark_mode = (result == ERROR_SUCCESS && light_mode == 0);
  DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                        &enable_dark_mode, sizeof(enable_dark_mode));
}
