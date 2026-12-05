package redmule_verif_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  import fpnew_pkg::*;
  import redmule_pkg::*;
  import hci_package::*;
  import hwpe_ctrl_package::*;

  // 硬件配置常量 (与 DUT 参数保持严格一致)
  localparam int unsigned TB_HEIGHT         = 8;
  localparam int unsigned TB_WIDTH          = 8;
  localparam int unsigned TB_NUM_PIPE_REGS  = 1;
  localparam int unsigned TB_REDMULE_DATA_W = TB_HEIGHT * (TB_NUM_PIPE_REGS + 1) * 16; // 256-bit
  localparam int unsigned TB_DW             = TB_REDMULE_DATA_W + 32;                   // 288-bit
  localparam int unsigned TB_UW             = hci_package::DEFAULT_UW;
  localparam int unsigned TB_IW             = hci_package::DEFAULT_IW;
  localparam int unsigned TB_PERIPH_ID_W    = 4;

  // 控制面 PeakRDL 寄存器地址偏移常量 (0x00 ~ 0x3C)
  localparam bit [31:0] REG_COMMIT_TRIGGER = 32'h00;
  localparam bit [31:0] REG_ACQUIRE        = 32'h04;
  localparam bit [31:0] REG_AUTOTRIGGER    = 32'h08;
  localparam bit [31:0] REG_STATUS         = 32'h0C;
  localparam bit [31:0] REG_RUNNING_JOB    = 32'h10;
  localparam bit [31:0] REG_SOFT_CLEAR     = 32'h14;
  localparam bit [31:0] REG_MCNFIG0        = 32'h20;
  localparam bit [31:0] REG_MCNFIG1        = 32'h24;
  localparam bit [31:0] REG_MCNFIG2        = 32'h28;
  localparam bit [31:0] REG_X_ADDR         = 32'h2C;
  localparam bit [31:0] REG_W_ADDR         = 32'h30;
  localparam bit [31:0] REG_Z_ADDR         = 32'h34;
  localparam bit [31:0] REG_MOPCNT         = 32'h38;
  localparam bit [31:0] REG_MCNFIG3        = 32'h3C;

  // 统一虚拟接口类型别名
  typedef virtual hwpe_ctrl_intf_periph #(.ID_WIDTH(TB_PERIPH_ID_W)) periph_vif_t;
  typedef virtual hci_core_intf #(.DW(TB_DW), .UW(TB_UW))            tcdm_vif_t;
  typedef virtual redmule_misc_if                                    misc_vif_t;

  // 按严格依赖顺序包含验证组件与测试类
  `include "redmule_dpi.svh"
  `include "periph_agent/periph_seq_item.sv"
  `include "periph_agent/periph_driver.sv"
  `include "periph_agent/periph_monitor.sv"
  `include "periph_agent/periph_agent.sv"
  `include "tcdm_slave_agent/tcdm_seq_item.sv"
  `include "tcdm_slave_agent/tcdm_mem_model.sv"
  `include "tcdm_slave_agent/tcdm_slave_driver.sv"
  `include "tcdm_slave_agent/tcdm_monitor.sv"
  `include "tcdm_slave_agent/tcdm_slave_agent.sv"
  `include "ral/redmule_reg_model.sv"
  `include "ral/periph_reg_adapter.sv"
  `include "redmule_scoreboard.sv"
  `include "redmule_coverage.sv"
  `include "redmule_env.sv"
  `include "periph_seq_lib.sv"
  `include "redmule_tests.sv"

endpackage
