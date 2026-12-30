// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#pragma once

#include "main_thread_watchdog.h"
#include <condition_variable>
#include <deque>
#include <mutex>

// Closed vocabulary shared by the desktop UI and the separate capture worker.
// Do not pass strings from drivers, display names or connection metadata.
namespace or_log {
enum class Change {
  DxgiFailed, Dxgi, Wgc, Gdi, Created, Removed, Mode, Plug, Unplug,
  Sleep, Wake, Low, Normal, Thermal, Wifi, Offline,
  DisplayApplyFailed, DisplayRollbackFailed, DisplayTrimFailed, DisplayRestoreFailed, DisplayEmptyFailed,
  SnapshotQueryFailed, SnapshotNameFailed, SnapshotCapacityFailed, SnapshotEmptyFailed,
  SnapshotSourceFailed, SnapshotMonitorFailed, SnapshotWriteFailed,
};

inline const char* DisplayFailureStage(Change kind) {
  switch (kind) {
    case Change::DisplayApplyFailed: return "apply";
    case Change::DisplayRollbackFailed: return "rollback";
    case Change::DisplayTrimFailed: return "trim";
    case Change::DisplayRestoreFailed: return "restore";
    case Change::DisplayEmptyFailed: return "empty_config";
    case Change::SnapshotQueryFailed: return "snapshot_query";
    case Change::SnapshotNameFailed: return "snapshot_name";
    case Change::SnapshotCapacityFailed: return "snapshot_capacity";
    case Change::SnapshotEmptyFailed: return "snapshot_empty";
    case Change::SnapshotSourceFailed: return "snapshot_source";
    case Change::SnapshotMonitorFailed: return "snapshot_monitor";
    case Change::SnapshotWriteFailed: return "snapshot_write";
    default: return nullptr;
  }
}

struct Observation {
  Change kind;
  int64_t value, height, rate, at;
  system_clock::time_point wall;
};

class EnvironmentWriter {
 public:
  EnvironmentWriter() : origin_(Millis()) {
    std::thread([this] {
#ifdef _WIN32
      SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
#else
      setpriority(PRIO_PROCESS, 0, 10);
#endif
      for (;;) {
        std::unique_lock<std::mutex> lock(mu_);
        ready_.wait(lock, [this] { return !items_.empty(); });
        const auto row = items_.front();
        items_.pop_front();
        lock.unlock();
        Write(row);
      }
    }).detach();
  }

  void Push(Change kind, int64_t value, int64_t height, int64_t rate) {
    std::unique_lock<std::mutex> lock(mu_, std::try_to_lock);
    if (!lock || items_.size() >= 256) {
      ++dropped_;
      return;
    }
    items_.push_back({kind, value, height, rate, Millis() - origin_, system_clock::now()});
    lock.unlock();
    ready_.notify_one();
  }

 private:
  void Write(const Observation& o) {
    const auto pid = std::to_string(Pid());
    std::ofstream file(Rotate("native-" + pid + "-" + Timestamp(true, o.wall) + ".jsonl",
                               (4 << 20) - 512), std::ios::app);
    if (!file) return;
    const auto* stage = DisplayFailureStage(o.kind);
    const char* ev = o.kind <= Change::Gdi ? "capture_change" :
                     (stage || o.kind <= Change::Unplug) ? "display_change" :
                     o.kind >= Change::Wifi ? "network_change" : "power_change";
    file << "{\"ts\":\"" << Timestamp(false, o.wall) << "\",\"pid\":" << pid
         << ",\"monoMs\":" << o.at << ",\"sid\":\"-\",\"proc\":\"" << platform
         << "\",\"mod\":\"system\",\"lvl\":\"INFO\",\"ev\":\"" << ev
         << "\",\"kv\":{\"dropped\":" << dropped_.exchange(0);
    switch (o.kind) {
      case Change::DxgiFailed:
        file << ",\"source\":\"dxgi\",\"state\":\"failed\",\"code\":" << o.value;
        break;
      case Change::Dxgi:
      case Change::Wgc:
      case Change::Gdi:
        file << ",\"source\":\"" << (o.kind == Change::Dxgi ? "dxgi" : o.kind == Change::Wgc ? "wgc" : "gdi")
             << "\",\"fallbackMs\":" << o.value;
        break;
      case Change::Created:
      case Change::Removed:
      case Change::Mode:
      case Change::Plug:
      case Change::Unplug:
        file << ",\"state\":\"" << (o.kind == Change::Created ? "created" : o.kind == Change::Removed ?
              "removed" : o.kind == Change::Plug ? "plug" : o.kind == Change::Unplug ? "unplug" : "mode") << "\"";
        if (o.value > 0) file << ",\"w\":" << o.value << ",\"h\":" << o.height;
        if (o.rate > 0) file << ",\"refreshMilliHz\":" << o.rate;
        break;
      case Change::Wifi:
      case Change::Offline:
        file << ",\"state\":\"" << (o.kind == Change::Wifi ? "wifi" : "offline") << "\"";
        break;
      default:
        if (stage) {
          file << ",\"state\":\"failed\",\"displayStage\":\"" << stage << "\"";
          if (o.value != 0) file << ",\"code\":" << o.value;
          if (o.height >= 0) file << ",\"pathCount\":" << o.height << ",\"modeCount\":" << o.rate;
          break;
        }
        file << ",\"state\":\"" << (o.kind == Change::Sleep ? "sleep" : o.kind == Change::Wake ? "wake" :
            o.kind == Change::Low ? "low" : o.kind == Change::Normal ? "normal" : "thermal") << "\"";
        if (o.kind == Change::Thermal) file << ",\"level\":" << o.value;
    }
    file << "}}\n";
  }
  int64_t origin_;
  std::atomic<unsigned> dropped_{0};
  std::mutex mu_;
  std::condition_variable ready_;
  std::deque<Observation> items_;
};

inline void Observe(Change kind, int64_t value = 0, int64_t height = 0, int64_t rate = 0) {
  static auto* writer = new EnvironmentWriter();
  writer->Push(kind, value, height, rate);
}
}  // namespace or_log
