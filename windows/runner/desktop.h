#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>
#include <optional>

void StartDesktop(HWND window, flutter::BinaryMessenger* messenger);
void StopDesktop();
std::optional<LRESULT> DesktopMessage(HWND window, UINT message, WPARAM w, LPARAM l);
