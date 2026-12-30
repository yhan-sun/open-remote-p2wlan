// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#include "remote_media.h"
#include "remote_display.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <charconv>
#include <cmath>
#include <limits>
#include <tuple>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <utility>

namespace openremote_native {
namespace display_modes {

namespace {

std::string Id(DWORD w, DWORD h) { return std::to_string(w) + "x" + std::to_string(h) + "@1"; }

bool Compatible(const DEVMODEW& mode, const DEVMODEW& current) {
  return mode.dmBitsPerPel == current.dmBitsPerPel &&
         (!(mode.dmFields & DM_DISPLAYORIENTATION) || mode.dmDisplayOrientation == current.dmDisplayOrientation);
}

bool ReadCurrent(const wchar_t* device, DEVMODEW& current) {
  current.dmSize = sizeof(current);
  return ::EnumDisplaySettingsW(device, ENUM_CURRENT_SETTINGS, &current);
}

bool IsTiming(const DEVMODEW& mode) {
  return mode.dmPelsWidth >= 320 && mode.dmPelsWidth <= 16384 && mode.dmPelsHeight >= 240 &&
         mode.dmPelsHeight <= 16384 && mode.dmDisplayFrequency > 1 && mode.dmDisplayFrequency <= 1000;
}

LONG SetMode(const wchar_t* device, DEVMODEW mode, DWORD flags) {
  mode.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL | DM_DISPLAYFREQUENCY |
                  (mode.dmFields & DM_DISPLAYFLAGS);
  return ::ChangeDisplaySettingsExW(device, &mode, nullptr, flags, nullptr);
}

}  // namespace

std::string Current(const std::wstring& device, bool include_refresh) {
  DEVMODEW mode{};
  if (!ReadCurrent(device.empty() ? nullptr : device.c_str(), mode)) return "";
  std::string id = Id(mode.dmPelsWidth, mode.dmPelsHeight);
  if (include_refresh && IsTiming(mode)) id += "@" + std::to_string(mode.dmDisplayFrequency * 1000);
  return id;
}

flutter::EncodableList List(std::string* current, const std::wstring& device) {
  const wchar_t* name = device.empty() ? nullptr : device.c_str();
  DEVMODEW now{};
  now.dmSize = sizeof(now);
  ::EnumDisplaySettingsW(name, ENUM_CURRENT_SETTINGS, &now);
  std::map<std::pair<DWORD, DWORD>, std::set<DWORD, std::greater<>>, std::greater<>> sizes;
  if (IsTiming(now)) sizes[{now.dmPelsWidth, now.dmPelsHeight}].insert(now.dmDisplayFrequency);
  DEVMODEW mode{};
  mode.dmSize = sizeof(mode);
  for (DWORD i = 0; ::EnumDisplaySettingsW(name, i, &mode); ++i) {
    // Same colour depth and orientation as now; nothing tiny.
    if (Compatible(mode, now) && IsTiming(mode) &&
        (std::max)(mode.dmPelsWidth, mode.dmPelsHeight) >= 800 &&
        (std::min)(mode.dmPelsWidth, mode.dmPelsHeight) >= 600) {
      sizes[{mode.dmPelsWidth, mode.dmPelsHeight}].insert(mode.dmDisplayFrequency);
    }
    mode.dmSize = sizeof(mode);
  }
  flutter::EncodableList list;
  for (const auto& [size, rates] : sizes) {
    if (list.size() >= 40) break;
    const auto [w, h] = size;
    flutter::EncodableList refresh_rates;
    for (const DWORD rate : rates) {
      if (refresh_rates.size() == 128) break;
      refresh_rates.emplace_back(static_cast<int32_t>(rate * 1000));
    }
    list.push_back(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("id"), flutter::EncodableValue(Id(w, h))},
        {flutter::EncodableValue("width"), flutter::EncodableValue(static_cast<int32_t>(w))},
        {flutter::EncodableValue("height"), flutter::EncodableValue(static_cast<int32_t>(h))},
        {flutter::EncodableValue("pixelWidth"), flutter::EncodableValue(static_cast<int32_t>(w))},
        {flutter::EncodableValue("pixelHeight"), flutter::EncodableValue(static_cast<int32_t>(h))},
        {flutter::EncodableValue("refreshRates"), flutter::EncodableValue(std::move(refresh_rates))},
    }));
  }
  if (current) *current = Id(now.dmPelsWidth, now.dmPelsHeight);
  return list;
}

