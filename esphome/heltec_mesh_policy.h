#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <string>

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
// using a median-of-5 VBAT filter, rolling 120s voltage trend, and transition hysteresis.
// Stationary-first: defaults to ExternalUsb at boot (even while charging a depleted LiPo)
// and switches to Battery on sustained voltage drop (unplugging USB drops VBAT immediately
// under ESP32-S3 Wi-Fi load).
struct PowerEstimator {
  static constexpr std::size_t kMedianSize = 5;
  static constexpr std::size_t kTrendSize = 12;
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

  void push_trend(float v) {
    if (trend_count < kTrendSize) {
      trend_ring[trend_count++] = v;
      trend_pos = trend_count % kTrendSize;
    } else {
      trend_ring[trend_pos] = v;
      trend_pos = (trend_pos + 1) % kTrendSize;
    }
  }

  PowerSource update(float raw_v) {
    if (!std::isfinite(raw_v) || raw_v < 2.50f || raw_v > 4.45f) {
      last_filtered_v = raw_v;
      return apply_candidate(PowerSource::UsbNoBattery);
    }

    const float prev_v = last_filtered_v;
    const float v = push_median(raw_v);
    last_filtered_v = v;
    push_trend(v);

    float min_v = v;
    float max_v = v;
    for (std::size_t i = 0; i < trend_count; ++i) {
      min_v = std::min(min_v, trend_ring[i]);
      max_v = std::max(max_v, trend_ring[i]);
    }
    const bool not_falling = !std::isfinite(prev_v) || v >= prev_v - 0.002f;
    const bool not_rising = !std::isfinite(prev_v) || v <= prev_v + 0.002f;

    PowerSource candidate = current;
    if (current == PowerSource::Unknown) {
      candidate = PowerSource::ExternalUsb;
    } else if (v >= 4.18f) {
      candidate = PowerSource::ExternalUsb;
    } else if (trend_count >= 3 && (v - min_v) >= 0.015f && not_falling) {
      candidate = PowerSource::ExternalUsb;
    } else if (v < 4.15f && trend_count >= 3 && (max_v - v) >= 0.015f && not_rising) {
      candidate = PowerSource::Battery;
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

inline constexpr std::uint8_t kDisplayPages = 2;
inline constexpr std::uint8_t kMessagePage = 1;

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

  // +/-1 px shift every 60s keeps the 64x128 portrait layout inside bounds while preventing burn-in.
  const std::uint32_t shift_step = (now_ms / 60000u) % 9u;
  const std::int8_t shift_x = static_cast<std::int8_t>(shift_step % 3u) - 1;
  const std::int8_t shift_y = static_cast<std::int8_t>(shift_step / 3u) - 1;

  // Auto-cycle between the 2 pages every 7s; pop message+chart page for 25s on new text.
  std::uint8_t page = static_cast<std::uint8_t>((now_ms / 7000u) % kDisplayPages);
  if (manual_page_until_ms != 0 &&
      static_cast<std::int32_t>(manual_page_until_ms - now_ms) > 0) {
    page = static_cast<std::uint8_t>(manual_page % kDisplayPages);
  } else if (has_msg && static_cast<std::uint32_t>(now_ms - last_msg_ms) < 25000u) {
    page = kMessagePage;
  }

  return DisplayDecision{screen_on, contrast, shift_x, shift_y, page};
}

// Extracts UTF-8 codepoint slice [start_cp, start_cp + max_cp) without splitting multibyte chars.
inline std::string utf8_slice(const std::string &s, std::size_t start_cp, std::size_t max_cp) {
  std::size_t i = 0;
  std::size_t cp = 0;
  std::size_t byte_start = s.size();
  while (i < s.size()) {
    if (cp == start_cp) byte_start = i;
    if (cp == start_cp + max_cp) return s.substr(byte_start, i - byte_start);
    const unsigned char c = static_cast<unsigned char>(s[i]);
    std::size_t len = 1;
    if ((c & 0xE0u) == 0xC0u)
      len = 2;
    else if ((c & 0xF0u) == 0xE0u)
      len = 3;
    else if ((c & 0xF8u) == 0xF0u)
      len = 4;
    i = std::min(s.size(), i + len);
    ++cp;
  }
  if (byte_start >= s.size()) return {};
  return s.substr(byte_start);
}

inline int rssi_bars(float rssi_dbm) {
  if (!std::isfinite(rssi_dbm)) return 0;
  if (rssi_dbm >= -75.0f) return 5;
  if (rssi_dbm >= -90.0f) return 4;
  if (rssi_dbm >= -102.0f) return 3;
  if (rssi_dbm >= -112.0f) return 2;
  return 1;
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

// Rolling 60-second packet-rate tracker (6 x 10s buckets = exact packets/min).
struct PacketRateTracker {
  static constexpr std::size_t kBuckets = 6;
  static constexpr std::uint32_t kBucketMs = 10000u;

  enum Category : std::size_t {
    Rx = 0,
    Tx = 1,
    Relayed = 2,
    Text = 3,
    NodeInfo = 4,
    Telemetry = 5,
    Position = 6,
    Other = 7,
    kCount = 8,
  };

  std::array<std::array<std::uint16_t, kBuckets>, kCount> buckets{};
  std::uint32_t last_bucket_id = 0;
  bool initialized = false;
  std::uint32_t prev_rx_total = 0;
  std::uint32_t prev_tx_total = 0;
  std::uint32_t prev_relayed_total = 0;
  bool totals_seeded = false;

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
      for (auto &row : buckets) row.fill(0);
    } else {
      for (std::uint32_t step = 1; step <= diff; ++step) {
        const std::size_t idx = (last_bucket_id + step) % kBuckets;
        for (auto &row : buckets) row[idx] = 0;
      }
    }
    last_bucket_id = bucket_id;
  }

  void add(std::uint32_t now_ms, Category cat, std::uint32_t delta = 1) {
    if (delta == 0) return;
    advance(now_ms);
    auto &slot = buckets[cat][last_bucket_id % kBuckets];
    const std::uint32_t next = static_cast<std::uint32_t>(slot) + delta;
    slot = next > UINT16_MAX ? UINT16_MAX : static_cast<std::uint16_t>(next);
  }

  // Classifies Meshtastic PortNum into packet-type rate buckets.
  void record_portnum(std::uint32_t now_ms, std::uint32_t portnum) {
    switch (portnum) {
      case 1:  // TEXT_MESSAGE_APP
        add(now_ms, Text, 1);
        break;
      case 3:  // POSITION_APP
        add(now_ms, Position, 1);
        break;
      case 4:  // NODEINFO_APP
        add(now_ms, NodeInfo, 1);
        break;
      case 67:  // TELEMETRY_APP
        add(now_ms, Telemetry, 1);
        break;
      default:
        add(now_ms, Other, 1);
        break;
    }
  }

  // Converts cumulative meshtastic rx/tx/relayed counters into rolling per-minute rates.
  void sync_cumulative(std::uint32_t now_ms, std::uint32_t rx_total, std::uint32_t tx_total,
                       std::uint32_t relayed_total) {
    advance(now_ms);
    if (!totals_seeded) {
      totals_seeded = true;
      prev_rx_total = rx_total;
      prev_tx_total = tx_total;
      prev_relayed_total = relayed_total;
      return;
    }
    if (rx_total >= prev_rx_total) add(now_ms, Rx, rx_total - prev_rx_total);
    if (tx_total >= prev_tx_total) add(now_ms, Tx, tx_total - prev_tx_total);
    if (relayed_total >= prev_relayed_total) add(now_ms, Relayed, relayed_total - prev_relayed_total);
    prev_rx_total = rx_total;
    prev_tx_total = tx_total;
    prev_relayed_total = relayed_total;
  }

  float per_min(std::uint32_t now_ms, Category cat) {
    advance(now_ms);
    std::uint32_t sum = 0;
    for (auto c : buckets[cat]) sum += c;
    return static_cast<float>(sum);
  }
};

inline PacketRateTracker &packet_rates() {
  static PacketRateTracker instance;
  return instance;
}

// Rolling 24-hour LoRa packet activity tracker (24 hourly buckets, oldest=0 .. current=23).
struct ActivityHistory24h {
  static constexpr std::size_t kHours = 24;
  static constexpr std::uint64_t kHourMs = 3600000ULL;

