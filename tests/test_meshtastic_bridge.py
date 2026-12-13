import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

MODULE_PATH = Path(__file__).resolve().parent.parent / "assets" / "meshtastic-bridge.py"
SPEC = importlib.util.spec_from_file_location("meshtastic_bridge", MODULE_PATH)
assert SPEC and SPEC.loader
BRIDGE_MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(BRIDGE_MOD)
MeshtasticBridge = BRIDGE_MOD.MeshtasticBridge


class MeshtasticBridgeTest(unittest.TestCase):
    def test_nodeinfo_telemetry_position_and_text(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            state_file = Path(tmp) / "nodes.json"
            bridge = MeshtasticBridge(state_file=state_file)

            # NodeInfo learns remote human-readable name.
            pubs = bridge.handle_message(
                "msh/EU_868/2/json/Srbija/!11111111",
                json.dumps(
                    {
                        "type": "nodeinfo",
                        "sender": "!aabbccdd",
                        "rssi": -88,
                        "snr": 6.5,
                        "payload": {"shortname": "BG01", "longname": "Avala Repeater"},
                    }
                ).encode(),
            )
            topics = {t: p for t, p, _ in pubs}
            self.assertIn("homeassistant/sensor/mesh_aabbccdd/rssi/config", topics)
            cfg = json.loads(topics["homeassistant/sensor/mesh_aabbccdd/rssi/config"])
            self.assertEqual(cfg["name"], "BG01 RSSI")
            self.assertEqual(cfg["device"]["name"], "Mesh BG01 (Avala Repeater)")
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/rssi"], "-88")
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/snr"], "6.5")
            self.assertTrue(state_file.exists())

            # Device + environment telemetry updates.
            pubs = bridge.handle_message(
                "msh/EU_868/2/json/Srbija/!11111111",
                json.dumps(
                    {
                        "type": "telemetry",
                        "sender": "!aabbccdd",
                        "payload": {
                            "battery_level": 101,
                            "voltage": 4.18,
                            "channel_utilization": 12.34,
                            "temperature": 21.45,
                            "relative_humidity": 52.0,
                        },
                    }
                ).encode(),
            )
            topics = {t: p for t, p, _ in pubs}
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/battery_level"], "100")
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/voltage"], "4.18")
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/channel_utilization"], "12.3")
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/temperature"], "21.4")
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/relative_humidity"], "52.0")

            # Position updates.
            pubs = bridge.handle_message(
                "msh/EU_868/2/json/Srbija/!11111111",
                json.dumps(
                    {
                        "type": "position",
                        "sender": "!aabbccdd",
                        "payload": {
                            "latitude_i": 448125000,
                            "longitude_i": 204612000,
                            "altitude": 120,
                        },
                    }
                ).encode(),
            )
            topics = {t: p for t, p, _ in pubs}
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/position"], "44.81250, 20.46120 (120m)")
            self.assertEqual(topics["meshtastic-bridge/aabbccdd/altitude"], "120")

            # Recent text feed uses learned shortname.
            pubs = bridge.handle_message(
                "msh/EU_868/2/json/Srbija/!11111111",
                json.dumps(
                    {
                        "type": "text",
                        "sender": "!aabbccdd",
                        "payload": {"text": "Zdravo Beograd"},
                    }
                ).encode(),
            )
            topics = {t: p for t, p, _ in pubs}
            self.assertIn("homeassistant/sensor/meshtastic_bridge/recent_messages/config", topics)
            self.assertEqual(topics["meshtastic-bridge/recent_messages"], "[Srbija] BG01: Zdravo Beograd")

            # MediumFast is bridged by default alongside Srbija.
            pubs = bridge.handle_message(
                "msh/EU_868/2/json/MediumFast/!11111111",
                json.dumps(
                    {
                        "type": "text",
                        "sender": "!aabbccdd",
                        "payload": {"text": "Pozdrav MF"},
                    }
                ).encode(),
            )
            topics = {t: p for t, p, _ in pubs}
            self.assertEqual(
                topics["meshtastic-bridge/recent_messages"],
                "[MediumFast] BG01: Pozdrav MF | [Srbija] BG01: Zdravo Beograd",
            )

            # Reloading from state_file preserves NodeInfo names.
            reloaded = MeshtasticBridge(state_file=state_file)
            self.assertEqual(reloaded._short_label("!aabbccdd"), "BG01")

    def test_ignores_gateway_self_downlink_and_other_channels(self) -> None:
        bridge = MeshtasticBridge(discover_channels={"Srbija"})
        self.assertEqual(
            bridge.handle_message(
                "msh/EU_868/2/json/Srbija/tx",
                json.dumps({"type": "sendtext", "payload": "hi"}).encode(),
            ),
            [],
        )
        # Packet from gateway itself is not duplicated as a remote node.
        pubs = bridge.handle_message(
            "msh/EU_868/2/json/Srbija/!11111111",
            json.dumps({"type": "telemetry", "sender": "!11111111", "payload": {"voltage": 4.2}}).encode(),
        )
        self.assertEqual(pubs, [])
        # Other channel ignored.
        pubs = bridge.handle_message(
            "msh/EU_868/2/json/LongFast/!11111111",
            json.dumps({"type": "telemetry", "sender": "!22222222", "payload": {"voltage": 4.1}}).encode(),
        )
        self.assertEqual(pubs, [])

    def test_lru_eviction_clears_discovery(self) -> None:
        bridge = MeshtasticBridge(max_tracked_nodes=2)
        for nid in ("!00000001", "!00000002"):
            bridge.handle_message(
                "msh/EU_868/2/json/Srbija/!99999999",
                json.dumps({"type": "telemetry", "sender": nid, "rssi": -90, "payload": {"voltage": 4.0}}).encode(),
            )
        pubs = bridge.handle_message(
            "msh/EU_868/2/json/Srbija/!99999999",
            json.dumps({"type": "telemetry", "sender": "!00000003", "rssi": -85, "payload": {"voltage": 4.1}}).encode(),
        )
        cleared = [(t, p) for t, p, r in pubs if r and p == ""]
        self.assertIn(("homeassistant/sensor/mesh_00000001/rssi/config", ""), cleared)
        self.assertIn(("homeassistant/sensor/mesh_00000001/voltage/config", ""), cleared)


if __name__ == "__main__":
    unittest.main()