int CurrentRefreshMilliHz(const std::wstring& device) {
  DEVMODEW current{};
  if (!ReadCurrent(device.c_str(), current) || !IsTiming(current)) return 0;
  return static_cast<int>(current.dmDisplayFrequency * 1000);
}

void AddVirtualTimings(flutter::EncodableMap& info, const std::wstring& device) {
  using Value = flutter::EncodableValue;
  DEVMODEW current{};
  if (!ReadCurrent(device.c_str(), current) || !IsTiming(current)) return;
  std::map<std::pair<DWORD, DWORD>, std::set<DWORD, std::greater<>>, std::greater<>> resolutions;
  resolutions[{current.dmPelsWidth, current.dmPelsHeight}].insert(current.dmDisplayFrequency);
  DEVMODEW mode{};
  mode.dmSize = sizeof(mode);
  for (DWORD i = 0; ::EnumDisplaySettingsW(device.c_str(), i, &mode); ++i) {
    if (Compatible(mode, current) && IsTiming(mode)) {
      resolutions[{mode.dmPelsWidth, mode.dmPelsHeight}].insert(mode.dmDisplayFrequency);
    }
    mode.dmSize = sizeof(mode);
  }

  flutter::EncodableList options;
  for (const auto& [size, rates] : resolutions) {
    if (options.size() == 256) break;
    flutter::EncodableList refresh_rates;
    for (const DWORD rate : rates) {
      if (refresh_rates.size() == 128) break;
      refresh_rates.emplace_back(static_cast<int>(rate * 1000));
    }
    options.emplace_back(flutter::EncodableMap{
        {Value("width"), Value(static_cast<int>(size.first))},
        {Value("height"), Value(static_cast<int>(size.second))},
        {Value("refreshRates"), Value(std::move(refresh_rates))},
    });
  }
  info[Value("currentMode")] = Value(flutter::EncodableMap{
      {Value("width"), Value(static_cast<int>(current.dmPelsWidth))},
      {Value("height"), Value(static_cast<int>(current.dmPelsHeight))},
      {Value("refreshMilliHz"), Value(static_cast<int>(current.dmDisplayFrequency * 1000))},
  });
  info[Value("virtualModes")] = Value(std::move(options));
}

bool Apply(const std::string& id, const std::wstring& device, int refresh_millihz) {
  const auto scale_at = id.find('@');
  const auto rate_at = scale_at == std::string::npos ? scale_at : id.find('@', scale_at + 1);
  const std::string mode_id = id.substr(0, rate_at);
  if (rate_at != std::string::npos) {
    const char* begin = id.data() + rate_at + 1;
    const char* end = id.data() + id.size();
    if (refresh_millihz != 0) return false;
    const auto parsed = std::from_chars(begin, end, refresh_millihz);
    if (parsed.ec != std::errc{} || parsed.ptr != end || refresh_millihz < 1000 || refresh_millihz > 1000000)
      return false;
  }
  const wchar_t* name = device.empty() ? nullptr : device.c_str();
  DEVMODEW current{};
  if (!ReadCurrent(name, current)) return false;
  DEVMODEW best{};
  bool found = false;
  DEVMODEW mode{};
  mode.dmSize = sizeof(mode);
  for (DWORD i = 0; ::EnumDisplaySettingsW(name, i, &mode); ++i) {
    if (Compatible(mode, current) && Id(mode.dmPelsWidth, mode.dmPelsHeight) == mode_id &&
        (refresh_millihz == 0 || (IsTiming(mode) && static_cast<int>(mode.dmDisplayFrequency * 1000) == refresh_millihz)) &&
        (!found || mode.dmDisplayFrequency > best.dmDisplayFrequency)) {
      best = mode;
      found = true;
    }
    mode.dmSize = sizeof(mode);
  }
  if (!found || SetMode(name, best, CDS_TEST) != DISP_CHANGE_SUCCESSFUL) return false;
  if (SetMode(name, best, 0) != DISP_CHANGE_SUCCESSFUL) return false;
  if (refresh_millihz == 0) return true;
  DEVMODEW applied{};
  if (ReadCurrent(name, applied) && Id(applied.dmPelsWidth, applied.dmPelsHeight) == mode_id &&
      applied.dmDisplayFrequency == best.dmDisplayFrequency) {
    return true;
  }
  SetMode(name, current, 0);
  return false;
}

void Restore(const std::wstring& device) {
  ::ChangeDisplaySettingsExW(device.empty() ? nullptr : device.c_str(), nullptr, nullptr, 0, nullptr);
}

}  // namespace display_modes
}  // namespace openremote_native