  std::array<std::uint16_t, kHours> buckets{};
  std::uint64_t total_ms = 0;
  std::uint32_t last_millis = 0;
  std::uint64_t last_hour_id = 0;
  bool initialized = false;

  void advance(std::uint32_t now_ms) {
    if (!initialized) {
      initialized = true;
      last_millis = now_ms;
      total_ms = now_ms;
      last_hour_id = total_ms / kHourMs;
      return;
    }
    const std::uint32_t delta = static_cast<std::uint32_t>(now_ms - last_millis);
    last_millis = now_ms;
    total_ms += delta;
    const std::uint64_t hour_id = total_ms / kHourMs;
    if (hour_id <= last_hour_id) return;
    const std::uint64_t diff = hour_id - last_hour_id;
    if (diff >= kHours) {
      buckets.fill(0);
    } else {
      for (std::uint64_t step = 1; step <= diff; ++step) {
        buckets[(last_hour_id + step) % kHours] = 0;
      }
    }
    last_hour_id = hour_id;
  }

  void record_packet(std::uint32_t now_ms) {
    advance(now_ms);
    auto &slot = buckets[last_hour_id % kHours];
    if (slot < UINT16_MAX) ++slot;
  }

  // index 0 = 23h ago (leftmost), index 23 = current hour (rightmost).
  std::uint16_t count_at(std::uint32_t now_ms, std::size_t index) {
    advance(now_ms);
    if (index >= kHours) return 0;
    const std::size_t slot = static_cast<std::size_t>((last_hour_id + 1 + index) % kHours);
    return buckets[slot];
  }

  std::uint32_t total_24h(std::uint32_t now_ms) {
    advance(now_ms);
    std::uint32_t sum = 0;
    for (auto c : buckets) sum += c;
    return sum;
  }

  std::uint16_t max_24h(std::uint32_t now_ms) {
    advance(now_ms);
    std::uint16_t m = 0;
    for (auto c : buckets) m = std::max(m, c);
    return m;
  }
};

struct RecentMessage {
  std::string sender;
  std::string channel;
  std::string text;
  std::uint32_t rx_ms = 0;
  bool valid = false;
};

struct MessageHistory {
  RecentMessage latest{};
  RecentMessage previous{};

  void push(const std::string &sender, const std::string &channel, const std::string &text,
            std::uint32_t rx_ms) {
    if (latest.valid) previous = latest;
    latest = RecentMessage{sender, channel, text, rx_ms, true};
  }
};

inline ActivityHistory24h &activity_24h() {
  static ActivityHistory24h instance;
  return instance;
}

inline MessageHistory &messages() {
  static MessageHistory instance;
  return instance;
}

}  // namespace heltec_mesh
