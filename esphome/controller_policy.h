#pragma once
#include <cstdint>

namespace controller {
inline bool relay_scheduled(bool synchronized, bool valid, int local_minute) {
  return synchronized && valid && local_minute >= 300 && local_minute < 1320;
}

inline std::uint32_t indicator_color(int battery_mv, std::uint64_t elapsed_ms) {
  if (elapsed_ms % 3000 >= 50) return 0;
  if (battery_mv < 2500 || battery_mv > 4500) return 0x180018;
  if (battery_mv <= 3300) return 0x180000;
  if (battery_mv < 3750)
    return 0x180000 | ((24 * (battery_mv - 3300) / 450) << 8);
  if (battery_mv < 4200)
    return ((24 * (4200 - battery_mv) / 450) << 16) | 0x001800;
  return 0x001800;
}
}  // namespace controller
