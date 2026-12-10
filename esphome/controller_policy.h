#pragma once
#include <cstdint>

namespace controller {
inline bool relay_scheduled(bool synchronized, bool valid, int local_minute) {
  return synchronized && valid && local_minute >= 300 && local_minute < 1320;
}

struct IndicatorScale {
  int red_at;
  int green_at;
  int valid_min;
  int valid_max;
};

inline constexpr IndicatorScale co2_indicator_scale{1800, 600, 0, UINT16_MAX};

inline std::uint32_t indicator_color(float reading, std::uint64_t elapsed_ms,
                                     const IndicatorScale &scale = {3300, 4200, 2500, 4500}) {
  if (elapsed_ms % 3000 >= 50) return 0;
  if (!(reading >= scale.valid_min && reading <= scale.valid_max)) return 0x180018;

  const int direction = scale.green_at > scale.red_at ? 1 : -1;
  const int span = (scale.green_at - scale.red_at) * direction;
  const int progress = (static_cast<int>(reading) - scale.red_at) * direction;
  if (progress <= 0) return 0x180000;
  if (progress >= span) return 0x001800;
  if (2 * progress < span)
    return 0x180000 | ((48 * progress / span) << 8);
  return ((48 * (span - progress) / span) << 16) | 0x001800;
}
}  // namespace controller
