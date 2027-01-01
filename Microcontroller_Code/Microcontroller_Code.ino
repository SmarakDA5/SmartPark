#include "Arduino.h"
#include "esp_camera.h"
#include "esp_heap_caps.h"
#include "driver/ledc.h"
#include "LittleFS.h"
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"
#include <math.h>

#include "fast_cnn.h"
#include "secrets.h" // Local only (copied from secrets.h.example)

// AI Thinker ESP32-CAM Camera Pins
#define PWDN_GPIO_NUM  32
#define RESET_GPIO_NUM -1
#define XCLK_GPIO_NUM   0
#define SIOD_GPIO_NUM  26
#define SIOC_GPIO_NUM  27
#define Y9_GPIO_NUM    35
#define Y8_GPIO_NUM    34
#define Y7_GPIO_NUM    39
#define Y6_GPIO_NUM    36
#define Y5_GPIO_NUM    21
#define Y4_GPIO_NUM    19
#define Y3_GPIO_NUM    18
#define Y2_GPIO_NUM     5
#define VSYNC_GPIO_NUM 25
#define HREF_GPIO_NUM  23
#define PCLK_GPIO_NUM  22

// Optional physical recalibration button: momentary switch between GPIO 13 and GND
#define CALIB_BTN_PIN  13
#define FLASH_LED_PIN  4

constexpr int FULL_W = 160, FULL_H = 120;
constexpr int MODEL_W = FAST_CNN_W, MODEL_H = FAST_CNN_H; // 24x24
constexpr int SLOT_BYTES = MODEL_W * MODEL_H;             // 576 B

constexpr int MAX_SLOTS = 16;
constexpr int EXPECTED_SLOTS = 8;
constexpr int MIN_CONFIDENCE = 65;      // Below 65% treated as undefined
constexpr int CONFIRM_FRAMES = 2;       // Consecutive clean frames before commit

constexpr int CLOSE_RADIUS = 1;                // Prevents adjacent bays fusing
constexpr uint8_t CHANGE_MAD_THRESH = 6;       // Min mean pixel delta (0..255) to trigger AI
constexpr uint8_t DEFAULT_FLASH_LEVEL = 48;    // ~19% PWM duty (safe for USB power & exposure)

constexpr unsigned long DB_MIN_INTERVAL_MS  = 500;
constexpr unsigned long WIFI_RETRY_MS       = 15000;
constexpr unsigned long LOG_THROTTLE_MS     = 3000;
constexpr unsigned long BTN_COOLDOWN_MS     = 2000;

constexpr uint8_t CLS_EMPTY     = 0;
constexpr uint8_t CLS_PARKED    = 1;
constexpr uint8_t CLS_UNDEFINED = 2;

struct Point2f { float x, y; };
struct SlotQuadUV { Point2f pTL, dU, dV; };

struct SlotGeom {
  uint16_t x;
  uint16_t y;
  uint16_t w;
  uint16_t h;
  int16_t  ang;
};
static_assert(sizeof(SlotGeom) == 10, "SlotGeom must have no struct padding");

struct SlotCropFP {
  int32_t x0, y0, duX, duY, dvX, dvY;
};

struct SavedSlotFile {
  uint32_t magic;
  uint8_t  count;
  SlotQuadUV quads[MAX_SLOTS];
};
constexpr uint32_t SLOT_FILE_MAGIC = 0x504B3848; // "PK8H" (invalidates old layouts)

struct DbSyncSnapshot {
  uint8_t  mask;
  uint8_t  scanId;
  bool     camOnline;
  bool     hasSlots;
  SlotGeom geom[EXPECTED_SLOTS];
};

QueueHandle_t syncQueue = nullptr;

// Active slot geometry & decision state (owned strictly by Core 1)
static bool fsMounted = false;
int numSlots = 0;
SlotQuadUV slotQuads[MAX_SLOTS];
volatile bool calibRequested = false;
volatile uint8_t flashLevel = 0;

static volatile bool calibBtnFlag = false;

static SlotGeom   cachedGeom[EXPECTED_SLOTS] = {};
static SlotCropFP cachedCrop[EXPECTED_SLOTS] = {};
static uint8_t    currGrays[EXPECTED_SLOTS][SLOT_BYTES];
static uint8_t    prevGrays[EXPECTED_SLOTS][SLOT_BYTES];
static bool       slotCacheValid[EXPECTED_SLOTS] = {};
static int8_t     slotInput[SLOT_BYTES];

bool     hasCandidate      = false;
uint8_t  lastCandidateMask = 0;
SlotGeom lastCandidateGeom[EXPECTED_SLOTS] = {};
uint8_t  stableStreak      = 0;

bool     hasCommitted        = false;
uint8_t  lastCommittedMask   = 0;
uint8_t  lastCommittedScanId = 0;
SlotGeom lastCommittedGeom[EXPECTED_SLOTS] = {};
bool     camOfflineSynced    = false;

