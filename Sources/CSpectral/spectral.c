#include "CSpectral.h"
#include <Accelerate/Accelerate.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { fftWidth = 4096, fftLog = 12, hop = 1024, bins = 2048, leftPad = fftWidth - hop };

typedef struct {
    FFTSetup fft;
    float window[fftWidth], real[bins], imag[bins], samples[fftWidth];
} NativeFFT;

static int frameCount(int count) {
    int frames = (count + hop - 1) / hop + 3;
    return frames + frames % 2;
}

static NativeFFT *createFFT(void) {
    NativeFFT *dsp = calloc(1, sizeof(*dsp));
    if (dsp == NULL) return NULL;
    dsp->fft = vDSP_create_fftsetup(fftLog, kFFTRadix2);
    if (dsp->fft == NULL) {
        free(dsp);
        return NULL;
    }
    vDSP_hann_window(dsp->window, fftWidth, 0);
    return dsp;
}

static void destroyFFT(NativeFFT *dsp) {
    vDSP_destroy_fftsetup(dsp->fft);
    free(dsp);
}

int csAnalyze(const float *pcm, int count, float *spectral) {
    if (count <= 0 || count > INT_MAX - 8 * fftWidth) return -1;
    NativeFFT *dsp = createFFT();
    if (dsp == NULL) return -1;
    int frames = frameCount(count);
    size_t plane = (size_t)bins * frames;
    DSPSplitComplex complex = {dsp->real, dsp->imag};

    for (int channel = 0; channel < 2; ++channel) {
        const float *source = pcm + (size_t)channel * count;
        float *real = spectral + (size_t)(2 * channel) * plane;
        float *imag = real + plane;
        for (int frame = 0; frame < frames; ++frame) {
            int start = frame * hop - leftPad;
            int first = start < 0 ? -start : 0;
            int end = count - start < fftWidth ? count - start : fftWidth;
            memset(dsp->samples, 0, sizeof(dsp->samples));
            if (end > first) {
                vDSP_vmul(source + (start + first), 1, dsp->window + first, 1,
                          dsp->samples + first, 1, end - first);
            }
            vDSP_ctoz((const DSPComplex *)dsp->samples, 2, &complex, 1, bins);
            vDSP_fft_zrip(dsp->fft, &complex, 1, fftLog, FFT_FORWARD);
            for (int bin = 0; bin < bins; ++bin) {
                const size_t index = (size_t)bin * frames + frame;
                // zrip doubles the ordinary forward DFT and packs Nyquist into
                // imag[0]. The original model discards Nyquist and DC's imaginary part.
                real[index] = dsp->real[bin] * 0.5f;
                imag[index] = bin == 0 ? 0.0f : dsp->imag[bin] * 0.5f;
            }
        }
    }
    destroyFFT(dsp);
    return frames;
}

// Undo one half-precision plane's padding and turn [bin][frame] into [frame][bin].
static void unpack(const uint16_t *half, size_t rowStride, int rows, int frames, float *scratch, float *out) {
    vImage_Buffer from = {(void *)half, rows, frames, rowStride * sizeof(uint16_t)};
    vImage_Buffer to = {scratch, rows, frames, (size_t)frames * sizeof(float)};
    vImageConvert_Planar16FtoPlanarF(&from, &to, 0);
    vDSP_mtrans(scratch, 1, out, 1, frames, rows);
}

// Gains are [part * 2 + channel][bin][frame]; imaginary gains exist only for the lowest bins.
// Only samples from..<to of each part are written; frames that do not touch them are skipped.
int csSynthesize(const float *spectral, const uint16_t *gains, size_t gainPlane, size_t gainRow,
                         const uint16_t *lowGains, size_t lowPlane, size_t lowRow, int lowBins,
                         int count, int from, int to, float *pcm, int roleCount) {
    if (roleCount < 1 || lowBins < 1 || lowBins > bins || count <= 0 || count > INT_MAX - 8 * fftWidth) return -1;
    if (from < 0 || from > to || to > count) return -1;
    NativeFFT *dsp = createFFT();
    if (dsp == NULL) return -1;
    int frames = frameCount(count);
    int first = from / hop, last = (to + leftPad + hop - 1) / hop;
    if (last > frames) last = frames;
    size_t plane = (size_t)bins * frames;
    size_t padded = (size_t)(frames - 1) * hop + fftWidth;
    float *sums = calloc(padded * 2, sizeof(float));
    float *work = malloc(5 * plane * sizeof(float));
    if (sums == NULL || work == NULL) {
        free(sums);
        free(work);
        destroyFFT(dsp);
        return -1;
    }
    float *envelope = sums + padded;
    float *inputReal = work, *inputImag = work + plane, *gain = work + 2 * plane;
    float *turn = work + 3 * plane, *scratch = work + 4 * plane;
    DSPSplitComplex complex = {dsp->real, dsp->imag};

    float square[fftWidth];
    vDSP_vsq(dsp->window, 1, square, 1, fftWidth);
    for (int frame = 0; frame < frames; ++frame) {
        float *destination = envelope + (size_t)frame * hop;
        vDSP_vadd(destination, 1, square, 1, destination, 1, fftWidth);
    }
    float scale = 1.0f / fftWidth;
    vDSP_vsmul(dsp->window, 1, &scale, square, 1, fftWidth);
    for (int channel = 0; channel < 2; ++channel) {
        const float *source = spectral + (size_t)(2 * channel) * plane;
        vDSP_mtrans(source, 1, inputReal, 1, frames, bins);
        vDSP_mtrans(source + plane, 1, inputImag, 1, frames, bins);
        for (int role = 0; role < roleCount; ++role) {
            memset(sums, 0, padded * sizeof(float));
            size_t index = (size_t)(2 * role + channel);
            unpack(gains + index * gainPlane, gainRow, bins, frames, scratch, gain);
            unpack(lowGains + index * lowPlane, lowRow, lowBins, frames, scratch, turn);
            for (int frame = first; frame < last; ++frame) {
                const float *real = inputReal + (size_t)frame * bins, *imag = inputImag + (size_t)frame * bins;
                const float *g = gain + (size_t)frame * bins, *t = turn + (size_t)frame * lowBins;
                for (int bin = 0; bin < lowBins; ++bin) {
                    dsp->real[bin] = real[bin] * g[bin] - imag[bin] * t[bin];
                    dsp->imag[bin] = real[bin] * t[bin] + imag[bin] * g[bin];
                }
                for (int bin = lowBins; bin < bins; ++bin) {
                    dsp->real[bin] = real[bin] * g[bin];
                    dsp->imag[bin] = imag[bin] * g[bin];
                }
                dsp->imag[0] = 0.0f; // zero-fill the skipped Nyquist bin
                vDSP_fft_zrip(dsp->fft, &complex, 1, fftLog, FFT_INVERSE);
                vDSP_ztoc(&complex, 1, (DSPComplex *)dsp->samples, 2, bins);
                float *destination = sums + (size_t)frame * hop;
                vDSP_vma(dsp->samples, 1, square, 1, destination, 1, destination, 1, fftWidth);
            }
            float *output = pcm + (size_t)(role * 2 + channel) * count;
            vDSP_vdiv(envelope + leftPad + from, 1, sums + leftPad + from, 1, output + from, 1, to - from);
        }
    }
    free(work);
    free(sums);
    destroyFFT(dsp);
    return frames;
}
