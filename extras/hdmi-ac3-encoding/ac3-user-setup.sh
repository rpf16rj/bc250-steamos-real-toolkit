#!/bin/bash
# AC-3 Surround Encoding — user-session setup script
# Runs as the real user (not root) to interact with PipeWire/WirePlumber.
# Called by start.sh install_ac3_surround and run_revert_ac3_surround.

ACTION="${1:-install}"
WP_CONF_DIR="${HOME}/.config/wireplumber/wireplumber.conf.d"
WP_CONF="${WP_CONF_DIR}/ac3-profile.conf"
PW_CONF_DIR="${HOME}/.config/pipewire/pipewire.conf.d"
PW_DOWNMIX_CONF="${PW_CONF_DIR}/bc250-ac3-downmix.conf"

# Three sinks listed like devices, all feeding the AC-3 5.1 sink (same Dolby Digital
# stream, no card profile switch; they show up in Steam's and Plasma's output lists):
#   "AC-3 5.1": the full 5.1 (the games' side channels SL/SR land on the stream's RL/RR).
#   "AC-3 3.1": front L/R + center + sub. PipeWire's channel mixer folds the games'
#               surround channels into the front pair; the stream's surrounds stay silent.
#   "AC-3 2.0": everything in front L/R (center at -3 dB, LFE mixed in).
# Each is a loopback whose playback side links port by port (stream.dont-remix) to the
# AC-3 sink and never falls back to another sink (no loop through the default sink).
write_downmix_conf() {
    local target="$1" out="${2:-$PW_DOWNMIX_CONF}"
    mkdir -p "$PW_CONF_DIR"
    cat > "$out" << PWEOF
# BC-250 toolkit: AC-3 downmix sinks for 3.1 and 2.0 speaker setups -> ${target}
context.modules = [
  { name = libpipewire-module-loopback
    args = {
      node.description = "AC-3 5.1 (surround)"
      capture.props = {
        node.name = "bc250-ac3-5.1"
        media.class = "Audio/Sink"
        # Listed like a device: Plasma's volume applet and Steam hide virtual sinks.
        node.virtual = false
        audio.position = [ FL FR FC LFE RL RR ]
      }
      playback.props = {
        node.name = "bc250-ac3-5.1.out"
        node.passive = true
        target.object = "${target}"
        node.dont-fallback = true
        node.dont-reconnect = true
        node.dont-move = true
        stream.dont-remix = true
        audio.position = [ FL FR FC LFE RL RR ]
      }
    }
  }
  { name = libpipewire-module-loopback
    args = {
      node.description = "AC-3 3.1 (front + center + sub)"
      capture.props = {
        node.name = "bc250-ac3-3.1"
        media.class = "Audio/Sink"
        # Listed like a device: Plasma's volume applet and Steam hide virtual sinks.
        node.virtual = false
        audio.position = [ FL FR FC LFE ]
      }
      playback.props = {
        node.name = "bc250-ac3-3.1.out"
        node.passive = true
        target.object = "${target}"
        node.dont-fallback = true
        node.dont-reconnect = true
        node.dont-move = true
        stream.dont-remix = true
        audio.position = [ FL FR FC LFE ]
      }
    }
  }
  { name = libpipewire-module-loopback
    args = {
      node.description = "AC-3 2.0 (stereo)"
      capture.props = {
        node.name = "bc250-ac3-2.0"
        media.class = "Audio/Sink"
        # Listed like a device: Plasma's volume applet and Steam hide virtual sinks.
        node.virtual = false
        audio.position = [ FL FR ]
      }
      playback.props = {
        node.name = "bc250-ac3-2.0.out"
        node.passive = true
        target.object = "${target}"
        node.dont-fallback = true
        node.dont-reconnect = true
        node.dont-move = true
        stream.dont-remix = true
        audio.position = [ FL FR ]
      }
    }
  }
]
PWEOF
}

case "$ACTION" in
    install)
        # Write WirePlumber config
        mkdir -p "$WP_CONF_DIR"
        cat > "$WP_CONF" << 'WPEOF'