// ================= PWM FLASH LED (GPIO 4, ISOLATED FROM CAMERA TIMER) =================
void initFlashPwm() {
  ledc_timer_config_t timerCfg = {};
  timerCfg.speed_mode      = LEDC_LOW_SPEED_MODE;
  timerCfg.duty_resolution = LEDC_TIMER_8_BIT;
  timerCfg.timer_num       = LEDC_TIMER_2; // Isolated from camera LEDC_TIMER_0
  timerCfg.freq_hz         = 5000;
  timerCfg.clk_cfg         = LEDC_AUTO_CLK;
  ledc_timer_config(&timerCfg);

  ledc_channel_config_t chanCfg = {};
  chanCfg.gpio_num   = FLASH_LED_PIN;
  chanCfg.speed_mode = LEDC_LOW_SPEED_MODE;
  chanCfg.channel    = LEDC_CHANNEL_4; // Isolated from camera LEDC_CHANNEL_0
  chanCfg.intr_type  = LEDC_INTR_DISABLE;
  chanCfg.timer_sel  = LEDC_TIMER_2;
  chanCfg.duty       = 0;
  chanCfg.hpoint     = 0;
  ledc_channel_config(&chanCfg);
}

void setFlashLevel(uint8_t level) {
  flashLevel = level;
  ledc_set_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_4, level);
  ledc_update_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_4);
}

