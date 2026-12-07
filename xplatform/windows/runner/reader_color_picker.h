#ifndef RUNNER_READER_COLOR_PICKER_H_
#define RUNNER_READER_COLOR_PICKER_H_

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>

#include <array>
#include <cstdint>
#include <memory>
#include <optional>

// Native Windows color picker MethodChannel bridge for Echoleaf's Custom reader
// theme. Presents the Win32 ChooseColorW common dialog parented to the active
// Flutter window.
class ReaderColorPicker
    : public std::enable_shared_from_this<ReaderColorPicker> {
 public:
  static constexpr const char* kChannelName =
      "com.rexhep.inkandecho/reader_color_picker";
  static constexpr const char* kMethodPickColor = "pickColor";

  ReaderColorPicker(flutter::BinaryMessenger* messenger, HWND owner_window);
  ~ReaderColorPicker();

  ReaderColorPicker(const ReaderColorPicker&) = delete;
  ReaderColorPicker& operator=(const ReaderColorPicker&) = delete;

  // Registers the method call handler on the Flutter binary messenger.
  void Register();

  // Unregisters the method call handler and clears the owner window handle.
  void Unregister();

  // Parses a direct 0xRRGGBB integer argument in range [0x000000, 0xFFFFFF].
  static std::optional<uint32_t> ParseRgb24Argument(
      const flutter::EncodableValue* argument);

  // Converts between 0xRRGGBB and Win32 COLORREF (0x00BBGGRR).
  static COLORREF Rgb24ToColorRef(uint32_t rgb24);
  static int32_t ColorRefToRgb24(COLORREF color);

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  flutter::BinaryMessenger* messenger_;
  HWND owner_window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::array<COLORREF, 16> custom_colors_;
  bool is_picking_ = false;
};

#endif  // RUNNER_READER_COLOR_PICKER_H_
