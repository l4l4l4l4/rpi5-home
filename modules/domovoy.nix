{
  domovoy,
  pkgs,
  ...
}:
{
  imports = [
    "${domovoy}/nix/module.nix"
  ];

  services.mosquitto = {
    enable = true;
    listeners = [
      {
        address = "0.0.0.0";
        port = 1883;
        acl = [ "pattern readwrite #" ];
        omitPasswordAuth = true;
        settings.allow_anonymous = true;
      }
    ];
  };
  networking.firewall.allowedTCPPorts = [ 1883 ];

  services.domovoy = {
    enable = true;
    package = pkgs.callPackage "${domovoy}/default.nix" { };
    settings = {
      version = 1;
      listen = "100.80.29.52:1880";
      home_dashboard = "home";
      integrations = {
        mqtt = {
          host = "127.0.0.1";
          port = 1883;
          discovery_prefix = "homeassistant";
        };
        meshtastic = {
          enabled = true;
          root_topic = "msh";
          region = "EU_868";
          tx_topic = "heltec-mesh/mesh/tx";
          rx_topic = "heltec-mesh/mesh/rx";
          local_name = "lalala";
          default_channels = [
            "Srbija"
            "MediumFast"
          ];
        };
      };
      aliases = {
        relay_mode = "homeassistant/select/plant-relay/relay_mode/config";
        relay_commanded = "homeassistant/binary_sensor/plant-relay/relay_commanded/config";
        relay_time_sync = "homeassistant/binary_sensor/plant-relay/time_synchronized/config";
        relay_co2 = "homeassistant/sensor/plant-relay/co2/config";
        relay_temp = "homeassistant/sensor/plant-relay/temperature/config";
        relay_hum = "homeassistant/sensor/plant-relay/humidity/config";
        co2led_co2 = "homeassistant/sensor/co2led/co2/config";
        co2led_temp = "homeassistant/sensor/co2led/temperature/config";
        co2led_hum = "homeassistant/sensor/co2led/humidity/config";
        co2led_strip = "homeassistant/light/co2led/co2_led_strip/config";
        mesh_usb_power = "homeassistant/binary_sensor/heltec-mesh/usb_power/config";
        mesh_oled_active = "homeassistant/binary_sensor/heltec-mesh/oled_active/config";
        mesh_power_source = "homeassistant/sensor/heltec-mesh/power_source/config";
        mesh_battery_v = "homeassistant/sensor/heltec-mesh/battery_voltage/config";
        mesh_battery_pct = "homeassistant/sensor/heltec-mesh/battery_level/config";
        mesh_nodes_online = "homeassistant/sensor/heltec-mesh/mesh_nodes_online/config";
        mesh_nodes_known = "homeassistant/sensor/heltec-mesh/mesh_nodes_known/config";
        mesh_neighbors = "homeassistant/sensor/heltec-mesh/mesh_neighbors/config";
        mesh_last_rx_age = "homeassistant/sensor/heltec-mesh/last_mesh_rx_age/config";
        mesh_rx_packets = "homeassistant/sensor/heltec-mesh/mesh_rx_packets/config";
        mesh_tx_packets = "homeassistant/sensor/heltec-mesh/mesh_tx_packets/config";
        mesh_relayed_packets = "homeassistant/sensor/heltec-mesh/mesh_relayed_packets/config";
        mesh_rx_rate = "homeassistant/sensor/heltec-mesh/mesh_rx_rate/config";
        mesh_tx_rate = "homeassistant/sensor/heltec-mesh/mesh_tx_rate/config";
        mesh_relayed_rate = "homeassistant/sensor/heltec-mesh/mesh_relayed_rate/config";
        mesh_pkt_text_rate = "homeassistant/sensor/heltec-mesh/packets_text_rate/config";
        mesh_pkt_nodeinfo_rate = "homeassistant/sensor/heltec-mesh/packets_nodeinfo_rate/config";
        mesh_pkt_telemetry_rate = "homeassistant/sensor/heltec-mesh/packets_telemetry_rate/config";
        mesh_pkt_position_rate = "homeassistant/sensor/heltec-mesh/packets_position_rate/config";
        mesh_pkt_other_rate = "homeassistant/sensor/heltec-mesh/packets_other_rate/config";
        mesh_last_rssi = "homeassistant/sensor/heltec-mesh/last_rx_rssi/config";
        mesh_last_snr = "homeassistant/sensor/heltec-mesh/last_rx_snr/config";
        mesh_channel_util = "homeassistant/sensor/heltec-mesh/channel_utilization/config";
        mesh_air_util_tx = "homeassistant/sensor/heltec-mesh/air_util_tx/config";
        mesh_wifi_rssi = "homeassistant/sensor/heltec-mesh/wifi_signal/config";
        mesh_uptime = "homeassistant/sensor/heltec-mesh/uptime/config";
        mesh_node_id = "homeassistant/sensor/heltec-mesh/mesh_node_id/config";
        mesh_last_message = "homeassistant/sensor/heltec-mesh/last_message/config";
        mesh_recent_messages = "homeassistant/sensor/meshtastic_bridge/recent_messages/config";
        mesh_tx_channel = "homeassistant/select/heltec-mesh/tx_channel/config";
        mesh_oled_mode = "homeassistant/select/heltec-mesh/oled_mode/config";
        mesh_send_message = "homeassistant/text/heltec-mesh/send_message/config";
        mesh_broadcast_nodeinfo = "homeassistant/button/heltec-mesh/broadcast_nodeinfo/config";
      };
      dashboards = [
        {
          id = "home";
          title = "Дом";
          layout = "responsive";
          sections = [
            {
              title = "Реле и свет";
              widgets = [
                {
                  type = "text";
                  title = "Реле";
                  entity = "relay_mode";
                  props = {
                    status_entity = "relay_commanded";
                    status_label = "Выход";
                  };
                }
                {
                  type = "color";
                  title = "CO2 LED лента";
                  entity = "co2led_strip";
                }
              ];
            }
            {
              title = "Воздух";
              widgets = [
                {
                  type = "value";
                  title = "CO₂ (co2led)";
                  entity = "co2led_co2";
                  props = {
                    gradient_min = 500;
                    gradient_max = 1800;
                  };
                }
                {
                  type = "value";
                  title = "CO₂ (plant-relay)";
                  entity = "relay_co2";
                  props = {
                    gradient_min = 500;
                    gradient_max = 1800;
                  };
                }
                {
                  type = "chart";
                  title = "CO₂, ppm";
                  entities = [
                    "co2led_co2"
                    "relay_co2"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Температура, °C";
                  entities = [
                    "co2led_temp"
                    "relay_temp"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Влажность, %";
                  entities = [
                    "co2led_hum"
                    "relay_hum"
                  ];
                  period = "24h";
                }
              ];
            }
          ];
        }
        {
          id = "meshtastic";
          title = "Meshtastic";
          layout = "responsive";
          sections = [
            {
              title = "Чаты";
              widgets = [
                {
                  type = "mesh_chat";
                  title = "Meshtastic — чаты (Srbija / MediumFast / DM)";
                }
              ];
            }
            {
              title = "Узлы сети";
              widgets = [
                {
                  type = "table";
                  title = "Услышанные узлы";
                  props = {
                    id_prefix = "homeassistant/sensor/mesh_";
                    strip_name_prefix = "Mesh ";
                    name_label = "Узел";
                    columns = [
                      {
                        key = "rssi";
                        label = "RSSI";
                      }
                      {
                        key = "snr";
                        label = "SNR";
                      }
                      {
                        key = "battery_level";
                        label = "Батарея";
                      }
                      {
                        key = "voltage";
                        label = "Напр.";
                      }
                      {
                        key = "channel_utilization";
                        label = "Эфир";
                      }
                      {
                        key = "temperature";
                        label = "Темп.";
                      }
                      {
                        key = "position";
                        label = "Позиция";
                      }
                    ];
                  };
                }
              ];
            }
            {
              title = "Статистика и графики";
              widgets = [
                {
                  type = "chart";
                  title = "Типы пакетов, пак/мин";
                  entities = [
                    "mesh_pkt_text_rate"
                    "mesh_pkt_nodeinfo_rate"
                    "mesh_pkt_telemetry_rate"
                    "mesh_pkt_position_rate"
                    "mesh_pkt_other_rate"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Трафик пакетов (RX / TX / Relay), пак/мин";
                  entities = [
                    "mesh_rx_rate"
                    "mesh_tx_rate"
                    "mesh_relayed_rate"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Узлы онлайн, соседи и база";
                  entities = [
                    "mesh_nodes_online"
                    "mesh_neighbors"
                    "mesh_nodes_known"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Радиосигнал RSSI, dBm";
                  entities = [
                    "mesh_last_rssi"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Сигнал/шум SNR, dB";
                  entities = [
                    "mesh_last_snr"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Загрузка эфира (ChUtil / AirTX), %";
                  entities = [
                    "mesh_channel_util"
                    "mesh_air_util_tx"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Батарея Heltec, В";
                  entities = [
                    "mesh_battery_v"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Заряд батареи, %";
                  entities = [
                    "mesh_battery_pct"
                  ];
                  period = "24h";
                }
                {
                  type = "chart";
                  title = "Wi-Fi сигнал, dBm";
                  entities = [
                    "mesh_wifi_rssi"
                  ];
                  period = "24h";
                }
              ];
            }
            {
              title = "Нода lalala";
              widgets = [
                {
                  type = "value";
                  title = "Узлы онлайн";
                  entity = "mesh_nodes_online";
                }
                {
                  type = "value";
                  title = "Соседи (0-hop)";
                  entity = "mesh_neighbors";
                }
                {
                  type = "value";
                  title = "Узлы в базе";
                  entity = "mesh_nodes_known";
                }
                {
                  type = "value";
                  title = "Сигнал RSSI";
                  entity = "mesh_last_rssi";
                }
                {
                  type = "value";
                  title = "SNR";
                  entity = "mesh_last_snr";
                }
                {
                  type = "value";
                  title = "Возраст последнего RX";
                  entity = "mesh_last_rx_age";
                }
                {
                  type = "value";
                  title = "Загрузка эфира";
                  entity = "mesh_channel_util";
                }
                {
                  type = "value";
                  title = "Air Util TX";
                  entity = "mesh_air_util_tx";
                }
                {
                  type = "value";
                  title = "RX пакеты";
                  entity = "mesh_rx_packets";
                }
                {
                  type = "value";
                  title = "TX пакеты";
                  entity = "mesh_tx_packets";
                }
                {
                  type = "value";
                  title = "Ретрансляции";
                  entity = "mesh_relayed_packets";
                }
                {
                  type = "value";
                  title = "Питание";
                  entity = "mesh_power_source";
                }
                {
                  type = "value";
                  title = "Заряд батареи";
                  entity = "mesh_battery_pct";
                }
                {
                  type = "value";
                  title = "Напряжение батареи";
                  entity = "mesh_battery_v";
                }
                {
                  type = "value";
                  title = "Wi-Fi сигнал";
                  entity = "mesh_wifi_rssi";
                }
                {
                  type = "value";
                  title = "Node ID";
                  entity = "mesh_node_id";
                }
                {
                  type = "text";
                  title = "OLED";
                  entity = "mesh_oled_mode";
                  props = {
                    status_entity = "mesh_oled_active";
                    status_label = "Экран";
                  };
                }
                {
                  type = "button";
                  title = "Отправить NodeInfo";
                  entity = "mesh_broadcast_nodeinfo";
                }
              ];
            }
          ];
        }
      ];
      automations = [
        {
          id = "co2_high_blink";
          name = "Высокий CO₂ — мигать лентой";
          description = "Если CO₂ на co2led > 1300 ppm и лента включена — мигать красным раз в минуту";
          enabled = true;
          cooldown_secs = 55;
          triggers = [
            {
              type = "interval";
              every_secs = 60;
            }
            {
              type = "state";
              entity = "co2led_co2";
              above = 1300;
            }
          ];
          conditions = [
            {
              entity = "co2led_co2";
              above = 1300;
            }
            {
              entity = "co2led_strip";
              is_on = true;
            }
          ];
          actions = [
            {
              type = "capture_state";
              entity = "co2led_strip";
              as = "prev";
            }
            {
              type = "command";
              entity = "co2led_strip";
              command = {
                action = "set_color";
                r = 255;
                g = 0;
                b = 0;
              };
            }
            {
              type = "delay";
              ms = 1000;
            }
            {
              type = "restore_state";
              entity = "co2led_strip";
              from = "prev";
            }
          ];
        }
      ];
    };
  };

  systemd.services.domovoy = {
    after = [
      "netbird.service"
      "mosquitto.service"
    ];
    wants = [
      "netbird.service"
      "mosquitto.service"
    ];
  };
}
