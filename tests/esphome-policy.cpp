#include <cassert>
#include <cstdio>
#include "controller_policy.h"

int main() {
  for (int minute = 0; minute < 1440; ++minute) {
    assert(!controller::relay_scheduled(false, true, minute));
    assert(!controller::relay_scheduled(true, false, minute));
    assert(controller::relay_scheduled(true, true, minute) ==
           (minute >= 300 && minute < 1320));
  }
  assert(!controller::relay_scheduled(true, true, -1));
  assert(!controller::relay_scheduled(true, true, 1440));
  std::puts("PASS: fail-off time validity and all schedule boundaries");
  for (unsigned ms = 0; ms < 9000; ++ms) {
    assert(controller::indicator_color(3300, ms) ==
           (ms % 3000 < 50 ? 0x180000u : 0u));
  }
  assert(controller::indicator_color(3750, 3000) == 0x181800);
  assert(controller::indicator_color(4200, 3000) == 0x001800);
  assert(controller::indicator_color(2499, 3000) == 0x180018);
  assert(controller::indicator_color(4501, 3000) == 0x180018);
  assert(controller::indicator_color(0, 3050) == 0);
  unsigned previous_green = 0;
  unsigned previous_red = 24;
  for (int mv = 3300; mv <= 4200; ++mv) {
    const auto color = controller::indicator_color(mv, 0);
    const auto red = (color >> 16) & 255;
    const auto green = (color >> 8) & 255;
    assert(red <= previous_red && green >= previous_green);
    assert(red <= 24 && green <= 24 && (color & 255) == 0);
    previous_red = red;
    previous_green = green;
  }
  std::puts("PASS: battery gradient and exact pulse boundaries");
}
