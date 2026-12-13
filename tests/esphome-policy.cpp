#include <cassert>
#include <cmath>
#include <cstdio>
#include "controller_policy.h"
#include "heltec_mesh_policy.h"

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

  // Heltec WiFi LoRa 32 V3 power estimation & OLED policy tests.
  {
    assert(std::isnan(heltec_mesh::battery_percent(0.0f)));
    assert(std::isnan(heltec_mesh::battery_percent(4.60f)));
    assert(heltec_mesh::battery_percent(3.20f) == 0.0f);
    assert(heltec_mesh::battery_percent(4.25f) == 100.0f);
    float prev_pct = -1.0f;
    for (int mv = 3300; mv <= 4200; mv += 10) {
      const float pct = heltec_mesh::battery_percent(static_cast<float>(mv) / 1000.0f);
      assert(pct >= prev_pct && pct >= 0.0f && pct <= 100.0f);
      prev_pct = pct;
    }

    // USB connected (4.24V) ignores single TX voltage sag spike.
    heltec_mesh::PowerEstimator est;
    assert(est.update(4.24f) == heltec_mesh::PowerSource::ExternalUsb);
    assert(est.update(4.23f) == heltec_mesh::PowerSource::ExternalUsb);
    assert(est.update(4.24f) == heltec_mesh::PowerSource::ExternalUsb);
    assert(est.update(3.95f) == heltec_mesh::PowerSource::ExternalUsb);  // single sag filtered
    assert(est.update(4.23f) == heltec_mesh::PowerSource::ExternalUsb);

    // Unplugging USB -> sustained discharge transitions after holdoff (3 samples).
    est.update(4.02f);
    est.update(4.01f);
    assert(est.current == heltec_mesh::PowerSource::ExternalUsb);
    est.update(4.00f);
    est.update(3.99f);
    est.update(3.98f);
    assert(est.current == heltec_mesh::PowerSource::Battery);

    // Plugging USB back in while LiPo is partially depleted -> rising slope detects charging
    // after median-of-5 lag + 3-sample holdoff.
    est.update(4.03f);
    est.update(4.08f);
    est.update(4.12f);
    est.update(4.16f);
    est.update(4.19f);
    est.update(4.20f);
    assert(est.current == heltec_mesh::PowerSource::ExternalUsb);

    // No battery connected (floating > 4.45V or < 2.5V).
    heltec_mesh::PowerEstimator no_batt;
    assert(no_batt.update(0.10f) == heltec_mesh::PowerSource::UsbNoBattery);
    assert(heltec_mesh::is_external_power(no_batt.current));

    // OLED policy: always-on on USB, night dimming, anti-burn-in shift, battery 30s timeout.
    const auto day_usb = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::Auto, heltec_mesh::PowerSource::ExternalUsb, 120000u, 0u, 0u, false,
        0u, 0u, 14, true);
    assert(day_usb.screen_on && std::fabs(day_usb.contrast - 0.35f) < 0.001f);
    assert(day_usb.shift_x >= -2 && day_usb.shift_x <= 2);
    assert(day_usb.shift_y >= -1 && day_usb.shift_y <= 1);

    const auto night_usb = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::Auto, heltec_mesh::PowerSource::ExternalUsb, 120000u, 0u, 0u, false,
        0u, 0u, 2, true);
    assert(night_usb.screen_on && std::fabs(night_usb.contrast - 0.15f) < 0.001f);

    const auto batt_awake = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::Auto, heltec_mesh::PowerSource::Battery, 15000u, 1000u, 0u, false,
        0u, 0u, 14, true);
    assert(batt_awake.screen_on && std::fabs(batt_awake.contrast - 0.50f) < 0.001f);

    const auto batt_sleep = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::Auto, heltec_mesh::PowerSource::Battery, 40000u, 1000u, 0u, false,
        0u, 0u, 14, true);
    assert(!batt_sleep.screen_on);

    const auto incoming_msg = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::Auto, heltec_mesh::PowerSource::ExternalUsb, 50000u, 0u, 45000u,
        true, 0u, 0u, 14, true);
    assert(incoming_msg.page == 1);

    const auto force_off = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::AlwaysOff, heltec_mesh::PowerSource::ExternalUsb, 50000u, 0u, 0u,
        false, 0u, 0u, 14, true);
    assert(!force_off.screen_on);

    // Airtime calculation (Semtech SX1262 SF9/BW250/CR4-5/pre16: ~180.7 ms for 50B) and 60s decay.
    const float toa50 = heltec_mesh::lora_medium_fast_airtime_ms(50);
    assert(toa50 > 175.0f && toa50 < 185.0f);
    heltec_mesh::AirtimeTracker airtime;
    airtime.record_rx(1000u, 50);
    airtime.record_tx(2000u, 50);
    assert(airtime.channel_utilization_pct(3000u) > airtime.air_util_tx_pct(3000u));
    assert(airtime.air_util_tx_pct(3000u) > 0.0f);
    assert(airtime.channel_utilization_pct(75000u) == 0.0f);
    std::puts("PASS: Heltec V3 power estimator, OLED anti-burn-in policy, and LoRa airtime");
  }
}
