#include "window_chrome.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>

#include <utility>
#include <variant>

namespace {

// DWM window attribute values documented on Microsoft Learn under
// DWMWINDOWATTRIBUTE. Declared as typed constants so builds succeed cleanly
// across both older (< 10.0.22000.0) and newer Windows SDKs without macro
// shadowing.
// - DWMWA_USE_IMMERSIVE_DARK_MODE (20): Windows 10 build 19041+
// - DWMWA_CAPTION_COLOR (35), DWMWA_TEXT_COLOR (36): Windows 11 build 22000+
constexpr DWORD kDwmwaUseImmersiveDarkMode = 20;
constexpr DWORD kDwmwaCaptionColor = 35;
constexpr DWORD kDwmwaTextColor = 36;
constexpr COLORREF kDwmwaColorDefault = 0xFFFFFFFFu;

std::optional<uint32_t> LookupRgb24Field(const flutter::EncodableMap& map,
                                         const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) {
    return std::nullopt;
  }
  const std::optional<int64_t> raw = it->second.TryGetLongValue();
  if (!raw.has_value() || *raw < 0 || *raw > 0xFFFFFF) {
    return std::nullopt;
  }
  return static_cast<uint32_t>(*raw);
}

}  // namespace

DesktopWindowChrome::DesktopWindowChrome(
    flutter::BinaryMessenger* messenger,
    HWND owner_window,
    RestoreSystemThemeFn restore_system_theme)
    : messenger_(messenger),
      owner_window_(owner_window),
      restore_system_theme_(restore_system_theme) {}

DesktopWindowChrome::~DesktopWindowChrome() {
  Unregister();
}

void DesktopWindowChrome::Register() {
  if (!messenger_ || channel_) {
    return;
  }

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger_, kChannelName, &flutter::StandardMethodCodec::GetInstance());

  std::weak_ptr<DesktopWindowChrome> weak_self = shared_from_this();
  channel_->SetMethodCallHandler(
      [weak_self](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        auto self = weak_self.lock();
        if (!self) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        self->HandleMethodCall(call, std::move(result));
      });
}

void DesktopWindowChrome::Unregister() {
  owner_window_ = nullptr;
  requested_palette_.reset();
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
  messenger_ = nullptr;
}

// static
std::optional<DesktopWindowChrome::Palette>
DesktopWindowChrome::ParsePaletteArgument(
    const flutter::EncodableValue* argument) {
  if (argument == nullptr) {
    return std::nullopt;
  }
  const auto* map = std::get_if<flutter::EncodableMap>(argument);
  if (map == nullptr) {
    return std::nullopt;
  }
  const std::optional<uint32_t> background =
      LookupRgb24Field(*map, "background");
  const std::optional<uint32_t> foreground =
      LookupRgb24Field(*map, "foreground");
  if (!background.has_value() || !foreground.has_value()) {
    return std::nullopt;
  }

  Palette palette{};
  palette.background_rgb24 = *background;
  palette.foreground_rgb24 = *foreground;
  const auto dark_it = map->find(flutter::EncodableValue("isDark"));
  if (dark_it != map->end()) {
    if (const auto* is_dark = std::get_if<bool>(&dark_it->second)) {
      palette.is_dark = *is_dark;
    }
  }
  return palette;
}

// static
COLORREF DesktopWindowChrome::Rgb24ToColorRef(uint32_t rgb24) noexcept {
  const BYTE r = static_cast<BYTE>((rgb24 >> 16) & 0xFF);
  const BYTE g = static_cast<BYTE>((rgb24 >> 8) & 0xFF);
  const BYTE b = static_cast<BYTE>(rgb24 & 0xFF);
  return RGB(r, g, b);
}

