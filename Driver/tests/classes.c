#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <unistd.h>
static OSStatus pc(AudioServerPlugInHostRef h, AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress* a) { (void)h; (void)o; (void)n; (void)a; return 0; }
static OSStatus cp(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef* d) { (void)h; (void)k; *d = NULL; return 0; }
static OSStatus wr(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef d) { (void)h; (void)k; (void)d; return 0; }
static OSStatus dl(AudioServerPlugInHostRef h, CFStringRef k) { (void)h; (void)k; return 0; }
static OSStatus rq(AudioServerPlugInHostRef h, AudioObjectID d, UInt64 a, void* i) { (void)h; (void)d; (void)a; (void)i; return 0; }
static AudioServerPlugInHostInterface host = { pc, cp, wr, dl, rq };
static void fourcc(UInt32 v, char* out) { for (int i = 0; i < 4; i++) out[i] = (char)((v >> (24 - 8 * i)) & 0xff); out[4] = 0; }
int main(void) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8*)"SoundMaxxing.driver", 19, true);
    CFPlugInRef p = CFPlugInCreate(NULL, url);
    CFArrayRef f = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, p);
    IUnknownVTbl** u = (IUnknownVTbl**)CFPlugInInstanceCreate(NULL, (CFUUIDRef)CFArrayGetValueAtIndex(f, 0), kAudioServerPlugInTypeUUID);
    AudioServerPlugInDriverRef d = NULL;
    (*u)->QueryInterface(u, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (LPVOID*)&d);
    (*d)->Initialize(d, &host);
    double one = 1; CFNumberRef n = CFNumberCreate(NULL, kCFNumberDoubleType, &one);
    AudioObjectPropertyAddress a = { 'ssac', kAudioObjectPropertyScopeGlobal, 0 };
    (*d)->SetPropertyData(d, 1, 0, &a, 0, NULL, sizeof(n), &n);
    usleep(100000);
    for (AudioObjectID o = 1; o <= 5; o++) {
        UInt32 cls = 0, base = 0, size = 0; char c[5], b[5];
        AudioObjectPropertyAddress ca = { kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal, 0 };
        AudioObjectPropertyAddress ba = { kAudioObjectPropertyBaseClass, kAudioObjectPropertyScopeGlobal, 0 };
        OSStatus s1 = (*d)->GetPropertyData(d, o, 0, &ca, 0, NULL, 4, &size, &cls);
        OSStatus s2 = (*d)->GetPropertyData(d, o, 0, &ba, 0, NULL, 4, &size, &base);
        fourcc(cls, c); fourcc(base, b);
        printf("object %u: class '%s' base '%s' (%d %d)\n", o, c, b, (int)s1, (int)s2);
        // owner and scope/element for controls
        if (o >= 4) {
            UInt32 scope = 0, element = 99; char sc[5];
            AudioObjectPropertyAddress sa = { kAudioControlPropertyScope, kAudioObjectPropertyScopeGlobal, 0 };
            AudioObjectPropertyAddress ea = { kAudioControlPropertyElement, kAudioObjectPropertyScopeGlobal, 0 };
            (*d)->GetPropertyData(d, o, 0, &sa, 0, NULL, 4, &size, &scope);
            (*d)->GetPropertyData(d, o, 0, &ea, 0, NULL, 4, &size, &element);
            fourcc(scope, sc);
            printf("   scope '%s' element %u\n", sc, element);
        }
    }
    return 0;
}
