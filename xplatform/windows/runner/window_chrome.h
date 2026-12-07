#ifndef RUNNER_WINDOW_CHROME_H_
#define RUNNER_WINDOW_CHROME_H_

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>

#include <cstdint>
#include <memory>
#include <optional>

// Native Win32/DWM titlebar MethodChannel bridge for Echoleaf's Match reading
// theme mode. Applies DWMWA_USE_IMMERSIVE_DARK_MODE (Windows 10 19041+) and
// DWMWA_CAPTION_COLOR / DWMWA_TEXT_COLOR (Windows 11 build 22000+), resets to
// DWMWA_COLOR_DEFAULT and system theme outside Match reading theme, and
// respects Windows High Contrast and unsupported OS builds cleanly.
class DesktopWindowChrome
    : public std::enable_shared_from_this<DesktopWindowChrome> {
 public:
  using RestoreSystemThemeFn = void (*)(HWND);

  static constexpr const char* kChannelName =
      "com.rexhep.inkandecho/desktop_window_chrome";
  static constexpr const char* kMethodSetChrome = "setChrome";
  static constexpr const char* kMethodResetChrome = "resetChrome";

  struct Palette {
    uint32_t background_rgb24 = 0;
    uint32_t foreground_rgb24 = 0;
    bool is_dark = false;
  };

  DesktopWindowChrome(flutter::BinaryMessenger* messenger,
                      HWND owner_window,
                      RestoreSystemThemeFn restore_system_theme);
  ~DesktopWindowChrome();

  DesktopWindowChrome(const DesktopWindowChrome&) = delete;
  DesktopWindowChrome& operator=(const DesktopWindowChrome&) = delete;

  // Registers the method call handler on the Flutter binary messenger.
  void Register();

  // Unregisters the method call handler and clears the owner window handle.
  void Unregister();

  // Re-evaluates system High Contrast and reapplies or resets DWM chrome when
  // the OS fires WM_DWMCOLORIZATIONCOLORCHANGED, WM_THEMECHANGED, or
  // WM_SETTINGCHANGE. Returns true if reading chrome is actively managing the
  // window frame (so callers skip resetting DWM to the OS registry theme).
  bool HandleSystemThemeChange() noexcept;

  // Parses the method-call argument map for setChrome.
  static std::optional<Palette> ParsePaletteArgument(
      const flutter::EncodableValue* argument);

  // Converts an opaque 0xRRGGBB integer to Win32 COLORREF (0x00BBGGRR).
  static COLORREF Rgb24ToColorRef(uint32_t rgb24) noexcept;

  // Returns true when Windows High Contrast mode is currently enabled.
  static bool IsSystemHighContrast() noexcept;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool ApplyRequestedChrome() noexcept;
  void ResetToSystemDecoration() noexcept;

  flutter::BinaryMessenger* messenger_;
  HWND owner_window_;
  RestoreSystemThemeFn restore_system_theme_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::optional<Palette> requested_palette_;
};

#endif  // RUNNER_WINDOW_CHROME_H_
