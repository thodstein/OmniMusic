#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

#ifdef _MSC_VER
// Shell_NotifyIcon lives in shell32.lib, which the runner does not link by
// default. The pragma keeps this integration self-contained in the runner.
#pragma comment(lib, "shell32.lib")
#endif

#ifndef MOD_NOREPEAT
#define MOD_NOREPEAT 0x4000
#endif

#ifndef VK_MEDIA_NEXT_TRACK
#define VK_MEDIA_NEXT_TRACK 0xB0
#endif
#ifndef VK_MEDIA_PREV_TRACK
#define VK_MEDIA_PREV_TRACK 0xB1
#endif
#ifndef VK_MEDIA_STOP
#define VK_MEDIA_STOP 0xB2
#endif
#ifndef VK_MEDIA_PLAY_PAUSE
#define VK_MEDIA_PLAY_PAUSE 0xB3
#endif

namespace {

// Tray icon identity and callback message.
constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayCallbackMessage = WM_APP + 1;
constexpr wchar_t kTrayTooltip[] = L"OmniMusic";

// Tray context-menu command identifiers.
constexpr UINT kTrayCommandShow = 0x1001;
constexpr UINT kTrayCommandPlayPause = 0x1002;
constexpr UINT kTrayCommandNext = 0x1003;
constexpr UINT kTrayCommandPrevious = 0x1004;
constexpr UINT kTrayCommandQuit = 0x1005;

// Hotkey identifiers passed to RegisterHotKey / UnregisterHotKey.
constexpr int kHotkeyPlayPause = 1;
constexpr int kHotkeyNext = 2;
constexpr int kHotkeyPrev = 3;
constexpr int kHotkeyStop = 4;

// Tray menu labels: "Show OmniMusic", "Play / Pause", "Next", "Previous",
// "Quit" in Russian. Universal character names keep this source ASCII-only so
// the build is independent of the compiler code page.
constexpr wchar_t kMenuShow[] =
    L"\u041F\u043E\u043A\u0430\u0437\u0430\u0442\u044C OmniMusic";
constexpr wchar_t kMenuPlayPause[] =
    L"\u0418\u0433\u0440\u0430\u0442\u044C / \u041F\u0430\u0443\u0437\u0430";
constexpr wchar_t kMenuNext[] =
    L"\u0421\u043B\u0435\u0434\u0443\u044E\u0449\u0438\u0439";
constexpr wchar_t kMenuPrevious[] =
    L"\u041F\u0440\u0435\u0434\u044B\u0434\u0443\u0449\u0438\u0439";
constexpr wchar_t kMenuQuit[] = L"\u0412\u044B\u0445\u043E\u0434";

// Reads a boolean argument sent either as a bare bool or as `{enabled: bool}`.
bool ReadEnabledArgument(const flutter::EncodableValue *arguments) {
  if (!arguments) {
    return false;
  }
  if (const auto *value = std::get_if<bool>(arguments)) {
    return *value;
  }
  if (const auto *args = std::get_if<flutter::EncodableMap>(arguments)) {
    auto it = args->find(flutter::EncodableValue("enabled"));
    if (it != args->end()) {
      if (const auto *value = std::get_if<bool>(&it->second)) {
        return *value;
      }
    }
  }
  return false;
}

} // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject &project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  taskbar_created_message_ = RegisterWindowMessageW(L"TaskbarCreated");
  RegisterDesktopChannel();

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RegisterDesktopChannel() {
  desktop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "dev.thodstein.omnimusic/desktop",
          &flutter::StandardMethodCodec::GetInstance());
  desktop_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setHud") {
          SetHudActive(ReadEnabledArgument(call.arguments()));
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  native_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "dev.thodstein.omnimusic/native",
          &flutter::StandardMethodCodec::GetInstance());
  native_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string &method = call.method_name();

        if (method == "setTrayEnabled") {
          const bool enabled = ReadEnabledArgument(call.arguments());
          tray_enabled_ = enabled;
          if (enabled) {
            if (!AddTrayIcon()) {
              result->Error("tray_unavailable",
                            "Failed to create the system tray icon");
              return;
            }
          } else {
            RemoveTrayIcon();
          }
          result->Success();
          return;
        }

        if (method == "setCloseToTray") {
          close_to_tray_ = ReadEnabledArgument(call.arguments());
          result->Success();
          return;
        }

        if (method == "setGlobalMediaKeys") {
          const bool enabled = ReadEnabledArgument(call.arguments());
          if (enabled == global_media_keys_) {
            result->Success();
            return;
          }
          if (enabled) {
            if (!RegisterMediaHotKeys()) {
              UnregisterMediaHotKeys();
              global_media_keys_ = false;
              result->Error("hotkey_unavailable",
                            "Failed to register global media hotkeys");
              return;
            }
            global_media_keys_ = true;
          } else {
            UnregisterMediaHotKeys();
            global_media_keys_ = false;
          }
          result->Success();
          return;
        }

        if (method == "setHudClickThrough") {
          hud_click_through_ = ReadEnabledArgument(call.arguments());
          ApplyClickThroughStyle(hud_click_through_ && hud_active_);
          result->Success();
          return;
        }

        if (method == "showMainWindow") {
          ShowMainWindow();
          result->Success();
          return;
        }

        if (method == "hideToTray") {
          if (HideToTray()) {
            result->Success();
          } else {
            result->Error("tray_unavailable",
                          "The system tray icon could not be created");
          }
          return;
        }

        result->NotImplemented();
      });
}

