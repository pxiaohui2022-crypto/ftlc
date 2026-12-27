// Compile with -mavx512f. Run on an AVX-512F machine.
#include <immintrin.h>
#include <initializer_list>

int main() {
    alignas(64) double d[8], sd[8], md[8], zd[8];
    alignas(64) float f[16], sf[16], mf[16], zf[16];
    alignas(64) long long di[8];
    alignas(64) int fi[16];
    for (int i = 0; i < 8; ++i) {
        d[i] = i + 1;
        sd[i] = -d[i];
        di[i] = 15 - i;
    }
    for (int i = 0; i < 16; ++i) {
        f[i] = i + 1;
        sf[i] = -f[i];
        fi[i] = 3 * i + 1;
    }
    for (unsigned k : {0u, 0xffffu, 0xa55au, 0x8181u}) {
        __m512i idx = _mm512_loadu_si512(di);
        __m512d a = _mm512_loadu_pd(d);
        _mm512_storeu_pd(md, _mm512_mask_permutexvar_pd(_mm512_loadu_pd(sd), (__mmask8)k, idx, a));
        _mm512_storeu_pd(zd, _mm512_maskz_permutexvar_pd((__mmask8)k, idx, a));
        for (int i = 0; i < 8; ++i) {
            double v = d[di[i] & 7];
            bool on = (k >> i) & 1;
            if (md[i] != (on ? v : sd[i]) || zd[i] != (on ? v : 0.0)) return 1;
        }
        idx = _mm512_loadu_si512(fi);
        __m512 b = _mm512_loadu_ps(f);
        _mm512_storeu_ps(mf, _mm512_mask_permutexvar_ps(_mm512_loadu_ps(sf), (__mmask16)k, idx, b));
        _mm512_storeu_ps(zf, _mm512_maskz_permutexvar_ps((__mmask16)k, idx, b));
        for (int i = 0; i < 16; ++i) {
            float v = f[fi[i] & 15];
            bool on = (k >> i) & 1;
            if (mf[i] != (on ? v : sf[i]) || zf[i] != (on ? v : 0.0f)) return 2;
        }
    }
}
