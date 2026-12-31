#include "Arduino.h"
#include "esp_camera.h"
#include "esp_heap_caps.h"
#include "driver/ledc.h"
#include "LittleFS.h"
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <WebServer.h>
#include <ESPmDNS.h>
#include <ArduinoJson.h>
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include <math.h>

#include <Chirale_TensorFlowLite.h>
#include "tensorflow/lite/micro/micro_mutable_op_resolver.h"
#include "tensorflow/lite/micro/micro_interpreter.h"
#include "tensorflow/lite/schema/schema_generated.h"
#include "model_data.h"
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

constexpr uint8_t DEFAULT_FLASH_LEVEL = 48; // ~19% PWM duty (safe for USB power & exposure)

constexpr int FULL_W = 480, FULL_H = 320;
constexpr int CV_W   = 240, CV_H   = 160;
constexpr int MODEL_W = 48, MODEL_H = 48;
constexpr int SLOT_BYTES = MODEL_W * MODEL_H;

constexpr int MAX_SLOTS = 16;
constexpr int EXPECTED_SLOTS = 8;
constexpr int MIN_CONFIDENCE = 65;      // Below 65% treated as undefined
constexpr int CONFIRM_FRAMES = 2;       // Consecutive clean frames before commit

constexpr int MAX_WIN_W = 80, MAX_WIN_H = 60;
constexpr int MIN_DOT_PX = 8, MAX_DOT_PX = 160;
constexpr int CLOSE_RADIUS = 3;
constexpr uint8_t MAX_CORNER_MISSES = 10;

constexpr unsigned long DB_MIN_INTERVAL_MS  = 500;
constexpr unsigned long WIFI_RETRY_MS       = 15000;
constexpr unsigned long LOG_THROTTLE_MS     = 3000;
constexpr unsigned long BTN_COOLDOWN_MS     = 2000;

constexpr uint8_t CLS_EMPTY     = 0;
constexpr uint8_t CLS_PARKED    = 1;
constexpr uint8_t CLS_UNDEFINED = 2;

constexpr bool ENABLE_DEBUG_WEB = true; // Set false for production

struct Point2f { float x, y; };
struct Homography { float a, b, c, d, e, f, g, h; };
struct SlotQuadUV { Point2f pTL, dU, dV; };

struct SlotGeom {
  uint16_t x;
  uint16_t y;
  uint16_t w;
  uint16_t h;
  int16_t  ang;
};
static_assert(sizeof(SlotGeom) == 10, "SlotGeom must have no struct padding");

struct SavedSlotFile {
  uint32_t magic;
  uint8_t  count;
  SlotQuadUV quads[MAX_SLOTS];
};
constexpr uint32_t SLOT_FILE_MAGIC = 0x504B3343; // "PK3C"

struct DbSyncSnapshot {
  uint8_t  mask;
  uint8_t  scanId;
  bool     camOnline;
  bool     hasSlots;
  SlotGeom geom[EXPECTED_SLOTS];
};

QueueHandle_t syncQueue = nullptr;

// PSRAM scratchpads (keeps internal SRAM open for Wi-Fi + TLS)
static uint8_t*  cvBuf      = nullptr;
static uint8_t*  winVisited = nullptr;
static uint16_t* bfsQueue   = nullptr;
static uint8_t*  slotCrops  = nullptr;

// Active slot geometry & decision state (owned strictly by Core 1)
static bool fsMounted = false;
int numSlots = 0;
SlotQuadUV slotQuads[MAX_SLOTS];
volatile bool calibRequested = false;
volatile bool webClientSeen = false;
volatile uint8_t flashLevel = 0;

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

static volatile bool calibBtnFlag = false;

Point2f boardCorners[4] = { {30, 20}, {FULL_W - 30, 20}, {FULL_W - 30, FULL_H - 20}, {30, FULL_H - 20} };
bool    cornerLocked[4] = {false, false, false, false};
uint8_t cornerMisses[4] = {0, 0, 0, 0};

bool     hasCandidate      = false;
uint8_t  lastCandidateMask = 0;
SlotGeom lastCandidateGeom[EXPECTED_SLOTS] = {};
uint8_t  stableStreak      = 0;

bool     hasCommitted        = false;
uint8_t  lastCommittedMask   = 0;
uint8_t  lastCommittedScanId = 0;
SlotGeom lastCommittedGeom[EXPECTED_SLOTS] = {};
bool     camOfflineSynced    = false;

struct DebugState {
  bool     camReady;
  bool     hasCommitted;
  uint8_t  committedMask;
  uint8_t  numSlots;
  bool     cornerLocked[4];
  Point2f  corners[4];
  bool     hasEval;
  uint8_t  states[EXPECTED_SLOTS];
  uint8_t  confs[EXPECTED_SLOTS];
  SlotGeom geom[EXPECTED_SLOTS];
};

static uint8_t*          dbgFrameBuf = nullptr;
static SemaphoreHandle_t dbgMutex    = nullptr;
static DebugState        dbgState    = {};
static WebServer         dbgServer(80);

