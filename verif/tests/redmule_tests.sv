// -----------------------------------------------------------------------------
// 1. 基础测试类 (组装 redmule_env)
// -----------------------------------------------------------------------------
class redmule_base_test extends uvm_test;
  `uvm_component_utils(redmule_base_test)

  redmule_env env;
  misc_vif_t  misc_vif;

  function new(string name = "redmule_base_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    env = redmule_env::type_id::create("env", this);
    if (!uvm_config_db#(misc_vif_t)::get(this, "", "misc_vif", misc_vif))
      `uvm_fatal("NOVIF", "redmule_base_test failed to get misc_vif!")
  endfunction
endclass

// -----------------------------------------------------------------------------
// 2. 控制面冒烟测试：运行 periph_reg_smoke_seq
// -----------------------------------------------------------------------------
class redmule_periph_smoke_test extends redmule_base_test;
  `uvm_component_utils(redmule_periph_smoke_test)

  function new(string name = "redmule_periph_smoke_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual task run_phase(uvm_phase phase);
    periph_reg_smoke_seq seq;
    phase.raise_objection(this);
    seq = periph_reg_smoke_seq::type_id::create("seq");
    seq.start(env.p_agent.sqr);
    repeat (5) @(posedge misc_vif.clk_i);
    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 3. 4x4 FP16 MATMUL 端到端冒烟测试：验证控制面 + TCDM Reactive Slave 全通路
// -----------------------------------------------------------------------------
class redmule_matmul_4x4_smoke_test extends redmule_base_test;
  `uvm_component_utils(redmule_matmul_4x4_smoke_test)

  function new(string name = "redmule_matmul_4x4_smoke_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual task run_phase(uvm_phase phase);
    localparam bit [31:0] X_ADDR = 32'h1C01_0000;
    localparam bit [31:0] W_ADDR = 32'h1C01_1000;
    localparam bit [31:0] Z_ADDR = 32'h1C01_2000;

    redmule_matmul_4x4_smoke_seq seq;
    bit [15:0] w_cols[4]    = '{16'h3C00, 16'h4000, 16'h4200, 16'h4400}; // 1.0, 2.0, 3.0, 4.0
    bit [15:0] exp_2x[4]    = '{16'h4000, 16'h4400, 16'h4600, 16'h4800}; // 2.0, 4.0, 6.0, 8.0
    bit [15:0] exp_1x[4]    = '{16'h3C00, 16'h4000, 16'h4200, 16'h4400}; // 1.0, 2.0, 3.0, 4.0
    shortint unsigned x_arr[];
    shortint unsigned w_arr[];
    shortint unsigned y_arr[];
    shortint unsigned z_gold[];
    int        err_cnt      = 0;

    x_arr  = new[16];
    w_arr  = new[16];
    y_arr  = new[16];
    z_gold = new[16];

    phase.raise_objection(this);

    // 1. 预装 4x4 矩阵到共享 mem_model (X 为对角阵 [2,2,1,1]，W 每行 [1,2,3,4])
    for (int r = 0; r < 4; r++) begin
      for (int c = 0; c < 4; c++) begin
        int unsigned idx      = r * 4 + c;
        int unsigned byte_off = idx * 2;
        bit [15:0] x_val = (r == c) ? ((r < 2) ? 16'h4000 : 16'h3C00) : 16'h0000;
        x_arr[idx] = x_val;
        w_arr[idx] = w_cols[c];
        y_arr[idx] = 16'h0000;
        env.mem_model.write_fp16(X_ADDR + byte_off, x_val);
        env.mem_model.write_fp16(W_ADDR + byte_off, w_cols[c]);
        env.mem_model.write_fp16(Z_ADDR + byte_off, 16'h0000);
      end
    end

    // 调用 DPI-C 黄金模型计算期望输出
    redmule_fp16_ref_gemm(4, 4, 4, 1'b0, x_arr, w_arr, y_arr, z_gold);

    // 2. 启动配置序列触发 DUT
    seq = redmule_matmul_4x4_smoke_seq::type_id::create("seq");
    seq.x_addr = X_ADDR;
    seq.w_addr = W_ADDR;
    seq.z_addr = Z_ADDR;
    seq.start(env.p_agent.sqr);

    // 3. 等待硬件完成中断脉冲 evt_o (带超时保护)
    fork
      begin
        wait (misc_vif.evt_o === 1'b1);
        `uvm_info("MATMUL_TEST", $sformatf("Observed evt_o asserted at %0t", $time), UVM_LOW)
      end
      begin
        #50000ns;
        `uvm_fatal("TIMEOUT", "Timeout waiting for RedMulE evt_o!")
      end
    join_any
    disable fork;

    repeat (5) @(posedge misc_vif.clk_i);

    // 4. 逐元素核对写回内存的 Z 矩阵结果 (同时核对硬编码期望与 DPI-C 黄金结果)
    for (int r = 0; r < 4; r++) begin
      for (int c = 0; c < 4; c++) begin
        int unsigned idx      = r * 4 + c;
        int unsigned byte_off = idx * 2;
        bit [15:0] got = env.mem_model.read_fp16(Z_ADDR + byte_off);
        bit [15:0] exp = (r < 2) ? exp_2x[c] : exp_1x[c];
        int unsigned ulp = redmule_fp16_ulp_diff(got, z_gold[idx]);
        if (got !== exp || ulp != 0) begin
          `uvm_error("MATMUL_TEST",
                     $sformatf("Z[%0d][%0d] mismatch: got=0x%04h exp=0x%04h dpi=0x%04h ulp=%0d",
                               r, c, got, exp, z_gold[idx], ulp))
          err_cnt++;
        end
      end
    end

    if (err_cnt == 0) begin
      `uvm_info("MATMUL_TEST", "PASSED! All 16 FP16 elements of Z[4x4] match DPI-C golden model (0 ULP).", UVM_LOW)
    end

    phase.drop_objection(this);
  endtask
endclass
