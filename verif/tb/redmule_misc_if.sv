interface redmule_misc_if (
  input logic clk_i,
  input logic rst_ni
);
  logic busy_o;
  logic evt_o;
  // 测试可控硬复位请求 (默认 0 不影响常规用例；置 1 时 uvm_tb_top 拉低 rst_ni)
  logic rst_req = 1'b0;
endinterface