// ================= BRIGHT-BAY INTEGRAL-IMAGE DETECTOR (160x120 QQVGA) =================
bool autoDetectSlots(const uint8_t* srcFrame, SlotQuadUV outQuads[MAX_SLOTS], int& outCount) {
  outCount = 0;
  constexpr size_t FRAME_BYTES = (size_t)FULL_W * FULL_H;
  const int IW = FULL_W + 1;

  uint8_t*  detMaskA   = (uint8_t*)heap_caps_malloc(FRAME_BYTES, MALLOC_CAP_SPIRAM);
  uint8_t*  detMaskB   = (uint8_t*)heap_caps_malloc(FRAME_BYTES, MALLOC_CAP_SPIRAM);
  uint8_t*  detVisited = (uint8_t*)heap_caps_malloc(FRAME_BYTES, MALLOC_CAP_SPIRAM);
  uint16_t* detBfsQ    = (uint16_t*)heap_caps_malloc(FRAME_BYTES * sizeof(uint16_t), MALLOC_CAP_SPIRAM);
  uint32_t* detInteg   = (uint32_t*)heap_caps_malloc((size_t)(FULL_W + 1) * (FULL_H + 1) * sizeof(uint32_t), MALLOC_CAP_SPIRAM);

  if (!detMaskA || !detMaskB || !detVisited || !detBfsQ || !detInteg) {
    free(detMaskA); free(detMaskB); free(detVisited); free(detBfsQ); free(detInteg);
    return false;
  }

  // 1. Integral image (161x121 uint32 in PSRAM) for fast 45x45 local-mean threshold
  memset(detInteg, 0, (size_t)IW * sizeof(uint32_t));
  for (int y = 0; y < FULL_H; y++) {
    uint32_t rowSum = 0;
    uint32_t* curRow        = detInteg + (y + 1) * IW;
    const uint32_t* prevRow = detInteg + y * IW;
    const uint8_t* sRow     = srcFrame + y * FULL_W;
    curRow[0] = 0;
    for (int x = 0; x < FULL_W; x++) {
      rowSum += sRow[x];
      curRow[x + 1] = prevRow[x + 1] + rowSum;
    }
  }

  // Bright interior pixels (frame > localMean_45x45 + 10)
  constexpr int R = 22;
  for (int y = 0; y < FULL_H; y++) {
    int ya = (y > R) ? (y - R) : 0;
    int yb = (y + R < FULL_H) ? (y + R) : (FULL_H - 1);
    const uint32_t* rTop = detInteg + ya * IW;
    const uint32_t* rBot = detInteg + (yb + 1) * IW;
    const uint8_t* sRow  = srcFrame + y * FULL_W;
    uint8_t* mRow        = detMaskA + y * FULL_W;
    for (int x = 0; x < FULL_W; x++) {
      int xa = (x > R) ? (x - R) : 0;
      int xb = (x + R < FULL_W) ? (x + R) : (FULL_W - 1);
      uint32_t sum  = rBot[xb + 1] - rTop[xb + 1] - rBot[xa] + rTop[xa];
      uint32_t mean = sum / (uint32_t)((yb - ya + 1) * (xb - xa + 1));
      mRow[x] = (sRow[x] > mean + 10) ? 1 : 0;
    }
  }

  // 2. Erode 3x3 (strips thin outer white borders & road dashes) -> detMaskB
  memset(detMaskB, 0, FRAME_BYTES);
  for (int y = 1; y < FULL_H - 1; y++) {
    for (int x = 1; x < FULL_W - 1; x++) {
      int idx = y * FULL_W + x;
      detMaskB[idx] = detMaskA[idx - FULL_W - 1] & detMaskA[idx - FULL_W] & detMaskA[idx - FULL_W + 1] &
                      detMaskA[idx - 1]          & detMaskA[idx]          & detMaskA[idx + 1] &
                      detMaskA[idx + FULL_W - 1] & detMaskA[idx + FULL_W] & detMaskA[idx + FULL_W + 1];
    }
  }

  // 3. Dilate 5x5 (fuses each bay's 4 X-triangles back into 1 solid bay) -> detMaskA
  memset(detMaskA, 0, FRAME_BYTES);
  for (int y = 2; y < FULL_H - 2; y++) {
    for (int x = 2; x < FULL_W - 2; x++) {
      uint8_t v = 0;
      for (int dy = -2; dy <= 2 && !v; dy++) {
        const uint8_t* row = detMaskB + (y + dy) * FULL_W + x;
        v = row[-2] | row[-1] | row[0] | row[1] | row[2];
      }
      detMaskA[y * FULL_W + x] = v;
    }
  }

  // 4. Connected-component BFS on bright bay islands (detMaskA == 1)
  struct DetCenter { float cx, cy; };
  DetCenter centers[MAX_SLOTS];

  memset(detVisited, 0, FRAME_BYTES);
  for (int y = 2; y < FULL_H - 2; y++) {
    for (int x = 2; x < FULL_W - 2; x++) {
      int start = y * FULL_W + x;
      if (!detMaskA[start] || detVisited[start]) continue;

      int head = 0, tail = 0;
      detVisited[start] = 1;
      detBfsQ[tail++] = (uint16_t)start;

      double sumX = 0, sumY = 0;
      while (head < tail) {
        int cur = detBfsQ[head++];
        int cx = cur % FULL_W, cy = cur / FULL_W;
        sumX += cx; sumY += cy;
        const int nb[4] = { cur - 1, cur + 1, cur - FULL_W, cur + FULL_W };
        for (int k = 0; k < 4; k++) {
          int nxt = nb[k];
          if (nxt < 0 || nxt >= (int)FRAME_BYTES) continue;
          if (detMaskA[nxt] && !detVisited[nxt]) {
            detVisited[nxt] = 1;
            if (tail < (int)FRAME_BYTES) detBfsQ[tail++] = (uint16_t)nxt;
          }
        }
      }

      if (tail < 260 || tail > 1600) continue;

      float mx = (float)(sumX / tail), my = (float)(sumY / tail);
      float sxx = 0, syy = 0, sxy = 0;
      for (int i = 0; i < tail; i++) {
        float dx = (detBfsQ[i] % FULL_W) - mx;
        float dy = (detBfsQ[i] / FULL_W) - my;
        sxx += dx * dx; syy += dy * dy; sxy += dx * dy;
      }

      float theta = 0.5f * atan2f(2.0f * sxy, sxx - syy);
      float ax = cosf(theta), ay = sinf(theta);
      float bx = -ay, by = ax;

      float minU = 1e9f, maxU = -1e9f, minV = 1e9f, maxV = -1e9f;
      for (int i = 0; i < tail; i++) {
        float dx = (detBfsQ[i] % FULL_W) - mx;
        float dy = (detBfsQ[i] / FULL_W) - my;
        float u = dx * ax + dy * ay;
        float v = dx * bx + dy * by;
        if (u < minU) minU = u; if (u > maxU) maxU = u;
        if (v < minV) minV = v; if (v > maxV) maxV = v;
      }

      float lenU = maxU - minU, lenV = maxV - minV;
      float ux, uy, vx, vy, W, L, cU, cV;
      if (lenU > lenV) {
        ux = bx; uy = by; vx = -ax; vy = -ay;
        W = lenV; L = lenU;
        cU = 0.5f * (minV + maxV); cV = -0.5f * (minU + maxU);
      } else {
        ux = ax; uy = ay; vx = bx; vy = by;
        W = lenU; L = lenV;
        cU = 0.5f * (minU + maxU); cV = 0.5f * (minV + maxV);
      }

      float aspect   = L / fmaxf(W, 1.0f);
      float rectFill = (float)tail / fmaxf(W * L, 1.0f);
      if (W < 10.0f || L < 22.0f || L > 58.0f || aspect < 1.35f || aspect > 3.2f || rectFill < 0.62f) continue;

      float bcx = mx + cU * ux + cV * vx;
      float bcy = my + cU * uy + cV * vy;
      float angDeg = atan2f(uy, ux) * (180.0f / 3.14159265f);
      if (angDeg >= 90.0f)      { ux = -ux; uy = -uy; vx = -vx; vy = -vy; }
      else if (angDeg < -90.0f) { ux = -ux; uy = -uy; vx = -vx; vy = -vy; }

      if (outCount < MAX_SLOTS) {
        centers[outCount] = { bcx, bcy };
        float tlx = (bcx - 0.5f * W * ux - 0.5f * L * vx) / FULL_W;
        float tly = (bcy - 0.5f * W * uy - 0.5f * L * vy) / FULL_H;
        outQuads[outCount].pTL = { tlx, tly };
        outQuads[outCount].dU  = { (W * ux / FULL_W) / MODEL_W, (W * uy / FULL_H) / MODEL_W };
        outQuads[outCount].dV  = { (L * vx / FULL_W) / MODEL_H, (L * vy / FULL_H) / MODEL_H };
        outCount++;
      }
    }
  }

  free(detMaskA); free(detMaskB); free(detVisited); free(detBfsQ); free(detInteg);

  // 5. Sort left-to-right columns, then top-to-bottom within each column
  for (int i = 0; i < outCount - 1; i++) {
    for (int j = i + 1; j < outCount; j++) {
      bool swap = (fabsf(centers[i].cx - centers[j].cx) > 22.0f)
                    ? (centers[j].cx < centers[i].cx)
                    : (centers[j].cy < centers[i].cy);
      if (swap) {
        DetCenter tc = centers[i]; centers[i] = centers[j]; centers[j] = tc;
        SlotQuadUV tq = outQuads[i]; outQuads[i] = outQuads[j]; outQuads[j] = tq;
      }
    }
  }
  return outCount == EXPECTED_SLOTS;
}

