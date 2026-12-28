// neginvert - inverts a camera-scanned negative at the raw data level.
//
// Input:   uncompressed DNG (Adobe DNG Converter, option -u), Bayer/X-Trans or linear.
// Output:  DNG with the same geometry whose sensor data contains the POSITIVE.
//
//   neginvert analyze IN.dng [options]           -> color parameters on stdout
//   neginvert invert  IN.dng OUT.dng [options]
//
// Options:
//   --crop L T R B        analysis area (0..1, relative to the unrotated image)
//   --color b,b,b,g,g,g,w,w,w   preset film base, gamma, white balance (output of analyze)
//   --bw                  black & white film: do not stretch channels individually
//   --orientation N       override the EXIF orientation (1..8)
//
// Model: a negative records light logarithmically, density D = gamma * log10(E). The measured
// transmission t and the film base b give the scene light E = (b/t)^(1/gamma) - 1.
// The result is linear again, so Lightroom treats it like any other raw photo.

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
// Windows passes arguments and opens files in a legacy code page unless the wide functions are used.
#define WIN32_LEAN_AND_MEAN
#define NOGDI
#include <windows.h>
#include <shellapi.h>
#endif

static void die(const char *msg) { fprintf(stderr, "neginvert: %s\n", msg); exit(1); }

static void *xalloc(size_t n) {
    void *p = calloc(1, n ? n : 1);
    if (!p) die("Not enough memory");
    return p;
}

// ---------------------------------------------------------------- platform

#ifdef _WIN32
static wchar_t *widen(const char *s) {
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
    wchar_t *w = xalloc((size_t)n * sizeof *w);
    MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
    return w;
}
static FILE *open_file(const char *path, const char *mode) {
    wchar_t *p = widen(path), *m = widen(mode);
    FILE *f = _wfopen(p, m);
    free(p);
    free(m);
    return f;
}
static void remove_file(const char *path) {
    wchar_t *p = widen(path);
    _wremove(p);
    free(p);
}
static char **utf8_args(char **argv) {
    int n;
    wchar_t **wide = CommandLineToArgvW(GetCommandLineW(), &n);
    if (!wide) return argv;
    char **args = xalloc((size_t)(n + 1) * sizeof *args);
    for (int i = 0; i < n; i++) {
        int len = WideCharToMultiByte(CP_UTF8, 0, wide[i], -1, NULL, 0, NULL, NULL);
        args[i] = xalloc((size_t)len);
        WideCharToMultiByte(CP_UTF8, 0, wide[i], -1, args[i], len, NULL, NULL);
    }
    LocalFree(wide);
    return args;
}
#else
static FILE *open_file(const char *path, const char *mode) { return fopen(path, mode); }
static void remove_file(const char *path) { remove(path); }
static char **utf8_args(char **argv) { return argv; }
#endif

// ---------------------------------------------------------------- TIFF

static uint8_t *F;            // file in memory, little endian
static size_t FN, FCAP;

static void need(size_t off, size_t n) {
    if (off > FN || n > FN - off) die("Damaged DNG file");
}
static uint16_t rd16(size_t o) { need(o, 2); return (uint16_t)(F[o] | F[o + 1] << 8); }
static uint32_t rd32(size_t o) { need(o, 4); return rd16(o) | (uint32_t)rd16(o + 2) << 16; }
static void wr16(uint8_t *p, uint32_t v) { p[0] = v & 255; p[1] = v >> 8 & 255; }
static void wr32(uint8_t *p, uint32_t v) { wr16(p, v); wr16(p + 2, v >> 16); }

static size_t append(const void *data, size_t n) {
    size_t at = (FN + 1) & ~(size_t)1;
    if (at + n > 0xFFFFFFFFu) die("DNG is too large");
    if (at + n > FCAP) {
        size_t cap = at + n + (1 << 20);
        F = realloc(F, cap);
        if (!F) die("Not enough memory");
        memset(F + FN, 0, cap - FN);
        FCAP = cap;
    }
    memcpy(F + at, data, n);
    FN = at + n;
    return at;
}

typedef struct { uint16_t tag, type; uint32_t count; uint8_t val[4]; } Entry;
typedef struct { Entry e[512]; int n; } Ifd;

static size_t type_size(int t) {
    static const uint8_t s[] = {0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4};
    return t < 14 ? s[t] : 0;
}

