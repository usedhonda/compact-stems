#include "CSpectral.h"
#include <Accelerate/Accelerate.h>
#include <stdlib.h>
#include <string.h>

// Fourth stem = mix - (vocals + drums + bass). The synthesis drops the Nyquist bin, so drop it from the mix too.
int csFinishResidual(const float *original, int n, float *pcm) {
    enum { width = 4096, hop = 1024, leftPad = width-hop };
    int frames = (n+hop-1)/hop+3;
    frames += frames%2;
    const int padded=(frames-1)*hop+width;
    float *work=calloc((size_t)padded*2,sizeof(float));
    if (!work) return -1;
    float *envelope=work, *removed=work+padded;
    float window[width], signedWindow[width], square[width];
    vDSP_hann_window(window,width,0);
    vDSP_vsq(window,1,square,1,width);
    for (int k=0;k<width;k++) signedWindow[k] = k%2 ? -window[k] : window[k];
    for (int frame=0;frame<frames;frame++) {
        float *dst=envelope+frame*hop;
        vDSP_vadd(dst,1,square,1,dst,1,width);
    }
    for (int ch=0;ch<2;ch++) {
        const float *input=original+ch*n;
        memset(removed,0,(size_t)padded*sizeof(float));
        for (int frame=0;frame<frames;frame++) {
            const int start=frame*hop-leftPad;
            const int first=start<0 ? -start : 0;
            const int end=n-start<width ? n-start : width;
            if (end<=first) continue;
            float nyquist=0;
            vDSP_dotpr(input+start+first,1,signedWindow+first,1,&nyquist,end-first);
            nyquist/=width;
            float *dst=removed+frame*hop;
            vDSP_vsma(signedWindow,1,&nyquist,dst,1,dst,1,width);
        }
        for (int k=0;k<n;k++) {
            const int i=ch*n+k;
            const float matched=input[k]-removed[leftPad+k]/envelope[leftPad+k];
            pcm[6*n+i]=matched-(pcm[i]+pcm[2*n+i]+pcm[4*n+i]);
        }
    }
    free(work);
    return 0;
}