// ================= LITTLEFS STORAGE =================
bool loadSavedSlots() {
  fsMounted = LittleFS.begin(true);
  if (!fsMounted) return false;
  File f = LittleFS.open("/auto_slots.bin", "r");
  if (!f) return false;
  SavedSlotFile sf;
  bool ok = (f.read((uint8_t*)&sf, sizeof(sf)) == sizeof(sf)) &&
            (sf.magic == SLOT_FILE_MAGIC) && (sf.count == EXPECTED_SLOTS);
  f.close();
  if (ok) {
    numSlots = sf.count;
    memcpy(slotQuads, sf.quads, sizeof(SlotQuadUV) * numSlots);
  }
  return ok;
}

bool saveSlotsToFlashSafe() {
  esp_camera_deinit();
  vTaskDelay(pdMS_TO_TICKS(50));

  if (!fsMounted) {
    fsMounted = LittleFS.begin(true);
    if (!fsMounted) return false;
  }

  SavedSlotFile sf = {};
  sf.magic = SLOT_FILE_MAGIC;
  sf.count = (uint8_t)numSlots;
  memcpy(sf.quads, slotQuads, sizeof(SlotQuadUV) * numSlots);

  File f = LittleFS.open("/auto_slots.bin", "w");
  if (!f) return false;
  size_t written = f.write((const uint8_t*)&sf, sizeof(sf));
  f.close();
  return (written == sizeof(sf));
}

// ================= FIXED-POINT CROPPING, GEOMETRY CACHE & CAMERA INIT =================
void getSlotGeometry(const SlotQuadUV& q, SlotGeom& out) {
  float cx = q.pTL.x + 0.5f * MODEL_W * q.dU.x + 0.5f * MODEL_H * q.dV.x;
  float cy = q.pTL.y + 0.5f * MODEL_W * q.dU.y + 0.5f * MODEL_H * q.dV.y;

  float uxPx = MODEL_W * q.dU.x * FULL_W;
  float uyPx = MODEL_W * q.dU.y * FULL_H;
  float vxPx = MODEL_H * q.dV.x * FULL_W;
  float vyPx = MODEL_H * q.dV.y * FULL_H;

  float wNorm = hypotf(uxPx, uyPx) / (float)FULL_W;
  float hNorm = hypotf(vxPx, vyPx) / (float)FULL_W;
  float angDeg = atan2f(uyPx, uxPx) * (180.0f / 3.14159265f);

  out.x   = (uint16_t)constrain((int)roundf(cx * 1000.0f), 0, 1000);
  out.y   = (uint16_t)constrain((int)roundf(cy * 1000.0f), 0, 1000);
  out.w   = (uint16_t)constrain((int)roundf(wNorm * 1000.0f), 1, 1000);
  out.h   = (uint16_t)constrain((int)roundf(hNorm * 1000.0f), 1, 1000);
  out.ang = (int16_t)constrain((int)roundf(angDeg), -180, 180);
}

void rebuildSlotCaches() {
  for (int i = 0; i < EXPECTED_SLOTS; i++) {
    const SlotQuadUV& q = slotQuads[i];
    getSlotGeometry(q, cachedGeom[i]);

    float startX = (q.pTL.x + 0.5f * q.dU.x + 0.5f * q.dV.x) * FULL_W;
    float startY = (q.pTL.y + 0.5f * q.dU.y + 0.5f * q.dV.y) * FULL_H;
    cachedCrop[i].x0  = (int32_t)lroundf(startX * 65536.0f);
    cachedCrop[i].y0  = (int32_t)lroundf(startY * 65536.0f);
    cachedCrop[i].duX = (int32_t)lroundf(q.dU.x * FULL_W * 65536.0f);
    cachedCrop[i].duY = (int32_t)lroundf(q.dU.y * FULL_H * 65536.0f);
    cachedCrop[i].dvX = (int32_t)lroundf(q.dV.x * FULL_W * 65536.0f);
    cachedCrop[i].dvY = (int32_t)lroundf(q.dV.y * FULL_H * 65536.0f);
  }
  memset(slotCacheValid, 0, sizeof(slotCacheValid));
}

void cropSlotFastGray(const uint8_t* frame, const SlotCropFP& fp, uint8_t* dst) {
  int32_t rowX = fp.x0;
  int32_t rowY = fp.y0;
  for (int dy = 0; dy < MODEL_H; dy++) {
    int32_t px = rowX;
    int32_t py = rowY;
    for (int dx = 0; dx < MODEL_W; dx++) {
      int sx = px >> 16;
      int sy = py >> 16;
      if (sx < 0) sx = 0; else if (sx >= FULL_W) sx = FULL_W - 1;
      if (sy < 0) sy = 0; else if (sy >= FULL_H) sy = FULL_H - 1;
      *dst++ = frame[sy * FULL_W + sx];
      px += fp.duX;
      py += fp.duY;
    }
    rowX += fp.dvX;
    rowY += fp.dvY;
  }
}