static void ifd_load(Ifd *d, uint32_t off) {
    d->n = rd16(off);
    if (d->n > 500) die("Damaged DNG file");
    for (int i = 0; i < d->n; i++) {
        size_t o = off + 2 + 12 * (size_t)i;
        need(o, 12);
        d->e[i].tag = rd16(o);
        d->e[i].type = rd16(o + 2);
        d->e[i].count = rd32(o + 4);
        memcpy(d->e[i].val, F + o + 8, 4);
    }
}
static Entry *ifd_find(Ifd *d, int tag) {
    for (int i = 0; i < d->n; i++) if (d->e[i].tag == tag) return &d->e[i];
    return NULL;
}
static void ifd_remove(Ifd *d, int tag) {
    for (int i = 0; i < d->n; i++) if (d->e[i].tag == tag) {
        memmove(&d->e[i], &d->e[i + 1], sizeof(Entry) * (size_t)(d->n - i - 1));
        d->n--;
        return;
    }
}
static void ifd_set(Ifd *d, int tag, int type, uint32_t count, const void *data) {
    ifd_remove(d, tag);
    int i = d->n;
    while (i > 0 && d->e[i - 1].tag > tag) { d->e[i] = d->e[i - 1]; i--; }
    d->n++;
    Entry *e = &d->e[i];
    e->tag = (uint16_t)tag; e->type = (uint16_t)type; e->count = count;
    memset(e->val, 0, 4);
    size_t bytes = type_size(type) * count;
    if (bytes <= 4) memcpy(e->val, data, bytes);
    else wr32(e->val, (uint32_t)append(data, bytes));
}
static uint32_t ifd_store(const Ifd *d) {
    size_t n = 2 + 12 * (size_t)d->n + 4;
    uint8_t *b = xalloc(n);
    wr16(b, (uint32_t)d->n);
    for (int i = 0; i < d->n; i++) {
        uint8_t *p = b + 2 + 12 * i;
        wr16(p, d->e[i].tag); wr16(p + 2, d->e[i].type); wr32(p + 4, d->e[i].count);
        memcpy(p + 8, d->e[i].val, 4);
    }
    uint32_t at = (uint32_t)append(b, n);
    free(b);
    return at;
}
// i-th numeric value of a tag
static double ifd_num(Ifd *d, int tag, uint32_t i, double def) {
    Entry *e = ifd_find(d, tag);
    if (!e || i >= e->count) return def;
    size_t sz = type_size(e->type), at;
    uint8_t tmp[8] = {0};
    if (sz * e->count <= 4) memcpy(tmp, e->val + sz * i, sz);
    else {
        at = (size_t)(e->val[0] | e->val[1] << 8 | e->val[2] << 16 | (uint32_t)e->val[3] << 24) + sz * i;
        need(at, sz);
        memcpy(tmp, F + at, sz);
    }
    uint32_t a = tmp[0] | tmp[1] << 8 | tmp[2] << 16 | (uint32_t)tmp[3] << 24;
    uint32_t b = tmp[4] | tmp[5] << 8 | tmp[6] << 16 | (uint32_t)tmp[7] << 24;
    switch (e->type) {
        case 1: return tmp[0];
        case 3: return tmp[0] | tmp[1] << 8;
        case 4: case 13: return a;
        case 5: return b ? (double)a / b : 0;
        case 9: return (int32_t)a;
        case 10: return b ? (double)(int32_t)a / (int32_t)b : 0;
        default: return def;
    }
}
static uint32_t ifd_int(Ifd *d, int tag, uint32_t i, uint32_t def) {
    double v = ifd_num(d, tag, i, def);
    return v < 0 ? 0 : (uint32_t)v;
}
static void set_short(Ifd *d, int tag, uint32_t v) { uint8_t b[2]; wr16(b, v); ifd_set(d, tag, 3, 1, b); }
static void set_ascii(Ifd *d, int tag, const char *s) { ifd_set(d, tag, 2, (uint32_t)strlen(s) + 1, s); }
static void set_ratio(Ifd *d, int tag, int is_signed, int n, const double *v) {
    uint8_t *b = xalloc(8 * (size_t)n);
    for (int i = 0; i < n; i++) {
        wr32(b + 8 * i, (uint32_t)(int32_t)lround(v[i] * 10000));
        wr32(b + 8 * i + 4, 10000);
    }
    ifd_set(d, tag, is_signed ? 10 : 5, (uint32_t)n, b);
    free(b);
}

