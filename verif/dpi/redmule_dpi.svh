// -----------------------------------------------------------------------------
// DPI-C FP16 黄金参考模型接口声明
// -----------------------------------------------------------------------------
import "DPI-C" function shortint unsigned redmule_fp16_fma(
  input shortint unsigned a,
  input shortint unsigned b,
  input shortint unsigned c
);

import "DPI-C" function void redmule_fp16_ref_op(
  input  int unsigned      m,
  input  int unsigned      n,
  input  int unsigned      k,
  input  int unsigned      op_code,
  input  shortint unsigned x[],
  input  shortint unsigned w[],
  input  shortint unsigned y[],
  output shortint unsigned z[]
);

import "DPI-C" function void redmule_fp16_ref_gemm(
  input  int unsigned      m,
  input  int unsigned      n,
  input  int unsigned      k,
  input  bit               is_gemm,
  input  shortint unsigned x[],
  input  shortint unsigned w[],
  input  shortint unsigned y[],
  output shortint unsigned z[]
);

import "DPI-C" function int unsigned redmule_fp16_ulp_diff(
  input shortint unsigned a,
  input shortint unsigned b
);

import "DPI-C" function void redmule_fp8_ref_op(
  input  int unsigned  m,
  input  int unsigned  n,
  input  int unsigned  k,
  input  int unsigned  op_code,
  input  bit           is_alt,
  input  byte unsigned x[],
  input  byte unsigned w[],
  input  byte unsigned y[],
  output byte unsigned z[]
);

import "DPI-C" function int unsigned redmule_fp8_ulp_diff(
  input byte unsigned a,
  input byte unsigned b,
  input bit           is_alt
);
