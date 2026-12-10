#!/usr/bin/env python3
# Reads GTA VI's (PPSA38500 01.002.001) live graphics settings from a running Kyty. Read-only.
# Needs root (ptrace_scope=1):  sudo python3 read-gta6-settings.py
# Field map: larp crates/larp-game/src/settings.rs (iceboerg00/larp-amd 6b5c936a56). graphics/advanced offsets are the
# same on PS5; the video part is 8 bytes lower on PS5 (frameRateLimit 0x658, from the community 40 FPS patch).
# With "BC-250: Base (live)" on, it also reads the routine's table: the game's own value of every field an option
# changes (kept when the game first applied its settings), so the PS5 defaults show even with options on.
import glob, os, re, struct, sys

FIELDS = [
    (0x490, 'gamma', 'U32'),
    (0x49c, 'desired_fps', 'U32'),
    (0x4a0, 'directional_shadow_quality', 'I32'),
    (0x4a8, 'global_illumination_quality', 'I32'),
    (0x4ac, 'graphics_quality_preset', 'F32'),
    (0x4b4, 'lighting_quality', 'I32'),
    (0x4b8, 'local_shadow_quality', 'I32'),
    (0x4bc, 'mirror_quality', 'I32'),
    (0x4c0, 'particle_quality', 'I32'),
    (0x4c4, 'reflection_quality', 'I32'),
    (0x4c8, 'subsurface_scatter_quality', 'I32'),
    (0x4cc, 'taa', 'I32'),
    (0x4d0, 'tessellation', 'I32'),
    (0x4d4, 'texture_quality', 'I32'),
    (0x4d8, 'volumetrics_quality', 'I32'),
    (0x4dc, 'water_quality', 'I32'),
    (0x4f0, 'async_compute_enabled', 'Bool'),
    (0x4f4, 'alpha_transmission', 'I32'),
    (0x4f8, 'bvh_quality', 'I32'),
    (0x4fc, 'damage_models_enabled', 'Bool'),
    (0x500, 'decal_quality', 'I32'),
    (0x504, 'decoration_resolution_shift', 'I32'),
    (0x508, 'deepsurface_quality', 'I32'),
    (0x50c, 'directional_screen_space_shadow_quality', 'F32'),
    (0x514, 'fur_display_quality', 'I32'),
    (0x518, 'grass_lod', 'F32'),
    (0x51c, 'hair_gpu_memory_budget', 'I32'),
    (0x520, 'hair_simulation_quality', 'I32'),
    (0x524, 'lod_scale', 'F32'),
    (0x528, 'tex_lod_scale_global', 'F32'),
    (0x52c, 'tex_lod_scale_mat_high', 'F32'),
    (0x530, 'tex_lod_scale_mat_med', 'F32'),
    (0x534, 'tex_lod_scale_mat_low', 'F32'),
    (0x538, 'tex_lod_scale_buildings', 'F32'),
    (0x53c, 'tex_lod_scale_objects', 'F32'),
    (0x540, 'tex_lod_scale_hd', 'F32'),
    (0x544, 'tex_lod_scale_orphan_hd', 'F32'),
    (0x548, 'tex_lod_scale_lod', 'F32'),
    (0x54c, 'tex_lod_scale_slod1', 'F32'),
    (0x550, 'tex_lod_scale_slod2', 'F32'),
    (0x554, 'tex_lod_scale_slod3', 'F32'),
    (0x558, 'tex_lod_scale_slod4', 'F32'),
    (0x55c, 'small_cull_threshold', 'F32'),
    (0x560, 'max_tex_upgrades_per_frame', 'I32'),
    (0x564, 'texture_streaming_quality', 'I32'),
    (0x568, 'lens_flares_screen_res_div_exponent', 'I32'),
    (0x56c, 'motion_blur', 'Bool'),
    (0x570, 'motion_blur_limit', 'F32'),
    (0x574, 'motion_blur_scale', 'F32'),
    (0x57c, 'ped_max_texture_quality', 'I32'),
    (0x580, 'ped_prop_max_texture_quality', 'I32'),
    (0x584, 'pom_quality', 'I32'),
    (0x588, 'rt_directional_shadows', 'I32'),
    (0x58c, 'rt_local_shadows', 'I32'),
    (0x590, 'rt_lod_light_shadows', 'Bool'),
    (0x591, 'rt_dynamic_shadows', 'Bool'),
    (0x594, 'scaling_mode', 'I32'),
    (0x59c, 'shadow_alpha_shadow_quality', 'I32'),
    (0x5a0, 'shadow_alpha_tinted_shadows', 'Bool'),
    (0x5a4, 'shadow_grass_shadows', 'I32'),
    (0x5a8, 'shadow_long_shadows', 'Bool'),
    (0x5a9, 'shadow_particle_shadows', 'Bool'),
    (0x5ac, 'shadow_soft_shadows', 'I32'),
    (0x5b4, 'sharpen_intensity', 'F32'),
    (0x5b8, 'ssro_sample_count', 'I32'),
    (0x5c4, 'transfer_queues_enabled', 'Bool'),
    (0x5c8, 'tree_quality', 'I32'),
    (0x5cc, 'tree_tessellation_enabled', 'Bool'),
    (0x5d0, 'imposter_quality', 'I32'),
    (0x5d4, 'vehicle_lod_bias', 'F32'),
    (0x5d8, 'vehicle_max_texture_quality', 'I32'),
    (0x5dc, 'vehicle_hd_count', 'I32'),
    (0x5e0, 'volumetrics_lighting_quality', 'I32'),
    (0x5e8, 'volumetrics_raymarch_resolution_unclamped', 'Bool'),
    (0x5ec, 'water_lighting_quality', 'I32'),
    (0x5f0, 'water_reflection_res_x', 'I32'),
    (0x5f4, 'water_reflection_res_y', 'I32'),
    (0x5f8, 'water_reflection_ssr', 'Bool'),
    (0x604, 'water_simulation_quality', 'I32'),
    (0x608, 'water_surface_wave_sim_quality', 'I32'),
    (0x60c, 'water_tessellation_quality', 'I32'),
    (0x610, 'weapon_max_texture_quality', 'I32'),
    (0x614, 'world_height_shadow_quality', 'F32'),
    (0x618, 'map_msaa', 'Bool'),
    (0x619, 'vrs_enabled', 'Bool'),
    (0x61c, 'timecycle_quality', 'I32'),
    (0x620, 'manual_mip_bias', 'F32'),
    # video: larp's offset - 8 on PS5 (frame_rate measured; the others inferred from it)
    (0x64c, 'resolution_w (ps5, inferred)', 'U32'),
    (0x650, 'resolution_h (ps5, inferred)', 'U32'),
    (0x658, 'frame_rate (ps5)', 'U32'),
    (0x65c, 'sync_interval (ps5, inferred)', 'U32'),]
