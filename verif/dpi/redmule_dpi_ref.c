#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include "svdpi.h"

/*
 * 将 IEEE-754 binary16 (FP16) 位模式无损转换为 double
 */
static double fp16_to_double(uint16_t h) {
  uint32_t sign = (uint32_t)(h >> 15) & 0x1U;
  uint32_t exp  = (uint32_t)(h >> 10) & 0x1FU;
  uint32_t frac = (uint32_t)h & 0x3FFU;
  double val;

  if (exp == 0U) {
    if (frac == 0U) {
      return sign ? -0.0 : 0.0;
    }
    /* Subnormal: frac * 2^-24 */
    val = ldexp((double)frac, -24);
    return sign ? -val : val;
  }

  if (exp == 31U) {
    if (frac == 0U) {
      return sign ? -INFINITY : INFINITY;
    }
    return NAN;
  }

  /* Normal: (1024 + frac) * 2^(exp - 15 - 10) */
  val = ldexp((double)(1024U + frac), (int)exp - 25);
  return sign ? -val : val;
}

/*
 * 将 double 按 IEEE-754 Round-to-Nearest-Ties-to-Even (RNE) 舍入为 FP16
 */
static uint16_t double_to_fp16_rne(double d) {
  uint16_t sign;
  double a;
  int e;
  double mant;
  int exp_unbiased;

  if (isnan(d)) {
    return 0x7E00U; /* Canonical quiet NaN */
  }

  sign = signbit(d) ? 0x8000U : 0x0000U;
  a    = fabs(d);

  if (isinf(a) || a >= 65520.0) {
    return (uint16_t)(sign | 0x7C00U);
  }

  if (a == 0.0) {
    return sign;
  }

  mant         = frexp(a, &e) * 2.0; /* 1.0 <= mant < 2.0 */
  exp_unbiased = e - 1;

  if (exp_unbiased >= -14) {
    double scaled   = (mant - 1.0) * 1024.0;
    uint32_t f_int  = (uint32_t)scaled;
    double rem      = scaled - (double)f_int;

    if ((rem > 0.5) || (rem == 0.5 && (f_int & 1U))) {
      f_int++;
    }
    if (f_int >= 1024U) {
      f_int = 0U;
      exp_unbiased++;
    }
    if (exp_unbiased > 15) {
      return (uint16_t)(sign | 0x7C00U);
    }
    return (uint16_t)(sign | ((uint32_t)(exp_unbiased + 15) << 10) | f_int);
  } else {
    /* Subnormal 或下溢至零 (LSB = 2^-24) */
    double scaled   = ldexp(a, 24);
    uint32_t s_int  = (uint32_t)scaled;
    double rem      = scaled - (double)s_int;

    if ((rem > 0.5) || (rem == 0.5 && (s_int & 1U))) {
      s_int++;
    }
    if (s_int >= 1024U) {
      return (uint16_t)(sign | 0x0400U); /* 进位为最小正规数 */
    }
    return (uint16_t)(sign | s_int);
  }
}

/*
 * 单步 FP16 乘加 (FMA with RNE): return fp16(a * b + c)
 */
uint16_t redmule_fp16_fma(uint16_t a, uint16_t b, uint16_t c) {
  double res = fma(fp16_to_double(a), fp16_to_double(b), fp16_to_double(c));
  return double_to_fp16_rne(res);
}

static uint16_t fp16_add_rne(uint16_t a, uint16_t b) {
  return double_to_fp16_rne(fp16_to_double(a) + fp16_to_double(b));
}

static uint16_t fp16_mul_rne(uint16_t a, uint16_t b) {
  return double_to_fp16_rne(fp16_to_double(a) * fp16_to_double(b));
}

static int fp16_is_nan(uint16_t h) {
  return ((h & 0x7FFFU) > 0x7C00U);
}

static uint16_t fp16_min(uint16_t a, uint16_t b) {
  int a_nan = fp16_is_nan(a);
  int b_nan = fp16_is_nan(b);
  if (a_nan && b_nan) return 0x7E00U;
  if (a_nan) return b;
  if (b_nan) return a;
  if (((a & 0x7FFFU) == 0U) && ((b & 0x7FFFU) == 0U)) {
    return ((a | b) & 0x8000U) ? 0x8000U : 0x0000U;
  }
  return (fp16_to_double(a) < fp16_to_double(b)) ? a : b;
}

