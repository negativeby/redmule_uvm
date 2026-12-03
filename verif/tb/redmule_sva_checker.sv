module redmule_sva_checker #(
  parameter int unsigned PERIPH_IW = 4,
  parameter int unsigned DW        = 288,
  parameter int unsigned UW        = 1,
  parameter int unsigned IW        = 1
)(
  input logic                  clk_i,
  input logic                  rst_ni,
  // Periph 控制面信号
  input logic                  periph_req,
  input logic                  periph_gnt,
  input logic [31:0]           periph_add,
  input logic                  periph_wen,
  input logic [3:0]            periph_be,
  input logic [31:0]           periph_data,
  input logic [PERIPH_IW-1:0]  periph_id,
  // TCDM 数据面请求与响应信号
  input logic                  tcdm_req,
  input logic                  tcdm_gnt,
  input logic [31:0]           tcdm_add,
  input logic                  tcdm_wen,
  input logic [DW/8-1:0]       tcdm_be,
  input logic [DW-1:0]         tcdm_data,
  input logic [IW-1:0]         tcdm_id,
  input logic [UW-1:0]         tcdm_user,
  input logic                  tcdm_r_valid,
  input logic                  tcdm_r_ready,
  input logic [DW-1:0]         tcdm_r_data,
  input logic [IW-1:0]         tcdm_r_id,
  input logic [UW-1:0]         tcdm_r_user,
  input logic                  tcdm_r_opc
);

  initial begin
    $display("[SVA] Protocol checker successfully bound at: %m");
  end

  // 断言 1: Periph 发起请求但未被 gnt 接收时，控制信号 (含 id，写操作含 data) 必须保持稳定
  property p_periph_req_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (periph_req && !periph_gnt) |=> (
      $stable(periph_req) && $stable(periph_add) &&
      $stable(periph_wen) && $stable(periph_be)  &&
      $stable(periph_id)  &&
      (periph_wen || $stable(periph_data))
    );
  endproperty
  assert property (p_periph_req_stable)
    else $error("[SVA_ERR] Periph request changed while stalled (req=1, gnt=0)!");

  // 断言 2: TCDM 发起请求但未被 gnt 接收时，地址/使能/标签 (写操作含 be 与 data) 必须稳定
  property p_tcdm_req_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (tcdm_req && !tcdm_gnt) |=> (
      $stable(tcdm_req) && $stable(tcdm_add) && $stable(tcdm_wen) &&
      $stable(tcdm_id)  && $stable(tcdm_user) &&
      (tcdm_wen || ($stable(tcdm_be) && $stable(tcdm_data)))
    );
  endproperty
  assert property (p_tcdm_req_stable)
    else $error("[SVA_ERR] TCDM request changed while stalled (req=1, gnt=0)!");

  // 断言 3: TCDM 响应通道 r_valid 拉高且 DUT 未拉高 r_ready 时，返回数据、标签与错误标志必须稳定
  property p_tcdm_rsp_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (tcdm_r_valid && !tcdm_r_ready) |=> (
      $stable(tcdm_r_valid) && $stable(tcdm_r_data) &&
      $stable(tcdm_r_id)    && $stable(tcdm_r_user) &&
      $stable(tcdm_r_opc)
    );
  endproperty
  assert property (p_tcdm_rsp_stable)
    else $error("[SVA_ERR] TCDM response changed while r_ready=0!");

endmodule