KIND = {off: kind for off, _, kind in FIELDS}
NAME = {off: key for off, key, _ in FIELDS}

def pid():
    for p in glob.glob('/proc/[0-9]*/comm'):
        try:
            if open(p).read().strip() == 'kyty_emulator':
                q = p.split('/')[2]
                if b'--game' in open(f'/proc/{q}/cmdline', 'rb').read():
                    return q
        except OSError:
            pass
    sys.exit('no kyty_emulator running a game')

def val(b, off, kind):
    if kind == 'F32': return struct.unpack_from('<f', b, off)[0]
    if kind == 'Bool': return b[off]
    if kind == 'I32': return struct.unpack_from('<i', b, off)[0]
    return struct.unpack_from('<I', b, off)[0]

def plausible(b):
    g = val(b, 0x490, 'U32'); taa = val(b, 0x4cc, 'I32'); sm = val(b, 0x594, 'I32')
    fr = val(b, 0x658, 'U32'); lod = val(b, 0x524, 'F32')
    q = [val(b, o, 'I32') for o in (0x4a0, 0x4b8, 0x4c4, 0x4d8, 0x4dc)]   # quality enums (PS5 uses up to 4)
    fps = val(b, 0x49c, 'U32')
    return (1 <= g <= 30 and fps in (30, 40, 60, 120) and 0 <= taa <= 2 and 0 <= sm <= 10
            and fr in (0, 30, 40, 60, 120) and 0.05 < lod < 16 and all(0 <= x <= 5 for x in q))

def show(off, kind, v):
    return f'{v:.4g}' if kind == 'F32' else str(v)

