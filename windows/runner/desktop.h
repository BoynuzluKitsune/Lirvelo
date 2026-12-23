#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>
#include <optional>
#include <string>

inline constexpr ULONG_PTR kLirveloOpenExternalAudioCopyData = 0x4C525641;  // 'LRVA'
inline constexpr size_t kMaxExternalAudioPathChars = 4096;

bool IsSupportedLocalAudioPathW(const std::wstring& path);
void StartDesktop(HWND window, flutter::BinaryMessenger* messenger);
void StopDesktop();
std::optional<LRESULT> DesktopMessage(HWND window, UINT message, WPARAM w, LPARAM l);