# Enable AC-3 (Dolby Digital) encoding profiles for HDMI/DP audio.
# The BC-250 DMI identifies as "AMD BC-250" instead of "OEM F7F", so
# SteamOS's valve-fremont hardware profile (which sets device.profile-set)
# is never loaded. This config points the card at our tuned profile set
# (bc250-hdmi-ac3.conf — 640 kbps + IEC61937 AES, vs stock 448 kbps/no AES).
monitor.alsa.rules = [
  {
    matches = [
      {
        device.name = "~alsa_card.pci-.*"
        device.nick = "~HD-Audio Generic"
      }
    ]
    actions = {
      update-props = {
        device.description = "HDMI / DisplayPort"
        api.acp.disable-pro-audio = true
        device.profile-set = "bc250-hdmi-ac3.conf"
        device.routes.default-sink-volume = 1.0
      }
    }
  }
  {
    matches = [
      {
        node.name = "~alsa_output.pci-.*hdmi.*"
      }
    ]
    actions = {
      update-props = {
        # Keep sink alive for 1 hour after last sound to prevent receiver
        # from falling back to PCM between tracks/dialogue pauses.
        session.suspend-timeout-seconds = 3600
      }
    }
  }
  {
    matches = [
      {
        # Match the AC-3 sinks by node name — backend-agnostic (the a52
        # plugin reports an empty alsa.name when reached via a named PCM)
        node.name = "~alsa_output.*ac3.*"
      }
    ]
    actions = {
      update-props = {
        # Collect one AC3 frame (1536 samples) before starting playback,
        # else the a52 plugin EPIPEs on startup.
        api.alsa.start-delay = 1536
        # The default output when nothing was chosen: above any USB device. A DS5
        # Bridge (or a DualSense on USB) brings a USB sound card that otherwise wins
        # in Game Mode, and Steam's UI sounds go to the controller instead of HDMI.
        priority.session = 3000
        priority.driver = 3000
      }
    }
  }
  {
    matches = [
      {
        node.name = "~alsa_output.usb-Sony_Interactive_Entertainment_DualSense.*"
      }
    ]
    actions = {
      update-props = {
        # Still selectable by hand (headphones on the controller), never the automatic default.
        priority.session = 100
        priority.driver = 100
      }
    }
  }
]
WPEOF

        # Restart WirePlumber
        systemctl --user restart wireplumber 2>/dev/null || true

        # Wait for WirePlumber to become active
        wp_ready=0
        for ((i=0; i<15; i++)); do
            sleep 1
            if systemctl --user is-active wireplumber 2>/dev/null | grep -q "active"; then
                wp_ready=1
                break
            fi
        done
        # Give WP extra time to probe the card with the new profile set
        sleep 3

        # Detect card name — get the first card with HDMI audio
        card_name=$(pactl list cards 2>/dev/null | grep "Name:" | awk '{print $2}' | head -1)
        if [[ -z "$card_name" ]]; then
            echo "ERROR: No HDMI/DP audio card found"
            exit 1
        fi
        echo "CARD=$card_name"

        # Select AC-3 profile
        if ! pactl set-card-profile "$card_name" output:hdmi-ac3-surround 2>/dev/null; then
            echo "WARN: Could not set output:hdmi-ac3-surround on $card_name, trying fallback..."
            pactl set-card-profile "$card_name" output:hdmi-ac3-surround 2>/dev/null || true
        fi
        sleep 1

        # Find and set AC-3 sink as default
        ac3_sink=$(pactl list sinks short 2>/dev/null | grep "hdmi-ac3-surround" | awk '{print $2}' | head -1)
        if [[ -n "$ac3_sink" ]]; then
            pactl set-default-sink "$ac3_sink" 2>/dev/null
            echo "SINK=$ac3_sink"
            # The downmix sinks load with PipeWire: restart it (and the session) once.
            # Rewritten when it differs (new sink name or a newer toolkit's set of sinks).
            write_downmix_conf "$ac3_sink" "$PW_DOWNMIX_CONF.new"
            if cmp -s "$PW_DOWNMIX_CONF.new" "$PW_DOWNMIX_CONF"; then
                rm -f "$PW_DOWNMIX_CONF.new"
            else
                mv -f "$PW_DOWNMIX_CONF.new" "$PW_DOWNMIX_CONF"
                systemctl --user restart pipewire pipewire-pulse wireplumber 2>/dev/null || true
                sleep 4
                pactl set-default-sink "$ac3_sink" 2>/dev/null || true
            fi
            pactl list sinks short 2>/dev/null | grep -q "bc250-ac3-3.1" && echo "DOWNMIX=5.1,3.1,2.0" || echo "DOWNMIX="
            echo "SUCCESS"
        else
            echo "ERROR: AC-3 profile selected but no sink created"
            exit 1
        fi
        ;;

    revert)
        # Remove WirePlumber config and the downmix sinks
        rm -f "$WP_CONF"
        if [[ -f "$PW_DOWNMIX_CONF" ]]; then
            rm -f "$PW_DOWNMIX_CONF"
            systemctl --user restart pipewire pipewire-pulse 2>/dev/null || true
        fi

        # Restart WirePlumber
        systemctl --user restart wireplumber 2>/dev/null || true

        # Wait for WirePlumber
        for ((i=0; i<10; i++)); do
            sleep 1
            if systemctl --user is-active wireplumber 2>/dev/null | grep -q "active"; then
                break
            fi
        done

        # Restore stereo profile
        card_name=$(pactl list cards 2>/dev/null | grep "Name:" | awk '{print $2}' | head -1)
        if [[ -n "$card_name" ]]; then
            pactl set-card-profile "$card_name" output:hdmi-stereo 2>/dev/null || true
        fi
        sleep 1

        stereo_sink=$(pactl list sinks short 2>/dev/null | grep "hdmi-stereo" | awk '{print $2}' | head -1)
        if [[ -n "$stereo_sink" ]]; then
            pactl set-default-sink "$stereo_sink" 2>/dev/null
        fi
        echo "REVERTED"
        ;;

    detect)
        # Just detect the card
        card_name=$(pactl list cards 2>/dev/null | grep "Name:" | awk '{print $2}' | head -1)
        if [[ -n "$card_name" ]]; then
            echo "CARD=$card_name"
        else
            echo "CARD="
        fi

        # Check if AC-3 profile is active
        active=$(pactl list cards 2>/dev/null | grep "Active Profile" | grep -q "ac3" && echo "yes" || echo "no")
        echo "AC3_ACTIVE=$active"
        ;;

    diag)
        # Run diagnostic pactl commands for the diagnostic log
        echo "== Audio Card =="
        pactl list cards 2>/dev/null | grep -A30 "HD-Audio Generic" || echo "No HD-Audio Generic card found"
        echo ""
        echo "== PipeWire Sinks =="
        pactl list sinks short 2>/dev/null || echo "N/A"
        echo ""
        echo "== Default Sink =="
        pactl get-default-sink 2>/dev/null || echo "N/A"
        echo ""
        echo "== WirePlumber Status =="
        systemctl --user status wireplumber --no-pager 2>&1 | head -15 || true
        ;;

    test)
        # Run speaker-test
        ac3_sink="$2"
        timeout 15 speaker-test -D "$ac3_sink" -c 6 -t sine -l 1 -p 1 2>&1 || true
        ;;

    *)
        echo "Usage: $0 {install|revert|detect|diag|test [sink]}"
        exit 1
        ;;
esac
