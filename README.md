# rpi5-home

Sanitized NixOS configuration for the Raspberry Pi 5 living-room display. It keeps the existing Bluetooth, PipeWire, ROC receiver, USB audio routing, Tailscale, Avahi, SSH, and Wi-Fi power-management behavior while replacing the fixed Grafana dashboard with a resilient playlist kiosk.

## Canonical checkout

Use `~/sources/my/rpi5-home` on branch `main`. The flake loads
`hosts/rpi5-home/default.nix`; there is no second root `configuration.nix`.

The consolidation follows the GitLab `main` history through `d896634` (2026-10-19),
not the obsolete `feat/resilient-grafana-kiosk` checkout. It retains sops-nix,
the kiosk and observer fixes, and native ESPHome and Node-RED. Domoticz stays
removed, as explicitly requested on 2026-10-19. The standalone checkout's
`networking.wireless.userControlled = true` change is carried into the host module.
Dependency pins and `system.stateVersion = "26.05"` are not changed by this merge.

The old standalone history is retained locally on `archive/pre-consolidation-20261022`;
it contains legacy plaintext credentials. Never publish that branch, use
`git push --all`, or mirror this local object database. The working `main`
continues the sanitized upstream history without those legacy commits.
Imported GitOps branch tips are retained under `refs/archive/gitops/heads/`.
The retired checkout is kept intact at
`~/sources/archive/rpi5-home-gitops-20261023`; its existing linked worktrees
remain separate historical checkouts, not the canonical deployment source.

This consolidation does not update the kernel or activate anything on the Pi.

## Version contract

- Host output: `nixosConfigurations.rpi5-home` (`aarch64-linux`)
- nixpkgs: `e72e4f299401a3689d4b3d5fc6496b11db7064eb` (the imported lock is intentionally unchanged)
- sops-nix: `dcd241ba97088c22569d1573286e1b9daad340c0`; `system.stateVersion = "26.05"` is unchanged.
- Grafana inventory: `/apis/playlist.grafana.app/v0alpha1/namespaces/default/playlists/habibi-tv`, verified against Grafana `v12.2.0`; the device does not enter its uniform player.
- Browser access is anonymous Viewer access inside the tailnet. This repository contains no Grafana credential.

The kiosk starts a self-contained local outage page immediately. It probes only `https://monitor.lalala.ing/api/health` every 15 seconds with a five-second bound, switches online after two successes and offline after three failures, and supervises Chromium with exponential restart delay capped at 60 seconds. Cage itself is restarted by systemd and once daily at 04:15 plus up to 15 minutes of jitter.

The Wi-Fi power-management oneshot requires and starts after the native `sys-subsystem-net-devices-wlan0.device`, as well as after `wpa_supplicant.service`. This prevents an early-boot write before `/sys/class/net/wlan0/power/control` exists. It still writes `on` to that interface's power control and disables `iw` power saving; there is no sleep or ignored failure.

## Bluetooth audio recovery

On 2026-11-03, Pixel 8 playback failed with BlueZ `SEP in bad state for resume`,
`Too small packet for stream_rej`, and WirePlumber transport `NotAuthorized`.
The services remained running; these errors alone do not establish a pairing
permission problem. A Bluetooth daemon restart earlier in the journal had not
resolved the failure.

Recovery observed: reconnect the already-paired phone using
`bluetoothctl connect PHONE_MAC` on the Pi (replace `PHONE_MAC` with its address),
then start playback on the phone. No service restart or configuration change
was needed. `wpctl status -n` showed the Bluetooth stream linked to the Roland
UA-22 output, and the owner confirmed sound. Subsequent playback and pause/resume
checks produced no warnings during the observed intervals.

The recovered stream used LDAC at 48 kHz. A five-second packet observation
contained 1,870 LDAC frames of 330 encoded bytes each: 990 kbit/s of encoded
audio, excluding transport overhead. This is an observation, not a fixed bitrate
setting or a guarantee against recurrence; the underlying trigger remains unknown.

## Router outage watchdog

`modules/router-watchdog.nix` enables `router-watchdog.service` on the Pi.
It targets the LAN Technicolor CGA2121 at `http://192.168.0.1`, with both
login fields empty. No activation or real router restart was performed
during development.

- Every second, probe `1.1.1.1`, `8.8.8.8`, and `9.9.9.9` concurrently using
  ICMP and TCP/443. Any successful external probe prevents a restart.
- Resolve `example.com` independently for diagnostics. DNS failure alone
  does not trigger a restart, and a cached DNS result cannot mask an outage.
- Require five seconds of continuous total external failure. Observation gaps
  longer than five seconds restart the confirmation window.
- Log in, retain the session cookie, read the current CSRF token from
  `/ad_restart_gateway.html`, and POST only `csrftoken` and
  `tch_devicerestart=0x00` to `/goform/ad_restart_gateway`.
  No factory-reset control or endpoint is submitted. A missing/mismatched
  form prevents reboot; preflight can retry after 60 seconds.
  Recheck external connectivity after login; recovery cancels the reboot.
  Login and the final probe add time beyond the five-second confirmation.
- Before sending the restart request, fsync a latch in the systemd-managed
  `/var/lib/router-watchdog/reboot-pending`. An uncertain response does not
  permit a second request. The latch survives service and Pi restarts and
  clears only after 30 seconds of continuously successful external checks.
  A short-lived return of connectivity does not rearm the watchdog.

If the router's admin HTTP server is itself hung, this cannot power-cycle it.
The service logs the failed preflight without claiming a successful restart.
It also cannot distinguish a router failure from an upstream provider outage;
the persistent one-attempt latch limits disruption in that case.

