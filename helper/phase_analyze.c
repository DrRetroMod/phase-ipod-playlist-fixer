/*
 * phase_analyze: run the Phase song analyzer from the user's own copy of
 * iTunes 10.7 (x86_64 slice) on a decoded song, and write the pha file.
 * No Apple code is included here: the user supplies their iTunes installer.
 *
 * Build (x86_64, runs under Rosetta on Apple silicon):
 *   clang -arch x86_64 -O1 \
 *         -framework Accelerate -o phase_analyze phase_analyze.c
 *
 * Usage: phase_analyze <itunes-x86_64-macho> <song-float32.wav> <out.pha>
 *   Decode songs first, e.g. afconvert -f WAVE -d LEF32 song.mp3 song.wav
 *
 * The iTunes image is mapped at a free address, rebased with its dyld rebase
 * opcodes, and its imports are bound via dlsym from its bind opcodes.
 * Static initializers are not run: the analyzer only touches libc, the C++
 * allocator, vDSP and its own constant tables.
 */
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

/* Analyzer API inside iTunes 10.7 x86_64 (see itunes-10.7 notes). */
#define A_CREATE  0x100ca9f40ULL /* void *create(void)                     */
#define A_INIT    0x100ca9f60ULL /* int init(void *a, int rate, long zero) */
#define A_FEED    0x100ca9ed0ULL /* char feed(void *a, float *s, int n)    */
#define A_FINISH  0x100ca9e90ULL /* void *finish(void *a, int *len, int *x)*/
#define A_DESTROY 0x100ca9fc0ULL /* void destroy(void *a)                  */

static const char *g_unresolved[4096];
static int g_nunres;

static void unresolved_trap(void) {
    fprintf(stderr, "FATAL: iTunes code called an unresolved import\n");
    abort();
}

static void *map_file(const char *path, size_t *len) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) { perror(path); exit(1); }
    struct stat st; fstat(fd, &st);
    void *p = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) { perror("mmap"); exit(1); }
    *len = st.st_size;
    return p;
}

static void *resolve(const char *name) {
    if (name[0] == '_') name++;
    void *p = dlsym(RTLD_DEFAULT, name);
    return p;
}

static uint64_t g_slide;
#define ADDR(a) ((a) + g_slide)

static uint64_t uleb(const uint8_t **p) {
    uint64_t r = 0; int sh = 0; uint8_t b;
    do { b = *(*p)++; r |= (uint64_t)(b & 0x7f) << sh; sh += 7; } while (b & 0x80);
    return r;
}
static int64_t sleb(const uint8_t **p) {
    int64_t r = 0; int sh = 0; uint8_t b;
    do { b = *(*p)++; r |= (int64_t)(b & 0x7f) << sh; sh += 7; } while (b & 0x80);
    if (sh < 64 && (b & 0x40)) r |= -(1LL << sh);
    return r;
}

static uint64_t g_segaddr[16];
static int g_nseg;

static void do_rebase(const uint8_t *p, const uint8_t *e) {
    int seg = 0; uint64_t off = 0; int n = 0;
    while (p < e) {
        uint8_t b = *p++, op = b & REBASE_OPCODE_MASK, imm = b & REBASE_IMMEDIATE_MASK;
        uint64_t cnt, skip;
        switch (op) {
        case REBASE_OPCODE_DONE: p = e; break;
        case REBASE_OPCODE_SET_TYPE_IMM: break;
        case REBASE_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB: seg = imm; off = uleb(&p); break;
        case REBASE_OPCODE_ADD_ADDR_ULEB: off += uleb(&p); break;
        case REBASE_OPCODE_ADD_ADDR_IMM_SCALED: off += imm * 8; break;
        case REBASE_OPCODE_DO_REBASE_IMM_TIMES:
            for (int i = 0; i < imm; i++) { *(uint64_t *)(ADDR(g_segaddr[seg]) + off) += g_slide; off += 8; n++; }
            break;
        case REBASE_OPCODE_DO_REBASE_ULEB_TIMES:
            cnt = uleb(&p);
            for (uint64_t i = 0; i < cnt; i++) { *(uint64_t *)(ADDR(g_segaddr[seg]) + off) += g_slide; off += 8; n++; }
            break;
        case REBASE_OPCODE_DO_REBASE_ADD_ADDR_ULEB:
            *(uint64_t *)(ADDR(g_segaddr[seg]) + off) += g_slide; off += 8 + uleb(&p); n++;
            break;
        case REBASE_OPCODE_DO_REBASE_ULEB_TIMES_SKIPPING_ULEB:
            cnt = uleb(&p); skip = uleb(&p);
            for (uint64_t i = 0; i < cnt; i++) { *(uint64_t *)(ADDR(g_segaddr[seg]) + off) += g_slide; off += 8 + skip; n++; }
            break;
        default: fprintf(stderr, "bad rebase op %x\n", op); exit(1);
        }
    }
    if (getenv("PHASE_VERBOSE")) fprintf(stderr, "rebased %d pointers\n", n);
}

