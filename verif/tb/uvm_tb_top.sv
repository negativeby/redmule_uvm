`include "uvm_macros.svh"

module uvm_tb_top #(
  parameter bit TB_ENABLE_REORDERING = 1'b0
);
  import uvm_pkg::*;
  import fpnew_pkg::*;
  import redmule_pkg::*;
  import hci_package::*;
  import hwpe_ctrl_package::*;
  import redmule_verif_pkg::*;

  localparam hci_size_parameter_t HciSizeTcdm = '{
    DW:  TB_DW,
    AW:  hci_package::DEFAULT_AW,
    BW:  hci_package::DEFAULT_BW,
    UW:  TB_UW,
    IW:  TB_IW,
    EW:  hci_package::DEFAULT_EW,
    EHW: hci_package::DEFAULT_EHW
  };

  // 时钟与复位 (100 MHz，支持测试通过 misc_if.rst_req 触发运行中硬复位)
  logic clk_i;
  logic init_rst_n;
  logic rst_ni;

  initial begin
    clk_i = 1'b0;
    forever #5ns clk_i = ~clk_i;
  end

  initial begin
    init_rst_n = 1'b0;
    repeat (10) @(posedge clk_i);
    init_rst_n = 1'b1;
  end

  // 3 个物理接口实例
  hci_core_intf #(.DW(TB_DW), .UW(TB_UW))            tcdm_if   (.clk(clk_i));
  hwpe_ctrl_intf_periph #(.ID_WIDTH(TB_PERIPH_ID_W)) periph_if (.clk(clk_i));
  redmule_misc_if                                    misc_if   (.clk_i(clk_i), .rst_ni(rst_ni));

  assign rst_ni = init_rst_n & ~misc_if.rst_req;

  // 控制面 periph_if 与数据面 tcdm_if 均已分别由 periph_driver 和 tcdm_slave_driver 接管驱动

  // 例化被测 DUT (redmule_mm_wrap)
  redmule_mm_wrap #(
    .HCI_SIZE_tcdm           ( HciSizeTcdm          ),
    .DataW                   ( TB_REDMULE_DATA_W    ),
    .MisalignedAccessSupport ( 1                    ),
    .EnableReordering        ( TB_ENABLE_REORDERING ),
    .Height                  ( TB_HEIGHT            ),
    .Width                   ( TB_WIDTH             ),
    .NumPipeRegs             ( TB_NUM_PIPE_REGS     )
  ) i_dut (
    .clk_i       ( clk_i          ),
    .rst_ni      ( rst_ni         ),
    .test_mode_i ( 1'b0           ),
    .busy_o      ( misc_if.busy_o ),
    .evt_o       ( misc_if.evt_o  ),
    .sync_o      (                ),
    .sync_i      ( 1'b0           ),
    .tcdm        ( tcdm_if        ),
    .target      ( periph_if      )
  );

  // 将 3 个接口注册进 uvm_config_db 并启动 UVM
  initial begin
    uvm_config_db#(periph_vif_t)::set(null, "uvm_test_top*", "periph_vif", periph_if);
    uvm_config_db#(tcdm_vif_t)::set(null,   "uvm_test_top*", "tcdm_vif",   tcdm_if);
    uvm_config_db#(misc_vif_t)::set(null,   "uvm_test_top*", "misc_vif",   misc_if);
    run_test();
  end

  // 波形录制
  initial begin
    $fsdbDumpfile("uvm_sim.fsdb");
    $fsdbDumpvars(0, uvm_tb_top);
  end

endmodule