static uint16_t fp16_max(uint16_t a, uint16_t b) {
  int a_nan = fp16_is_nan(a);
  int b_nan = fp16_is_nan(b);
  if (a_nan && b_nan) return 0x7E00U;
  if (a_nan) return b;
  if (b_nan) return a;
  if (((a & 0x7FFFU) == 0U) && ((b & 0x7FFFU) == 0U)) {
    return ((a & b) & 0x8000U) ? 0x8000U : 0x0000U;
  }
  return (fp16_to_double(a) > fp16_to_double(b)) ? a : b;
}

/*
 * 逐级按硬件归约顺序 (n = 0 .. N-1) 计算 FP16 全部 8 种算子参考矩阵:
 *   op_code: 0=MATMUL, 1=GEMM, 2=ADDMAX, 3=ADDMIN, 4=MULMAX, 5=MULMIN, 6=MAXMIN, 7=MINMAX
 */
void redmule_fp16_ref_op(
  uint32_t m,
  uint32_t n,
  uint32_t k,
  uint32_t op_code,
  const svOpenArrayHandle x,
  const svOpenArrayHandle w,
  const svOpenArrayHandle y,
  const svOpenArrayHandle z
) {
  for (uint32_t mi = 0; mi < m; mi++) {
    for (uint32_t ki = 0; ki < k; ki++) {
      uint32_t z_idx = mi * k + ki;
      uint16_t acc   = 0x0000U;

      /* 除 MATMUL (0) 外，其余 7 种算子均从 Y 载入初始累加值 */
      if (op_code != 0U) {
        const uint16_t *yp = (const uint16_t *)svGetArrElemPtr1(y, (int)z_idx);
        acc = yp ? *yp : 0x0000U;
      }

      for (uint32_t ni = 0; ni < n; ni++) {
        const uint16_t *xp = (const uint16_t *)svGetArrElemPtr1(x, (int)(mi * n + ni));
        const uint16_t *wp = (const uint16_t *)svGetArrElemPtr1(w, (int)(ni * k + ki));
        uint16_t xv = xp ? *xp : 0x0000U;
        uint16_t wv = wp ? *wp : 0x0000U;

        switch (op_code) {
          case 0U: /* MATMUL */
          case 1U: /* GEMM   */
            acc = redmule_fp16_fma(xv, wv, acc);
            break;
          case 2U: /* ADDMAX */
            acc = fp16_max(fp16_add_rne(xv, wv), acc);
            break;
          case 3U: /* ADDMIN */
            acc = fp16_min(fp16_add_rne(xv, wv), acc);
            break;
          case 4U: /* MULMAX */
            acc = fp16_max(fp16_mul_rne(xv, wv), acc);
            break;
          case 5U: /* MULMIN */
            acc = fp16_min(fp16_mul_rne(xv, wv), acc);
            break;
          case 6U: /* MAXMIN */
            acc = fp16_min(fp16_max(xv, wv), acc);
            break;
          case 7U: /* MINMAX */
            acc = fp16_max(fp16_min(xv, wv), acc);
            break;
          default:
            acc = redmule_fp16_fma(xv, wv, acc);
            break;
        }
      }

      uint16_t *zp = (uint16_t *)svGetArrElemPtr1(z, (int)z_idx);
      if (zp) {
        *zp = acc;
      }
    }
  }
}

/*
 * 兼容旧接口：FP16 MATMUL / GEMM 黄金参考矩阵
 */
void redmule_fp16_ref_gemm(
  uint32_t m,
  uint32_t n,
  uint32_t k,
  svBit    is_gemm,
  const svOpenArrayHandle x,
  const svOpenArrayHandle w,
  const svOpenArrayHandle y,
  const svOpenArrayHandle z
) {
  redmule_fp16_ref_op(m, n, k, is_gemm ? 1U : 0U, x, w, y, z);
}

/*
 * 计算两个 FP16 数值之间的 ULP 整数距离 (+0.0 与 -0.0 距离为 0)
 * 若仅一方为 NaN，返回 0xFFFFFFFF
 */
uint32_t redmule_fp16_ulp_diff(uint16_t a, uint16_t b) {
  uint16_t a_abs = a & 0x7FFFU;
  uint16_t b_abs = b & 0x7FFFU;

  int a_nan = (a_abs > 0x7C00U);
  int b_nan = (b_abs > 0x7C00U);
  if (a_nan || b_nan) {
    return (a_nan && b_nan) ? 0U : 0xFFFFFFFFU;
  }

  if (a_abs == 0U && b_abs == 0U) {
    return 0U;
  }

  int32_t ord_a = (a & 0x8000U) ? -(int32_t)a_abs : (int32_t)a_abs;
  int32_t ord_b = (b & 0x8000U) ? -(int32_t)b_abs : (int32_t)b_abs;
  int32_t diff  = ord_a - ord_b;
  return (uint32_t)(diff < 0 ? -diff : diff);
}