static const char DBG_HTML[] PROGMEM = R"rawliteral(<!doctype html><html><head><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>SmartPark CAM</title>
<style>body{margin:10px;background:#111;color:#eee;font:13px monospace}canvas{width:100%;max-width:480px;border:1px solid #444;display:block;image-rendering:pixelated}.row{display:flex;gap:8px;flex-wrap:wrap;margin:8px 0}button{padding:6px 10px;background:#222;color:#eee;border:1px solid #555;cursor:pointer}#st{color:#9f9;white-space:pre-wrap}</style>
</head><body>
<div class=row><button id=tg>Pause</button><button id=sn>Snap</button><button id=cb>Recalibrate</button><button id=fb>Flash</button><input id=fl type=range min=0 max=255 value=48 title="Flash"></div>
<canvas id=c width=240 height=160></canvas><div id=st>Connecting...</div>
<script>
const c=document.getElementById('c'),x=c.getContext('2d'),im=x.createImageData(240,160),st=document.getElementById('st'),fl=document.getElementById('fl');
let run=true,busy=false;
document.getElementById('tg').onclick=e=>{run=!run;e.target.textContent=run?'Pause':'Resume';if(run)tick();};
document.getElementById('sn').onclick=()=>tick(true);
document.getElementById('cb').onclick=()=>fetch('/calib',{method:'POST'});
document.getElementById('fb').onclick=async()=>{const r=await fetch('/flash',{method:'POST'});if(r.ok){const j=await r.json();fl.value=j.flash;}};
fl.onchange=()=>fetch('/flash?level='+fl.value,{method:'POST'});
async function tick(once){
  if(busy||(!run&&!once))return; busy=true;
  try{
    const [fr,sr]=await Promise.all([fetch('/frame'),fetch('/state')]);
    if(fr.ok){
      const b=new Uint8Array(await fr.arrayBuffer()),d=im.data;
      for(let i=0,j=0;i<b.length;i++,j+=4){d[j]=d[j+1]=d[j+2]=b[i];d[j+3]=255;}
      x.putImageData(im,0,0);
    }
    if(sr.ok){
      const s=await sr.json(),co=s.corners;
      if(co&&co.length===4){
        x.strokeStyle=co.every(p=>p[2])?'#0f0':'#fa0';x.lineWidth=1;x.beginPath();
        co.forEach((p,i)=>i?x.lineTo(p[0]/2,p[1]/2):x.moveTo(p[0]/2,p[1]/2));x.closePath();x.stroke();
        co.forEach((p,i)=>{x.fillStyle=p[2]?'#0f0':'#f33';x.fillRect(p[0]/2-3,p[1]/2-3,6,6);});
        if(s.slots&&s.slots.length){
          x.font='9px monospace';
          s.slots.forEach((sl,i)=>{
            const u=sl[0]/1000,v=sl[1]/1000;
            const px=((1-u)*(1-v)*co[0][0]+u*(1-v)*co[1][0]+u*v*co[2][0]+(1-u)*v*co[3][0])/2;
            const py=((1-u)*(1-v)*co[0][1]+u*(1-v)*co[1][1]+u*v*co[2][1]+(1-u)*v*co[3][1])/2;
            x.fillStyle=sl[2]==='P'?'#f44':sl[2]==='E'?'#0f0':'#ff0';
            x.fillText('S'+i+':'+sl[2]+sl[3],px-14,py+3);
          });
        }
      }
      if(document.activeElement!==fl&&typeof s.flash==='number')fl.value=s.flash;
      st.textContent=`CAM:${s.cam?'OK':'FAIL'} Slots:${s.numSlots} Commit:${s.committed} Mask:0x${s.mask.toString(16)} SRAM:${s.sram}B RSSI:${s.rssi}dBm Flash:${s.flash}\n`+
        (s.slots.length?s.slots.map((sl,i)=>`S${i}:${sl[2]}(${sl[3]}%)`).join(' '):'Waiting for corners / 8-slot calibration...');
    }
  }catch(e){st.textContent='Fetch error: '+e.message;}
  busy=false;
  if(run)setTimeout(tick,1000);
}
tick();
</script></body></html>)rawliteral";

const char* wifiStatusName(wl_status_t st) {
  switch (st) {
    case WL_IDLE_STATUS:     return "IDLE";
    case WL_NO_SSID_AVAIL:   return "NO_SSID_AVAIL (check 2.4GHz SSID)";
    case WL_SCAN_COMPLETED:  return "SCAN_COMPLETED";
    case WL_CONNECTED:       return "CONNECTED";
    case WL_CONNECT_FAILED:  return "CONNECT_FAILED (check password)";
    case WL_CONNECTION_LOST: return "CONNECTION_LOST";
    case WL_DISCONNECTED:    return "DISCONNECTED";
    default:                 return "UNKNOWN";
  }
}

void printWebPreviewUrl() {
  if (WiFi.status() == WL_CONNECTED) {
    Serial.printf("[Web] Live Preview: http://%s/  (or http://smartpark-cam.local/)\n",
                  WiFi.localIP().toString().c_str());
  } else {
    Serial.printf("[WiFi] Connecting to \"%s\"... status=%s\n",
                  WIFI_SSID, wifiStatusName(WiFi.status()));
  }
}

static void handleDbgRoot() {
  webClientSeen = true;
  dbgServer.send_P(200, "text/html", DBG_HTML);
}

static void handleDbgFrame() {
  if (!dbgFrameBuf || !dbgMutex || xSemaphoreTake(dbgMutex, pdMS_TO_TICKS(50)) != pdTRUE) {
    dbgServer.send(503, "text/plain", "busy");
    return;
  }
  dbgServer.sendHeader("Cache-Control", "no-store");
  dbgServer.setContentLength(CV_W * CV_H);
  dbgServer.send(200, "application/octet-stream", "");
  dbgServer.client().write(dbgFrameBuf, CV_W * CV_H);
  xSemaphoreGive(dbgMutex);
}

static void handleDbgState() {
  if (!dbgMutex || xSemaphoreTake(dbgMutex, pdMS_TO_TICKS(50)) != pdTRUE) {
    dbgServer.send(503, "application/json", "{\"error\":\"busy\"}");
    return;
  }
  DebugState snap = dbgState;
  xSemaphoreGive(dbgMutex);

  JsonDocument doc;
  doc["cam"]       = snap.camReady;
  doc["numSlots"]  = snap.numSlots;
  doc["committed"] = snap.hasCommitted;
  doc["mask"]      = (unsigned int)snap.committedMask;
  doc["sram"]      = (unsigned int)heap_caps_get_free_size(MALLOC_CAP_INTERNAL);
  doc["rssi"]      = (int)WiFi.RSSI();
  doc["flash"]     = (unsigned int)flashLevel;

  JsonArray corners = doc["corners"].to<JsonArray>();
  for (int i = 0; i < 4; i++) {
    JsonArray c = corners.add<JsonArray>();
    c.add(roundf(snap.corners[i].x));
    c.add(roundf(snap.corners[i].y));
    c.add(snap.cornerLocked[i]);
  }

  JsonArray slots = doc["slots"].to<JsonArray>();
  if (snap.hasEval && snap.numSlots == EXPECTED_SLOTS) {
    for (int i = 0; i < EXPECTED_SLOTS; i++) {
      JsonArray s = slots.add<JsonArray>();
      s.add(snap.geom[i].x);
      s.add(snap.geom[i].y);
      s.add(snap.states[i] == CLS_PARKED ? "P" : (snap.states[i] == CLS_EMPTY ? "E" : "U"));
      s.add(snap.confs[i]);
    }
  }

  String json;
  serializeJson(doc, json);
  dbgServer.sendHeader("Cache-Control", "no-store");
  dbgServer.send(200, "application/json", json);
}