static int g_bound;
static void bind_one(int seg, uint64_t off, const char *name, int64_t addend, int lazy) {
    void *p = resolve(name);
    if (!p) {
        if (g_nunres < 4096) g_unresolved[g_nunres++] = name;
        p = (void *)unresolved_trap;
    } else g_bound++;
    (void)lazy;
    *(uint64_t *)(ADDR(g_segaddr[seg]) + off) = (uint64_t)p + addend;
}

static void do_bind(const uint8_t *p, const uint8_t *e, int lazy) {
    int seg = 0; uint64_t off = 0; const char *name = ""; int64_t addend = 0;
    while (p < e) {
        uint8_t b = *p++, op = b & BIND_OPCODE_MASK, imm = b & BIND_IMMEDIATE_MASK;
        uint64_t cnt, skip;
        switch (op) {
        case BIND_OPCODE_DONE: if (!lazy) p = e; break;
        case BIND_OPCODE_SET_DYLIB_ORDINAL_IMM: break;
        case BIND_OPCODE_SET_DYLIB_ORDINAL_ULEB: uleb(&p); break;
        case BIND_OPCODE_SET_DYLIB_SPECIAL_IMM: break;
        case BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM: name = (const char *)p; p += strlen(name) + 1; break;
        case BIND_OPCODE_SET_TYPE_IMM: break;
        case BIND_OPCODE_SET_ADDEND_SLEB: addend = sleb(&p); break;
        case BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB: seg = imm; off = uleb(&p); break;
        case BIND_OPCODE_ADD_ADDR_ULEB: off += uleb(&p); break;
        case BIND_OPCODE_DO_BIND: bind_one(seg, off, name, addend, lazy); off += 8; break;
        case BIND_OPCODE_DO_BIND_ADD_ADDR_ULEB: bind_one(seg, off, name, addend, lazy); off += 8 + uleb(&p); break;
        case BIND_OPCODE_DO_BIND_ADD_ADDR_IMM_SCALED: bind_one(seg, off, name, addend, lazy); off += 8 + imm * 8; break;
        case BIND_OPCODE_DO_BIND_ULEB_TIMES_SKIPPING_ULEB:
            cnt = uleb(&p); skip = uleb(&p);
            for (uint64_t i = 0; i < cnt; i++) { bind_one(seg, off, name, addend, lazy); off += 8 + skip; }
            break;
        default: fprintf(stderr, "bad bind op %x\n", op); exit(1);
        }
    }
}

