#!/bin/bash
# BC-250 Dolby Digital outputs: four sinks that always stay listed (Steam, KDE),
# all feeding the HDMI card's AC-3 5.1 sink.
#   bc250-ac3-5.1  "Dolby Digital 5.1"                         FL FR FC LFE RL RR
#   bc250-ac3-3.1  "Dolby Digital 3.1 (Front + Center + Sub)"  FL FR FC LFE
#   bc250-ac3-2.0  "Dolby Digital Stereo"                      FL FR
#   bc250-ac3-3.1v "Dolby Digital 3.1 (Virtual Surround)"      FL FR FC LFE RL RR in, FL FR FC LFE out
# 3.1 and 2.0: PipeWire's channel mixer folds the games' surround into the front pair.
# 3.1 Virtual Surround (a filter-chain, its own pipewire process): each surround channel,
# its highs shelved down 4 dB (sounds from behind are duller), goes to its own front
# speaker at -3 dB and, low-passed at 2.5 kHz, delayed 0.27 ms and inverted at -6 dB, to
# the other one (crosstalk cancellation, as in a soundbar's virtual surround), so it
# sounds wider than the speakers instead of only in front. Front, center and LFE pass
# unchanged.
#
# The loopbacks' playback side is never linked by WirePlumber (node.autoconnect=false):
# a loopback whose target goes away unloads itself, and the outputs would vanish
# whenever the card leaves the AC-3 profile. This script links them port by port to
# the AC-3 sink whenever it exists, and when one of them is picked as the output while
# the card is on another profile (e.g. stereo PCM) it switches the card back to AC-3.
# Run by ~/.config/systemd/user/bc250-ac3-outputs.service (ac3-user-setup.sh install).
#
# Usage: ac3-outputs.sh <AC-3 sink, e.g. alsa_output.pci-0000_01_00.1.hdmi-ac3-surround>

AC3="${1:?AC-3 sink name}"
CARD="alsa_card.${AC3#alsa_output.}"; CARD="${CARD%.*}"   # alsa_card.pci-0000_01_00.1
PROFILE="output:${AC3##*.}"                                 # output:hdmi-ac3-surround

declare -A DESC=( [5.1]="Dolby Digital 5.1" [3.1]="Dolby Digital 3.1 (Front + Center + Sub)" [2.0]="Dolby Digital Stereo"
                  [3.1v]="Dolby Digital 3.1 (Virtual Surround)" )
# The playback side's channels (what gets linked to the AC-3 sink).
declare -A POS=( [5.1]="FL FR FC LFE RL RR" [3.1]="FL FR FC LFE" [2.0]="FL FR" [3.1v]="FL FR FC LFE" )
OUTS="5.1 3.1 2.0 3.1v"

virtual_surround_conf() {
    cat << EOF
context.properties = { log.level = 0 }
context.spa-libs = {
    audio.convert.* = audioconvert/libspa-audioconvert
    support.*       = support/libspa-support
}
context.modules = [
    { name = libpipewire-module-rt args = { } flags = [ ifexists nofail ] }
    { name = libpipewire-module-protocol-native }
    { name = libpipewire-module-client-node }
    { name = libpipewire-module-adapter }
    { name = libpipewire-module-filter-chain
        args = {
            node.description = "${DESC[3.1v]}"
            filter.graph = {
                nodes = [
                    { type = builtin label = copy name = cFL }
                    { type = builtin label = copy name = cFR }
                    { type = builtin label = copy name = cFC }
                    { type = builtin label = copy name = cLFE }
                    { type = builtin label = bq_highshelf name = shL control = { "Freq" = 4000.0 "Q" = 0.7 "Gain" = -4.0 } }
                    { type = builtin label = bq_highshelf name = shR control = { "Freq" = 4000.0 "Q" = 0.7 "Gain" = -4.0 } }
                    { type = builtin label = bq_lowpass name = lpL control = { "Freq" = 2500.0 "Q" = 0.7 } }
                    { type = builtin label = bq_lowpass name = lpR control = { "Freq" = 2500.0 "Q" = 0.7 } }
                    { type = builtin label = delay name = dL config = { "max-delay" = 0.01 } control = { "Delay (s)" = 0.00027 } }
                    { type = builtin label = delay name = dR config = { "max-delay" = 0.01 } control = { "Delay (s)" = 0.00027 } }
                    { type = builtin label = mixer name = mixL control = { "Gain 1" = 1.0 "Gain 2" = 0.71 "Gain 3" = -0.5 } }
                    { type = builtin label = mixer name = mixR control = { "Gain 1" = 1.0 "Gain 2" = 0.71 "Gain 3" = -0.5 } }
                ]
                links = [
                    { output = "cFL:Out" input = "mixL:In 1" }
                    { output = "shL:Out" input = "mixL:In 2" }
                    { output = "dR:Out"  input = "mixL:In 3" }
                    { output = "cFR:Out" input = "mixR:In 1" }
                    { output = "shR:Out" input = "mixR:In 2" }
                    { output = "dL:Out"  input = "mixR:In 3" }
                    { output = "shL:Out" input = "lpL:In" }
                    { output = "shR:Out" input = "lpR:In" }
                    { output = "lpL:Out" input = "dL:In" }
                    { output = "lpR:Out" input = "dR:In" }
                ]
                inputs  = [ "cFL:In" "cFR:In" "cFC:In" "cLFE:In" "shL:In" "shR:In" ]
                outputs = [ "mixL:Out" "mixR:Out" "cFC:Out" "cLFE:Out" ]
            }
            capture.props = {
                node.name = "bc250-ac3-3.1v"
                node.nick = "${DESC[3.1v]}"
                media.class = Audio/Sink
                node.virtual = false
                audio.position = [ FL FR FC LFE RL RR ]
            }
            playback.props = {
                node.name = "bc250-ac3-3.1v.out"
                node.description = "${DESC[3.1v]} (to AC-3)"
                node.autoconnect = false
                node.passive = true
                node.dont-move = true
                stream.dont-remix = true
                audio.position = [ FL FR FC LFE ]
            }
        }
    }
]
EOF
}

