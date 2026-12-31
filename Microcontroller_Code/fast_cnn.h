#pragma once
#include <cstdint>

// Placeholder until replaced with Colab's exported fast_cnn.h
constexpr bool FAST_CNN_READY = false;
constexpr int  FAST_CNN_W = 24;
constexpr int  FAST_CNN_H = 24;
static const int8_t FAST_CNN_QUANT_LUT[256] = {};

inline void fastCnnClassify(const int8_t*, uint8_t& outCls, uint8_t& outConf) {
  outCls  = 2; // CLS_UNDEFINED (Rule 2 blocks Neon commits until real weights are dropped in)
  outConf = 0;
}