// ---------------------------------------------------------------- raw image

typedef struct {
    uint32_t w, h, spp;               // size, values per pixel (1 = mosaic, 3 = linear)
    uint32_t cfaw, cfah;
    uint8_t cfa[64];                  // color channel per mosaic position
    uint32_t bw, bh;
    double black[64 * 3];
    double white[3];
    uint16_t *lin; uint32_t linN;     // LinearizationTable
    uint32_t tiled, segw, segh, nseg;
    uint32_t cx, cy, cw, ch;          // visible area
} Raw;

static void raw_open(Raw *r, Ifd *d) {
    memset(r, 0, sizeof *r);
    if (ifd_int(d, 259, 0, 1) != 1) die("DNG is compressed (expected: uncompressed)");
    r->w = ifd_int(d, 256, 0, 0);
    r->h = ifd_int(d, 257, 0, 0);
    r->spp = ifd_int(d, 277, 0, 1);
    if (!r->w || !r->h || r->w > 100000 || r->h > 100000) die("Invalid image size");
    if (r->spp != 1 && r->spp != 3) die("Unsupported sensor type");
    if (r->spp == 3 && ifd_int(d, 284, 0, 1) != 1) die("Unsupported data layout");
    for (uint32_t i = 0; i < r->spp; i++)
        if (ifd_int(d, 258, i, 0) != 16) die("Only 16-bit DNGs are supported");

    r->cfaw = r->cfah = 1;
    if (r->spp == 1) {
        r->cfah = ifd_int(d, 33421, 0, 0);
        r->cfaw = ifd_int(d, 33421, 1, 0);
        if (!r->cfaw || !r->cfah || r->cfaw * r->cfah > 64) die("Not a color sensor raw file (CFA pattern missing)");
        for (uint32_t i = 0; i < r->cfaw * r->cfah; i++) {
            r->cfa[i] = (uint8_t)ifd_int(d, 33422, i, 9);
            if (r->cfa[i] > 2) die("Unsupported color filter pattern");
        }
    }
    r->bh = ifd_int(d, 50713, 0, 1);
    r->bw = ifd_int(d, 50713, 1, 1);
    if (!r->bw || !r->bh || r->bw * r->bh > 64) die("Invalid black level");
    for (uint32_t i = 0; i < r->bw * r->bh * r->spp; i++) r->black[i] = ifd_num(d, 50714, i, 0);
    for (uint32_t i = 0; i < 3; i++) r->white[i] = ifd_num(d, 50717, r->spp == 3 ? i : 0, 65535);

    Entry *lt = ifd_find(d, 50712);
    if (lt && lt->type == 3 && lt->count > 1 && lt->count <= 65536) {
        r->linN = lt->count;
        r->lin = xalloc(2 * (size_t)r->linN);
        for (uint32_t i = 0; i < r->linN; i++) r->lin[i] = (uint16_t)ifd_int(d, 50712, i, 0);
    }

    r->tiled = ifd_find(d, 324) != NULL;
    if (r->tiled) {
        r->segw = ifd_int(d, 322, 0, 0);
        r->segh = ifd_int(d, 323, 0, 0);
    } else {
        r->segw = r->w;
        r->segh = ifd_int(d, 278, 0, r->h);
        if (r->segh > r->h) r->segh = r->h;
    }
    if (!r->segw || !r->segh) die("Invalid data layout");
    Entry *so = ifd_find(d, r->tiled ? 324 : 273);
    r->nseg = ((r->w + r->segw - 1) / r->segw) * ((r->h + r->segh - 1) / r->segh);
    if (!so || so->count != r->nseg) die("Invalid data layout");

    // DefaultCrop is relative to the ActiveArea
    uint32_t at = ifd_int(d, 50829, 0, 0), al = ifd_int(d, 50829, 1, 0);
    r->cx = al + ifd_int(d, 50719, 0, 0);
    r->cy = at + ifd_int(d, 50719, 1, 0);
    r->cw = ifd_int(d, 50720, 0, r->w);
    r->ch = ifd_int(d, 50720, 1, r->h);
    if (r->cx >= r->w || r->cy >= r->h) die("Invalid image crop");
    if (r->cw > r->w - r->cx) r->cw = r->w - r->cx;
    if (r->ch > r->h - r->cy) r->ch = r->h - r->cy;
}