// static
bool DesktopWindowChrome::IsSystemHighContrast() noexcept {
  HIGHCONTRASTW high_contrast{};
  high_contrast.cbSize = static_cast<UINT>(sizeof(HIGHCONTRASTW));
  if (::SystemParametersInfoW(SPI_GETHIGHCONTRAST,
                              static_cast<UINT>(sizeof(HIGHCONTRASTW)),
                              &high_contrast, 0) == FALSE) {
    return false;
  }
  return (high_contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
}

bool DesktopWindowChrome::HandleSystemThemeChange() noexcept {
  if (!requested_palette_.has_value()) {
    return false;
  }
  if (IsSystemHighContrast()) {
    ResetToSystemDecoration();
    return false;
  }
  ApplyRequestedChrome();
  return true;
}

void DesktopWindowChrome::ResetToSystemDecoration() noexcept {
  if (owner_window_ == nullptr || ::IsWindow(owner_window_) == FALSE) {
    return;
  }
  const COLORREF default_color = kDwmwaColorDefault;
  // Ignore unsupported-attribute HRESULTs on Windows 10 (< build 22000).
  (void)::DwmSetWindowAttribute(owner_window_, kDwmwaCaptionColor,
                                &default_color,
                                static_cast<DWORD>(sizeof(default_color)));
  (void)::DwmSetWindowAttribute(owner_window_, kDwmwaTextColor, &default_color,
                                static_cast<DWORD>(sizeof(default_color)));
  if (restore_system_theme_ != nullptr) {
    restore_system_theme_(owner_window_);
  }
}

bool DesktopWindowChrome::ApplyRequestedChrome() noexcept {
  if (owner_window_ == nullptr || ::IsWindow(owner_window_) == FALSE) {
    return false;
  }
  if (!requested_palette_.has_value() || IsSystemHighContrast()) {
    ResetToSystemDecoration();
    return false;
  }

  const Palette& palette = *requested_palette_;
  // Set immersive dark mode first so minimize/maximize/close glyphs match the
  // reading page luminance on Windows 11 and provide luminance-matched frame
  // fallback on Windows 10 (build 19041+).
  const BOOL dark_mode = palette.is_dark ? TRUE : FALSE;
  const HRESULT dark_hr = ::DwmSetWindowAttribute(
      owner_window_, kDwmwaUseImmersiveDarkMode, &dark_mode,
      static_cast<DWORD>(sizeof(dark_mode)));

  // Exact caption and text colors require Windows 11 build 22000+; older builds
  // return E_INVALIDARG and fall back cleanly to the luminance-matched frame.
  const COLORREF caption_color = Rgb24ToColorRef(palette.background_rgb24);
  const HRESULT caption_hr = ::DwmSetWindowAttribute(
      owner_window_, kDwmwaCaptionColor, &caption_color,
      static_cast<DWORD>(sizeof(caption_color)));

  const COLORREF text_color = Rgb24ToColorRef(palette.foreground_rgb24);
  const HRESULT text_hr = ::DwmSetWindowAttribute(
      owner_window_, kDwmwaTextColor, &text_color,
      static_cast<DWORD>(sizeof(text_color)));

  return SUCCEEDED(caption_hr) || SUCCEEDED(text_hr) || SUCCEEDED(dark_hr);
}

void DesktopWindowChrome::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (method_call.method_name() == kMethodSetChrome) {
    const std::optional<Palette> palette =
        ParsePaletteArgument(method_call.arguments());
    if (!palette.has_value()) {
      result->Error(
          "invalid_args",
          "Expected a map with 0xRRGGBB background and foreground colors.");
      return;
    }
    requested_palette_ = *palette;
    const bool applied = ApplyRequestedChrome();
    result->Success(flutter::EncodableValue(applied));
    return;
  }

  if (method_call.method_name() == kMethodResetChrome) {
    requested_palette_.reset();
    ResetToSystemDecoration();
    result->Success(flutter::EncodableValue(
        owner_window_ != nullptr && ::IsWindow(owner_window_) != FALSE));
    return;
  }

  result->NotImplemented();
}
