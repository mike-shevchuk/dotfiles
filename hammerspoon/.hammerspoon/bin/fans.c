// fans — print each fan's "actual min max" RPM, one line per fan, read from the SMC (no sudo).
// build: clang -O2 -framework IOKit -o fans fans.c   (sysmonitor builds it on first run)
#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include <string.h>

typedef struct {
  uint32_t key;
  struct { uint8_t major, minor, build, reserved; uint16_t release; } vers;
  struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } pLimit;
  struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } keyInfo;
  uint8_t result, status, data8;
  uint32_t data32;
  uint8_t bytes[32];
} SMCParam;

static io_connect_t conn;

static uint32_t k4(const char *s) { return (uint32_t)s[0] << 24 | (uint32_t)s[1] << 16 | (uint32_t)s[2] << 8 | (uint32_t)s[3]; }

static int call(SMCParam *in, SMCParam *out) {
  size_t n = sizeof(SMCParam);
  return IOConnectCallStructMethod(conn, 2, in, sizeof(SMCParam), out, &n);
}

// a key's value as a number: Apple Silicon fans are "flt " (float32 LE), Intel ones "fpe2" (14.2 fixed BE)
static double readKey(const char *key) {
  SMCParam in = {0}, out = {0};
  in.key = k4(key);
  in.data8 = 9; // read key info
  if (call(&in, &out) || out.result) return -1;
  uint32_t size = out.keyInfo.dataSize, type = out.keyInfo.dataType;
  in.keyInfo.dataSize = size;
  in.data8 = 5; // read bytes
  memset(&out, 0, sizeof out);
  if (call(&in, &out) || out.result) return -1;
  if (type == k4("flt ") && size == 4) { float f; memcpy(&f, out.bytes, 4); return f; }
  if (type == k4("fpe2") && size == 2) return ((out.bytes[0] << 8) | out.bytes[1]) / 4.0;
  if (size == 1) return out.bytes[0];
  return -1;
}

int main(void) {
  io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
  if (!svc || IOServiceOpen(svc, mach_task_self(), 0, &conn)) return 1;
  int n = (int)readKey("FNum");
  for (int i = 0; i < n; i++) {
    char a[5], mn[5], mx[5];
    snprintf(a, 5, "F%dAc", i); snprintf(mn, 5, "F%dMn", i); snprintf(mx, 5, "F%dMx", i);
    printf("%.0f %.0f %.0f\n", readKey(a), readKey(mn), readKey(mx));
  }
  IOServiceClose(conn);
  return 0;
}