// Calls fn for every image row of every segment.
typedef void (*RowFn)(void *ctx, uint8_t *px, uint32_t x, uint32_t y, uint32_t n);
static void raw_rows(Ifd *d, const Raw *r, RowFn fn, void *ctx) {
    uint32_t across = (r->w + r->segw - 1) / r->segw;
    for (uint32_t s = 0; s < r->nseg; s++) {
        uint32_t x0 = s % across * r->segw, y0 = s / across * r->segh;
        uint32_t n = r->w - x0 < r->segw ? r->w - x0 : r->segw;
        size_t off = ifd_int(d, r->tiled ? 324 : 273, s, 0), stride = 2 * (size_t)r->segw * r->spp;
        for (uint32_t y = y0; y < y0 + r->segh && y < r->h; y++) {
            size_t o = off + stride * (y - y0);
            need(o, 2 * (size_t)n * r->spp);
            fn(ctx, F + o, x0, y, n);
        }
    }
}

static int chan(const Raw *r, uint32_t x, uint32_t y, uint32_t s) {
    return r->spp == 3 ? (int)s : r->cfa[(y % r->cfah) * r->cfaw + x % r->cfaw];
}
// The black level grid starts at the ActiveArea, which is aligned to the mosaic pattern.
static double black_at(const Raw *r, uint32_t x, uint32_t y, uint32_t s) {
    return r->black[((y % r->bh) * r->bw + x % r->bw) * r->spp + s];
}
static double sample(const Raw *r, uint32_t v) {
    if (!r->lin) return v;
    return r->lin[v < r->linN ? v : r->linN - 1];
}

// ---------------------------------------------------------------- analysis

typedef struct { double base[3], gamma[3], wb[3]; } Color;

#define FILM_GAMMA 0.60    // typical contrast of negative film
#define FLOOR (1.0 / 8192) // lowest meaningful transmission

typedef struct {
    const Raw *r;
    uint32_t x0, y0, x1, y1, cell, nx, ny;
    double *sum[3];
    uint32_t *cnt[3];
} Grid;

static void grid_row(void *ctx, uint8_t *p, uint32_t x, uint32_t y, uint32_t n) {
    Grid *g = ctx;
    const Raw *r = g->r;
    if (y < g->y0 || y >= g->y1) return;
    uint32_t cy = (y - g->y0) / g->cell;
    if (cy >= g->ny) return;
    for (uint32_t i = 0; i < n; i++) {
        uint32_t px = x + i;
        if (px < g->x0) continue;
        uint32_t cx = (px - g->x0) / g->cell;
        if (cx >= g->nx) break;
        for (uint32_t s = 0; s < r->spp; s++) {
            const uint8_t *q = p + 2 * (i * r->spp + s);
            int c = chan(r, px, y, s);
            double b = black_at(r, px, y, s);
            g->sum[c][cy * g->nx + cx] += (sample(r, q[0] | q[1] << 8) - b) / (r->white[r->spp == 3 ? s : 0] - b);
            g->cnt[c][cy * g->nx + cx]++;
        }
    }
}

static int cmp(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}
static double pct(const double *v, uint32_t n, double p) {
    double f = p * (n - 1);
    uint32_t i = (uint32_t)f;
    return i + 1 < n ? v[i] + (v[i + 1] - v[i]) * (f - i) : v[n - 1];
}
static double clampd(double v, double lo, double hi) { return v < lo ? lo : v > hi ? hi : v; }