static void handleDbgCalib() {
  calibRequested = true;
  dbgServer.sendHeader("Cache-Control", "no-store");
  dbgServer.send(200, "application/json", "{\"ok\":true}");
}

static void handleDbgFlash() {
  int lvl = flashLevel ? 0 : DEFAULT_FLASH_LEVEL;
  if (dbgServer.hasArg("level")) {
    lvl = constrain(dbgServer.arg("level").toInt(), 0, 255);
  }
  setFlashLevel((uint8_t)lvl);
  char resp[32];
  snprintf(resp, sizeof(resp), "{\"flash\":%u}", (unsigned)flashLevel);
  dbgServer.sendHeader("Cache-Control", "no-store");
  dbgServer.send(200, "application/json", resp);
}

// ================= TFLITE MICRO (PSRAM ARENA, RAW 3-CLASS) =================
constexpr int kArenaSize = 48 * 1024;
static uint8_t* tensor_arena = nullptr;
static tflite::MicroInterpreter* tfl_interp = nullptr;
static TfLiteTensor *tfl_in = nullptr, *tfl_out = nullptr;
static int8_t quant_lut[256];

bool initModel() {
  tensor_arena = (uint8_t*)heap_caps_aligned_alloc(16, kArenaSize, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
  if (!tensor_arena) return false;

  const tflite::Model* model = tflite::GetModel(parking_int8_tflite);
  if (!model || model->version() != TFLITE_SCHEMA_VERSION) {
    Serial.println("[AI] Model schema version mismatch");
    return false;
  }

  // Matches all 8 built-in ops in model_data.h (Flatten -> Shape, StridedSlice, Pack, Reshape)
  static tflite::MicroMutableOpResolver<8> resolver;
  if (resolver.AddConv2D()         != kTfLiteOk ||
      resolver.AddMaxPool2D()      != kTfLiteOk ||
      resolver.AddShape()          != kTfLiteOk ||
      resolver.AddStridedSlice()   != kTfLiteOk ||
      resolver.AddPack()           != kTfLiteOk ||
      resolver.AddReshape()        != kTfLiteOk ||
      resolver.AddFullyConnected() != kTfLiteOk ||
      resolver.AddSoftmax()        != kTfLiteOk) {
    Serial.println("[AI] Op resolver registration failed");
    return false;
  }

  static tflite::MicroInterpreter static_interp(model, resolver, tensor_arena, kArenaSize);
  tfl_interp = &static_interp;
  if (tfl_interp->AllocateTensors() != kTfLiteOk) {
    Serial.println("[AI] AllocateTensors failed");
    return false;
  }

  tfl_in  = tfl_interp->input(0);
  tfl_out = tfl_interp->output(0);
  if (!tfl_in || !tfl_out ||
      tfl_in->type != kTfLiteInt8 || tfl_out->type != kTfLiteInt8 ||
      tfl_in->bytes != SLOT_BYTES || tfl_out->bytes < 3) {
    Serial.println("[AI] Model tensor signature mismatch (expected int8 48x48x1 -> int8 3)");
    return false;
  }

  float sc = tfl_in->params.scale;
  int32_t zp = tfl_in->params.zero_point;
  if (sc <= 0.0f) {
    Serial.println("[AI] Invalid input quantization scale");
    return false;
  }
  for (int i = 0; i < 256; i++) {
    int32_t q = (int32_t)roundf((i / 255.0f) / sc) + zp;
    quant_lut[i] = (int8_t)constrain(q, -128, 127);
  }
  Serial.printf("[AI] Ready (PSRAM arena) | Used: %u / %d B\n",
                (unsigned)tfl_interp->arena_used_bytes(), kArenaSize);
  return true;
}

void classifySlotRaw(const uint8_t* gray48x48, uint8_t& outCls, uint8_t& outConf) {
  int8_t* dst = tfl_in->data.int8;
  for (int i = 0; i < SLOT_BYTES; i++) dst[i] = quant_lut[gray48x48[i]];

  if (tfl_interp->Invoke() != kTfLiteOk) {
    outCls = CLS_UNDEFINED;
    outConf = 0;
    return;
  }

  float sc = tfl_out->params.scale;
  int32_t zp = tfl_out->params.zero_point;

  uint8_t bestCls = CLS_UNDEFINED;
  float bestProb = -1.0f;
  for (uint8_t c = 0; c < 3; c++) {
    float p = (tfl_out->data.int8[c] - zp) * sc;
    if (p > bestProb) {
      bestProb = p;
      bestCls = c;
    }
  }
  outCls  = bestCls;
  outConf = (uint8_t)constrain((int)roundf(bestProb * 100.0f), 0, 100);
}

// ================= CORNER TRACKING & HOMOGRAPHY =================
void downsampleToCV(const uint8_t* src) {
  for (int y = 0; y < CV_H; y++) {
    const uint8_t* row = src + (y * 2) * FULL_W;
    uint8_t* dst = cvBuf + y * CV_W;
    for (int x = 0; x < CV_W; x++) dst[x] = row[x * 2];
  }
}

bool isValidConvexQuad(const Point2f c[4]) {
  for (int i = 0; i < 4; i++) {
    const Point2f &p0 = c[i], &p1 = c[(i + 1) % 4], &p2 = c[(i + 2) % 4];
    float cross = (p1.x - p0.x) * (p2.y - p1.y) - (p1.y - p0.y) * (p2.x - p1.x);
    if (cross < 500.0f) return false;
  }
  return true;
}

void computeHomography(const Point2f c[4], Homography& H) {
  float x0 = c[0].x, y0 = c[0].y, x1 = c[1].x, y1 = c[1].y;
  float x2 = c[2].x, y2 = c[2].y, x3 = c[3].x, y3 = c[3].y;
  float dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3;
  float dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3;
  float det = dx1 * dy2 - dx2 * dy1;
  if (fabsf(det) < 1e-5f) {
    H = { x1 - x0, x3 - x0, x0, y1 - y0, y3 - y0, y0, 0, 0 };
    return;
  }
  H.g = (dx3 * dy2 - dx2 * dy3) / det;
  H.h = (dx1 * dy3 - dx3 * dy1) / det;
  H.a = x1 - x0 + H.g * x1; H.b = x3 - x0 + H.h * x3; H.c = x0;
  H.d = y1 - y0 + H.g * y1; H.e = y3 - y0 + H.h * y3; H.f = y0;
}

bool findCornerDot(int x0, int y0, int w, int h, int cornerIdx, Point2f& outPt) {
  uint8_t minL = 255, maxL = 0;
  for (int ly = 0; ly < h; ly++) {
    const uint8_t* row = cvBuf + (y0 + ly) * CV_W + x0;
    for (int lx = 0; lx < w; lx++) {
      if (row[lx] < minL) minL = row[lx];
      if (row[lx] > maxL) maxL = row[lx];
    }
  }
  if (maxL - minL < 50) return false;
  int thresh = minL + (int)((maxL - minL) * 0.65f);
  memset(winVisited, 0, w * h);

  bool found = false;
  float bestScore = 1e9f, bestX = 0, bestY = 0;
  int anchorX = (cornerIdx == 1 || cornerIdx == 2) ? (w - 1) : 0;
  int anchorY = (cornerIdx == 2 || cornerIdx == 3) ? (h - 1) : 0;

  for (int ly = 0; ly < h; ly++) {
    for (int lx = 0; lx < w; lx++) {
      int startIdx = ly * w + lx;
      if (winVisited[startIdx] || cvBuf[(y0 + ly) * CV_W + (x0 + lx)] < thresh) continue;

      int head = 0, tail = 0;
      bfsQueue[tail++] = startIdx;
      winVisited[startIdx] = 1;

      int area = 0, sumX = 0, sumY = 0;
      uint32_t blobLum = 0;
      int minX = lx, maxX = lx, minY = ly, maxY = ly;

      while (head < tail) {
        int cur = bfsQueue[head++];
        int cx = cur % w, cy = cur / w;
        area++; sumX += cx; sumY += cy;
        blobLum += cvBuf[(y0 + cy) * CV_W + (x0 + cx)];
        if (cx < minX) minX = cx; if (cx > maxX) maxX = cx;
        if (cy < minY) minY = cy; if (cy > maxY) maxY = cy;

        const int dx[4] = {1, -1, 0, 0}, dy[4] = {0, 0, 1, -1};
        for (int k = 0; k < 4; k++) {
          int nx = cx + dx[k], ny = cy + dy[k];
          if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
          int nIdx = ny * w + nx;
          if (!winVisited[nIdx] && cvBuf[(y0 + ny) * CV_W + (x0 + nx)] >= thresh) {
            winVisited[nIdx] = 1;
            bfsQueue[tail++] = nIdx;
          }
        }
      }

      int bw = maxX - minX + 1, bh = maxY - minY + 1;
      if (area < MIN_DOT_PX || area > MAX_DOT_PX || bw > bh * 2 || bh > bw * 2) continue;

      int rx0 = max(0, minX - 2), rx1 = min(w - 1, maxX + 2);
      int ry0 = max(0, minY - 2), ry1 = min(h - 1, maxY + 2);
      uint32_t ringLum = 0, ringCnt = 0;
      for (int x = rx0; x <= rx1; x++) {
        ringLum += cvBuf[(y0 + ry0) * CV_W + (x0 + x)] + cvBuf[(y0 + ry1) * CV_W + (x0 + x)];
        ringCnt += 2;
      }
      for (int y = ry0 + 1; y < ry1; y++) {
        ringLum += cvBuf[(y0 + y) * CV_W + (x0 + rx0)] + cvBuf[(y0 + y) * CV_W + (x0 + rx1)];
        ringCnt += 2;
      }
      if ((int)(blobLum / area) - (int)(ringLum / ringCnt) < 45) continue;

      float cx = (float)sumX / area, cy = (float)sumY / area;
      float dist = (cx - anchorX) * (cx - anchorX) + (cy - anchorY) * (cy - anchorY);
      if (dist < bestScore) {
        bestScore = dist;
        bestX = (x0 + cx) * 2.0f;
        bestY = (y0 + cy) * 2.0f;
        found = true;
      }
    }
  }
  if (!found) return false;
  outPt = { bestX, bestY };
  return true;
}

bool updateBoardCorners() {
  Point2f cand[4] = { boardCorners[0], boardCorners[1], boardCorners[2], boardCorners[3] };
  bool hit[4];
  const int defX[4] = { 0, CV_W - MAX_WIN_W, CV_W - MAX_WIN_W, 0 };
  const int defY[4] = { 0, 0, CV_H - MAX_WIN_H, CV_H - MAX_WIN_H };

  for (int i = 0; i < 4; i++) {
    if (!cornerLocked[i]) {
      hit[i] = findCornerDot(defX[i], defY[i], MAX_WIN_W, MAX_WIN_H, i, cand[i]);
    } else {
      int wx = constrain((int)(boardCorners[i].x * 0.5f) - 24, 0, CV_W - 48);
      int wy = constrain((int)(boardCorners[i].y * 0.5f) - 24, 0, CV_H - 48);
      hit[i] = findCornerDot(wx, wy, 48, 48, i, cand[i]);
      if (!hit[i]) hit[i] = findCornerDot(defX[i], defY[i], MAX_WIN_W, MAX_WIN_H, i, cand[i]);
    }
  }

  for (int i = 0; i < 4; i++) {
    if (!cornerLocked[i]) continue;
    bool rejectedJump = false;
    if (hit[i]) {
      float dx = cand[i].x - boardCorners[i].x, dy = cand[i].y - boardCorners[i].y;
      if (dx * dx + dy * dy >= 900.0f) rejectedJump = true;
    }
    if (!hit[i] || rejectedJump) {
      if (++cornerMisses[i] >= MAX_CORNER_MISSES) {
        cornerLocked[i] = false;
        cornerMisses[i] = 0;
      } else if (rejectedJump) {
        cand[i] = boardCorners[i];
      }
    } else {
      cornerMisses[i] = 0;
    }
  }

  bool allReady = true;
  for (int i = 0; i < 4; i++) if (!cornerLocked[i] && !hit[i]) allReady = false;
  if (!allReady) return false;
  if (!isValidConvexQuad(cand)) return (cornerLocked[0] && cornerLocked[1] && cornerLocked[2] && cornerLocked[3]);

  for (int i = 0; i < 4; i++) {
    if (!hit[i]) continue;
    if (!cornerLocked[i]) {
      boardCorners[i] = cand[i];
      cornerLocked[i] = true;
      cornerMisses[i] = 0;
    } else {
      float dx = cand[i].x - boardCorners[i].x, dy = cand[i].y - boardCorners[i].y;
      float d2 = dx * dx + dy * dy;
      if (d2 > 2.25f && d2 < 900.0f) {
        boardCorners[i].x = 0.7f * boardCorners[i].x + 0.3f * cand[i].x;
        boardCorners[i].y = 0.7f * boardCorners[i].y + 0.3f * cand[i].y;
      }
    }
  }
  return true;
}

// ================= EMPTY-BOARD AUTO-DETECTION =================
void morph1D(const uint8_t* src, uint8_t* dst, int w, int h, int r, bool isDilate) {
  uint8_t* tmp = (uint8_t*)heap_caps_malloc(w * h, MALLOC_CAP_SPIRAM);
  if (!tmp) { memcpy(dst, src, w * h); return; }

  for (int y = 0; y < h; y++) {
    const uint8_t* sr = src + y * w;
    uint8_t* dr = tmp + y * w;
    for (int x = 0; x < w; x++) {
      uint8_t v = isDilate ? 0 : 1;
      for (int k = max(0, x - r); k <= min(w - 1, x + r); k++) {
        if (isDilate ? (sr[k] != 0) : (sr[k] == 0)) { v = isDilate ? 1 : 0; break; }
      }
      dr[x] = v;
    }
  }
  for (int y = 0; y < h; y++) {
    int y0 = max(0, y - r), y1 = min(h - 1, y + r);
    for (int x = 0; x < w; x++) {
      uint8_t v = isDilate ? 0 : 1;
      for (int k = y0; k <= y1; k++) {
        uint8_t p = tmp[k * w + x];
        if (isDilate ? (p != 0) : (p == 0)) { v = isDilate ? 1 : 0; break; }
      }
      dst[y * w + x] = v;
    }
  }
  free(tmp);
}

struct DetectedBay { float cx, cy, w, l, ux, uy, vx, vy; int area; };

bool autoDetectSlots(const uint8_t* fullFrame, const Homography& H,
                     SlotQuadUV outQuads[MAX_SLOTS], int& outCount) {
  const int RW = CV_W, RH = CV_H, N = RW * RH;

  uint8_t*  rectImg   = (uint8_t*)heap_caps_malloc(N, MALLOC_CAP_SPIRAM);
  uint8_t*  binRaw    = (uint8_t*)heap_caps_malloc(N, MALLOC_CAP_SPIRAM);
  uint8_t*  binTmp    = (uint8_t*)heap_caps_malloc(N, MALLOC_CAP_SPIRAM);
  uint8_t*  binClosed = (uint8_t*)heap_caps_malloc(N, MALLOC_CAP_SPIRAM);
  uint8_t*  visited   = (uint8_t*)heap_caps_calloc(N, 1, MALLOC_CAP_SPIRAM);
  uint16_t* qBuf      = (uint16_t*)heap_caps_malloc(N * sizeof(uint16_t), MALLOC_CAP_SPIRAM);

  if (!rectImg || !binRaw || !binTmp || !binClosed || !visited || !qBuf) {
    free(rectImg); free(binRaw); free(binTmp); free(binClosed); free(visited); free(qBuf);
    return false;
  }

  for (int y = 0; y < RH; y++) {
    float v = (y + 0.5f) / RH;
    for (int x = 0; x < RW; x++) {
      float u = (x + 0.5f) / RW;
      float denom = H.g * u + H.h * v + 1.0f;
      if (fabsf(denom) < 1e-4f) denom = 1e-4f;
      int sx = constrain((int)((H.a * u + H.b * v + H.c) / denom), 0, FULL_W - 1);
      int sy = constrain((int)((H.d * u + H.e * v + H.f) / denom), 0, FULL_H - 1);
      rectImg[y * RW + x] = fullFrame[sy * FULL_W + sx];
    }
  }

  const int TW = RW / 4, TH = RH / 4;
  for (int ty = 0; ty < 4; ty++) {
    for (int tx = 0; tx < 4; tx++) {
      uint8_t minL = 255, maxL = 0;
      for (int y = ty * TH; y < (ty + 1) * TH; y++) {
        for (int x = tx * TW; x < (tx + 1) * TW; x++) {
          uint8_t p = rectImg[y * RW + x];
          if (p < minL) minL = p;
          if (p > maxL) maxL = p;
        }
      }
      int thresh = (maxL - minL < 35) ? 256 : (minL + (int)((maxL - minL) * 0.55f));
      for (int y = ty * TH; y < (ty + 1) * TH; y++) {
        for (int x = tx * TW; x < (tx + 1) * TW; x++) {
          binRaw[y * RW + x] = (rectImg[y * RW + x] >= thresh) ? 1 : 0;
        }
      }
    }
  }

  for (int y = 0; y < 16; y++) {
    for (int x = 0; x < 16; x++) {
      binRaw[y * RW + x] = 0;
      binRaw[y * RW + (RW - 1 - x)] = 0;
      binRaw[(RH - 1 - y) * RW + x] = 0;
      binRaw[(RH - 1 - y) * RW + (RW - 1 - x)] = 0;
    }
  }

  morph1D(binRaw, binTmp, RW, RH, CLOSE_RADIUS, true);
  morph1D(binTmp, binClosed, RW, RH, CLOSE_RADIUS, false);

  DetectedBay foundBays[32];
  int foundCnt = 0;

  for (int sy = 0; sy < RH; sy++) {
    for (int sx = 0; sx < RW; sx++) {
      int start = sy * RW + sx;
      if (visited[start] || !binClosed[start]) continue;

      int head = 0, tail = 0;
      qBuf[tail++] = start;
      visited[start] = 1;
      float sumX = 0, sumY = 0;

      while (head < tail) {
        int cur = qBuf[head++];
        int cx = cur % RW, cy = cur / RW;
        sumX += cx; sumY += cy;

        const int dx[4] = {1, -1, 0, 0}, dy[4] = {0, 0, 1, -1};
        for (int k = 0; k < 4; k++) {
          int nx = cx + dx[k], ny = cy + dy[k];
          if (nx < 0 || nx >= RW || ny < 0 || ny >= RH) continue;
          int nIdx = ny * RW + nx;
          if (!visited[nIdx] && binClosed[nIdx]) {
            visited[nIdx] = 1;
            qBuf[tail++] = nIdx;
          }
        }
      }

      if (tail < 350 || tail > 6500) continue;

      float cx = sumX / tail, cy = sumY / tail;
      float mu20 = 0, mu02 = 0, mu11 = 0;
      for (int k = 0; k < tail; k++) {
        float px = (qBuf[k] % RW) - cx;
        float py = (qBuf[k] / RW) - cy;
        mu20 += px * px; mu02 += py * py; mu11 += px * py;
      }

      float angle = 0.5f * atan2f(2.0f * mu11, mu20 - mu02);
      float vx = cosf(angle), vy = sinf(angle);
      if ((fabsf(vy) >= fabsf(vx) && vy < 0) || (fabsf(vx) > fabsf(vy) && vx < 0)) {
        vx = -vx; vy = -vy;
      }
      float ux = vy, uy = -vx;

      float minU = 1e9f, maxU = -1e9f, minV = 1e9f, maxV = -1e9f;
      for (int k = 0; k < tail; k++) {
        float px = (qBuf[k] % RW) - cx;
        float py = (qBuf[k] / RW) - cy;
        float pu = px * ux + py * uy;
        float pv = px * vx + py * vy;
        if (pu < minU) minU = pu; if (pu > maxU) maxU = pu;
        if (pv < minV) minV = pv; if (pv > maxV) maxV = pv;
      }

      float midU = 0.5f * (minU + maxU), midV = 0.5f * (minV + maxV);
      float boxCx = cx + midU * ux + midV * vx;
      float boxCy = cy + midU * uy + midV * vy;

      float W = maxU - minU + 1.0f;
      float L = maxV - minV + 1.0f;
      if (W > L) {
        float tmp = W; W = L; L = tmp;
        float tx = ux, ty = uy; ux = vx; uy = vy; vx = -tx; vy = -ty;
      }

      float aspect = L / W;
      float rectFill = (float)tail / (W * L);
      if (W < 15.0f || L < 22.0f || aspect < 1.15f || aspect > 3.1f || rectFill < 0.72f) continue;

      int whiteHits = 0;
      for (int gy = 0; gy < 10; gy++) {
        float lv = ((gy + 0.5f) / 10.0f - 0.5f) * (L * 0.80f);
        for (int gx = 0; gx < 10; gx++) {
          float lu = ((gx + 0.5f) / 10.0f - 0.5f) * (W * 0.80f);
          int px = constrain((int)(boxCx + lu * ux + lv * vx), 0, RW - 1);
          int py = constrain((int)(boxCy + lu * uy + lv * vy), 0, RH - 1);
          whiteHits += binRaw[py * RW + px];
        }
      }
      if (whiteHits < 28 || whiteHits > 84) continue;

      if (foundCnt < 32) {
        foundBays[foundCnt++] = { boxCx, boxCy, W, L, ux, uy, vx, vy, tail };
      }
    }
  }

  free(rectImg); free(binRaw); free(binTmp); free(binClosed); free(visited); free(qBuf);
  if (foundCnt == 0) return false;

  if (foundCnt > MAX_SLOTS) {
    for (int i = 0; i < foundCnt - 1; i++) {
      for (int j = i + 1; j < foundCnt; j++) {
        if (foundBays[j].area > foundBays[i].area) {
          DetectedBay t = foundBays[i]; foundBays[i] = foundBays[j]; foundBays[j] = t;
        }
      }
    }
    foundCnt = MAX_SLOTS;
  }

  float avgW = 0;
  for (int i = 0; i < foundCnt; i++) avgW += foundBays[i].w;
  float rowTol = (avgW / foundCnt) * 0.65f;

  for (int i = 0; i < foundCnt - 1; i++) {
    for (int j = i + 1; j < foundCnt; j++) {
      if (foundBays[j].cy < foundBays[i].cy) {
        DetectedBay t = foundBays[i]; foundBays[i] = foundBays[j]; foundBays[j] = t;
      }
    }
  }
  int start = 0;
  while (start < foundCnt) {
    float bandSumY = foundBays[start].cy;
    int end = start + 1;
    while (end < foundCnt && fabsf(foundBays[end].cy - (bandSumY / (end - start))) < rowTol) {
      bandSumY += foundBays[end].cy;
      end++;
    }
    for (int i = start; i < end - 1; i++) {
      for (int j = i + 1; j < end; j++) {
        if (foundBays[j].cx < foundBays[i].cx) {
          DetectedBay t = foundBays[i]; foundBays[i] = foundBays[j]; foundBays[j] = t;
        }
      }
    }
    start = end;
  }

  for (int i = 0; i < foundCnt; i++) {
    const DetectedBay& b = foundBays[i];
    float hw = b.w * 0.45f, hl = b.l * 0.45f;
    Point2f tl = { (b.cx - hw * b.ux - hl * b.vx) / RW, (b.cy - hw * b.uy - hl * b.vy) / RH };
    Point2f tr = { (b.cx + hw * b.ux - hl * b.vx) / RW, (b.cy + hw * b.uy - hl * b.vy) / RH };
    Point2f bl = { (b.cx - hw * b.ux + hl * b.vx) / RW, (b.cy - hw * b.uy + hl * b.vy) / RH };

    outQuads[i].pTL = tl;
    outQuads[i].dU  = { (tr.x - tl.x) / MODEL_W, (tr.y - tl.y) / MODEL_W };
    outQuads[i].dV  = { (bl.x - tl.x) / MODEL_H, (bl.y - tl.y) / MODEL_H };
  }
  outCount = foundCnt;
  return true;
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

// ================= CROPPING, RENDER GEOMETRY & CAMERA INIT =================
void getSlotGeometry(const SlotQuadUV& q, SlotGeom& out) {
  float cx = q.pTL.x + 0.5f * MODEL_W * q.dU.x + 0.5f * MODEL_H * q.dV.x;
  float cy = q.pTL.y + 0.5f * MODEL_W * q.dU.y + 0.5f * MODEL_H * q.dV.y;

  float uxPx = MODEL_W * q.dU.x * CV_W;
  float uyPx = MODEL_W * q.dU.y * CV_H;
  float vxPx = MODEL_H * q.dV.x * CV_W;
  float vyPx = MODEL_H * q.dV.y * CV_H;

  float wNorm = hypotf(uxPx, uyPx) / (float)CV_W;
  float hNorm = hypotf(vxPx, vyPx) / (float)CV_W;
  float angDeg = atan2f(uyPx, uxPx) * (180.0f / 3.14159265f);

  out.x   = (uint16_t)constrain((int)roundf(cx * 1000.0f), 0, 1000);
  out.y   = (uint16_t)constrain((int)roundf(cy * 1000.0f), 0, 1000);
  out.w   = (uint16_t)constrain((int)roundf(wNorm * 1000.0f), 1, 1000);
  out.h   = (uint16_t)constrain((int)roundf(hNorm * 1000.0f), 1, 1000);
  out.ang = (int16_t)constrain((int)roundf(angDeg), -180, 180);
}

void cropSlotHomography(const uint8_t* frame, const SlotQuadUV& q, const Homography& H, uint8_t* dst) {
  constexpr float maxX = FULL_W - 1.001f, maxY = FULL_H - 1.001f;
  for (int dy = 0; dy < MODEL_H; dy++) {
    float baseU = q.pTL.x + (dy + 0.5f) * q.dV.x;
    float baseV = q.pTL.y + (dy + 0.5f) * q.dV.y;
    for (int dx = 0; dx < MODEL_W; dx++) {
      float u = baseU + (dx + 0.5f) * q.dU.x;
      float v = baseV + (dx + 0.5f) * q.dU.y;
      float denom = H.g * u + H.h * v + 1.0f;
      if (fabsf(denom) < 1e-4f) { dst[dy * MODEL_W + dx] = 0; continue; }

      float fx = constrain((H.a * u + H.b * v + H.c) / denom, 0.0f, maxX);
      float fy = constrain((H.d * u + H.e * v + H.f) / denom, 0.0f, maxY);
      int x0 = (int)fx, y0 = (int)fy;
      uint32_t ax = (uint32_t)((fx - x0) * 256.0f);
      uint32_t ay = (uint32_t)((fy - y0) * 256.0f);
      uint32_t iax = 256 - ax, iay = 256 - ay;

      const uint8_t* r0 = frame + y0 * FULL_W + x0;
      const uint8_t* r1 = r0 + FULL_W;
      dst[dy * MODEL_W + dx] = (uint8_t)((r0[0] * iax * iay + r0[1] * ax * iay +
                                          r1[0] * iax * ay  + r1[1] * ax * ay) >> 16);
    }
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
  config.frame_size   = FRAMESIZE_HVGA;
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

// ================= CORE 1: CAPTURE + CV + AI + 3-RULE GATE =================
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
      } else if (strcmp(cmdBuf, "IP") == 0) {
        printWebPreviewUrl();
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
  Homography H;
  uint8_t scanCounter = 0;
  unsigned long lastFaultLogMs = 0;

  uint8_t  states[MAX_SLOTS];
  uint8_t  confs[MAX_SLOTS];
  SlotGeom geom[MAX_SLOTS];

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
      for (int i = 0; i < 4; i++) {
        cornerLocked[i] = false;
        cornerMisses[i] = 0;
      }
      hasCandidate = false;
      stableStreak = 0;
    }

    camera_fb_t* fb = esp_camera_fb_get();
    if (!fb || !fb->buf || fb->len < (size_t)(FULL_W * FULL_H)) {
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

    downsampleToCV(fb->buf);
    bool cornersOk = updateBoardCorners();
    if (ENABLE_DEBUG_WEB && dbgFrameBuf && dbgMutex && xSemaphoreTake(dbgMutex, 0) == pdTRUE) {
      memcpy(dbgFrameBuf, cvBuf, CV_W * CV_H);
      dbgState.camReady      = camReady;
      dbgState.numSlots      = (uint8_t)numSlots;
      dbgState.hasCommitted  = hasCommitted;
      dbgState.committedMask = lastCommittedMask;
      for (int i = 0; i < 4; i++) {
        dbgState.cornerLocked[i] = cornerLocked[i];
        dbgState.corners[i]      = boardCorners[i];
      }
      xSemaphoreGive(dbgMutex);
    }
    if (!cornersOk) {
      esp_camera_fb_return(fb);
      hasCandidate = false;
      stableStreak = 0;
      if (millis() - lastFaultLogMs >= LOG_THROTTLE_MS) {
        Serial.printf("[%s] Waiting for 4 board corner dots...\n", DEVICE_ID);
        lastFaultLogMs = millis();
      }
      vTaskDelay(pdMS_TO_TICKS(250));
      continue;
    }

    computeHomography(boardCorners, H);

    if (calibRequested || numSlots == 0) {
      calibRequested = false;
      SlotQuadUV detected[MAX_SLOTS];
      int detectedCount = 0;
      bool ok = autoDetectSlots(fb->buf, H, detected, detectedCount);
      esp_camera_fb_return(fb);

      if (ok && detectedCount == EXPECTED_SLOTS) {
        numSlots = detectedCount;
        memcpy(slotQuads, detected, sizeof(SlotQuadUV) * numSlots);
        bool saved = saveSlotsToFlashSafe();
        camReady = initCameraWithRetry();
        if (saved) {
          Serial.printf("[%s] Calibrated & saved %d slots\n", DEVICE_ID, numSlots);
        } else {
          Serial.printf("[%s] Calibrated %d slots (WARNING: LittleFS save failed)\n", DEVICE_ID, numSlots);
        }
      } else {
        Serial.printf("[%s] Calibration rejected (found %d, expected %d) — %s\n",
                      DEVICE_ID, ok ? detectedCount : 0, EXPECTED_SLOTS,
                      (numSlots == EXPECTED_SLOTS) ? "keeping previous layout" : "retrying");
        vTaskDelay(pdMS_TO_TICKS(500));
        continue;
      }
      vTaskDelay(pdMS_TO_TICKS(150));
      continue;
    }

    int n = numSlots;
    for (int idx = 0; idx < n; idx++) {
      getSlotGeometry(slotQuads[idx], geom[idx]);
      cropSlotHomography(fb->buf, slotQuads[idx], H, slotCrops + idx * SLOT_BYTES);
    }
    esp_camera_fb_return(fb);

    for (int idx = 0; idx < n; idx++) {
      classifySlotRaw(slotCrops + idx * SLOT_BYTES, states[idx], confs[idx]);
    }

    evaluateAndCommit(scanCounter++, n, states, confs, geom);
    if (ENABLE_DEBUG_WEB && dbgMutex && xSemaphoreTake(dbgMutex, 0) == pdTRUE) {
      dbgState.numSlots      = (uint8_t)n;
      dbgState.hasCommitted  = hasCommitted;
      dbgState.committedMask = lastCommittedMask;
      if (n == EXPECTED_SLOTS) {
        memcpy(dbgState.states, states, EXPECTED_SLOTS);
        memcpy(dbgState.confs, confs, EXPECTED_SLOTS);
        memcpy(dbgState.geom, geom, sizeof(SlotGeom) * EXPECTED_SLOTS);
        dbgState.hasEval = true;
      }
      xSemaphoreGive(dbgMutex);
    }

    vTaskDelay(pdMS_TO_TICKS(50));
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

  cvBuf      = (uint8_t*)heap_caps_malloc(CV_W * CV_H, MALLOC_CAP_SPIRAM);
  winVisited = (uint8_t*)heap_caps_malloc(MAX_WIN_W * MAX_WIN_H, MALLOC_CAP_SPIRAM);
  bfsQueue   = (uint16_t*)heap_caps_malloc(MAX_WIN_W * MAX_WIN_H * sizeof(uint16_t), MALLOC_CAP_SPIRAM);
  slotCrops  = (uint8_t*)heap_caps_malloc(MAX_SLOTS * SLOT_BYTES, MALLOC_CAP_SPIRAM);

  if (!cvBuf || !winVisited || !bfsQueue || !slotCrops) {
    Serial.println("[CAM] Fatal: PSRAM alloc failed (enable PSRAM in Tools menu)");
    while (true) delay(1000);
  }

  if (!loadSavedSlots()) {
    Serial.printf("[%s] No valid 8-slot layout — will auto-detect once 4 corners lock.\n", DEVICE_ID);
    calibRequested = true;
  } else {
    Serial.printf("[%s] Loaded %d slots from LittleFS.\n", DEVICE_ID, numSlots);
  }

  if (!initModel()) {
    Serial.println("[CAM] Fatal: TFLite init failed");
    while (true) delay(1000);
  }

  if (ENABLE_DEBUG_WEB) {
    dbgFrameBuf = (uint8_t*)heap_caps_malloc(CV_W * CV_H, MALLOC_CAP_SPIRAM);
    dbgMutex    = xSemaphoreCreateMutex();
  }

  syncQueue = xQueueCreate(1, sizeof(DbSyncSnapshot));

  if (ENABLE_NEON || ENABLE_DEBUG_WEB) {
    WiFi.persistent(false);
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    WiFi.begin(WIFI_SSID, WIFI_PASS);
    WiFi.setSleep(false);
    WiFi.setTxPower(WIFI_POWER_11dBm);
    delay(500);
  }

  if (ENABLE_DEBUG_WEB) {
    dbgServer.on("/", HTTP_GET, handleDbgRoot);
    dbgServer.on("/frame", HTTP_GET, handleDbgFrame);
    dbgServer.on("/state", HTTP_GET, handleDbgState);
    dbgServer.on("/calib", HTTP_POST, handleDbgCalib);
    dbgServer.on("/flash", HTTP_POST, handleDbgFlash);
    dbgServer.begin();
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
  if (ENABLE_DEBUG_WEB) {
    dbgServer.handleClient();
    static bool wifiWasUp = false;
    static unsigned long lastUrlLogMs = 0;
    static unsigned long lastWifiRetryMs = 0;

    if (WiFi.status() == WL_CONNECTED) {
      if (!wifiWasUp) {
        wifiWasUp = true;
        MDNS.begin("smartpark-cam");
        printWebPreviewUrl();
        lastUrlLogMs = millis();
      } else if (!webClientSeen && (millis() - lastUrlLogMs >= 5000)) {
        printWebPreviewUrl();
        lastUrlLogMs = millis();
      }
    } else {
      if (wifiWasUp) {
        wifiWasUp = false;
        webClientSeen = false;
        MDNS.end();
      }
      if (millis() - lastUrlLogMs >= 5000) {
        printWebPreviewUrl();
        lastUrlLogMs = millis();
      }
      if (millis() - lastWifiRetryMs >= WIFI_RETRY_MS) {
        lastWifiRetryMs = millis();
        Serial.println("[WiFi] Retrying connection...");
        WiFi.disconnect(false);
        WiFi.begin(WIFI_SSID, WIFI_PASS);
        WiFi.setTxPower(WIFI_POWER_11dBm);
      }
    }
  }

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