def live_table(mem, maps):
    # "BC-250: Base (live)": find its routine in the game's code by its bytes (from the patch file), then read the
    # table (TABLE), the game's values (ORIG = TABLE+0x400, VALID = TABLE+0x600) and the flags (FLAGS = TABLE+0x6c0);
    # layout as in tools/live.s.
    xml = os.path.expanduser('~' + os.environ.get('SUDO_USER', '') + '/.config/KytyPS5-Native/patches/PPSA38500.xml')
    try:
        text = open(xml).read()
    except OSError:
        return
    m = re.search(r'Name="BC-250: Base \(live\)".*?Address="0x0936a600" Value="([0-9a-f]+)".*?'
                  r'Address="(0x[0-9a-f]+)" Value="([0-9a-f]+)"', text, re.S)
    if not m:
        return
    code, table_at, table = bytes.fromhex(m.group(1)), int(m.group(2), 16), bytes.fromhex(m.group(3))
    for lo, hi in maps:
        if hi - lo > 1 << 31:
            continue
        try:
            mem.seek(lo); chunk = mem.read(hi - lo)
        except OSError:
            continue
        at = chunk.find(code[:64])
        if at < 0:
            continue
        t = lo + at + (table_at - 0x936a600)
        mem.seek(t); live = mem.read(0x700)
        if live[:len(table)] != table:
            print('routine found, but its table differs from the patch file: skipped')
            return
        print('== BC-250 live: the game\'s own value of each field an option changes')
        flags = live[0x6c0:0x700]
        seen = set()
        for i in range(len(table) // 8):
            w, flag, member = struct.unpack_from('<HBB', table, i * 8)
            off, byte = w & 0x7fff, w & 0x8000
            on = flags[flag] or (member and flags[0])
            if off in seen:
                continue
            seen.add(off)
            kind = 'Bool' if byte else KIND.get(off, 'I32')
            valid = live[0x600 + i]
            raw = live[0x400 + i * 4:0x404 + i * 4]
            orig = val(raw, 0, 'Bool' if byte else kind) if valid else '(same as an option value)'
            print(f'  {off:#05x} {NAME.get(off, "?"):42s} game={show(off, kind, orig) if valid else orig}'
                  f'{"   [option on]" if on else ""}')
        return

p = pid()
mem = open(f'/proc/{p}/mem', 'rb', 0)
rwx = []
for line in open(f'/proc/{p}/maps'):
    a, perms = line.split()[:2]
    if perms.startswith('rwx'):
        rwx.append(tuple(int(x, 16) for x in a.split('-')))
live_table(mem, rwx)
anchor = struct.pack('<f', 16.0)  # motion_blur_limit default (parser default 16)
found = []
for line in open(f'/proc/{p}/maps'):
    a, perms = line.split()[:2]
    if not perms.startswith('rw') or ('/dev/' in line and '/dev/dri/' not in line):
        continue
    lo, hi = (int(x, 16) for x in a.split('-'))
    if hi - lo > 1 << 34:
        continue
    pos = lo
    while pos < hi:
        n = min(1 << 26, hi - pos)
        try:
            mem.seek(pos); chunk = mem.read(n)
        except OSError:
            break
        for m in re.finditer(re.escape(anchor), chunk):
            o = m.start() - 0x570
            if o < 0 or o + 0x6f8 > len(chunk) or (pos + o) % 4:
                continue
            blk = chunk[o:o + 0x6f8]
            if plausible(blk):
                found.append((pos + o, blk))
        pos += n
if not found:
    sys.exit('settings block not found (load into the game world first)')
# The settings manager keeps its blocks 0x6a0 apart: current (manager+0x7c4), pending (+0xe64), restart-pending
# (+0x1504). The current one is printed whole, the others only where they differ from it.
addrs = {a: b for a, b in found}
label = {}
for a in addrs:
    if a + 0x6a0 in addrs and a + 0xd40 in addrs:
        label[a] = f'current (manager {a - 0x7c4:#x}, with the BC-250 options that are on)'
        label[a + 0x6a0] = 'pending'
        label[a + 0xd40] = 'restart-pending'
order = sorted(addrs, key=lambda a: (a not in label or not label[a].startswith('current'), a))
base = addrs[order[0]]
seen = set()
for addr in order:
    blk = addrs[addr]
    if blk in seen:
        continue
    seen.add(blk)
    print(f'== block at {addr:#x}: {label.get(addr, "other copy")}')
    for off, key, kind in FIELDS:
        v = val(blk, off, kind)
        if addr != order[0] and v == val(base, off, kind):
            continue
        print(f'  {off:#05x} {key:42s} {show(off, kind, v)}')
print(f'{len(found)} copies, {len(seen)} distinct')
