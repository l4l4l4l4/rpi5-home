{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.grafanaKiosk;
  # Start on a real dashboard, never Grafana's independently timed player.
  bootstrapUrl = "${cfg.origin}/d/${cfg.primaryUid}?kiosk&habibi-playlist=${cfg.playlistUid}";
  healthUrl = "${cfg.origin}/api/health";
  offlinePage = pkgs.runCommand "grafana-kiosk-offline" { } ''
    install -Dm0444 ${../assets/monitoring-offline.html} "$out/monitoring-offline.html"
  '';
  extension =
    let
      manifest = pkgs.writeText "manifest.json" (
        builtins.toJSON {
          manifest_version = 3;
          name = "Grafana kiosk playlist and display";
          version = "1.2.0";
          permissions = [
            "tabs"
            "storage"
            "webRequest"
          ];
          host_permissions = [ "${cfg.origin}/*" ];
          background.service_worker = "playlist-worker.js";
          content_scripts = [
            {
              matches = [ "${cfg.origin}/*" ];
              css = [ "kiosk.css" ];
              js = [
                "playlist-config.js"
                "playlist.js"
              ];
              run_at = "document_start";
            }
          ];
        }
      );
      playlistConfig = pkgs.writeText "playlist-config.js" ''
        const kioskPlaylistConfig = ${
          builtins.toJSON {
            inherit (cfg) playlistUid;
            inherit bootstrapUrl;
            origin = cfg.origin;
            primaryUid = cfg.primaryUid;
            retryMilliseconds = cfg.probeIntervalSeconds * 1000;
          }
        };
      '';
    in
    pkgs.runCommand "grafana-kiosk-extension" { } ''
      install -Dm0444 ${manifest} "$out/manifest.json"
      install -Dm0444 ${../assets/grafana-kiosk.css} "$out/kiosk.css"
      install -Dm0444 ${playlistConfig} "$out/playlist-config.js"
      install -Dm0444 ${../assets/grafana-kiosk-playlist.js} "$out/playlist.js"
      install -Dm0444 ${../assets/grafana-kiosk-worker.js} "$out/playlist-worker.js"
    '';
  cageCursorPatch = pkgs.writeText "cage-hide-cursor.patch" (
    builtins.concatStringsSep "\n" [
      "diff --git a/seat.c b/seat.c"
      "--- a/seat.c"
      "+++ b/seat.c"
      "@@ -126,12 +126,8 @@ update_capabilities(struct cg_seat *seat)"
      " 	}"
      " 	wlr_seat_set_capabilities(seat->seat, caps);"
      " "
      "-	/* Hide cursor if the seat doesn't have pointer capability. */"
      "-	if ((caps & WL_SEAT_CAPABILITY_POINTER) == 0) {"
      "-		wlr_cursor_unset_image(seat->cursor);"
      "-	} else {"
      "-		wlr_cursor_set_xcursor(seat->cursor, seat->xcursor_manager, DEFAULT_XCURSOR);"
      "-	}"
      "+	/* This Cage instance is a kiosk and never renders a pointer image. */"
      "+	wlr_cursor_unset_image(seat->cursor);"
      " }"
      " "
      " static void"
      "@@ -493,7 +489,7 @@ handle_request_set_cursor(struct wl_listener *listener, void *data)"
      " 	/* This can be sent by any client, so we check to make sure"
      " 	 * this one actually has pointer focus first. */"
      " 	if (focused_client == event->seat_client->client) {"
      "-		wlr_cursor_set_surface(seat->cursor, event->surface, event->hotspot_x, event->hotspot_y);"
      "+		wlr_cursor_unset_image(seat->cursor);"
      " 	}"
      " }"
      ""
    ]
  );
  # Cage 0.3.1 exposes output management but no transform flag. Set the initial
  # wlroots state before layout/mode testing, also covering HDMI reconnection.
  # wlroots' scene renderer applies the inverse: transform90 renders CCW90 in
  # the native framebuffer, compensating the television's physical CW90 turn.
  cagePortraitPatch = pkgs.writeText "cage-portrait.patch" (
    builtins.concatStringsSep "\n" [
      "diff --git a/output.c b/output.c"
      "--- a/output.c"
      "+++ b/output.c"
      "@@ -281,6 +281,7 @@ handle_new_output(struct wl_listener *listener, void *data)"
      " "
      " \tstruct wlr_output_state state = {0};"
      " \twlr_output_state_set_enabled(&state, true);"
      "+\twlr_output_state_set_transform(&state, WL_OUTPUT_TRANSFORM_90);"
      " \tif (!wl_list_empty(&wlr_output->modes)) {"
      " \t\tstruct wlr_output_mode *preferred_mode = wlr_output_preferred_mode(wlr_output);"
      " \t\tif (preferred_mode) {"
      ""
    ]
  );
  # PAM moves Cage and its primary supervisor outside the service cgroup.
  # Stop only the still-owned child before waiting, never a reaped/reused PID.
  cageShutdownPatch = pkgs.writeText "cage-primary-shutdown.patch" (
    builtins.concatStringsSep "\n" [
      "diff --git a/cage.c b/cage.c"
      "--- a/cage.c"
      "+++ b/cage.c"
      "@@ -10,6 +10,7 @@"
      " "
      " #include \"config.h\""
      " "
      "+#include <errno.h>"
      " #include <fcntl.h>"
      " #include <getopt.h>"
      " #include <signal.h>"
      "@@ -180,7 +181,27 @@ cleanup_primary_client(pid_t pid)"
      " {"
      " \tint status;"
      "+\tpid_t waited;"
      " "
      "-\twaitpid(pid, &status, 0);"
      "+\tdo {"
      "+\t\twaited = waitpid(pid, &status, WNOHANG);"
      "+\t} while (waited < 0 && errno == EINTR);"
      "+\tif (waited == 0) {"
      "+\t\t/* An unreaped child retains its PID even if it exits here."
      "+\t\t * The event-loop pipe handler never reaps children. */"
      "+\t\tif (kill(pid, SIGTERM) < 0 && errno != ESRCH) {"
      "+\t\t\twlr_log_errno(WLR_ERROR, \"Unable to terminate primary client\");"
      "+\t\t}"
      "+\t\tdo {"
      "+\t\t\twaited = waitpid(pid, &status, 0);"
      "+\t\t} while (waited < 0 && errno == EINTR);"
      "+\t}"
      "+\tif (waited < 0) {"
      "+\t\tif (errno == ECHILD) {"
      "+\t\t\treturn 0;"
      "+\t\t}"
      "+\t\twlr_log_errno(WLR_ERROR, \"Unable to reap primary client\");"
      "+\t\treturn 1;"
      "+\t}"
      " "
      " \tif (WIFEXITED(status)) {"
      " \t\twlr_log(WLR_DEBUG, \"Child exited normally with exit status %d\", WEXITSTATUS(status));"
      ""
    ]
  );
  kioskCage = pkgs.cage.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      cageCursorPatch
      cagePortraitPatch
      cageShutdownPatch
      ../assets/cage-monitoring-background.patch
    ];
  });
  supervisor = pkgs.writeShellApplication {
    name = "grafana-kiosk-supervisor";
    runtimeInputs = [
      pkgs.chromium
      pkgs.coreutils
      pkgs.curl
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      state=offline
      successes=0
      failures=0
      browser_pid=""
      browser_started=0
      backoff=5
      next_restart=0
      next_probe=0
      offline_url='file://${offlinePage}/monitoring-offline.html'
      online_url='${bootstrapUrl}'

      log_state() {
        logger --tag grafana-kiosk -- "state=$1"
      }

      stop_browser() {
        [[ -n "$browser_pid" ]] || return 0
        if kill -0 "$browser_pid" 2>/dev/null; then
          kill -TERM "$browser_pid" 2>/dev/null || true
          for _ in $(seq 1 10); do
            kill -0 "$browser_pid" 2>/dev/null || break
            sleep 1
          done
          if kill -0 "$browser_pid" 2>/dev/null; then
            kill -KILL "$browser_pid" 2>/dev/null || true
          fi
        fi
        wait "$browser_pid" 2>/dev/null || true
        browser_pid=""
      }

      launch_browser() {
        local url="$offline_url"
        [[ "$state" == online ]] && url="$online_url"
        chromium \
          --class=grafana-kiosk \
          --disable-extensions-except=${extension} \
          --disable-features=Translate,PasswordManagerOnboarding,PasswordImport \
          --disable-pinch \
          --disable-session-crashed-bubble \
          --kiosk \
          --load-extension=${extension} \
          --no-first-run \
          --noerrdialogs \
          --overscroll-history-navigation=0 \
          --ozone-platform=wayland \
          --user-data-dir="$HOME/.local/share/grafana-kiosk/chromium" \
          "$url" &
        browser_pid=$!
        browser_started=$(date +%s)
      }

      transition() {
        local target="$1"
        [[ "$target" != "$state" ]] || return 0
        state="$target"
        successes=0
        failures=0
        backoff=5
        next_restart=0
        log_state "$state"
        stop_browser
        launch_browser
      }

      cleanup() {
        systemctl --user stop kiosk-cast.target ||
          logger --tag grafana-kiosk -- "failed to stop casting receivers"
        stop_browser
      }
      terminate() {
        trap - EXIT INT TERM
        cleanup
        exit 0
      }
      trap cleanup EXIT
      trap terminate INT TERM

      log_state "$state"
      launch_browser

      # Receivers must use this Cage socket, not a stale user-manager display.
      systemctl --user import-environment WAYLAND_DISPLAY
      systemctl --user restart kiosk-cast.target

      while true; do
        now=$(date +%s)
        if (( now >= next_probe )); then
          next_probe=$((now + ${toString cfg.probeIntervalSeconds}))
          if curl --fail --silent --show-error --output /dev/null \
              --connect-timeout ${toString cfg.probeTimeoutSeconds} \
              --max-time ${toString cfg.probeTimeoutSeconds} \
              '${healthUrl}'; then
            successes=$((successes + 1))
            failures=0
            if [[ "$state" == offline ]] && (( successes >= ${toString cfg.successThreshold} )); then
              transition online
            fi
          else
            failures=$((failures + 1))
            successes=0
            if [[ "$state" == online ]] && (( failures >= ${toString cfg.failureThreshold} )); then
              transition offline
            fi
          fi
        fi

        if [[ -n "$browser_pid" ]] && ! kill -0 "$browser_pid" 2>/dev/null; then
          wait "$browser_pid" 2>/dev/null || true
          browser_pid=""
          runtime=$((now - browser_started))
          (( runtime >= 300 )) && backoff=5
          next_restart=$((now + backoff))
          logger --tag grafana-kiosk -- "browser exited; restart in ''${backoff}s"
          backoff=$((backoff * 2))
          (( backoff > 60 )) && backoff=60
        fi

        # Refresh only Chromium daily; restarting Cage would interrupt casting.
        if [[ -n "$browser_pid" ]] && (( now - browser_started >= 86400 )); then
          stop_browser
          next_restart=0
        fi

        if [[ -z "$browser_pid" ]] && (( now >= next_restart )); then
          launch_browser
        fi
        sleep 1
      done
    '';
  };
in
{
  options.services.grafanaKiosk = {
    enable = lib.mkEnableOption "resilient Grafana playlist kiosk";
    user = lib.mkOption {
      type = lib.types.str;
      default = "boobay";
    };
    origin = lib.mkOption {
      type = lib.types.str;
      default = "https://monitor.lalala.ing";
    };
    playlistUid = lib.mkOption {
      type = lib.types.str;
      default = "habibi-tv";
    };
    primaryUid = lib.mkOption {
      type = lib.types.str;
      default = "habibi-service-health";
      description = "Dashboard from the server playlist shown for 20 seconds; all remaining items share 10 seconds.";
    };
    probeIntervalSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 15;
    };
    probeTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5;
    };
    successThreshold = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
    };
    failureThreshold = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.match "https://[^/?#]+" cfg.origin != null;
        message = "services.grafanaKiosk.origin must be an HTTPS origin without path or query";
      }
    ];

    system.build.grafanaKioskExtension = extension;
    system.build.grafanaKioskCage = kioskCage;

    services.cage = {
      enable = true;
      user = cfg.user;
      package = kioskCage;
      program = lib.getExe supervisor;
    };

    systemd.user.targets.kiosk-cast = {
      description = "HDMI casting receivers for the active kiosk session";
      unitConfig.ConditionUser = cfg.user;
    };

    # Mask both tty1 getty names: activation can otherwise start its autovt alias.
    systemd.services."getty@tty1".enable = false;
    systemd.services."autovt@tty1".enable = false;

    environment.etc."chromium/policies/managed/grafana-kiosk.json".text = builtins.toJSON {
      BrowserSignin = 0;
      PasswordManagerEnabled = false;
      SyncDisabled = true;
    };

    systemd.services.cage-tty1 = {
      after = [
        "network-online.target"
        "tailscaled.service"
      ];
      wants = [
        "network-online.target"
        "tailscaled.service"
      ];
      serviceConfig = {
        Restart = "always";
        RestartSec = "5s";
      };
    };
  };
}