bool initCameraWithRetry() {
  camera_config_t config = {};
  config.ledc_channel = LEDC_CHANNEL_0; config.ledc_timer = LEDC_TIMER_0;
  config.pin_d0 = Y2_GPIO_NUM;   config.pin_d1 = Y3_GPIO_NUM;
  config.pin_d2 = Y4_GPIO_NUM;   config.pin_d3 = Y5_GPIO_NUM;
  config.pin_d4 = Y6_GPIO_NUM;   config.pin_d5 = Y7_GPIO_NUM;
  config.pin_d6 = Y8_GPIO_NUM;   config.pin_d7 = Y9_GPIO_NUM;
  config.pin_xclk = XCLK_GPIO_NUM; config.pin_pclk = PCLK_GPIO_NUM;
  config.pin_vsync = VSYNC_GPIO_NUM; config.pin_href = HREF_GPIO_NUM;
  config.pin_sccb_sda = SIOD_GPIO_NUM; config.pin_sccb_scl = SIOC_GPIO_NUM;
  config.pin_pwdn = PWDN_GPIO_NUM; config.pin_reset = RESET_GPIO_NUM;
  config.xclk_freq_hz = 12000000;
  config.pixel_format = PIXFORMAT_GRAYSCALE;
  config.frame_size   = FRAMESIZE_QQVGA;
  config.fb_count     = 2;
  config.fb_location  = CAMERA_FB_IN_PSRAM;
  config.grab_mode    = CAMERA_GRAB_LATEST;

  for (int attempt = 0; attempt < 3; attempt++) {
    if (esp_camera_init(&config) == ESP_OK) {
      for (int w = 0; w < 6; w++) {
        camera_fb_t* warm = esp_camera_fb_get();
        if (warm) esp_camera_fb_return(warm);
        vTaskDelay(pdMS_TO_TICKS(50));
      }
      return true;
    }
    esp_camera_deinit();
    vTaskDelay(pdMS_TO_TICKS(400));
  }
  return false;
}

// ================= DECISION ENGINE (3 RULES + CONFIRM) =================
void queueNeonSync(uint8_t mask, uint8_t scanId, bool online,
                   bool hasSlots, const SlotGeom* geom) {
  if (!ENABLE_NEON || !syncQueue) return;
  DbSyncSnapshot snap = {};
  snap.mask      = mask;
  snap.scanId    = scanId;
  snap.camOnline = online;
  snap.hasSlots  = hasSlots;
  if (hasSlots && geom) {
    memcpy(snap.geom, geom, sizeof(snap.geom));
  }
  xQueueOverwrite(syncQueue, &snap);
}

void markCamOffline(const char* reason) {
  hasCandidate = false;
  stableStreak = 0;
  if (!camOfflineSynced) {
    camOfflineSynced = true;
    Serial.printf("[%s] Camera offline (%s) — syncing status\n", DEVICE_ID, reason);
    queueNeonSync(lastCommittedMask, lastCommittedScanId, false, hasCommitted,
                  hasCommitted ? lastCommittedGeom : nullptr);
  }
}

