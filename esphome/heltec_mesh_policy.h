#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>

namespace heltec_mesh {

enum class PowerSource : std::uint8_t {
  Unknown = 0,
  ExternalUsb,
  Battery,
  UsbNoBattery,
};

inline const char *power_source_label(PowerSource s) {
  switch (s) {
    case PowerSource::ExternalUsb:
      return "USB";
    case PowerSource::Battery:
      return "Battery";
    case PowerSource::UsbNoBattery:
      return "USB (no batt)";
    case PowerSource::Unknown:
    default:
      return "Unknown";
  }
}

inline bool is_external_power(PowerSource s) {
  return s == PowerSource::ExternalUsb || s == PowerSource::UsbNoBattery ||
         s == PowerSource::Unknown;
}

inline float battery_percent(float voltage) {
  if (!std::isfinite(voltage) || voltage < 2.50f || voltage > 4.45f) {
    return NAN;
  }
  struct Point {
    float v;
    float pct;
  };
  static constexpr std::array<Point, 7> kCurve{{
      {3.30f, 0.0f},
      {3.60f, 10.0f},
      {3.70f, 25.0f},
      {3.80f, 50.0f},
      {3.95f, 75.0f},
      {4.10f, 92.0f},
      {4.20f, 100.0f},
  }};
  if (voltage <= kCurve.front().v) return 0.0f;
  if (voltage >= kCurve.back().v) return 100.0f;
  for (std::size_t i = 1; i < kCurve.size(); ++i) {
    if (voltage <= kCurve[i].v) {
      const float t = (voltage - kCurve[i - 1].v) / (kCurve[i].v - kCurve[i - 1].v);
      return kCurve[i - 1].pct + t * (kCurve[i].pct - kCurve[i - 1].pct);
    }
  }
  return 100.0f;
}

// Infers USB vs. LiPo battery power on Heltec WiFi LoRa 32 V3 (no dedicated VBUS GPIO)
// using a median-of-5 VBAT filter, rolling voltage trend, and transition hysteresis.
struct PowerEstimator {
  static constexpr std::size_t kMedianSize = 5;
  static constexpr std::size_t kTrendSize = 6;
  static constexpr std::uint8_t kConfirmSamples = 3;

  std::array<float, kMedianSize> raw_ring{};
  std::size_t raw_pos = 0;
  std::size_t raw_count = 0;

  std::array<float, kTrendSize> trend_ring{};
  std::size_t trend_pos = 0;
  std::size_t trend_count = 0;

  PowerSource current = PowerSource::Unknown;
  PowerSource pending = PowerSource::Unknown;
  std::uint8_t pending_hits = 0;
  float last_filtered_v = NAN;

  float push_median(float v) {
    raw_ring[raw_pos] = v;
    raw_pos = (raw_pos + 1) % kMedianSize;
    if (raw_count < kMedianSize) ++raw_count;

    std::array<float, kMedianSize> sorted{};
    for (std::size_t i = 0; i < raw_count; ++i) sorted[i] = raw_ring[i];
    std::sort(sorted.begin(), sorted.begin() + static_cast<std::ptrdiff_t>(raw_count));
    return sorted[raw_count / 2];
  }

  float update_trend(float v) {
    if (trend_count < kTrendSize) {
      trend_ring[trend_count++] = v;
      trend_pos = trend_count % kTrendSize;
    } else {
      trend_ring[trend_pos] = v;
      trend_pos = (trend_pos + 1) % kTrendSize;
    }
    const std::size_t oldest_idx = (trend_count < kTrendSize) ? 0 : trend_pos;
    return v - trend_ring[oldest_idx];
  }

  PowerSource update(float raw_v) {
    if (!std::isfinite(raw_v) || raw_v < 2.50f || raw_v > 4.45f) {
      last_filtered_v = raw_v;
      return apply_candidate(PowerSource::UsbNoBattery);
    }

    const float v = push_median(raw_v);
    last_filtered_v = v;
    const float delta_v = update_trend(v);

    PowerSource candidate = current;
    if (v >= 4.22f) {
      candidate = PowerSource::ExternalUsb;
    } else if (trend_count >= 3 && delta_v >= 0.025f) {
      candidate = PowerSource::ExternalUsb;
    } else if (v < 4.05f && (trend_count < 3 || delta_v <= 0.005f)) {
      candidate = PowerSource::Battery;
    } else if (v < 4.15f && trend_count >= 3 && delta_v <= -0.008f) {
      candidate = PowerSource::Battery;
    } else if (current == PowerSource::Unknown) {
      candidate = (v >= 4.15f) ? PowerSource::ExternalUsb : PowerSource::Battery;
    }

    return apply_candidate(candidate);
  }