// Averages of small cells, so grain, noise and dust carry no weight.
static uint32_t measure(Ifd *d, const Raw *r, const double crop[4], double *t[3]) {
    Grid g = {.r = r};
    g.x0 = r->cx + (uint32_t)(crop[0] * r->cw);
    g.x1 = r->cx + (uint32_t)(crop[2] * r->cw);
    g.y0 = r->cy + (uint32_t)(crop[1] * r->ch);
    g.y1 = r->cy + (uint32_t)(crop[3] * r->ch);
    uint32_t shorter = g.x1 - g.x0 < g.y1 - g.y0 ? g.x1 - g.x0 : g.y1 - g.y0;
    g.cell = shorter / 250;
    if (g.cell < 6) g.cell = 6;
    g.nx = (g.x1 - g.x0) / g.cell;
    g.ny = (g.y1 - g.y0) / g.cell;
    if (g.nx < 8 || g.ny < 8) die("Analysis area is too small");
    uint32_t N = g.nx * g.ny;
    for (int c = 0; c < 3; c++) {
        g.sum[c] = xalloc(N * sizeof(double));
        g.cnt[c] = xalloc(N * sizeof(uint32_t));
    }
    raw_rows(d, r, grid_row, &g);
    for (int c = 0; c < 3; c++) {
        for (uint32_t i = 0; i < N; i++) {
            if (!g.cnt[c][i]) die("Color channel without data");
            g.sum[c][i] = clampd(g.sum[c][i] / g.cnt[c][i], FLOOR, 1);
        }
        free(g.cnt[c]);
        t[c] = g.sum[c];
    }
    return N;
}

static double expose(double t, double base, double gamma) { return pow(base / t, 1 / gamma) - 1; }

static Color analyze_color(double *t[3], uint32_t N, int bw) {
    Color k;
    double range[3];
    double *s = xalloc(N * sizeof(double));
    for (int c = 0; c < 3; c++) {
        memcpy(s, t[c], N * sizeof(double));
        qsort(s, N, sizeof(double), cmp);
        k.base[c] = pct(s, N, 0.998);
        range[c] = log10(k.base[c] / pct(s, N, 0.005));
    }
    for (int c = 0; c < 3; c++) {
        // The dye layers differ in contrast: match their density range to green.
        double rel = range[1] > 0.05 ? range[c] / range[1] : 1;
        k.gamma[c] = FILM_GAMMA * (bw ? 1 : clampd(rel, 0.70, 1.45));
    }
    // White balance: average of neutral highlights and gray world over the midtones.
    double hi[3], mid[3];
    for (int c = 0; c < 3; c++) {
        for (uint32_t i = 0; i < N; i++) s[i] = fmax(expose(t[c][i], k.base[c], k.gamma[c]), 0);
        qsort(s, N, sizeof(double), cmp);
        hi[c] = pct(s, N, 0.99);
        double acc = 0; uint32_t cnt = 0;
        for (uint32_t i = N / 4; i < N - N / 10; i++) { acc += log(s[i] + 0.05); cnt++; }
        mid[c] = exp(acc / cnt);
    }
    for (int c = 0; c < 3; c++) k.wb[c] = sqrt(hi[1] / hi[c] * mid[1] / mid[c]);
    free(s);
    return k;
}

// ---------------------------------------------------------------- inversion

#define PEDESTAL 1024.0

typedef struct { const Raw *r; uint16_t *lut[64 * 3]; uint32_t pw, ph; } Inv;

static void inv_row(void *ctx, uint8_t *p, uint32_t x, uint32_t y, uint32_t n) {
    Inv *v = ctx;
    uint32_t spp = v->r->spp;
    for (uint32_t i = 0; i < n; i++)
        for (uint32_t s = 0; s < spp; s++) {
            uint8_t *q = p + 2 * (i * spp + s);
            const uint16_t *l = v->lut[((y % v->ph) * v->pw + (x + i) % v->pw) * spp + s];
            wr16(q, l[q[0] | q[1] << 8]);
        }
}

static uint32_t lcm(uint32_t a, uint32_t b) {
    uint32_t x = a, y = b;
    while (y) { uint32_t t = x % y; x = y; y = t; }
    return a / x * b;
}

static void invert_pixels(Ifd *d, const Raw *r, const Color *k, double scale) {
    Inv v = {.r = r, .pw = lcm(r->cfaw, r->bw), .ph = lcm(r->cfah, r->bh)};
    if (v.pw * v.ph > 64) die("Unsupported sensor pattern");
    for (uint32_t y = 0; y < v.ph; y++)
        for (uint32_t x = 0; x < v.pw; x++)
            for (uint32_t s = 0; s < r->spp; s++) {
                uint16_t *l = xalloc(65536 * 2);
                int c = chan(r, x, y, s);
                double b = black_at(r, x, y, s), w = r->white[r->spp == 3 ? s : 0];
                for (uint32_t i = 0; i < 65536; i++) {
                    double t = clampd((sample(r, i) - b) / (w - b), FLOOR, 1);
                    double e = expose(t, k->base[c], k->gamma[c]) * k->wb[c] * scale;
                    l[i] = (uint16_t)lround(clampd(PEDESTAL + e * (65535 - PEDESTAL), 0, 65535));
                }
                v.lut[(y * v.pw + x) * r->spp + s] = l;
            }
    raw_rows(d, r, inv_row, &v);
}

