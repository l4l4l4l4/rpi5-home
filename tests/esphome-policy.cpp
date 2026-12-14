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

    // Booting on USB with a deeply discharged LiPo (3.45V charging slowly) stays ExternalUsb.
    heltec_mesh::PowerEstimator charging_boot;
    assert(charging_boot.update(3.45f) == heltec_mesh::PowerSource::ExternalUsb);
    assert(charging_boot.update(3.46f) == heltec_mesh::PowerSource::ExternalUsb);
    assert(charging_boot.update(3.46f) == heltec_mesh::PowerSource::ExternalUsb);
    assert(charging_boot.update(3.47f) == heltec_mesh::PowerSource::ExternalUsb);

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

    // Plugging USB back in while LiPo is partially depleted -> rising slope detects charging.
    for (float v : {4.03f, 4.08f, 4.12f, 4.16f, 4.19f, 4.20f, 4.21f}) {
      est.update(v);
    }
    assert(est.current == heltec_mesh::PowerSource::ExternalUsb);

    // No battery connected (floating > 4.45V or < 2.5V).
    heltec_mesh::PowerEstimator no_batt;
    assert(no_batt.update(0.10f) == heltec_mesh::PowerSource::UsbNoBattery);
    assert(heltec_mesh::is_external_power(no_batt.current));

    // OLED policy: always-on on USB, night dimming, anti-burn-in shift, 2-page auto-cycle, battery 30s timeout.
    const auto day_usb = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::Auto, heltec_mesh::PowerSource::ExternalUsb, 126000u, 0u, 0u, false,
        0u, 0u, 14, true);
    assert(day_usb.screen_on && std::fabs(day_usb.contrast - 0.35f) < 0.001f);
    assert(day_usb.shift_x >= -1 && day_usb.shift_x <= 1);
    assert(day_usb.shift_y >= -1 && day_usb.shift_y <= 1);
    assert(day_usb.page == 0);
    const auto next_page = heltec_mesh::evaluate_display(
        heltec_mesh::OledMode::Auto, heltec_mesh::PowerSource::ExternalUsb, 133000u, 0u, 0u, false,
        0u, 0u, 14, true);
    assert(next_page.page == 1);

    // 24h rolling packet activity chart & 2-message ring.
    heltec_mesh::ActivityHistory24h hist;
    hist.record_packet(1000u);
    hist.record_packet(2000u);
    assert(hist.count_at(3000u, 23) == 2);
    assert(hist.total_24h(3000u) == 2);
    // Advance 2 hours -> old count shifts left by 2 slots.
    hist.record_packet(7203000u);
    assert(hist.count_at(7203000u, 21) == 2);
    assert(hist.count_at(7203000u, 22) == 0);
    assert(hist.count_at(7203000u, 23) == 1);
    assert(hist.total_24h(7203000u) == 3);
    assert(hist.max_24h(7203000u) == 2);
    // Advance 25 hours -> fully expires old buckets.
    assert(hist.total_24h(7203000u + 25u * 3600000u) == 0);

    heltec_mesh::MessageHistory mh;
    mh.push("!00000001", "Srbija", "First", 100u);
    assert(mh.latest.valid && !mh.previous.valid);
    mh.push("!00000002", "MediumFast", "Second", 200u);
    assert(mh.latest.text == "Second" && mh.previous.text == "First");

    // Per-minute packet rates (directions + Meshtastic PortNum types) and 60s expiry.
    heltec_mesh::PacketRateTracker pr;
    pr.sync_cumulative(1000u, 10, 2, 1);
    assert(pr.per_min(1000u, heltec_mesh::PacketRateTracker::Rx) == 0.0f);
    pr.sync_cumulative(11000u, 15, 4, 3);
    assert(pr.per_min(11000u, heltec_mesh::PacketRateTracker::Rx) == 5.0f);
    assert(pr.per_min(11000u, heltec_mesh::PacketRateTracker::Tx) == 2.0f);
    assert(pr.per_min(11000u, heltec_mesh::PacketRateTracker::Relayed) == 2.0f);
    pr.record_portnum(12000u, 1);
    pr.record_portnum(12000u, 4);
    pr.record_portnum(12000u, 67);
    pr.record_portnum(12000u, 3);
    pr.record_portnum(12000u, 70);
    assert(pr.per_min(15000u, heltec_mesh::PacketRateTracker::Text) == 1.0f);
    assert(pr.per_min(15000u, heltec_mesh::PacketRateTracker::NodeInfo) == 1.0f);
    assert(pr.per_min(15000u, heltec_mesh::PacketRateTracker::Telemetry) == 1.0f);
    assert(pr.per_min(15000u, heltec_mesh::PacketRateTracker::Position) == 1.0f);
    assert(pr.per_min(15000u, heltec_mesh::PacketRateTracker::Other) == 1.0f);
    assert(pr.per_min(80000u, heltec_mesh::PacketRateTracker::Rx) == 0.0f);
    assert(pr.per_min(80000u, heltec_mesh::PacketRateTracker::Text) == 0.0f);

    // UTF-8 safe slicing for Cyrillic & Serbian Latin on 64px portrait OLED.
    assert(heltec_mesh::utf8_slice("Привет, Белград!", 0, 6) == "Привет");
    assert(heltec_mesh::utf8_slice("Привет, Белград!", 8, 7) == "Белград");
    assert(heltec_mesh::utf8_slice("ČĆŽŠĐčćžšđ", 0, 5) == "ČĆŽŠĐ");
    assert(heltec_mesh::utf8_slice("abc", 10, 5).empty());
    assert(heltec_mesh::rssi_bars(NAN) == 0);
    assert(heltec_mesh::rssi_bars(-70.0f) == 5);
    assert(heltec_mesh::rssi_bars(-100.0f) == 3);
    assert(heltec_mesh::rssi_bars(-125.0f) == 1);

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
    assert(incoming_msg.page == heltec_mesh::kMessagePage);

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