  PowerSource apply_candidate(PowerSource candidate) {
    if (current == PowerSource::Unknown) {
      current = candidate;
      pending = candidate;
      pending_hits = 0;
      return current;
    }
    if (candidate == current) {
      pending = current;
      pending_hits = 0;
      return current;
    }
    if (candidate == pending) {
      if (++pending_hits >= kConfirmSamples) {
        current = candidate;
        pending_hits = 0;
      }
    } else {
      pending = candidate;
      pending_hits = 1;
    }
    return current;
  }
};

enum class OledMode : std::uint8_t {
  Auto = 0,
  AlwaysOn,
  AlwaysOff,
};

struct DisplayDecision {
  bool screen_on;
  float contrast;
  std::int8_t shift_x;
  std::int8_t shift_y;
  std::uint8_t page;
};

inline constexpr std::uint8_t kDisplayPages = 4;

inline DisplayDecision evaluate_display(OledMode mode, PowerSource power, std::uint32_t now_ms,
                                        std::uint32_t last_wake_ms, std::uint32_t last_msg_ms,
                                        bool has_msg, std::uint32_t manual_page_until_ms,
                                        std::uint8_t manual_page, int local_hour, bool time_valid,
                                        std::uint32_t battery_timeout_ms = 30000u) {
  bool screen_on = true;
  if (mode == OledMode::AlwaysOff) {
    screen_on = false;
  } else if (mode == OledMode::AlwaysOn) {
    screen_on = true;
  } else if (power == PowerSource::Battery) {
    screen_on = static_cast<std::uint32_t>(now_ms - last_wake_ms) < battery_timeout_ms;
  }

  float contrast = 0.35f;
  if (power == PowerSource::Battery) {
    contrast = 0.50f;
  } else if (time_valid && (local_hour >= 23 || local_hour < 7)) {
    contrast = 0.15f;
  }

  const std::uint32_t shift_step = (now_ms / 60000u) % 15u;
  const std::int8_t shift_x = static_cast<std::int8_t>(shift_step % 5u) - 2;
  const std::int8_t shift_y = static_cast<std::int8_t>(shift_step / 5u) - 1;

  std::uint8_t page = static_cast<std::uint8_t>((now_ms / 15000u) % kDisplayPages);
  if (manual_page_until_ms != 0 &&
      static_cast<std::int32_t>(manual_page_until_ms - now_ms) > 0) {
    page = static_cast<std::uint8_t>(manual_page % kDisplayPages);
  } else if (has_msg && static_cast<std::uint32_t>(now_ms - last_msg_ms) < 30000u) {
    page = 1;
  }

  return DisplayDecision{screen_on, contrast, shift_x, shift_y, page};
}

// Semtech SX1262 LoRa packet Time-on-Air for EU_868 MEDIUM_FAST (SF9, BW250kHz, CR4/5, preamble 16).
inline float lora_medium_fast_airtime_ms(std::size_t payload_bytes) {
  static constexpr float kSymbolMs = 2.048f;  // 2^9 / 250 kHz
  static constexpr float kPreambleMs = (16.0f + 4.25f) * kSymbolMs;
  const int num = 8 * static_cast<int>(payload_bytes) - 4 * 9 + 28 + 16;
  const int blocks = num > 0 ? (num + 35) / 36 : 0;  // ceil(num / (4 * SF9))
  const int payload_syms = 8 + blocks * 5;           // CR 4/5 -> factor 5
  return kPreambleMs + static_cast<float>(payload_syms) * kSymbolMs;
}

struct AirtimeTracker {
  static constexpr std::size_t kBuckets = 6;
  static constexpr std::uint32_t kBucketMs = 10000u;
  static constexpr float kWindowMs = static_cast<float>(kBuckets * kBucketMs);

  std::array<float, kBuckets> rx_ms{};
  std::array<float, kBuckets> tx_ms{};
  std::uint32_t last_bucket_id = 0;
  bool initialized = false;

  void advance(std::uint32_t now_ms) {
    const std::uint32_t bucket_id = now_ms / kBucketMs;
    if (!initialized) {
      initialized = true;
      last_bucket_id = bucket_id;
      return;
    }
    const std::uint32_t diff = bucket_id - last_bucket_id;
    if (diff == 0) return;
    if (diff >= kBuckets) {
      rx_ms.fill(0.0f);
      tx_ms.fill(0.0f);
    } else {
      for (std::uint32_t step = 1; step <= diff; ++step) {
        const std::size_t idx = (last_bucket_id + step) % kBuckets;
        rx_ms[idx] = 0.0f;
        tx_ms[idx] = 0.0f;
      }
    }
    last_bucket_id = bucket_id;
  }

  void record_rx(std::uint32_t now_ms, std::size_t bytes) {
    advance(now_ms);
    rx_ms[last_bucket_id % kBuckets] += lora_medium_fast_airtime_ms(bytes);
  }

  void record_tx(std::uint32_t now_ms, std::size_t bytes) {
    advance(now_ms);
    tx_ms[last_bucket_id % kBuckets] += lora_medium_fast_airtime_ms(bytes);
  }

  float channel_utilization_pct(std::uint32_t now_ms) {
    advance(now_ms);
    float total = 0.0f;
    for (std::size_t i = 0; i < kBuckets; ++i) total += rx_ms[i] + tx_ms[i];
    return std::min(100.0f, (total / kWindowMs) * 100.0f);
  }

  float air_util_tx_pct(std::uint32_t now_ms) {
    advance(now_ms);
    float total = 0.0f;
    for (std::size_t i = 0; i < kBuckets; ++i) total += tx_ms[i];
    return std::min(100.0f, (total / kWindowMs) * 100.0f);
  }
};

inline PowerEstimator &power() {
  static PowerEstimator instance;
  return instance;
}

inline AirtimeTracker &airtime() {
  static AirtimeTracker instance;
  return instance;
}

}  // namespace heltec_mesh