// ---------------------------------------------------------------- main

static void load(const char *path) {
    FILE *f = open_file(path, "rb");
    if (!f) die("Cannot open the input file");
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (n < 16) die("Damaged DNG file");
    FN = (size_t)n;
    FCAP = FN + (4 << 20);
    F = xalloc(FCAP);
    if (fread(F, 1, FN, f) != FN) die("Read error");
    fclose(f);
    if (memcmp(F, "II*\0", 4)) die("Not a supported DNG (little endian TIFF expected)");
}

int main(int argc, char **argv) {
    argv = utf8_args(argv);
    int invert = argc > 1 && !strcmp(argv[1], "invert");
    if (argc < 3 + invert || (!invert && strcmp(argv[1], "analyze"))) {
        fprintf(stderr, "Usage: neginvert analyze IN.dng | invert IN.dng OUT.dng "
                        "[--crop L T R B] [--color ...] [--bw] [--orientation N]\n");
        return 2;
    }
    double crop[4] = {0.1, 0.1, 0.9, 0.9};
    int bw = 0, orientation = 0, have_color = 0;
    Color k;
    for (int i = 3 + invert; i < argc; i++) {
        if (!strcmp(argv[i], "--bw")) bw = 1;
        else if (!strcmp(argv[i], "--crop") && i + 4 < argc) {
            for (int j = 0; j < 4; j++) crop[j] = clampd(atof(argv[++i]), 0, 1);
            if (crop[2] <= crop[0] || crop[3] <= crop[1]) die("Invalid analysis area");
        } else if (!strcmp(argv[i], "--orientation") && i + 1 < argc) {
            orientation = atoi(argv[++i]);
            if (orientation < 1 || orientation > 8) die("Invalid orientation");
        } else if (!strcmp(argv[i], "--color") && i + 1 < argc) {
            char *s = argv[++i];
            double tmp[9];
            for (int j = 0; j < 9; j++) {
                char *end;
                tmp[j] = strtod(s, &end);
                if (end == s || !(tmp[j] > 0)) die("Invalid color parameters");
                s = *end ? end + 1 : end;
            }
            for (int j = 0; j < 3; j++) { k.base[j] = tmp[j]; k.gamma[j] = tmp[3 + j]; k.wb[j] = tmp[6 + j]; }
            have_color = 1;
        } else die("Unknown option");
    }

    load(argv[2]);
    static Ifd root, sub;
    ifd_load(&root, rd32(4));

    // Find the main image: IFD0 itself or one of the SubIFDs
    Ifd *img = NULL;
    uint32_t subIndex = 0;
    Entry *se = ifd_find(&root, 330);
    uint32_t p0 = ifd_int(&root, 262, 0, 0);
    if (ifd_int(&root, 254, 0, 0) == 0 && (p0 == 32803 || p0 == 34892)) img = &root;
    for (uint32_t i = 0; !img && se && i < se->count; i++) {
        ifd_load(&sub, ifd_int(&root, 330, i, 0));
        uint32_t p = ifd_int(&sub, 262, 0, 0);
        if (ifd_int(&sub, 254, 0, 0) == 0 && (p == 32803 || p == 34892)) { img = &sub; subIndex = i; }
    }
    if (!img) die("No raw data found");

    Raw r;
    raw_open(&r, img);
    double *t[3];
    uint32_t N = measure(img, &r, crop, t);
    if (!have_color) k = analyze_color(t, N, bw);

    if (!invert) {
        printf("%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f\n", k.base[0], k.base[1], k.base[2],
               k.gamma[0], k.gamma[1], k.gamma[2], k.wb[0], k.wb[1], k.wb[2]);
        return 0;
    }

    // Brightness: highlights with headroom below white, midtones via BaselineExposure.
    double *lum = xalloc(N * sizeof(double)), *peak = xalloc(N * sizeof(double));
    for (uint32_t i = 0; i < N; i++) {
        double e[3];
        for (int c = 0; c < 3; c++) e[c] = fmax(expose(t[c][i], k.base[c], k.gamma[c]) * k.wb[c], 0);
        lum[i] = 0.25 * e[0] + 0.6 * e[1] + 0.15 * e[2];
        peak[i] = fmax(e[0], fmax(e[1], e[2]));
    }
    qsort(lum, N, sizeof(double), cmp);
    qsort(peak, N, sizeof(double), cmp);
    double hi = fmax(pct(peak, N, 0.999), 0.05);
    double scale = 0.5 / hi;                                   // one stop of headroom
    double mid = fmax(pct(lum, N, 0.5) * scale, 1e-4);
    double ev = clampd(log2(0.14 / mid), 0, 3);                // midtones to middle gray ...
    ev = fmin(ev, log2(1.2 / fmax(pct(lum, N, 0.98) * scale, 1e-4))); // ... without sacrificing highlights

    invert_pixels(img, &r, &k, scale);

    // Raw data description: linear, one shared black level, full 16-bit range
    static const int img_drop[] = {50712, 50713, 50715, 50716, 51041, 51009, 51022, 50733, 0};
    for (int i = 0; img_drop[i]; i++) ifd_remove(img, img_drop[i]);
    uint8_t rep[4] = {1, 0, 1, 0}, blk[6], wht[6];
    for (int i = 0; i < 3; i++) { wr16(blk + 2 * i, (uint32_t)PEDESTAL); wr16(wht + 2 * i, 65535); }
    ifd_set(img, 50713, 3, 2, rep);
    ifd_set(img, 50714, 3, r.spp, blk);
    ifd_set(img, 50717, 3, r.spp, wht);

    // Camera profile, noise profile, checksums and old develop settings no longer apply.
    static const int root_drop[] = {700, 50722, 50723, 50724, 50725, 50726, 50727, 50729, 50740, 50779, 50781,
        50931, 50932, 50933, 50937, 50938, 50939, 50940, 50941, 50942, 50964, 50965, 50966, 50967, 50968,
        50969, 50970, 50971, 50972, 50981, 50982, 51041, 51107, 51108, 51109, 51110, 51111, 51125, 0};
    for (int i = 0; root_drop[i]; i++) ifd_remove(&root, root_drop[i]);

    // The channels are now balanced to neutral: "camera space" = linear RGB with D65.
    static const double xyz2rgb[9] = {3.2404542, -1.5371385, -0.4985314, -0.9692660, 1.8760108, 0.0415560,
                                      0.0556434, -0.2040259, 1.0572252};
    static const double one[3] = {1, 1, 1};
    set_ratio(&root, 50721, 1, 9, xyz2rgb);
    set_ratio(&root, 50728, 0, 3, one);
    set_short(&root, 50778, 21);
    set_ratio(&root, 50730, 1, 1, &ev);
    set_ascii(&root, 50708, "NegativeInverter Positive");
    set_ascii(&root, 50936, "Negative Inverter");
    if (orientation) set_short(&root, 274, (uint32_t)orientation);

    if (img == &sub) {
        uint32_t at = ifd_store(&sub);
        if (se->count == 1) { se = ifd_find(&root, 330); wr32(se->val, at); }
        else {
            se = ifd_find(&root, 330);
            wr32(F + (se->val[0] | se->val[1] << 8 | se->val[2] << 16 | (uint32_t)se->val[3] << 24) + 4 * subIndex, at);
        }
    }
    uint32_t at = ifd_store(&root);
    wr32(F + 4, at);

    FILE *f = open_file(argv[3], "wb");
    if (!f) die("Cannot create the output file");
    if (fwrite(F, 1, FN, f) != FN || fclose(f)) { remove_file(argv[3]); die("Write error (disk full?)"); }
    fprintf(stderr, "ev=%.2f scale=%.5f base=%.3f,%.3f,%.3f gamma=%.2f,%.2f,%.2f wb=%.2f,%.2f,%.2f\n", ev, scale,
            k.base[0], k.base[1], k.base[2], k.gamma[0], k.gamma[1], k.gamma[2], k.wb[0], k.wb[1], k.wb[2]);
    return 0;
}
