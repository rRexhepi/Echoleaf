#include "reader_color_picker.h"

#include <commdlg.h>
#include <flutter/standard_method_codec.h>

#include <string>
#include <utility>

namespace {

class ScopedBoolReset {
 public:
  explicit ScopedBoolReset(bool& flag) : flag_(flag) { flag_ = true; }
  ~ScopedBoolReset() { flag_ = false; }

  ScopedBoolReset(const ScopedBoolReset&) = delete;
  ScopedBoolReset& operator=(const ScopedBoolReset&) = delete;

 private:
  bool& flag_;
};

}  // namespace

ReaderColorPicker::ReaderColorPicker(flutter::BinaryMessenger* messenger,
                                     HWND owner_window)
    : messenger_(messenger), owner_window_(owner_window) {
  custom_colors_.fill(RGB(255, 255, 255));
}

ReaderColorPicker::~ReaderColorPicker() {
  Unregister();
}

void ReaderColorPicker::Register() {
  if (!messenger_ || channel_) {
    return;
  }

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger_, kChannelName, &flutter::StandardMethodCodec::GetInstance());

  std::weak_ptr<ReaderColorPicker> weak_self = shared_from_this();
  channel_->SetMethodCallHandler(
      [weak_self](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        auto self = weak_self.lock();
        if (!self) {
          result->Success();
          return;
        }
        self->HandleMethodCall(call, std::move(result));
      });
}

void ReaderColorPicker::Unregister() {
  owner_window_ = nullptr;
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
  messenger_ = nullptr;
}

// static
std::optional<uint32_t> ReaderColorPicker::ParseRgb24Argument(
    const flutter::EncodableValue* argument) {
  if (argument == nullptr) {
    return std::nullopt;
  }

  const flutter::EncodableValue* color_value = argument;
  if (const auto* map = std::get_if<flutter::EncodableMap>(argument)) {
    const auto it = map->find(flutter::EncodableValue("color"));
    if (it == map->end()) {
      return std::nullopt;
    }
    color_value = &it->second;
  }

  const std::optional<int64_t> raw = color_value->TryGetLongValue();
  if (!raw.has_value() || *raw < 0 || *raw > 0xFFFFFF) {
    return std::nullopt;
  }

  return static_cast<uint32_t>(*raw);
}

// static
COLORREF ReaderColorPicker::Rgb24ToColorRef(uint32_t rgb24) {
  const BYTE r = static_cast<BYTE>((rgb24 >> 16) & 0xFF);
  const BYTE g = static_cast<BYTE>((rgb24 >> 8) & 0xFF);
  const BYTE b = static_cast<BYTE>(rgb24 & 0xFF);
  return RGB(r, g, b);
}

// static
int32_t ReaderColorPicker::ColorRefToRgb24(COLORREF color) {
  const int32_t r = static_cast<int32_t>(GetRValue(color));
  const int32_t g = static_cast<int32_t>(GetGValue(color));
  const int32_t b = static_cast<int32_t>(GetBValue(color));
  return (r << 16) | (g << 8) | b;
}

void ReaderColorPicker::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (method_call.method_name() != kMethodPickColor) {
    result->NotImplemented();
    return;
  }

  const std::optional<uint32_t> initial_rgb24 =
      ParseRgb24Argument(method_call.arguments());
  if (!initial_rgb24.has_value()) {
    result->Error(
        "invalid_args",
        "Expected an integer 0xRRGGBB color in range 0x000000..0xFFFFFF.");
    return;
  }

  if (is_picking_) {
    result->Error("already_active", "A color picker dialog is already open.");
    return;
  }

  if (owner_window_ == nullptr || !::IsWindow(owner_window_)) {
    result->Error("no_window", "No active Flutter window is available.");
    return;
  }

  ScopedBoolReset picking_guard(is_picking_);

  CHOOSECOLORW dialog{};
  dialog.lStructSize = static_cast<DWORD>(sizeof(CHOOSECOLORW));
  dialog.hwndOwner = owner_window_;
  dialog.rgbResult = Rgb24ToColorRef(*initial_rgb24);
  dialog.lpCustColors = custom_colors_.data();
  dialog.Flags = CC_RGBINIT | CC_FULLOPEN | CC_ANYCOLOR;

  const BOOL accepted = ::ChooseColorW(&dialog);
  const DWORD error_code = accepted != FALSE ? 0 : ::CommDlgExtendedError();

  // An external WM_CLOSE during ChooseColorW's modal loop can re-enter
  // OnDestroy(), unregister this channel, and tear down the Flutter engine.
  // Drop the response if the messenger was already detached.
  if (messenger_ == nullptr) {
    return;
  }

  if (accepted != FALSE) {
    result->Success(flutter::EncodableValue(ColorRefToRgb24(dialog.rgbResult)));
    return;
  }

  if (error_code == 0) {
    result->Success();
    return;
  }

  result->Error("picker_failed",
                "ChooseColorW failed with error " +
                    std::to_string(error_code) + ".");
}
