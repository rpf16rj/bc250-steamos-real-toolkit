# BC-250 live settings for GTA VI PS5 01.002.001 (Kyty, PS Patch System XML).
# Linked at 0x936a600 (patch address = guest va + 0x400000), in the zero padding after the code
# segment's file end (0x936a5b8), still inside its RWX mapping (aligned to 0x936c000).
.intel_syntax noprefix
.globl _start

.set COPY,        0x4373070   # settings_copy(dst, src)
.set APPLY_RET,   0x4373ce5   # after the copy call inside frame_settings_mgr_apply (rbx = manager)
.set SET,         0x73771c0   # frame_settings_mgr_set(manager, settings)
.set NEEDS_RET,   0x7376b96   # after "mov ecx,[rdi+0x800]" in frame_settings_mgr_needs_update
.set BLOCK,       0x7c4       # the settings block (larp offsets) in the manager
.set OBJ_DELTA,   0x44        # the settings object starts at block + 0x44
.set OBJ_SIZE,    0x6a0       # manager+0x808 .. +0xea8

_start:
# --- hook 1: jmp here from 0x4373ce0 (was "call COPY") ---
apply_hook:
  call COPY
  lea r8, [rip+TABLE]
  xor ecx, ecx
1:
  movzx eax, word ptr [r8]
  test eax, eax
  jz 4f
  call eff
  mov edx, dword ptr [r8+4]
  btr eax, 15
  jc 2f
  mov r10d, dword ptr [rbx+rax+BLOCK]
  call isov                          # one of our values (any choice for this field)? then not the game's
  test r11d, r11d
  jnz 5f
  call keep
5:
  test r9b, r9b
  jz 3f
  mov dword ptr [rbx+rax+BLOCK], edx
  jmp 3f
2:
  movzx r10d, byte ptr [rbx+rax+BLOCK]
  call isov
  test r11d, r11d
  jnz 6f
  call keep
6:
  test r9b, r9b
  jz 3f
  mov byte ptr [rbx+rax+BLOCK], dl
3:
  add r8, 8
  inc ecx
  jmp 1b
4:
  call snapshot
  mov byte ptr [rip+READY], 1
  jmp APPLY_RET

# --- hook 2: jmp here from 0x7376b90 (was "mov ecx,[rdi+0x800]"), rdi = manager, every frame ---
needs_hook:
  cmp byte ptr [rip+READY], 0
  je orig
  lea rax, [rip+FLAGS]
  lea rdx, [rip+SNAP]
  mov ecx, 8
1:
  mov rsi, qword ptr [rax+rcx*8-8]
  cmp rsi, qword ptr [rdx+rcx*8-8]
  jne changed
  dec ecx
  jnz 1b
orig:
  mov ecx, dword ptr [rdi+0x800]
  jmp NEEDS_RET

changed:
  cmp byte ptr [rdi+0x22f0], 0      # a pending block waits: next frame
  jne orig
  cmp byte ptr [rdi+0x22f3], 0      # a restart-pending block waits: next frame
  jne orig
  push rbp
  mov rbp, rsp
  push rbx
  push r12
  push rdi
  sub rsp, 0x6a8
  mov rbx, rdi
  call snapshot
  lea rsi, [rbx+0x808]
  mov rdi, rsp
  mov ecx, OBJ_SIZE/8
  rep movsq
  # pass 1: every field back to the game's value; pass 2: the options that are on (so a choice that is off
  # never undoes another choice of the same field)
  lea r8, [rip+TABLE]
  xor ecx, ecx
1:
  movzx eax, word ptr [r8]
  test eax, eax
  jz 7f
  lea r11, [rip+VALID]
  cmp byte ptr [r11+rcx], 0
  je 3f
  lea r11, [rip+ORIG]
  mov edx, dword ptr [r11+rcx*4]
  btr eax, 15
  jc 5f
  mov dword ptr [rsp+rax-OBJ_DELTA], edx
  jmp 3f
5:
  mov byte ptr [rsp+rax-OBJ_DELTA], dl
3:
  add r8, 8
  inc ecx
  jmp 1b
7:
  lea r8, [rip+TABLE]
1:
  movzx eax, word ptr [r8]
  test eax, eax
  jz 4f
  call eff
  test r9b, r9b
  jz 3f
  mov edx, dword ptr [r8+4]
  btr eax, 15
  jc 5f
  mov dword ptr [rsp+rax-OBJ_DELTA], edx
  jmp 3f
5:
  mov byte ptr [rsp+rax-OBJ_DELTA], dl
3:
  add r8, 8
  jmp 1b
4:
  mov rdi, rbx
  mov rsi, rsp
  call SET
  add rsp, 0x6a8
  pop rdi
  pop r12
  pop rbx
  pop rbp
  jmp orig

# r8 = entry -> r9b = its flag, or the preset's for a preset member. Clobbers r11.
eff:
  movzx r11d, byte ptr [r8+2]
  lea r9, [rip+FLAGS]
  movzx r9d, byte ptr [r9+r11]
  test byte ptr [r8+3], 1
  jz 1f
  lea r11, [rip+FLAGS]
  or r9b, byte ptr [r11]
1:
  ret

# ecx = entry index, r10d = the game's value -> ORIG/VALID. Clobbers r11.
keep:
  lea r11, [rip+ORIG]
  mov dword ptr [r11+rcx*4], r10d
  lea r11, [rip+VALID]
  mov byte ptr [r11+rcx], 1
  ret

# eax = field (bit 15 cleared), r10d = the incoming value -> r11d = 1 if a table entry for this field has
# that value (dword, or low byte for a byte field). Clobbers rsi, rdi, r11.
isov:
  lea rsi, [rip+TABLE]
  xor r11d, r11d
1:
  movzx edi, word ptr [rsi]
  test edi, edi
  jz 3f
  btr edi, 15
  jc 2f
  cmp edi, eax
  jne 4f
  cmp r10d, dword ptr [rsi+4]
  jne 4f
  mov r11d, 1
  ret
2:
  cmp edi, eax
  jne 4f
  cmp r10b, byte ptr [rsi+4]
  jne 4f
  mov r11d, 1
  ret
4:
  add rsi, 8
  jmp 1b
3:
  ret

# SNAP = FLAGS. Clobbers rsi, rdi, rcx -> saves them (callers use rcx/rdi).
snapshot:
  push rsi
  push rdi
  push rcx
  lea rsi, [rip+FLAGS]
  lea rdi, [rip+SNAP]
  mov ecx, 8
  rep movsq
  pop rcx
  pop rdi
  pop rsi
  ret

# --- data, at fixed places (the option patches write FLAGS+n) ---
.org 0x400
TABLE:          # 0x936aa00: entries of 8 bytes: u16 field|0x8000=byte, u8 flag, u8 preset member, u32 value; 0 ends
.org 0x800
ORIG:           # 0x936ae00: u32 per entry, the game's value
.org 0xa00
VALID:          # 0x936b000: u8 per entry, ORIG holds a value
.org 0xa80
SNAP:           # 0x936b080: the flags last applied
.org 0xac0
FLAGS:          # 0x936b0c0: one byte per option, written live by Kyty (flag 0 = preset)
.org 0xb00
READY:          # 0x936b100: the game has applied its settings once
.byte 0
