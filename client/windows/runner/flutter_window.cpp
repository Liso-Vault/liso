#include "flutter_window.h"

#include <optional>

#include <flutter_windows.h>
#include <wtsapi32.h>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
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

  // L2b: lock the vault when the Windows session locks or the PC suspends.
  secure_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "com.liso.app/secure",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "com.liso.app/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setInterceptClose") {
          if (const auto* on = std::get_if<bool>(call.arguments())) {
            intercept_close_ = *on;
          } else {
            intercept_close_ = false;
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
  wts_registered_ =
      ::WTSRegisterSessionNotification(GetHandle(), NOTIFY_FOR_THIS_SESSION) !=
      FALSE;

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (wts_registered_) {
    ::WTSUnRegisterSessionNotification(GetHandle());
    wts_registered_ = false;
  }
  secure_channel_ = nullptr;
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_WTSSESSION_CHANGE:
      if (wparam == WTS_SESSION_LOCK && secure_channel_) {
        secure_channel_->InvokeMethod("osLocked", nullptr);
      }
      break;
    case WM_POWERBROADCAST:
      if (wparam == PBT_APMSUSPEND && secure_channel_) {
        secure_channel_->InvokeMethod("osLocked", nullptr);
      }
      break;
    case WM_QUERYENDSESSION:
      session_ending_ = true;
      break;
    case WM_ENDSESSION:
      if (!wparam) {
        session_ending_ = false;
      }
      break;
    case WM_CLOSE:
      // Catch raw WM_CLOSE too (e.g. taskbar "Close window"), which bypasses
      // libnativeapi's WM_SYSCOMMAND/SC_CLOSE hook.
      if (intercept_close_ && !session_ending_) {
        if (window_channel_) {
          window_channel_->InvokeMethod("windowCloseIntercepted", nullptr);
        }
        return 0;
      }
      break;
    case WM_GETMINMAXINFO: {
      // Same floor as macOS: 420 x 560 logical pixels.
      const double scale =
          FlutterDesktopGetDpiForMonitor(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)) /
          96.0;
      auto info = reinterpret_cast<MINMAXINFO*>(lparam);
      info->ptMinTrackSize.x = static_cast<LONG>(420 * scale);
      info->ptMinTrackSize.y = static_cast<LONG>(560 * scale);
      return 0;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
