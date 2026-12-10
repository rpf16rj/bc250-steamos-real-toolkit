# Generates the "BC-250:" GTA VI patches (PPSA38500 01.002.001) for Kyty's PS Patch System XML.
# Usage: python3 gen.py <text.bin> <live.bin> <live.o> > entries.xml
#   text.bin: the eboot's code segment (file 0x485d0, size 0x8f6a5b8; va 0 = patch address 0x400000)
#   live.bin: tools/live.s assembled and linked at 0x936a600 (as --64; ld -Ttext=0x936a600 --oformat binary)
# "BC-250: Base (live)" installs the two hooks, the routine and the table (restart once). Each option is one Line that
# changes one byte (its flag), so Kyty's menu toggles it live; the routine then has the game apply its settings again.
import struct, sys

text = open(sys.argv[1], 'rb').read()
live = open(sys.argv[2], 'rb').read()
def at(a, n):
    s = a - 0x400000
    b = text[s:s + n]
    return b + b'\0' * (n - len(b))  # past the file end: the segment's zero padding

import subprocess
SYM = {l.split()[2]: int(l.split()[0], 16) for l in subprocess.run(['nm', sys.argv[3]], capture_output=True,
       text=True).stdout.splitlines() if l.split()[1] == 't'}
CAVE = 0x936a600
NEEDS_HOOK, TABLE, FLAGS = CAVE + SYM['needs_hook'], CAVE + SYM['TABLE'], CAVE + SYM['FLAGS']
CAVE_END = CAVE + SYM['READY'] + 1
APPLY_AT, NEEDS_AT = 0x4373ce0, 0x7376b90
assert at(APPLY_AT, 5) == bytes.fromhex('e88bf3ffff')
assert at(NEEDS_AT, 6) == bytes.fromhex('8b8f00080000')
assert at(CAVE, CAVE_END - CAVE) == bytes(CAVE_END - CAVE)
assert 0x936a5b8 <= CAVE and CAVE_END <= 0x936c000          # padding inside the RWX mapping
code = live[:SYM['TABLE']].rstrip(b'\0')
assert code[NEEDS_HOOK - CAVE:NEEDS_HOOK - CAVE + 2] == bytes.fromhex('803d')  # cmp byte [READY],0
def rel(src, dst): return struct.pack('<i', dst - (src + 5))