static void load_itunes(const char *path) {
    size_t flen;
    uint8_t *f = map_file(path, &flen);
    struct mach_header_64 *mh = (void *)f;
    if (mh->magic != MH_MAGIC_64 || mh->cputype != CPU_TYPE_X86_64) {
        fprintf(stderr, "%s: not an x86_64 Mach-O (use the thin slice)\n", path);
        exit(1);
    }
    struct dyld_info_command *di = NULL;
    uint64_t lo = ~0ULL, hi = 0;
    uint8_t *lc = f + sizeof(*mh);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        struct load_command *c = (void *)lc;
        if (c->cmd == LC_SEGMENT_64) {
            struct segment_command_64 *s = (void *)c;
            g_segaddr[g_nseg++] = s->vmaddr;
            if (s->initprot) {
                if (s->vmaddr < lo) lo = s->vmaddr;
                if (s->vmaddr + s->vmsize > hi) hi = s->vmaddr + s->vmsize;
            }
        } else if (c->cmd == LC_DYLD_INFO_ONLY || c->cmd == LC_DYLD_INFO) di = (void *)c;
        lc += c->cmdsize;
    }
    if (!di) { fprintf(stderr, "no dyld info\n"); exit(1); }
    uint8_t *base = mmap(NULL, hi - lo, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (base == MAP_FAILED) { perror("mmap"); exit(1); }
    g_slide = (uint64_t)base - lo;
    lc = f + sizeof(*mh);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        struct load_command *c = (void *)lc;
        if (c->cmd == LC_SEGMENT_64) {
            struct segment_command_64 *s = (void *)c;
            if (s->initprot) memcpy((void *)ADDR(s->vmaddr), f + s->fileoff, s->filesize);
        }
        lc += c->cmdsize;
    }
    do_rebase(f + di->rebase_off, f + di->rebase_off + di->rebase_size);
    do_bind(f + di->bind_off, f + di->bind_off + di->bind_size, 0);
    do_bind(f + di->weak_bind_off, f + di->weak_bind_off + di->weak_bind_size, 0);
    do_bind(f + di->lazy_bind_off, f + di->lazy_bind_off + di->lazy_bind_size, 1);
    lc = f + sizeof(*mh);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        struct load_command *c = (void *)lc;
        if (c->cmd == LC_SEGMENT_64) {
            struct segment_command_64 *s = (void *)c;
            if (s->vmsize && s->initprot) {
                int prot = 0;
                if (s->initprot & VM_PROT_READ) prot |= PROT_READ;
                if (s->initprot & VM_PROT_WRITE) prot |= PROT_WRITE;
                if (s->initprot & VM_PROT_EXECUTE) prot |= PROT_EXEC;
                if (mprotect((void *)ADDR(s->vmaddr), s->vmsize, prot)) { perror("mprotect"); exit(1); }
            }
        }
        lc += c->cmdsize;
    }
    if (getenv("PHASE_VERBOSE"))
        fprintf(stderr, "slide %#llx, bound %d imports, %d unresolved\n",
                (unsigned long long)g_slide, g_bound, g_nunres);
}

/* First 4 bytes (push rbp; mov rbp,rsp) of each entry point plus a few more,
 * taken from iTunes 10.7 x86_64 (sha256 2abf0eb8...). Refuse anything else. */
static int check_signature(void) {
    static const struct { uint64_t addr; uint8_t bytes[8]; } sig[] = {
        {A_CREATE,  {0x55,0x48,0x89,0xe5,0xbf,0x10,0x00,0x00}},
        {A_INIT,    {0x55,0x48,0x89,0xe5,0x48,0x89,0x5d,0xe8}},
        {A_FEED,    {0x55,0x48,0x89,0xe5,0x41,0x55,0x41,0x54}},
        {A_FINISH,  {0x55,0x48,0x89,0xe5,0x48,0x89,0x5d,0xf0}},
        {A_DESTROY, {0x55,0x48,0x89,0xe5,0x48,0x89,0x5d,0xf0}},
    };
    for (size_t i = 0; i < sizeof sig / sizeof sig[0]; i++)
        if (memcmp((void *)ADDR(sig[i].addr), sig[i].bytes, 8)) return 0;
    return 1;
}

typedef void *(*create_fn)(void);
typedef int (*init_fn)(void *, int, long);
typedef char (*feed_fn)(void *, float *, int);
typedef void *(*finish_fn)(void *, int *, int *);
typedef void (*destroy_fn)(void *);

