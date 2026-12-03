#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // Sized for the sidebar, list and detail panels on the primary monitor's work area (taskbar
  // excluded), centered. Logical pixels: Create scales them by the monitor's DPI.
  const POINT zero = {0, 0};
  HMONITOR monitor = ::MonitorFromPoint(zero, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO info = {sizeof(MONITORINFO)};
  double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
  if (scale <= 0) scale = 1.0;
  double left = 0, top = 0, area_w = 1440, area_h = 900;
  if (::GetMonitorInfo(monitor, &info)) {
    left = info.rcWork.left / scale;
    top = info.rcWork.top / scale;
    area_w = (info.rcWork.right - info.rcWork.left) / scale;
    area_h = (info.rcWork.bottom - info.rcWork.top) / scale;
  }
  const double width = std::min(std::min(std::max(area_w - 80, 960.0), 1440.0), area_w);
  const double height = std::min(std::min(std::max(area_h - 60, 640.0), 960.0), area_h);
  Win32Window::Point origin(static_cast<int>(left + (area_w - width) / 2),
                            static_cast<int>(top + (area_h - height) / 2));
  Win32Window::Size size(static_cast<int>(width), static_cast<int>(height));
  if (!window.Create(L"liso", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