I, B, F = 'I', 'B', 'F'
# (name, note, preset member, [(larp field offset, type, value)])
OPTS = [
 ("Volumetricos baixo", "Neblina e raios de luz baixos; raymarch limitado.", 1, [(0x4d8,I,0),(0x5e0,I,0),(0x5e8,B,0)]),
 ("Sombra do sol baixo", "directionalShadowQuality = 0.", 1, [(0x4a0,I,0)]),
 ("Sombras locais baixo", "Sombras de postes, farois e luzes.", 1, [(0x4b8,I,0)]),
 ("Sombras suaves baixo", "Bordas de sombra mais duras.", 1, [(0x5ac,I,0)]),
 ("Sombras extras off", "Sombra de vidro baixa; sombra da grama e de particulas off.", 1, [(0x59c,I,0),(0x5a4,I,0),(0x5a9,B,0)]),
 ("Reflexos baixo", "Reflexos e espelhos baixos.", 1, [(0x4c4,I,0),(0x4bc,I,0)]),
 ("Agua baixo", "Agua: qualidade, luz, simulacao, ondas, tesselacao baixas; SSR off.", 1,
   [(0x4dc,I,0),(0x5ec,I,0),(0x5f8,B,0),(0x604,I,0),(0x608,I,0),(0x60c,I,0)]),
 ("Iluminacao baixo", "lightingQuality = 0.", 1, [(0x4b4,I,0)]),
 ("Particulas baixo", "Fumaca, faiscas, poeira.", 1, [(0x4c0,I,0)]),
 ("Pele SSS baixo", "Subsurface scattering da pele.", 1, [(0x4c8,I,0)]),
 ("Arvores baixo", "Arvores e impostores baixos; tesselacao das arvores off.", 1, [(0x5c8,I,0),(0x5d0,I,0),(0x5cc,B,0)]),
 ("Tesselacao off", "Tesselacao e relevo (POM) = 0.", 1, [(0x4d0,I,0),(0x584,I,0)]),
 ("Decais baixo", "Marcas, sujeira, pichacoes.", 1, [(0x500,I,0)]),
 ("Cabelo e pelo baixo", "Pelo e simulacao de cabelo = 0.", 1, [(0x514,I,0),(0x520,I,0)]),
 ("Motion blur off", "Motion blur desligado.", 1, [(0x56c,B,0)]),
 ("Texturas baixo", "textureQuality = 0 (menos memoria, mais borrado).", 1, [(0x4d4,I,0)]),
 ("Ray tracing off", "Sombras RT off e bvhQuality = 0.", 1, [(0x588,I,0),(0x58c,I,0),(0x590,B,0),(0x591,B,0),(0x4f8,I,0)]),
 # Distance, texture and memory (larp's choices; not in the preset). Choices of one field: use one; if two are on, the
 # one further down wins. The PS5's own value is unknown until read (tools/read-gta6-settings.py).
 ("Distancia LOD 0.75", "lodScale = 0.75: objetos perdem detalhe mais perto. Nao junte com o patch 'LOD 50%' da comunidade.", 0, [(0x524,F,0.75)]),
 ("Distancia LOD 0.5", "lodScale = 0.5. Nao junte com o patch 'LOD 50%' da comunidade.", 0, [(0x524,F,0.5)]),
 ("Distancia grama 0.5", "grassLod = 0.5: detalhe da grama ate a metade da distancia.", 0, [(0x518,F,0.5)]),
 ("Distancia grama 0.25", "grassLod = 0.25.", 0, [(0x518,F,0.25)]),
 ("Corte objetos pequenos 2", "smallCullThreshold = 2 (PS5: 1): objetos pequenos somem antes.", 0, [(0x55c,F,2.0)]),
 ("Corte objetos pequenos 4", "smallCullThreshold = 4.", 0, [(0x55c,F,4.0)]),
 ("Veiculos HD 0", "Nenhum veiculo em alto detalhe (PS5: 1).", 0, [(0x5dc,I,0)]),
 ("Distancia texturas 0.75", "texLodScale global = 0.75: texturas nitidas ate 3/4 da distancia.", 0, [(0x528,F,0.75)]),
 ("Distancia texturas 0.5", "texLodScale global = 0.5.", 0, [(0x528,F,0.5)]),
 ("Streaming texturas baixo", "textureStreamingQuality = 0: menos memoria de texturas em streaming.", 0, [(0x564,I,0)]),
 ("Upgrades textura 2 por frame", "maxTexUpgradesPerFrame = 2 (PS5: 5): menos picos ao carregar texturas, mais pop-in.", 0, [(0x560,I,2)]),
 ("Upgrades textura 1 por frame", "maxTexUpgradesPerFrame = 1.", 0, [(0x560,I,1)]),
 ("Limite texturas modelos baixo", "Teto de textura de pessoas, acessorios, veiculos e armas = baixo (menos memoria).", 0,
   [(0x57c,I,0),(0x580,I,0),(0x5d8,I,0),(0x610,I,0)]),
 ("Texturas decoracao 1/2", "decorationResolutionShift = 1: texturas de decoracao na metade (aplica no frame reset).", 0, [(0x504,I,1)]),
 ("Texturas decoracao 1/4", "decorationResolutionShift = 2.", 0, [(0x504,I,2)]),
 ("Memoria cabelo baixo", "hairGpuMemoryBudget = baixo (PS5: 2).", 0, [(0x51c,I,0)]),
 # Fields the PS5 read showed above low (2026-12-08); larp marks them untested.
 ("Reflexo agua 256x128", "Resolucao do reflexo da agua 256x128 (PS5: 512x256).", 0, [(0x5f0,I,256),(0x5f4,I,128)]),
 ("AO amostras 1", "ssroSampleCount = 1 (PS5: 2): oclusao ambiente mais barata, mais ruido.", 0, [(0x5b8,I,1)]),
 ("Transmissao alpha baixo", "alphaTransmission = 0 (PS5: 2): luz atravessando folhas e tecidos.", 0, [(0x4f4,I,0)]),
 ("Texturas nivel +0.5", "manualMipBias = 0.5 (PS5: 0): todas as texturas meio nivel mais grossas; menos banda de memoria. "
  "Equivalente por setting do 'Texture detail' do larp.", 0, [(0x620,F,0.5)]),
 ("Texturas nivel +1", "manualMipBias = 1: um nivel mais grosso (mais borrado).", 0, [(0x620,F,1.0)]),
 ("Deepsurface baixo", "deepSurfaceQuality = 0 (PS5: 2): superficies com profundidade (lama, neve, areia?).", 0, [(0x508,I,0)]),
]
assert len(OPTS) < 64

table = b''
for k, (name, note, member, ents) in enumerate(OPTS, start=1):
    for off, ty, val in ents:
        w = off | (0x8000 if ty == B else 0)
        v = struct.pack('<f', val) if ty == F else struct.pack('<I', val)
        table += struct.pack('<HBB', w, k, member) + v
assert len(table) // 8 <= 127 and len(OPTS) < 64

def meta(name, note, ver, lines):
    out = [f'  <Metadata Title="Grand Theft Auto VI" Name="BC-250: {name}" Note="{note}" Author="BC-250 toolkit" '
           f'PatchVer="{ver}" AppVer="01.002.001" AppElf="eboot.bin">', '    <PatchList>']
    out += [f'      <Line Type="bytes" Address="0x{a:08x}" Value="{v}" />' for a, v in lines]
    return out + ['    </PatchList>', '  </Metadata>']

COMMON = ("Requer 'BC-250: Base (live)'. Liga e desliga na hora pelo menu do Kyty; o jogo aplica sozinho "
          "(sombras e reflexos podem piscar um frame).")
xml = meta("Base (live)",
           "EXPERIMENTAL (BC-250 toolkit, mapa de settings do larp). Necessario para as opcoes 'BC-250:'. Ligue e "
           "reinicie o jogo uma vez; depois as opcoes ligam e desligam ao vivo. Hooks em frame_settings_mgr_apply "
           "(0x4373ce0) e needs_update (0x7376b90); rotina em 0x936a600.", "0.3",
           [(APPLY_AT, 'e9' + rel(APPLY_AT, CAVE).hex()),
            (NEEDS_AT, 'e9' + rel(NEEDS_AT, NEEDS_HOOK).hex() + '90'),
            (CAVE, code.hex()),
            (TABLE, table.hex())])
xml += meta("Preset tudo baixo", "Liga todas as opcoes 'BC-250:' de qualidade de uma vez. " + COMMON, "0.3",
            [(FLAGS, '01')])
for k, (name, note, member, ents) in enumerate(OPTS, start=1):
    xml += meta(name, note + ' ' + COMMON, "0.3", [(FLAGS + k, '01')])
print('\n'.join(xml))