Configuration is supplied through the service environment. Override
`services.routerWatchdog.routerUrl` for the LAN origin. If credentials change,
set `services.routerWatchdog.environmentFile` to a protected runtime file
outside the Nix store containing `ROUTER_USERNAME` and `ROUTER_PASSWORD`.
Do not commit credentials. Runtime environment overrides can set the numeric
`PROBE_ADDRESSES`, `DNS_NAME`, `FAILURE_SECONDS` (minimum 5) and
`RECOVERY_SECONDS` (minimum 30).

Validation: `make watchdog-test`, `make watchdog-build`, and `make eval`.
The packaged command supports `--probe` (one diagnostic round) and
`--check-router` (login/form validation); neither sends a reboot request.
Both use the same environment as the service. Logs after authorized activation:
`journalctl -u router-watchdog.service -f`.

Local verification passed: nine behavioral tests; x86_64 and aarch64 watchdog
package builds; full host derivation evaluation; fallback secret scan; real
CGA2121 login/form preflight without restarting it. A packaged worker with a
loopback router fixture sent exactly one reboot request after a confirmed
five-second outage, then remained inhibited through a process restart.

Release evidence for this worker (not a web server):

| Twelve-Factor gate | Status | Evidence / remaining gate |
| --- | --- | --- |
| I. Codebase | Pass, source | This repository owns the module, executable, and tests; live revision unverified. |
| II. Dependencies | Pass, local | Pinned Nix package builds; Python, iputils and getent declared; packaged probes exercised. |
| III. Config | Pass, source | Deploy configuration through environment; nonempty credentials use an external environment file. |
| IV. Backing services | Pass, local | Router origin supplied through environment; actual CGA2121 preflight and loopback protocol fixture exercised. |
| V. Build/release/run | Unknown, release | Immutable package built locally; ARM release identity and rollback closure must be captured before activation. |
| VI. Processes | Owner-approved deviation | On 2026-10-31 the owner explicitly approved the local safety latch; it is not an external backing service. Do not claim strict compliance. |
| VII. Port binding | Not applicable | Outbound-only worker, no server protocol or inbound port. |
| VIII. Concurrency | Pass, source | One foreground systemd worker per physical router; replicas for the same router are unsafe and unsupported. |
| IX. Disposability | Partial | Packaged foreground SIGTERM and process restart with an outstanding latch exercised; live systemd restart/power-loss behavior unverified. |
| X. Dev/prod parity | Unknown, release | Same pinned source/dependencies; live ARM closure and real reboot behavior not exercised. |
| XI. Logs | Partial | Foreground event stream observed; Pi journal collection unverified. |
| XII. Admin processes | Pass, local | Same executable/environment provides non-rebooting `--probe` and `--check-router`. |

Applicable unknown/failed gates prevent deployment and a compliance claim.
Remote transfer/inspection requires operation-specific consent. Activation and
any deliberate real reboot test require separate owner authorization.

## Secrets (sops-nix)