/* Find the fmt and data chunks of a float32 WAVE file. */
static float *wav_float(const char *path, int *rate, int *chans, long *frames) {
    size_t len;
    uint8_t *b = map_file(path, &len);
    if (len < 12 || memcmp(b, "RIFF", 4) || memcmp(b + 8, "WAVE", 4)) {
        fprintf(stderr, "%s: not a WAVE file\n", path); exit(1);
    }
    int fmt = 0, bits = 0; *rate = 0; *chans = 0;
    size_t o = 12;
    while (o + 8 <= len) {
        uint32_t sz; memcpy(&sz, b + o + 4, 4);
        if (!memcmp(b + o, "fmt ", 4)) {
            uint16_t f, c, bp; uint32_t r;
            memcpy(&f, b + o + 8, 2); memcpy(&c, b + o + 10, 2);
            memcpy(&r, b + o + 12, 4); memcpy(&bp, b + o + 22, 2);
            fmt = f; *chans = c; *rate = r; bits = bp;
            if (fmt == 0xFFFE && sz >= 26) memcpy(&f, b + o + 32, 2), fmt = f;
        } else if (!memcmp(b + o, "data", 4)) {
            if (fmt != 3 || bits != 32 || *chans < 1) {
                fprintf(stderr, "%s: need float32 WAVE (fmt %d, %d bits)\n", path, fmt, bits);
                exit(1);
            }
            if (sz > len - o - 8) sz = len - o - 8;
            *frames = sz / (4L * *chans);
            return (float *)(b + o + 8);
        }
        o += 8 + sz + (sz & 1);
    }
    fprintf(stderr, "%s: no data chunk\n", path); exit(1);
}

/* iTunes analyzes 16-bit mono audio: mix channels, truncate to 16 bits. */
static float to_q16(const float *frame, int chans) {
    double v = 0;
    for (int c = 0; c < chans; c++) v += frame[c];
    v = v / chans * 32768.0;
    long q = (long)v; /* truncation toward zero */
    if (q > 32767) q = 32767;
    if (q < -32768) q = -32768;
    return (float)(q / 32768.0);
}

int main(int argc, char **argv) {
    const int chunk = 1024; /* iTunes feeds 1024-frame buffers */
    if (argc != 4) {
        fprintf(stderr, "usage: %s itunes-x86_64 song-float32.wav out.pha\n", argv[0]);
        return 2;
    }
    load_itunes(argv[1]);
    if (!check_signature()) {
        fprintf(stderr, "this is not the iTunes 10.7 (x86_64) executable this tool supports\n");
        return 3;
    }
    int rate, chans; long frames;
    float *pcm = wav_float(argv[2], &rate, &chans, &frames);

    void *a = ((create_fn)ADDR(A_CREATE))();
    if (!a) { fprintf(stderr, "create failed\n"); return 1; }
    ((init_fn)ADDR(A_INIT))(a, rate, 0);

    float buf[1024];
    long pos = 0;
    while (pos < frames) {
        int n = (frames - pos < chunk) ? (int)(frames - pos) : chunk;
        for (int i = 0; i < n; i++) buf[i] = to_q16(pcm + (pos + i) * chans, chans);
        char more = ((feed_fn)ADDR(A_FEED))(a, buf, n);
        pos += n;
        if (!more) break; /* analyzer has enough */
    }
    int len = 0, extra = 0;
    uint8_t *blob = ((finish_fn)ADDR(A_FINISH))(a, &len, &extra);
    if (getenv("PHASE_VERBOSE"))
        fprintf(stderr, "%d Hz x%d, fed %ld of %ld frames, pha %d bytes\n",
                rate, chans, pos, frames, len);
    int ok = blob && len > 10 && !memcmp(blob, "pha\x02", 4);
    if (ok) {
        FILE *o = fopen(argv[3], "wb");
        if (!o) { perror(argv[3]); return 1; }
        if (fwrite(blob, 1, len, o) != (size_t)len || fclose(o)) { perror(argv[3]); return 1; }
    } else fprintf(stderr, "analyzer produced no pha data\n");
    ((destroy_fn)ADDR(A_DESTROY))(a);
    return ok ? 0 : 1;
}