void evaluateAndCommit(uint8_t scanId, int n, const uint8_t* states,
                       const uint8_t* confs, const SlotGeom* geom) {
  // RULE 1: Discard entire update if slot count is not exactly 8
  if (n != EXPECTED_SLOTS) {
    hasCandidate = false;
    stableStreak = 0;
    return;
  }

  // RULE 2: Discard entire update if ANY slot is undefined or below confidence floor
  uint8_t candidateMask = 0;
  for (int i = 0; i < EXPECTED_SLOTS; i++) {
    if ((states[i] != CLS_EMPTY && states[i] != CLS_PARKED) ||
        confs[i] < MIN_CONFIDENCE) {
      hasCandidate = false;
      stableStreak = 0;
      return;
    }
    if (states[i] == CLS_PARKED) {
      candidateMask |= (1U << i);
    }
  }

  // RULE 3: Anti-infinite-write gate — discard if both mask AND geometry match last commit
  bool sameAsCommitted = hasCommitted &&
                         (candidateMask == lastCommittedMask) &&
                         (memcmp(geom, lastCommittedGeom, sizeof(lastCommittedGeom)) == 0);
  if (sameAsCommitted) {
    if (camOfflineSynced) {
      camOfflineSynced = false;
      lastCommittedScanId = scanId;
      Serial.printf("[%s] Camera recovered (state unchanged) — syncing online status\n", DEVICE_ID);
      queueNeonSync(lastCommittedMask, scanId, true, true, lastCommittedGeom);
    }
    hasCandidate = false;
    stableStreak = 0;
    return;
  }

  // Confirm across CONFIRM_FRAMES consecutive clean frames
  bool sameAsCandidate = hasCandidate &&
                         (candidateMask == lastCandidateMask) &&
                         (memcmp(geom, lastCandidateGeom, sizeof(lastCandidateGeom)) == 0);
  if (sameAsCandidate) {
    stableStreak++;
  } else {
    lastCandidateMask = candidateMask;
    memcpy(lastCandidateGeom, geom, sizeof(lastCandidateGeom));
    hasCandidate = true;
    stableStreak = 1;
  }
  if (stableStreak < CONFIRM_FRAMES) return;

  // COMMIT TO LOCAL STATE & QUEUE SERVER SYNC ON CORE 0
  lastCommittedMask   = candidateMask;
  lastCommittedScanId = scanId;
  memcpy(lastCommittedGeom, geom, sizeof(lastCommittedGeom));
  hasCommitted     = true;
  camOfflineSynced = false;
  hasCandidate     = false;
  stableStreak     = 0;

  int parkedCount = 0;
  Serial.printf("[COMMIT] %s (%s @ %.6f, %.6f) | Scan %u | Mask=0x%02X | Free SRAM=%u B\n",
                DEVICE_ID, DEVICE_LOCATION, DEVICE_LAT, DEVICE_LNG,
                scanId, lastCommittedMask,
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
  for (int i = 0; i < EXPECTED_SLOTS; i++) {
    bool occ = ((lastCommittedMask >> i) & 1U) != 0;
    if (occ) parkedCount++;
    const SlotGeom& g = lastCommittedGeom[i];
    Serial.printf("  S%d=%s (%u%%) @(%.3f,%.3f) %.3fx%.3f %ddeg\n",
                  i, occ ? "PARKED" : "EMPTY ", confs[i],
                  g.x / 1000.0f, g.y / 1000.0f,
                  g.w / 1000.0f, g.h / 1000.0f, (int)g.ang);
  }
  Serial.printf("  Total Parked: %d / %d\n", parkedCount, EXPECTED_SLOTS);

  queueNeonSync(lastCommittedMask, scanId, true, true, lastCommittedGeom);
}

// ================= CORE 1: DIRECT CAPTURE + CHANGE-GATED AI + 3-RULE GATE =================
void pollCalibTriggers() {
  static char cmdBuf[24];
  static uint8_t cmdPos = 0;
  while (Serial.available()) {
    char ch = (char)Serial.read();
    if (ch == '\n' || ch == '\r') {
      cmdBuf[cmdPos] = '\0';
      if (strstr(cmdBuf, "CALIB") != nullptr) {
        calibRequested = true;
        Serial.printf("[%s] Recalibration requested via Serial\n", DEVICE_ID);
      } else if (strncmp(cmdBuf, "FLASH", 5) == 0) {
        int lvl = (cmdBuf[5] == ' ') ? constrain(atoi(cmdBuf + 6), 0, 255)
                                     : (flashLevel ? 0 : DEFAULT_FLASH_LEVEL);
        setFlashLevel((uint8_t)lvl);
        Serial.printf("[%s] Flash level set to %u / 255\n", DEVICE_ID, (unsigned)flashLevel);
      }
      cmdPos = 0;
    } else if (cmdPos < sizeof(cmdBuf) - 1) {
      cmdBuf[cmdPos++] = ch;
    }
  }

  static bool hasBtnTriggered = false;
  static unsigned long lastBtnTriggerMs = 0;
  if (calibBtnFlag) {
    calibBtnFlag = false;
    unsigned long now = millis();
    if (!hasBtnTriggered || (now - lastBtnTriggerMs >= BTN_COOLDOWN_MS)) {
      hasBtnTriggered = true;
      lastBtnTriggerMs = now;
      calibRequested = true;
      Serial.printf("[%s] Recalibration requested via GPIO%d button\n", DEVICE_ID, CALIB_BTN_PIN);
    }
  }
}

void visionAndDecisionTask(void* pv) {
  vTaskDelay(pdMS_TO_TICKS(300));
  bool camReady = initCameraWithRetry();
  int fbFailCount = 0;
  uint8_t scanCounter = 0;
  uint8_t rrSlot = 0;
  unsigned long lastFaultLogMs = 0;
  unsigned long lastPerfLogMs = 0;
  uint32_t frameCount = 0;

  uint8_t states[EXPECTED_SLOTS];
  uint8_t confs[EXPECTED_SLOTS];
  for (int i = 0; i < EXPECTED_SLOTS; i++) {
    states[i] = CLS_UNDEFINED;
    confs[i] = 0;
  }

  while (true) {
    pollCalibTriggers();

    if (!camReady) {
      markCamOffline("cam_fail");
      if (millis() - lastFaultLogMs >= LOG_THROTTLE_MS) {
        Serial.printf("[%s] Camera init failed — retrying...\n", DEVICE_ID);
        lastFaultLogMs = millis();
      }
      vTaskDelay(pdMS_TO_TICKS(1500));
      camReady = initCameraWithRetry();
      continue;
    }

    if (calibRequested) {
      hasCandidate = false;
      stableStreak = 0;
    }

    camera_fb_t* fb = esp_camera_fb_get();
    if (!fb || !fb->buf || fb->width != FULL_W || fb->height != FULL_H || fb->len < (size_t)(FULL_W * FULL_H)) {
      if (fb) esp_camera_fb_return(fb);
      if (++fbFailCount >= 5) {
        fbFailCount = 0;
        esp_camera_deinit();
        camReady = false;
      }
      vTaskDelay(pdMS_TO_TICKS(20));
      continue;
    }
    fbFailCount = 0;

    if (calibRequested || numSlots != EXPECTED_SLOTS) {
      calibRequested = false;
      SlotQuadUV detected[MAX_SLOTS];
      int detectedCount = 0;
      bool ok = autoDetectSlots(fb->buf, detected, detectedCount);
      esp_camera_fb_return(fb);

      if (ok && detectedCount == EXPECTED_SLOTS) {
        numSlots = detectedCount;
        memcpy(slotQuads, detected, sizeof(SlotQuadUV) * numSlots);
        rebuildSlotCaches();
        bool saved = saveSlotsToFlashSafe();
        camReady = initCameraWithRetry();
        if (saved) {
          Serial.printf("[%s] Calibrated & saved %d slots\n", DEVICE_ID, numSlots);
        } else {
          Serial.printf("[%s] Calibrated %d slots (WARNING: LittleFS save failed)\n", DEVICE_ID, numSlots);
        }
      } else {
        Serial.printf("[%s] Calibration found %d / %d bays — retrying...\n",
                      DEVICE_ID, ok ? detectedCount : 0, EXPECTED_SLOTS);
        vTaskDelay(pdMS_TO_TICKS(500));
        continue;
      }
      vTaskDelay(pdMS_TO_TICKS(150));
      continue;
    }

    unsigned long t0 = millis();
    for (int idx = 0; idx < EXPECTED_SLOTS; idx++) {
      cropSlotFastGray(fb->buf, cachedCrop[idx], currGrays[idx]);
    }
    esp_camera_fb_return(fb);
    unsigned long tCrop = millis();

    uint8_t inferredThisFrame = 0;
    bool confirming = hasCandidate;
    for (int idx = 0; idx < EXPECTED_SLOTS; idx++) {
      uint8_t mad = 255;
      if (slotCacheValid[idx]) {
        uint32_t diffSum = 0;
        const uint8_t* curr = currGrays[idx];
        const uint8_t* prev = prevGrays[idx];
        for (int k = 0; k < SLOT_BYTES; k++) {
          int d = (int)curr[k] - (int)prev[k];
          diffSum += (d < 0) ? -d : d;
        }
        mad = (uint8_t)(diffSum / SLOT_BYTES);
      }

      bool needInfer = !slotCacheValid[idx] ||
                       confirming ||
                       (idx == rrSlot) ||
                       (mad >= CHANGE_MAD_THRESH) ||
                       (states[idx] == CLS_UNDEFINED) ||
                       (confs[idx] < MIN_CONFIDENCE);
      if (needInfer) {
        memcpy(prevGrays[idx], currGrays[idx], SLOT_BYTES);
        for (int k = 0; k < SLOT_BYTES; k++) {
          slotInput[k] = FAST_CNN_QUANT_LUT[currGrays[idx][k]];
        }
        fastCnnClassify(slotInput, states[idx], confs[idx]);
        slotCacheValid[idx] = true;
        inferredThisFrame++;
      }
    }
    rrSlot = (rrSlot + 1) % EXPECTED_SLOTS;
    unsigned long tInf = millis();

    evaluateAndCommit(scanCounter++, EXPECTED_SLOTS, states, confs, cachedGeom);

    frameCount++;
    unsigned long now = millis();
    if (now - lastPerfLogMs >= LOG_THROTTLE_MS) {
      float elapsedSec = (lastPerfLogMs == 0) ? 0.0f : (now - lastPerfLogMs) / 1000.0f;
      float fps = (elapsedSec > 0.0f) ? (frameCount / elapsedSec) : 0.0f;
      Serial.printf("[PERF] %.1f FPS (crop=%lums inf=%lums bays=%u/%d) | SRAM=%uB |",
                    fps, (unsigned long)(tCrop - t0), (unsigned long)(tInf - tCrop),
                    (unsigned)inferredThisFrame, EXPECTED_SLOTS,
                    (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
      for (int i = 0; i < EXPECTED_SLOTS; i++) {
        char c = (states[i] == CLS_PARKED) ? 'P' : ((states[i] == CLS_EMPTY) ? 'E' : 'U');
        Serial.printf(" S%d:%c%u", i, c, (unsigned)confs[i]);
      }
      Serial.println();
      frameCount = 0;
      lastPerfLogMs = now;
    }

    vTaskDelay(pdMS_TO_TICKS(5));
  }
}

// ================= CORE 0: EVENT-DRIVEN NEON SQL-OVER-HTTP SYNC =================
bool postToNeon(WiFiClientSecure& client, HTTPClient& http, const DbSyncSnapshot& snap) {
  char url[160];
  char slotsJson[256];

  JsonDocument req;
  req["query"] = "SELECT public.sync_device_parking_state("
                 "$1::text,$2::text,$3::double precision,$4::double precision,"
                 "$5::int,$6::text,$7::boolean,$8::int)";
  JsonArray params = req["params"].to<JsonArray>();
  params.add(DEVICE_ID);
  params.add(DEVICE_LOCATION);
  params.add(DEVICE_LAT);
  params.add(DEVICE_LNG);
  params.add((unsigned int)snap.mask);

  if (snap.hasSlots) {
    int pOff = snprintf(slotsJson, sizeof(slotsJson), "[");
    for (int i = 0; i < EXPECTED_SLOTS; i++) {
      const SlotGeom& g = snap.geom[i];
      int rem = (int)sizeof(slotsJson) - pOff - 2;
      if (rem <= 0) return false;
      int n = snprintf(slotsJson + pOff, (size_t)(rem + 1),
                       "[%u,%u,%u,%u,%d]%s",
                       g.x, g.y, g.w, g.h, (int)g.ang,
                       (i < EXPECTED_SLOTS - 1) ? "," : "");
      if (n < 0 || n >= rem) return false;
      pOff += n;
    }
    slotsJson[pOff++] = ']';
    slotsJson[pOff]   = '\0';
    params.add(slotsJson);
  } else {
    params.add(nullptr);
  }

  params.add(snap.camOnline);
  params.add((unsigned int)snap.scanId);

  String body;
  serializeJson(req, body);

  snprintf(url, sizeof(url), "https://%s/sql", NEON_HOST);
  if (!http.begin(client, url)) {
    client.stop();
    return false;
  }
  http.addHeader("Content-Type", "application/json");
  http.addHeader("Neon-Connection-String", NEON_CONN_STR);

  int code = http.POST((uint8_t*)body.c_str(), body.length());
  if (code != 200) {
    Serial.printf("[Neon] Sync failed (HTTP %d): %s\n", code, http.getString().c_str());
    http.end();
    client.stop();
    return false;
  }
  http.end();
  client.stop();
  Serial.printf("[Neon] Synced %s (HTTP 200) mask=0x%02X online=%d slots=%d\n",
                DEVICE_ID, snap.mask, snap.camOnline, snap.hasSlots);
  return true;
}

void neonTask(void* pv) {
  WiFiClientSecure client;
  client.setInsecure();
  client.setHandshakeTimeout(10);
  HTTPClient http;
  http.setReuse(false);
  http.setConnectTimeout(8000);
  http.setTimeout(8000);

  unsigned long lastPostMs = 0;

  while (true) {
    DbSyncSnapshot snap;
    if (xQueueReceive(syncQueue, &snap, portMAX_DELAY) != pdTRUE) continue;

    unsigned long waitStart = millis();
    while (WiFi.status() != WL_CONNECTED) {
      if (millis() - waitStart >= WIFI_RETRY_MS) {
        Serial.println("[WiFi] Reconnecting...");
        WiFi.disconnect(false);
        WiFi.begin(WIFI_SSID, WIFI_PASS);
        WiFi.setTxPower(WIFI_POWER_11dBm);
        waitStart = millis();
      }
      vTaskDelay(pdMS_TO_TICKS(500));
    }

    DbSyncSnapshot newer;
    if (xQueueReceive(syncQueue, &newer, 0) == pdTRUE) {
      snap = newer;
    }

    unsigned long elapsed = millis() - lastPostMs;
    if (elapsed < DB_MIN_INTERVAL_MS) {
      vTaskDelay(pdMS_TO_TICKS(DB_MIN_INTERVAL_MS - elapsed));
      if (xQueueReceive(syncQueue, &newer, 0) == pdTRUE) {
        snap = newer;
      }
    }

    if (postToNeon(client, http, snap)) {
      lastPostMs = millis();
    } else {
      vTaskDelay(pdMS_TO_TICKS(2000));
      xQueueSend(syncQueue, &snap, 0);
    }
  }
}

void setup() {
  Serial.begin(115200);
  pinMode(CALIB_BTN_PIN, INPUT_PULLUP);
  initFlashPwm();

  if (!loadSavedSlots()) {
    Serial.printf("[%s] No valid 8-slot layout — will auto-detect bays directly on QQVGA.\n", DEVICE_ID);
    calibRequested = true;
  } else {
    rebuildSlotCaches();
    Serial.printf("[%s] Loaded %d slots from LittleFS.\n", DEVICE_ID, numSlots);
  }

  if (!FAST_CNN_READY) {
    Serial.println("[AI] WARNING: Placeholder fast_cnn.h active — export real weights from Colab!");
  } else {
    Serial.println("[AI] Pure C++ INT8 CNN ready (24x24, 1.7 KB SRAM)");
  }

  syncQueue = xQueueCreate(1, sizeof(DbSyncSnapshot));

  if (ENABLE_NEON) {
    WiFi.persistent(false);
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    WiFi.begin(WIFI_SSID, WIFI_PASS);
    WiFi.setSleep(false);
    WiFi.setTxPower(WIFI_POWER_11dBm);
    delay(500);
  }

  setFlashLevel(DEFAULT_FLASH_LEVEL);
  xTaskCreatePinnedToCore(visionAndDecisionTask, "Vision_Core1", 16384, NULL, 1, NULL, 1);

  if (ENABLE_NEON) {
    xTaskCreatePinnedToCore(neonTask, "Neon_Core0", 12288, NULL, 1, NULL, 0);
    Serial.printf("[%s] Standalone CAM ready at \"%s\" (Neon sync ENABLED)\n",
                  DEVICE_ID, DEVICE_LOCATION);
  } else {
    Serial.printf("[%s] Standalone CAM ready at \"%s\" (Offline mode — set ENABLE_NEON=true in secrets.h)\n",
                  DEVICE_ID, DEVICE_LOCATION);
  }
}

void loop() {
  static uint8_t lowStreak = 0;
  static bool latched = false;

  if (digitalRead(CALIB_BTN_PIN) == LOW) {
    if (!latched && ++lowStreak >= 2) {
      latched = true;
      calibBtnFlag = true;
    }
  } else {
    lowStreak = 0;
    latched = false;
  }
  vTaskDelay(pdMS_TO_TICKS(25));
}
