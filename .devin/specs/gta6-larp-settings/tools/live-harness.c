#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <sys/mman.h>
#include <stdlib.h>
static uint8_t *map(uint64_t a, size_t n){ void*p=mmap((void*)a,n,PROT_READ|PROT_WRITE|PROT_EXEC,MAP_PRIVATE|MAP_ANONYMOUS|MAP_FIXED_NOREPLACE,-1,0); if(p!=(void*)a){perror("mmap");exit(1);} return p;}
static uint8_t *P(uint64_t a){return (uint8_t*)a;}
#define SETBUF 0x7400000ULL
static uint8_t mgr[0x2400] __attribute__((aligned(16)));
static int setcalls;
static void call_apply(void){ __asm__ volatile("push %%rbx; mov %0,%%rbx; call *%1; pop %%rbx"::"r"(mgr),"r"(0x936a600ULL):"rax","rcx","rdx","rsi","rdi","r8","r9","r10","r11","memory","cc"); }
static void call_needs(void){ __asm__ volatile("call *%1"::"D"(mgr),"r"(0x936a687ULL):"rax","rcx","rdx","rsi","r8","r9","r10","r11","memory","cc"); }
static uint32_t blk(int f){uint32_t v; memcpy(&v,mgr+0x7c4+f,4); return v;}
static void setblk(int f,uint32_t v){memcpy(mgr+0x7c4+f,&v,4);}
static uint32_t setobj(int f){uint32_t v; memcpy(&v,P(SETBUF)+f-0x44,4); return v;}
int main(int c,char**v){
  map(0x4370000,0x10000); map(0x7370000,0x10000); map(0x9368000,0x4000); map(SETBUF,0x1000);
  P(0x4373070)[0]=0xc3; P(0x4373ce5)[0]=0xc3; P(0x7376b96)[0]=0xc3;
  // SET stub: copy 0x6a0 bytes from rsi to SETBUF, inc counter at SETBUF+0xff0, ret
  uint8_t s[]={0x48,0xbf,0,0,0x40,0x07,0,0,0,0, 0xb9,0xa0,0x06,0,0, 0xf3,0xa4, 0x48,0xb8,0xf0,0x0f,0x40,0x07,0,0,0,0, 0xff,0x00, 0xc3};
  memcpy(P(0x73771c0),s,sizeof s);
  FILE*f=fopen("live.bin","rb"); uint8_t buf[0x1000]; size_t n=fread(buf,1,sizeof buf,f); fclose(f);
  memcpy(P(0x936a600),buf,n);
  // table from entries.xml line written by test driver: argv[1] hex
  const char*h=v[1]; for(size_t i=0;h[2*i];i++){unsigned x; sscanf(h+2*i,"%2x",&x); P(0x936aa00)[i]=x;}
  uint8_t*FL=P(0x936b0c0); int*cnt=(int*)(P(SETBUF)+0xff0);
  // game defaults: volumetrics 0x4d8=2, 0x5e0=3, bool 0x5e8=1, sun shadow 0x4a0=2, motion blur 0x56c=1
  setblk(0x4d8,2); setblk(0x5e0,3); mgr[0x7c4+0x5e8]=1; setblk(0x4a0,2); mgr[0x7c4+0x56c]=1; setblk(0x4dc,2);
  FL[1]=1; // volumetrics on at boot
  call_needs(); printf("before ready: sets=%d (0)\n",*cnt);
  call_apply(); printf("boot apply: vol=%u light=%u bool=%u sun=%u (0 0 0 2)\n",blk(0x4d8),blk(0x5e0),mgr[0x7c4+0x5e8],blk(0x4a0));
  // the current object = block+0x44 copied as-is
  call_needs(); printf("no change: sets=%d (0)\n",*cnt);
  FL[1]=0; call_needs(); printf("vol off: sets=%d (1) obj vol=%u light=%u bool=%u\n",*cnt,setobj(0x4d8),setobj(0x5e0),P(SETBUF)[0x5e8-0x44]);
  // game applies the set block: copy into current
  memcpy(mgr+0x808,P(SETBUF),0x6a0); call_apply(); printf("re-apply: vol=%u light=%u bool=%u (2 3 1)\n",blk(0x4d8),blk(0x5e0),mgr[0x7c4+0x5e8]);
  FL[0]=1; call_needs(); printf("preset on: sets=%d (2) vol=%u sun=%u mblur=%u water=%u (0 0 0 0)\n",*cnt,setobj(0x4d8),setobj(0x4a0),P(SETBUF)[0x56c-0x44],setobj(0x4dc));
  memcpy(mgr+0x808,P(SETBUF),0x6a0); call_apply(); printf("re-apply: sun=%u mblur=%u (0 0)\n",blk(0x4a0),mgr[0x7c4+0x56c]);
  FL[0]=0; mgr[0x22f0]=1; call_needs(); printf("pending waits: sets=%d (2)\n",*cnt);
  mgr[0x22f0]=0; call_needs(); printf("preset off: sets=%d (3) vol=%u sun=%u mblur=%u water=%u (2 2 1 2)\n",*cnt,setobj(0x4d8),setobj(0x4a0),P(SETBUF)[0x56c-0x44],setobj(0x4dc));
  // multi-choice: lodScale (0x524) game value 1.0; flag 18 = 0.75, flag 19 = 0.5
  { float g=1.0f,x; uint32_t u; memcpy(&u,&g,4); setblk(0x524,u); memcpy(mgr+0x808,mgr+0x7c4+0x44,0x6a0); call_apply();
    FL[18]=1; int c0=*cnt; call_needs(); memcpy(&x,P(SETBUF)+0x524-0x44,4); printf("LOD .75 on: %.2f (0.75) sets+%d pend=%d,%d\n",x,*cnt-c0,mgr[0x22f0],mgr[0x22f3]);
    memcpy(mgr+0x808,P(SETBUF),0x6a0); call_apply(); memcpy(&x,mgr+0x7c4+0x524,4); printf("  applied %.2f\n",x);
    FL[18]=0; FL[19]=1; call_needs(); memcpy(&x,P(SETBUF)+0x524-0x44,4); printf("switch to .5: %.2f (0.50)\n",x);
    memcpy(mgr+0x808,P(SETBUF),0x6a0); call_apply();
    FL[19]=0; call_needs(); memcpy(&x,P(SETBUF)+0x524-0x44,4); printf("all off: %.2f (1.00)\n",x);
    FL[18]=1; FL[19]=1; call_needs(); memcpy(&x,P(SETBUF)+0x524-0x44,4); printf("both on: %.2f (0.50, lower one wins)\n",x); }
  return 0;
}
