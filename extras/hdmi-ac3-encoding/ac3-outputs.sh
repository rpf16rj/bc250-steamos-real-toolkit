#!/bin/bash
# BC-250 Dolby Digital outputs: three sinks that always stay listed (Steam, KDE),
# all feeding the HDMI card's AC-3 5.1 sink.
#   bc250-ac3-5.1  "Dolby Digital 5.1"                         FL FR FC LFE RL RR
#   bc250-ac3-3.1  "Dolby Digital 3.1 (Front + Center + Sub)"  FL FR FC LFE
#   bc250-ac3-2.0  "Dolby Digital Stereo"                      FL FR
# 3.1 and 2.0: PipeWire's channel mixer folds the games' surround into the front pair.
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

declare -A DESC=( [5.1]="Dolby Digital 5.1" [3.1]="Dolby Digital 3.1 (Front + Center + Sub)" [2.0]="Dolby Digital Stereo" )
declare -A POS=( [5.1]="FL FR FC LFE RL RR" [3.1]="FL FR FC LFE" [2.0]="FL FR" )
OUTS="5.1 3.1 2.0"

pids=()
trap 'kill "${pids[@]}" 2>/dev/null; exit 0' TERM INT
for o in $OUTS; do
    p="${POS[$o]// /,}"
    pw-loopback -n "bc250-ac3-$o" \
        "--capture-props=node.name=bc250-ac3-$o node.description=\"${DESC[$o]}\" node.nick=\"${DESC[$o]}\" media.class=Audio/Sink node.virtual=false audio.position=[$p]" \
        "--playback-props=node.name=bc250-ac3-$o.out node.description=\"${DESC[$o]} (to AC-3)\" node.autoconnect=false node.passive=true node.dont-move=true stream.dont-remix=true audio.position=[$p]" &
    pids+=($!)
done

last_switch=-10
while sleep 1; do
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
done