void FlutterWindow::OnDestroy() {
  UnregisterMediaHotKeys();
  RemoveTrayIcon();
  ApplyClickThroughStyle(false);
  has_original_ex_style_ = false;
  if (native_channel_) {
    native_channel_->SetMethodCallHandler(nullptr);
    native_channel_ = nullptr;
  }
  if (desktop_channel_) {
    desktop_channel_->SetMethodCallHandler(nullptr);
    desktop_channel_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Close-to-tray: hide the window instead of destroying it while a tray icon
  // is available. An explicit tray "Quit" sets `exiting_` to allow destruction.
  if (message == WM_CLOSE && close_to_tray_ && !exiting_) {
    if (HideToTray()) {
      return 0;
    }
  }

  if (message == kTrayCallbackMessage) {
    switch (LOWORD(lparam)) {
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU:
      ShowTrayMenu(hwnd);
      return 0;
    case WM_LBUTTONDBLCLK:
      ShowMainWindow();
      return 0;
    default:
      break;
    }
  } else if (message == WM_HOTKEY) {
    if (!exiting_) {
      switch (static_cast<int>(wparam)) {
      case kHotkeyPlayPause:
        InvokeDart("mediaKey", "play_pause");
        return 0;
      case kHotkeyNext:
        InvokeDart("mediaKey", "next");
        return 0;
      case kHotkeyPrev:
        InvokeDart("mediaKey", "prev");
        return 0;
      case kHotkeyStop:
        InvokeDart("mediaKey", "stop");
        return 0;
      default:
        break;
      }
    }
  } else if (taskbar_created_message_ != 0 &&
             message == taskbar_created_message_) {
    // Explorer restarted: re-create the tray icon when it is enabled.
    if (tray_enabled_) {
      tray_icon_added_ = false;
      AddTrayIcon();
    }
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
  case WM_FONTCHANGE:
    if (flutter_controller_ && flutter_controller_->engine()) {
      flutter_controller_->engine()->ReloadSystemFonts();
    }
    break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

bool FlutterWindow::AddTrayIcon() {
  if (tray_icon_added_) {
    return true;
  }
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  if (!tray_icon_) {
    HINSTANCE instance = GetModuleHandle(nullptr);
    HICON icon = static_cast<HICON>(
        LoadImageW(instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
                   GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
                   LR_DEFAULTCOLOR));
    if (icon) {
      tray_icon_ = icon;
      tray_icon_owned_ = true;
    } else {
      tray_icon_ = LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
      tray_icon_owned_ = false;
    }
    if (!tray_icon_) {
      // Fallback so the tray entry stays reachable even if the resource is
      // missing from a stripped build.
      tray_icon_ = LoadIconW(nullptr, IDI_APPLICATION);
      tray_icon_owned_ = false;
    }
  }

  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd;
  data.uID = kTrayIconId;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = tray_icon_;
  lstrcpynW(data.szTip, kTrayTooltip, ARRAYSIZE(data.szTip));

  if (!Shell_NotifyIconW(NIM_ADD, &data)) {
    if (tray_icon_ && tray_icon_owned_) {
      DestroyIcon(tray_icon_);
    }
    tray_icon_ = nullptr;
    tray_icon_owned_ = false;
    return false;
  }

  tray_icon_data_ = data;
  tray_icon_added_ = true;
  return true;
}

void FlutterWindow::RemoveTrayIcon() {
  if (tray_icon_added_) {
    Shell_NotifyIconW(NIM_DELETE, &tray_icon_data_);
    tray_icon_added_ = false;
  }
  if (tray_icon_ && tray_icon_owned_) {
    DestroyIcon(tray_icon_);
  }
  tray_icon_ = nullptr;
  tray_icon_owned_ = false;
  tray_icon_data_ = NOTIFYICONDATAW{};
}

void FlutterWindow::ShowTrayMenu(HWND hwnd) {
  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }
  AppendMenuW(menu, MF_STRING, kTrayCommandShow, kMenuShow);
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayCommandPlayPause, kMenuPlayPause);
  AppendMenuW(menu, MF_STRING, kTrayCommandNext, kMenuNext);
  AppendMenuW(menu, MF_STRING, kTrayCommandPrevious, kMenuPrevious);
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayCommandQuit, kMenuQuit);

  POINT cursor{};
  GetCursorPos(&cursor);
  // Required so the menu closes when the user clicks elsewhere.
  SetForegroundWindow(hwnd);
  const UINT command =
      TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY,
                     cursor.x, cursor.y, 0, hwnd, nullptr);
  DestroyMenu(menu);
  PostMessage(hwnd, WM_NULL, 0, 0);

  if (command != 0) {
    HandleTrayCommand(hwnd, command);
  }
}

