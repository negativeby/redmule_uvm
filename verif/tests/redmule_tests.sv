// -----------------------------------------------------------------------------
// 1. 基础测试类 (组装 redmule_env 并提供统一的任务排空等待辅助任务)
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

  // 等待单次硬件任务完整排空：
  // 针对 Finding #5 (evt_o 早于 i_store_fifo 排空)，先等 evt_o 脉冲，再等 busy_o 拉低并留足响应余量
  virtual task wait_job_done_and_drained();
    do begin
      @(posedge misc_vif.clk_i);
    end while (misc_vif.evt_o !== 1'b1);
    `uvm_info("BASE_TEST", $sformatf("Observed evt_o asserted at %0t", $time), UVM_MEDIUM)

    while (misc_vif.busy_o !== 1'b0) begin
      @(posedge misc_vif.clk_i);
    end
    repeat (3) @(posedge misc_vif.clk_i);
  endtask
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
// 3. 4x4 FP16 MATMUL 端到端冒烟测试：激励与检查解耦，由 redmule_scoreboard 全自动比对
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
    bit [15:0] w_cols[4] = '{16'h3C00, 16'h4000, 16'h4200, 16'h4400}; // 1.0, 2.0, 3.0, 4.0

    phase.raise_objection(this);

    // 1. 预装 4x4 矩阵到共享 mem_model (X 为对角阵 [2,2,1,1]，W 每行 [1,2,3,4])
    for (int r = 0; r < 4; r++) begin
      for (int c = 0; c < 4; c++) begin
        int unsigned byte_off = (r * 4 + c) * 2;
        bit [15:0]   x_val    = (r == c) ? ((r < 2) ? 16'h4000 : 16'h3C00) : 16'h0000;
        env.mem_model.write_fp16(X_ADDR + byte_off, x_val);
        env.mem_model.write_fp16(W_ADDR + byte_off, w_cols[c]);
        env.mem_model.write_fp16(Z_ADDR + byte_off, 16'hDEAD); // 预涂非零毒化值，验证真实写回覆盖
      end
    end

    // 2. 启动配置序列触发 DUT (Scoreboard 自动捕获配置并快照黄金参考)
    seq        = redmule_matmul_4x4_smoke_seq::type_id::create("seq");
    seq.x_addr = X_ADDR;
    seq.w_addr = W_ADDR;
    seq.z_addr = Z_ADDR;
    seq.start(env.p_agent.sqr);

    // 3. 等待硬件完成且 Store FIFO 完全排空 (C4 超时保护与 C1/C2 校验均由 Scoreboard 自动执行)
    wait_job_done_and_drained();

    phase.drop_objection(this);
  endtask
endclass