Secrets live **encrypted in this repository** (`secrets/rpi5-home.yaml`) and are installed into `/run/secrets` on every activation — including every boot — by [sops-nix](https://github.com/Mic92/sops-nix). Plaintext never enters the Nix store, the repository, or the SD image.

Recipients (defined in `.sops.yaml`; either key can decrypt the file):

- `pc` — the operator's age key, `~/.config/sops/age/keys.txt` on the workstation. Used for editing.
- `rpi5-home` — an age key derived from the device's SSH host key (`/etc/ssh/ssh_host_ed25519_key`); it never leaves the device.

Installed files:

| Path | Owner/mode | Content and consumer |
|---|---|---|
| `/run/secrets/wpa_supplicant.conf` | `root:wpa_supplicant`, `0640` | `psk_home=<passphrase>` line; read by `wpa_supplicant` via `networking.wireless.secretsFile` + `pskRaw = "ext:psk_home"` |
| `/run/secrets/boobay-authorized_keys` | `root:root`, `0644` | Public SSH key(s) for `boobay`; `sshd` reads them via `AuthorizedKeysFile ... /run/secrets/%u-authorized_keys` |

`/run` is volatile: sops-nix recreates the secrets (ramfs, symlinked generation directory) before `wpa_supplicant`/`sshd` need them.

Editing or rotating secrets:

```sh
make secrets-edit    # decrypts, opens $EDITOR, re-encrypts in place (uses the pc age key)
make check
make deploy          # activates; wpa_supplicant restarts when its secret changed
```

If the device's SSH host key is ever regenerated, update the `rpi5-home` recipient in `.sops.yaml` and run `sops updatekeys secrets/rpi5-home.yaml`. For emergency access, `~/.ssh/authorized_keys` on the device is also honored by sshd.

NetBird enrollment is runtime-only: `sudo netbird up --management-url https://netbird.lalala.ing --setup-key <one-off key>`. Never add an auth key to this flake. No Grafana token, cookie, password, or authenticated URL belongs on this host.

## Validate and build

```sh
make esphome-policy # relay schedule, indicator gradient and secret-scanner behavior
make kiosk-runtime # real pinned Cage output + Chromium extension navigation/timing
make observer-test # local TLS + Telegram-like fixture; no real notifications
make secret-scan
make check
make build       # builds the aarch64 system closure; can be expensive
```

The kiosk gate exercises the actual pinned extension and Cage rather than checking source-code strings. The URL-credential security guard remains in `make secret-scan`.

Required CI runs only `bash tests/http-smoke.sh` (locally `make smoke-http`)
on the existing `habibi-shell` runner, with a five-minute job timeout.
Its three TLS-verifying curl requests require
exact HTTP200, each with a three-second connect/eight-second total bound.
Grafana is pinned to its existing private ingress `100.80.108.131` (NetBird), including when the
runner is on that server. This checks the currently served homepage, Grafana
health and playlist object; it does not validate the candidate Nix closure or
prove the physical display. It has no deployment, provisioning or activation.
The manual build, secret scan and native kiosk/observer checks above remain
available for release-owner verification outside the mandatory pipeline.

`make check` does not update `flake.lock`. `make secret-scan` prefers TruffleHog and uses a conservative tracked-file fallback when it is unavailable.

The DNS-failure case uses the actual pinned curl binary with a temporary fixture-only launcher selecting the existing loopback TLS server as its DNS-over-HTTPS resolver. That server returns a DNS NXDOMAIN response for the synthetic test hostname; the fixture CA remains verified. It needs no root privileges, network namespace, public DNS response or production endpoint, and does not replace curl or alter the production checker's DNS-versus-timeout classification. The test requires real resolver queries, exact `dns` state, no target HTTP probe and one accepted fixture notification after the existing failure threshold.

CI failure and repair record: pipeline 912 / job 2055 on `c389860` had 20 passing tests and one DNS failure (`timeout` instead of `dns`); the earlier local pass did not establish CI success. After isolating the resolver, one parent-authorized local canonical `make check secret-scan` run passed all 21 tests in 10.779 seconds, both rebuilt Nix checks, toplevel evaluation and the secret scan. This local result does not replace the required pipeline result on the pushed repair revision; production observer code, classification, time bounds and pins are unchanged.

## Deploy

The device is a pure consumer: it receives a prebuilt closure over SSH. Build and activate from the workstation:

```sh
make deploy-dry   # previews activation; sops-nix DOES decrypt/materialize boot secrets
make deploy       # nixos-rebuild switch --flake .#rpi5-home --target-host boobay@rpi5-home.local --use-remote-sudo
```

Capture the previous `/run/current-system` closure before release, then roll back to that exact closure (see observer runbook below); do not assume the immediately previous generation belongs to this release.

This dedicated appliance masks both `getty@tty1.service` and its
`autovt@tty1.service` alias: Cage owns that terminal. Masking only the first name
does not prevent activation from starting the second and stopping Cage.
Other consoles and SSH remain available. After every activation, verify that
Cage is active and both tty1 getty names remain masked; dry activation is insufficient.

## ESPHome controller and Dashboard

Domoticz was deliberately removed by the owner. Its service and TCP 8080 opening are no longer declared; do not re-enable it when deploying the rest of this configuration.

`services.esphome` runs the pinned native ESPHome Device Builder 1.24.0 with ESPHome CLI 2026.9.1, not a container or separate Nix profile. ESPHome no longer includes the legacy Dashboard, so the service must not use the CLI as its server executable. The authenticated Dashboard binds only to the Pi's NetBird address at `http://100.80.29.52:6052/`; the Device Builder's build listener also binds only to `100.80.29.52` (port 6055), with no new firewall opening. Login is `admin`; recover its password from the encrypted `esphome_dashboard_env` value or the operator's ignored `.private/esphome-dashboard.env`. Never reuse the Wi-Fi password as the Dashboard password.

The service owns `/var/lib/esphome`. It seeds `supermini-relay.yaml` and `controller_policy.h` only when missing, preserving subsequent Dashboard edits. This writable directory, including `.esphome`, is application state and must be backed up for recovery. Export intentional Dashboard configuration changes back into this repository before replacing a device. `secrets.yaml` links to the read-only sops-nix runtime secret: change credentials through SOPS/Nix, not the Dashboard secrets editor. Credentials never enter the Nix store. The encrypted repository values target both the existing workstation and Pi age recipients.

Both the workstation CLI and the native service use `esphome/package.nix`. This wrapper exposes the pinned `platformio-core` Python module to SDK installer subprocesses: the upstream Nix interpreter includes its dependencies but omits the module itself, breaking a cold pioarduino tool installation. Do not repair this with an operator-only pip installation. SDK/tool caches remain private application build state under the service's `.platformio` directory.

The service wrapper supplies the existing encrypted `USERNAME` / `PASSWORD` credentials as `ESPHOME_USERNAME` / `ESPHOME_PASSWORD` (explicit new names take precedence), and refuses to start without both. `make esphome-runtime` launches the evaluated service command natively with disposable state and loopback ports, verifies that authentication is required, rejects a bad password, and accepts the existing credential format. This also runs in `nix flake check`; it does not deploy, contact devices, or compile firmware.

The ESP32-C6 Super Mini configuration is `esphome/supermini-relay.yaml`:

- GPIO3: the installed battery divider, 680 kohm / 680 kohm, using 12 dB attenuation, built-in calibration and a factor of two. GPIO0 is unused: the owner confirmed there is no VBUS divider, so this hardware cannot report USB power presence.
- GPIO8: onboard WS2812, GRB. A battery-color pulse lasts 50 ms every 3000 ms regardless of USB power. Red/yellow/green points are 3.30/3.75/4.20 V; invalid battery readings pulse magenta.
- GPIO5: active-high 2N3904 NPN / SSR control. GPIO5 → 1 kohm → B, 10 kohm B–E, E → GND, C → SSR input 4 (−). SSR input 3 (+) needs its rated supply; use 5 V only for the DC5 variant of the previously discussed G3MB. Keep a common ground.
- Relay output always initializes OFF. Only an actual SNTP event enables the 05:00-inclusive to 22:00-exclusive schedule in `Europe/Belgrade`, including DST. The schedule runs locally, not in Dashboard or Node-RED. After sync it survives network loss; after reboot without sync it stays OFF.
- The built-in device web UI is at `http://supermini-relay.local/` (last observed LAN address `192.168.0.16`). It serves the pinned release's default version-2 assets locally, requires its own `admin` password, hides internal entities, and disables web OTA and log streaming. This is LAN HTTP, not HTTPS; do not publish it to the Internet. Native password-authenticated ESPHome OTA remains available.
- The standard `Relay mode` selector provides `Auto`, `OFF`, and `ON`. Auto uses the existing schedule; OFF overrides it continuously; ON overrides the time window but still requires actual SNTP synchronization and valid local time. Overrides last until changed or rebooted; reboot returns to Auto, with the GPIO OFF until synchronization. `Relay commanded` is software state, not electrical feedback from the SSR.
- Password-store entries are `rpi5-home/esphome-dashboard`, `rpi5-home/node-red`, `rpi5-home/supermini-relay-ota`, and `rpi5-home/supermini-relay-web`. Each includes its connection metadata. Firmware and the Pi's read-only device secret use the same SOPS-protected credentials.
- API and Wi-Fi reboot timeouts are disabled, so loss of a server or network does not periodically reboot the controller. API transport is encrypted. The pinned release uses password-authenticated OTA, not encrypted OTA: update only on the trusted local network and protect firmware artifacts because they contain credentials.
- The 680 kohm battery divider is high impedance. A 100 nF capacitor to GND is recommended; averaging is not a substitute for a multimeter accuracy check. ADC readings are voltage, not battery percentage. A floating GPIO may look plausible.

Keep the AC load disconnected until transistor/SSR operation is measured. The G3MB is an AC SSR with OFF-state leakage, not a dry contact or safety disconnect. GPIO5's MTDI strap only affects unused SDIO edges here; GPIO8 is the existing onboard LED strap. ESPHome's strap warnings are retained, not suppressed.

Local build setup, with the operator age key already available:

```sh
umask 077
nix run .#sops -- --decrypt --extract '["esphome_device_secrets"]' \
  --output esphome/secrets.yaml secrets/rpi5-home.yaml
make esphome-policy
make esphome-validate
make esphome-build
make esphome-flash  # attached native USB; PORT may override the default
make esphome-ota    # subsequent update via supermini-relay.local
```

The first ESPHome image was USB-flashed on 2026-10-19: application, bootloader, partition table and initial OTA data all passed esptool verification without BOOT. The ESP-IDF 5.5.4 application is 932720 bytes. A real password-authenticated OTA of that image subsequently succeeded in 5.35 seconds; after its reboot, an encrypted API capture at 04:55 confirmed `synced=1 relay=0`. The real local-time transition was then observed at **05:00:00.826**, with `synced=1 relay=1`, without a GPIO override or further firmware update.

These are commanded states, not physical SSR/load verification. Earlier VBUS readings came from an unconnected GPIO0 and are invalid. The owner chose battery-only indication on 2026-10-19; the floating ADC input, false power-presence entity and corresponding LED override were removed rather than filtered or fabricated.

The full canonical NixOS configuration was activated on the Pi from `da770e8`, retaining the approved kiosk, monitoring, SSH and Wi-Fi services and leaving Domoticz absent. Actual browser acceptance confirmed authenticated ESPHome 2026.6.5 Dashboard access and the controller's ONLINE card. The Pi itself opened encrypted wireless device logs; at 05:29 they showed `synced=1 relay=1`, without another firmware upload or device reboot. State directories are mode 0750 and the device secret is mode 0400 owned by `esphome`.

The battery-only/web release from `d8389bf` was OTA-flashed on 2026-10-19: the 1016288-byte image uploaded in 7.43 seconds. Reboot returned the selector to Auto; encrypted device logs at 06:23 confirmed continuous `synced=1 relay=1` output with battery-only telemetry. The C++ policy check executes all schedule minutes, battery-gradient boundaries and exact 50 ms / 3000 ms pulse boundaries; no optical pulse-timing or physical SSR acceptance is claimed.

Actual default-v2 browser acceptance showed the four battery/time/relay entities and Auto/OFF/ON selector using only same-device resources. Anonymous root, event-stream and select-state requests returned HTTP 401. Both editable Pi source files were reconciled with Git after proving there were no owner edits, with the original files retained under `/var/backups/rpi5-home/supermini-web-20261019T061721`. Native ESPHome, Node-RED, kiosk, SSH and Wi-Fi services remained active; the SOPS runtime credentials matched the protected build inputs.

The pinned stock frontend still reports `invalid template strings array` despite rendering the live table; its exact impact is tracked separately in [issue #15](https://git.lalala.ing/habibi/rpi5-home/-/work_items/15). This is not a console-error-free GUI acceptance. Do not hide it by modifying vendor assets or claiming that the displayed relay command verifies the physical load.

## Independent Habibi observer (rpi5-home#3 / services#97)

The sole checker is `assets/habibi-observer/observer.py`; the relocated loopback fixture is `tests/habibi-observer/test_observer.py`. It replaces only the exposed legacy services scanner, not the independent mail monitor. Do not restore the retired scanner. This repository owns runtime code, declaration and protected provisioning; there is no private-services Git fetch or duplicated services runtime.

After the security warning, the owner explicitly chose to keep the current Telegram token unchanged and authorized the release owner to provision that existing credential for this direct observer through the host-encrypted file. Rotation or revocation is not a prerequisite for this release. The known exposure risk is accepted and tracked in [services#6](https://git.lalala.ing/habibi/services/-/issues/6): removing the scanner from Git neither revokes the token nor removes historical Git objects. Protected handling limits further disclosure; it does not undo the prior exposure. Feature workers never receive the credential bytes or probe credentials to discover authentication.

Stable CLI (equals or separate argument syntax both work):

```sh
python3 assets/habibi-observer/observer.py --target=https://lalala.ing/ \
  --state-dir=/var/lib/habibi-observer --timeout=5 --failures=3 --recoveries=2 \
  --api-base=https://api.telegram.org
```

`--ca-file=PATH` supplies an explicit trusted CA for local fixtures. HTTPS hostname/TLS verification, no redirects/proxy, bounded DNS/transport and **exact HTTP200** are required. Each request has five seconds plus a two-second outer subprocess bound. Three failures establish an incident; two fresh consecutive successes establish recovery. Atomic/fsynced mode0600 JSON persists failure/recovery streaks, incident/episode coalescing and pending delivery in `/var/lib/habibi-observer` (DynamicUser state directory mode0700). Nonblocking overlap locking, corrupt/schema/target-mismatched state fail closed without reset. Missing state starts fresh.

Persisted state is validated **before any probe, overwrite or send**: simultaneous nonzero failure/recovery streaks, counters beyond configured thresholds, inconsistent active/recovered flags, missing episode/observation metadata and invalid schema types fail closed with original state bytes preserved. Threshold changes incompatible with recorded streaks require operator state review/back-up, not an automatic reset.

At most one Telegram send is attempted per tick, directly to the Telegram chat configured by `services.habibiObserver.chatId` (default: the shared `monitoring` supergroup; the bot must be a member), with `--probe-name` identifying the probe host in each message. HTTP200 plus JSON `ok:true` and integer `result.message_id` establish acceptance, not owner readership. Failed transport/HTTP/API/malformed replies remain pending and retry. If recovery precedes accepted firing, outage is delivered first, then recovery; a new failure cancels the recovery streak. Bounded flaps coalesce into one incident/episode count. A crash after remote acceptance before durable acknowledgment can duplicate delivery: **at-least-once, not exactly-once**.

`modules/habibi-observer.nix` declares a hardened oneshot (`DynamicUser`, no capabilities, restricted address families, read-only system/home, private devices/tmp, UMask0077, 20-second bound) and timer (boot30s, every30s, accuracy1s). No inbound ports, Habibi SSH, Prometheus/Grafana, or notification-relay dependency is added. The unit loads only `$CREDENTIALS_DIRECTORY/telegram_bot_token`; the checker also accepts `TELEGRAM_BOT_TOKEN` from a protected environment for non-unit use, never a literal Nix/unit value. Credentials/credential URLs are absent from argv and logs.

### Protected provisioning and build versus activation

**Build-ready is not activation-ready.** Evaluation, local fixtures and building the system closure require no token. Switch/test/boot-selection **and dry-activation** require valid host-bound ciphertext at `/var/lib/habibi-observer-secrets/telegram_bot_token.cred`, root:root0600 in root:root0700 directory; the pinned `system.preSwitchChecks` gate checks metadata and decryptability before unit changes. Missing or wrong-host ciphertext rejects deployment, rather than silently enabling an uncredentialed checker. This is not a boot-activation abort: if credentials later disappear at reboot, observer loading fails while existing Wi-Fi/SSH boot secrets can still be installed. This feature does not invent an encrypted SOPS field or claim that a missing token is ready.

Wi-Fi/SSH continue through their unchanged sops-nix encrypted boot-secret lane. The observer credential is provisioned by the release owner through the built closure's packaged `habibi-observer-provision-credential` command. The release owner first creates timestamped backups of any prior ciphertext and state, then supplies the current existing token from its protected secret source under the owner's explicit decision above. Plaintext is streamed on stdin over the authorized SSH lane, never as an argument, Git file, log entry or unprotected environment variable.

```sh
make observer-copy # release owner only; Nix closure copy, no activation
TOPLEVEL=$(readlink -f result)
# Connect the parent's protected token source to this command's stdin.
ssh boobay@rpi5-home.local \
  "sudo '$TOPLEVEL/etc/habibi-observer/provision-credential'"
```

The reviewed locally built closure is unsigned. On this device Nix2.34.8 does
not trust ordinary `boobay` imports, so `observer-copy` uses the existing
passwordless-sudo SSH lane to run the remote daemon. Its per-copy
`--no-check-sigs` skips signatures for this single closure import; it does not change
`trusted-users`, trusted cache keys or global signature verification. Both
deployment targets depend on this copy before `nixos-rebuild` runs, avoiding
an unsigned import through its ordinary target-user connection.

The closure's `etc/habibi-observer/provision-credential` symlink retains the real
executable before activation. It does not add the helper to the global system
package profile: that otherwise changes unrelated D-Bus/polkit package restart
triggers even though no policy changed. Use this exact closure path, not an
obsolete `sw/bin` launcher.

`system.configurationRevision` stays at the deployed `7cb8f1da2fdd64d1d19186f55f2498bc2c21b6da`.
Pinned `services.dbus.packages` includes `system.path`, and `nixos-version` embeds
that string, so a moving revision restarts D-Bus and polkit with no policy change.
The real source revision is `/run/current-system/etc/habibi-observer/nixos-version`.
The global `nixos-version` command is the frozen package input, not activation proof.

The helper is root-only, rejects symlinked destinations, creates the protected directory, runs `systemd-creds encrypt --with-key=host --name=telegram_bot_token - ...`, validates local decryptability without output, and fsyncs/atomically replaces ciphertext. It **does not start units**. No plaintext file is created; no token enters the Nix store. `/var/lib/systemd/credential.secret` and ciphertext must survive reboot; reimaging/replacement requires fresh host-bound encryption, not blind ciphertext reuse. Parent alone runs this helper; feature workers receive neither token nor production credentials.

### Serialized release, recovery and rollback

Canonical base is fetched `origin/main` `7cb8f1da2fdd64d1d19186f55f2498bc2c21b6da`, including sops predecessor `ccbff05`; the unrelated primary kiosk branch `5469731` is stale and untouched. Parent-reported live Pi is **26.11.20260804.e72e4f2 / Nix2.34.8**, consistent with the retained nixpkgs pin; stateVersion26.05 is not a release downgrade. An absent live configuration-revision file is not evidence of a different source revision.

Release owner sequence:

1. Independent machine/source review, then stage all intended new files before the Git-backed Nix snapshot. Run `make observer-test`, `make check`, `make secret-scan`, `make build` in a serialized parent-granted slot; inspect the built closure for the exact observer unit, timer, checker and provisioner. CI runs the credential-free fixture and Nix checks only.
2. Record `/run/current-system`, current system-profile generation, Wi-Fi/SSH boot-secret presence (metadata only), and timestamped protected backups of observer state/ciphertext and host credential key. Preserve backups/data; no destruction or secret printing.
3. Copy the reviewed closure via the existing deployment lane, provision new encrypted ciphertext as above, then `make deploy-dry`. This previews unit changes **but sops-nix decrypts real boot secrets**; it is not a no-op. Approve real outage/recovery notifications explicitly before `make deploy`. Existing kiosk/audio/Wi-Fi services can restart during switch, so inspect the plan and maintain recovery access.
4. From the Pi, prove the representative route directly reaches Habibi (not a masking CDN/cache, VPN or proxy), trusted TLS/exact200, unit/timer/credential metadata and state durability. Reboot only under the separate owner-authorized release lane and verify Wi-Fi/SSH boot secrets, credential loading, timer and incident history persist. No synthetic production notifications/calls are a feature test. Retire only the established exact old-scanner scheduler; preserve the current independent mail monitor. Keep both issues open through live acceptance.

Recover the timer without clearing incident history:

```sh
ssh boobay@rpi5-home.local \
  'sudo systemctl restart habibi-observer.timer; sudo systemctl start habibi-observer.service'
```

For corrupt/schema/target changes, stop the timer, back up state, and review a compatible state or an explicitly chosen fresh history; never silently delete/reset it. If deployment fails after activation started, establish the running closure/unit state before retrying. On the Pi, restore the **captured exact prior closure**:

```sh
sudo nix-env -p /nix/var/nix/profiles/system --set "$PREVIOUS_SYSTEM"
sudo "$PREVIOUS_SYSTEM/bin/switch-to-configuration" switch
```

Preserve observer state/ciphertext/backups and the owner's unchanged-token decision. System rollback does not change credential authorization or permit the retired scanner; it must not be represented as rotation or revocation. Test the rollback path in the parent's serialized release lane before declaring live acceptance.

Scope is **representative external HTTP/TLS reachability**, not every service/backup/evaluator or whole-estate health. Separate Pi compute/storage still shares home power/router/ISP/DNS and depends on clock/storage, public DNS/certificates/edge and Telegram. Pi death or those dependencies can prevent reporting; an unavailable target does not establish a root cause.

Historical source evidence: original15-case services fixture recorded8passed/7failed (fixture `TestCase.fail` shadow and TLS Content-Length framing); corrected7affected cases plus one new fresh-recovery-streak case recorded8passed in3.906s. That is **not** an aggregate16-case pass. The relocated full fixture has its own final parent-slot evidence, distinct from source history and from live acceptance.

Change record: paired [rpi5-home#3](https://git.lalala.ing/habibi/rpi5-home/-/work_items/3) / [services#97](https://git.lalala.ing/habibi/services/-/issues/97): sole canonical checker, fixture, hardened declaration, protected host-bound provisioning, build/activation gate and reviewed recovery path; unchanged pins/stateVersion/kiosk/Wi-Fi/SSH secrets.

## Display/burn-in operations

The television is physically turned **clockwise 90 degrees onto its right side**.
The appliance-specific Cage package keeps the existing cursor patch and sets
`WL_OUTPUT_TRANSFORM_90` when each output is created, before mode testing/layout.
This also covers HDMI reconnect, rather than relying on a one-time startup
`wlr-randr` command. Cage 0.3.1 has no transform command-line option.

Do not substitute `270` based on the enum's name: wlroots 0.20.2's scene renderer
maps logical coordinates through the **inverse** output transform. Its actual box
mapping for transform90 renders the portrait image counter-clockwise90 in the
native framebuffer; the television's physical clockwise90 turn cancels it.
At the current HDMI-A-1 mode1360×768, scale1, the expected logical output/browser
viewport is **768×1360**, not a rotated CSS rectangle or a zoomed landscape page.
The patch is local to this single-TV appliance's Cage package; no desktop
compositor or other host is changed.

The launcher enters the ordinary primary dashboard with the explicit
`?kiosk&habibi-playlist=habibi-tv` bootstrap marker. Its packaged extension reads
the existing anonymous, same-origin
`/apis/playlist.grafana.app/v0alpha1/namespaces/default/playlists/habibi-tv`.
The server remains the sole inventory; this repository does not copy or rewrite
the services playlist. Never load Grafana's independently timed native player:
[`window.stop()` cannot interrupt its parent document loading](https://developer.mozilla.org/en-US/docs/Web/API/Window/stop)
and therefore cannot establish exclusive ownership. This kiosk uses an absolute
**30-second** repeating timeline:

| Slot | Dashboard | Duration |
|---|---|---|
| 0–20s | Habibi monitoring (`habibi-service-health`) | 20s |
| 20–22.5s | `habibi-containers` | 2.5s |
| 22.5–25s | `traefik-traffic-domains` | 2.5s |
| 25–27.5s | `habibi-errors-logs` | 2.5s |
| 27.5–30s | `habibi-backup-capacity` | 2.5s |

All non-primary items retain server order and share **10s total**, not10s each.
The consumer derives each absolute deadline from `10000 / otherCount`, rounding
only the absolute boundary up; three, seven, etc. items cannot accumulate
per-item rounding drift. Each dashboard has its own cached native tab. Startup
activates each owned tab once, waits for document completion and same-origin
network quiescence, and confirms two animation frames before starting the first
full Habibi slot. Subsequent switches activate the already-painted document;
they do not reload Grafana or depend on its private router/DOM.

The bootstrap document remains alive while all fresh owned dashboard tabs warm,
then closes. It is not reused as a partially tracked dashboard or navigated away
while its startup request is still pending.

Readiness identifies the configured origin, exact dashboard UID and kiosk query,
not a literal URL: Grafana adds a dashboard slug, orgId and time-range parameters
with same-document navigation. Canonicalization must not leave warming stuck on
the primary dashboard.

The visible document owns the deadline. Extension session storage retains the
inventory and start epoch across Manifest V3 worker suspension. Hidden tabs
cancel their timers; an unrelated active tab is never selected away by the
kiosk. A new browser/online recovery reloads the inventory and warms a fresh
cache. Metadata or warm-up failure retries after the existing15s probe interval.
Permissions are limited to tabs, extension session storage, and read-only request
observation on the configured Grafana origin. No credential, CSS rotation,
scaling or new browser-debugging listener is introduced.

The server playlist's native60s interval remains unchanged for other clients.
The inventory is fetched on playlist bootstrap, not on every data refresh.
No nonexistent rest dashboard is added. Actual on-TV rendering and timing still
require device acceptance; a local fixture is not that proof.

`make kiosk-runtime` runs the actual patched Cage on an isolated headless
wlroots/pixman output, reads its Wayland transform/logical geometry, and checks
all portrait corners with the actual pinned wlroots transform functions.
It then launches real Chromium directly into the marked primary URL with the
packaged extension and an isolated profile, not `about:blank` followed by CDP
navigation. Loopback dashboards canonicalize their slug/query with same-document
navigation and make real three-second data requests, longer than a
secondary slot. Browser visibility-event timestamps require two30s
cycles of already-rendered documents, unchanged document identities and kiosk URLs,
survival of actual worker suspension, and an unaffected ordinary active tab.
Sequential CDP polling only observes state; its response latency does not measure dwell.
Both four and three secondary dashboards are exercised. Fixture-only origin
configuration and host permissions point to loopback; no production profile or
output is touched. This is not an on-TV screenshot.
The browser fixture owns an isolated process group and waits for its writers to
exit before deleting its profile; waiting only for Chromium's parent can race
remaining child writes and make an otherwise passing check fail during cleanup.

### Graceful compositor shutdown (issue #2)

On the Pi, PAM moves Cage and its primary supervisor into a login-session scope
outside `cage-tty1.service`'s cgroup. `KillMode=control-group` therefore does not
deliver TERM to that supervisor. Pinned Cage0.3.1 exits its event loop on TERM
but then waits for its primary child without stopping it, causing the90s timeout.
The appliance's local Cage patch now first checks/reaps the primary with
`waitpid(..., WNOHANG)`. Only a still-owned, unreaped child receives SIGTERM
before the blocking reap. An exited child retains its status; `ECHILD` never
causes a signal to a potentially reused PID, and interrupted waits retry.
The existing supervisor TERM handler stops Chromium and exits0. No systemd
timeout, kill mode or forced-kill policy is changed.

`make kiosk-runtime` signals **only actual packaged Cage**, then requires the
owned primary's TERM receipt/exit0, Cage exit0 in under20s, and no remaining
child/process group. A second real lifecycle preserves natural client exit17
without TERM. The old immutable portrait package fails the Cage-only regression:
its primary receives no TERM and Cage remains blocked after19s.
The isolated compositor and synthetic client retain their dedicated process
group; group TERM/KILL teardown is failure containment only, never the passing
shutdown mechanism. This fixture is not actual Pi restart timing.

### Portrait release and actual-device acceptance

This change is stacked on observer !2 (`6442acb`), after !1. Preserve their
credential gate, frozen configurationRevision, Wi-Fi/SSH secrets and observer
state. Merge/retarget in that order before deployment; do not deploy stale
main7cb8f1d or the primary feature checkout5469731.

Read-only baseline on2026-10-15: Pi26.11.20260804.e72e4f2, Nix2.34.8, running
`/nix/store/6ich6wgfjdsqzylnjmphln2i3ig02cfb-nixos-system-rpi5-home-sd-card-26.11.20260804.e72e4f2`.
Its existing Cage Wayland output reports HDMI-A-1, mode1360×768@60.366Hz,
transform0, scale1, logical1360×768. Kernel DRM independently reports that active
mode. The browser is Chromium151.0.7922.71 under Cage0.3.1; its existing process
has no CDP listener, so its DOM viewport/current URL/frame was not inspected.

The parent alone captures rollback closure/state, satisfies the unchanged
observer provisioning gate, then runs `make deploy-dry` and `make deploy` from
the reviewed integrated source. **Dry-activation materializes real secrets**;
workers do not run it. The pinned Cage unit has `restartIfChanged=false`, so
activation alone does not replace the running compositor. A separately
authorized `ssh boobay@rpi5-home.local 'sudo systemctl restart cage-tty1.service'`
is required to load the new Cage/extension. The first restart still stops the
**old running Cage**, so its existing90s timeout can occur once. After loading
the patched package, the parent must time a second real restart and require
successful graceful stop under20s, no timeout/SIGKILL, and no orphaned old
supervisor/Chromium. Do not claim issue#2's device acceptance from local fixtures
or activation alone.

After restart, require active Cage/supervisor, the actual new package/unit
paths, Wayland transform1 and logical768×1360 at the retained native1360×768
mode. `tests/kiosk-output.py` can be streamed to an existing Pi Python interpreter
under its existing `XDG_RUNTIME_DIR=/run/user/1000`, `WAYLAND_DISPLAY=wayland-0`
to read these fields without mutation. Discover the interpreter rather than
hard-coding a store path. Capture the existing compositor's actual display
frame; check upright text and legibility/no clipping at the last panel. Observe
the actual on-TV order and20s/2.5s/2.5s/2.5s/2.5s timing over multiple cycles.
Finally verify the observer, Wi-Fi/SSH, ESPHome, Node-RED and outage recovery remain
healthy, and Domoticz stays absent. Keep issue#5 open until this live acceptance; source build/fixtures
alone do not claim it.

During commissioning, enable the television's pixel-shift/logo-dimming and use
conservative brightness. No display power schedule is configured because a
verified CEC/hardware control path is not yet known.

The dedicated Chromium profile persists caches across outages, but it stores no password or sync data by policy and cached pages are never presented as live monitoring. The local outage page makes no network requests and moves its dim status block once per minute.

## Native Node-RED

`services.node-red` uses the pinned native Nix package and a system service, without containers, separate Nix profiles or runtime npm installation. The authenticated editor listens only at `http://100.80.29.52:1880/` on the Pi's NetBird address; no public/LAN firewall port is added.

The login is `admin`. The operator's ignored `.private/node-red-login.json` contains its generated password; it can also be recovered by decrypting the `node_red_login` value in `secrets/node-red.yaml` with the existing operator age key. The service receives only the bcrypt user configuration and stable flow-credential encryption key through a systemd credential sourced from sops-nix. Never place either password or credential key in `settings.js` or the Nix store.

Flows, encrypted flow credentials and filesystem-backed context persist under `/var/lib/node-red`. Back up this directory together with the encrypted `secrets/node-red.yaml`; losing its stable credential key prevents decryption of saved flow credentials. Changes to the server or additional node packages go through this repository. Palette/module downloads are disabled; stock nodes remain available.

Build and activate with the existing `make build`, `make deploy-dry` and `make deploy` workflow after integrating the ESPHome change. Verify `systemctl is-active node-red`, authenticated editor access and a real flow after deployment. A server installation does not itself create an ESPHome-to-Node-RED integration or move the ESP's local relay schedule onto the Pi.

Actual acceptance on 2026-10-19 used the native Node-RED 5.0.4 / Node.js 24.18.1 service: browser login and editor rendering succeeded, anonymous `GET /flows` returned 401, and an authenticated HTTP → Function → HTTP response flow executed. Its filesystem-backed request counter survived a native systemd restart, advancing from 1 to 2. Only the temporary check's nodes were then removed, its route returned 404, and its API token was revoked. Optional update-notification telemetry was declined.

## Private web UI access

The admin interfaces deliberately do not bind to the shared apartment LAN. A workstation with a tailnet route can use the addresses above. Otherwise run the authenticated SSH forward in a terminal:

```sh
make ui-tunnel
```

Keep it running while browsing `http://127.0.0.1:16052/` for ESPHome or `http://127.0.0.1:11880/` for Node-RED. Both still require their separate admin logins; protected operator copies are `.private/esphome-dashboard.env` and `.private/node-red-login.json`. Stop the forward with Ctrl-C. This does not install a local profile or expose an admin port to the LAN.

Deployment copies permit substitution directly on the Pi and compress SSH transfer, avoiding a slow workstation relay of public cache dependencies. This copy mode and the loopback web access were both exercised against the actual Pi.

## Evidence sources

- Grafana playlist docs: <https://grafana.com/docs/grafana/latest/visualizations/dashboards/create-manage-playlists/>
- Grafana 12.2.0 route source: <https://github.com/grafana/grafana/blob/v12.2.0/public/app/routes/routes.tsx>
- Grafana12.2 native playlist timing: <https://github.com/grafana/grafana/blob/v12.2.0/public/app/features/playlist/PlaylistSrv.ts>
- Cage0.3.1 output initialization and output management: <https://github.com/cage-kiosk/cage/blob/v0.3.1/output.c>
- Current Cage manual (no transform flag): <https://github.com/cage-kiosk/cage/blob/master/cage.1.scd>
- Wayland output transform and presentation semantics: <https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_output-enum-transform>
- Pinned wlroots0.20.2 executable truth: `types/scene/wlr_scene.c` (`transform_output_box`) and `util/box.c` (`wlr_box_transform`) in the retained nixpkgs input's `wlroots_0_20.src`.
- Current Nix build manual: <https://nix.dev/manual/nix/latest/command-ref/new-cli/nix3-build> (current2.35 docs, local2.34.7; existing build flags retained).
- NixOS manual/options: <https://nixos.org/manual/nixos/stable/options>
- sops-nix: <https://github.com/Mic92/sops-nix>
- systemd credential/state semantics: <https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html>
- Host-bound stdin encryption: <https://www.freedesktop.org/software/systemd/man/latest/systemd-creds.html>
- curl exact status/TLS/timeouts: <https://curl.se/docs/manpage.html>
- Telegram acknowledgment: <https://core.telegram.org/bots/api#making-requests>

All Nix options are additionally evaluated against the pinned nixpkgs source by `make check`.