pids=()
trap 'kill "${pids[@]}" 2>/dev/null; exit 0' TERM INT
VS_CONF="${XDG_RUNTIME_DIR:-/tmp}/bc250-ac3-virtual-surround.conf"
virtual_surround_conf > "$VS_CONF"
pipewire -c "$VS_CONF" &
pids+=($!)
for o in 5.1 3.1 2.0; do
    p="${POS[$o]// /,}"
    pw-loopback -n "bc250-ac3-$o" \
        "--capture-props=node.name=bc250-ac3-$o node.description=\"${DESC[$o]}\" node.nick=\"${DESC[$o]}\" media.class=Audio/Sink node.virtual=false audio.position=[$p]" \
        "--playback-props=node.name=bc250-ac3-$o.out node.description=\"${DESC[$o]} (to AC-3)\" node.autoconnect=false node.passive=true node.dont-move=true stream.dont-remix=true audio.position=[$p]" &
    pids+=($!)
done

# Reconciled at start and on audio events only (a sink or card coming or going, the default
# output changing), plus every 30 s; pactl subscribe is one idle client, not a poll.
last_switch=-10
reconcile() {
    local pid o ch links
    for pid in "${pids[@]}"; do
        kill -0 "$pid" 2>/dev/null || { kill "${pids[@]}" 2>/dev/null; exit 1; }
    done
    if pw-link -i 2>/dev/null | grep -qx "$AC3:playback_FL"; then
        links=$(pw-link -l 2>/dev/null)
        for o in $OUTS; do
            for ch in ${POS[$o]}; do
                grep -A6 -x "bc250-ac3-$o.out:output_$ch" <<<"$links" | grep -q -- "-> $AC3:playback_$ch\$" \
                    || pw-link "bc250-ac3-$o.out:output_$ch" "$AC3:playback_$ch" 2>/dev/null
            done
        done
    elif [[ "$(pactl get-default-sink 2>/dev/null)" == bc250-ac3-* ]] && (( SECONDS - last_switch >= 5 )); then
        # One of ours is the output but the card left AC-3: bring it back.
        pactl set-card-profile "$CARD" "$PROFILE" 2>/dev/null
        last_switch=$SECONDS
    fi
}

sleep 1
reconcile
exec {events}< <(pactl subscribe 2>/dev/null)
while :; do
    if read -r -t 30 -u "$events" line; then
        case "$line" in
            *"'new' on sink #"*|*"'remove' on sink #"*|*" on card #"*|*" on server"*) ;;
            *) continue ;;
        esac
        sleep 0.3   # let the rest of a burst (a profile switch) land first
        while read -r -t 0.2 -u "$events" line; do :; done
    elif (( $? <= 128 )); then
        break       # pactl subscribe ended (PipeWire restarted): systemd starts us again
    fi
    reconcile
done
kill "${pids[@]}" 2>/dev/null
exit 1
