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
      integrations.mqtt = {
        host = "127.0.0.1";
        port = 1883;
        discovery_prefix = "homeassistant";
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
