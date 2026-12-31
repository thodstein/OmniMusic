#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <windows.h>

#include <shellapi.h>

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject &project);
  virtual ~FlutterWindow();

protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

private:
  // Registers the Dart <-> native desktop channels (`.../desktop` and
  // `.../native`).
  void RegisterDesktopChannel();

  // System tray icon lifecycle (Shell_NotifyIcon).
  bool AddTrayIcon();
  void RemoveTrayIcon();
  void ShowTrayMenu(HWND hwnd);
  void HandleTrayCommand(HWND hwnd, UINT command_id);

  // Global media-key hotkeys (RegisterHotKey / UnregisterHotKey).
  bool RegisterMediaHotKeys();
  void UnregisterMediaHotKeys();

  // Window helpers for tray, hotkeys and the click-through HUD.
  void ShowMainWindow();
  bool HideToTray();
  void SetHudActive(bool enabled);
  void ApplyClickThroughStyle(bool enabled);

  // Sends a callback method to Dart on the `.../native` channel.
  void InvokeDart(const std::string &method, const std::string &argument);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Native channel for the compact always-on-top Mini-HUD.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      desktop_channel_;

  // Native channel for tray, close-to-tray, global media keys and HUD
  // click-through (`dev.thodstein.omnimusic/native`).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      native_channel_;

  // Saved window rectangle restored when leaving the Mini-HUD.
  RECT saved_rect_{};
  bool has_saved_rect_ = false;
  bool hud_active_ = false;

  // Tray state.
  bool tray_enabled_ = false;
  bool tray_icon_added_ = false;
  NOTIFYICONDATAW tray_icon_data_{};
  HICON tray_icon_ = nullptr;
  bool tray_icon_owned_ = false;
  UINT taskbar_created_message_ = 0;

  // Desktop integration flags.
  bool close_to_tray_ = false;
  bool exiting_ = false;
  bool global_media_keys_ = false;
  bool hud_click_through_ = false;

  // Original extended window style restored after click-through HUD.
  LONG_PTR original_ex_style_ = 0;
  bool has_original_ex_style_ = false;
};

#endif // RUNNER_FLUTTER_WINDOW_H_