void FlutterWindow::HandleTrayCommand(HWND hwnd, UINT command_id) {
  switch (command_id) {
  case kTrayCommandShow:
    ShowMainWindow();
    break;
  case kTrayCommandPlayPause:
    if (!exiting_) {
      InvokeDart("trayAction", "play_pause");
    }
    break;
  case kTrayCommandNext:
    if (!exiting_) {
      InvokeDart("trayAction", "next");
    }
    break;
  case kTrayCommandPrevious:
    if (!exiting_) {
      InvokeDart("trayAction", "prev");
    }
    break;
  case kTrayCommandQuit:
    if (exiting_) {
      break;
    }
    exiting_ = true;
    InvokeDart("trayAction", "quit");
    PostMessage(hwnd, WM_CLOSE, 0, 0);
    break;
  default:
    break;
  }
}

bool FlutterWindow::RegisterMediaHotKeys() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  const struct {
    int id;
    UINT virtual_key;
  } keys[] = {
      {kHotkeyPlayPause, VK_MEDIA_PLAY_PAUSE},
      {kHotkeyNext, VK_MEDIA_NEXT_TRACK},
      {kHotkeyPrev, VK_MEDIA_PREV_TRACK},
      {kHotkeyStop, VK_MEDIA_STOP},
  };
  for (const auto &key : keys) {
    if (!RegisterHotKey(hwnd, key.id, MOD_NOREPEAT, key.virtual_key)) {
      return false;
    }
  }
  return true;
}

void FlutterWindow::UnregisterMediaHotKeys() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  UnregisterHotKey(hwnd, kHotkeyPlayPause);
  UnregisterHotKey(hwnd, kHotkeyNext);
  UnregisterHotKey(hwnd, kHotkeyPrev);
  UnregisterHotKey(hwnd, kHotkeyStop);
}

void FlutterWindow::ShowMainWindow() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}

bool FlutterWindow::HideToTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  if (!tray_icon_added_ && !AddTrayIcon()) {
    return false;
  }
  tray_enabled_ = true;
  ShowWindow(hwnd, SW_HIDE);
  return true;
}

void FlutterWindow::SetHudActive(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  if (enabled) {
    if (!has_saved_rect_) {
      GetWindowRect(hwnd, &saved_rect_);
      has_saved_rect_ = true;
    }
    hud_active_ = true;
    SetWindowPos(hwnd, HWND_TOPMOST, 80, 80, 380, 190, SWP_SHOWWINDOW);
    ApplyClickThroughStyle(hud_click_through_);
    return;
  }

  ApplyClickThroughStyle(false);
  hud_active_ = false;
  if (has_saved_rect_) {
    SetWindowPos(hwnd, HWND_NOTOPMOST, saved_rect_.left, saved_rect_.top,
                 saved_rect_.right - saved_rect_.left,
                 saved_rect_.bottom - saved_rect_.top, SWP_SHOWWINDOW);
    has_saved_rect_ = false;
  } else {
    SetWindowPos(hwnd, HWND_NOTOPMOST, 10, 10, 1280, 720, SWP_SHOWWINDOW);
  }
}

void FlutterWindow::ApplyClickThroughStyle(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  if (enabled) {
    if (has_original_ex_style_) {
      return;
    }
    original_ex_style_ = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
    has_original_ex_style_ = true;
    SetWindowLongPtr(hwnd, GWL_EXSTYLE,
                     original_ex_style_ | WS_EX_LAYERED | WS_EX_TRANSPARENT);
    // A layered window needs an explicit alpha to keep painting while input
    // is passed through to the windows below.
    SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED);
    return;
  }
  if (!has_original_ex_style_) {
    return;
  }
  SetWindowLongPtr(hwnd, GWL_EXSTYLE, original_ex_style_);
  has_original_ex_style_ = false;
  SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                   SWP_FRAMECHANGED);
}

void FlutterWindow::InvokeDart(const std::string &method,
                               const std::string &argument) {
  if (!native_channel_) {
    return;
  }
  native_channel_->InvokeMethod(
      method, std::make_unique<flutter::EncodableValue>(argument));
}
