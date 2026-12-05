// -----------------------------------------------------------------------------
// 1. 基础测试类 (组装 redmule_env 并提供统一的任务排空与随机内存预装辅助任务)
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

  // 生成合法且不溢出的随机 FP16 浮点数 (覆盖 ±0.0、正负号与全 10-bit 尾数 RNE 舍入)
  virtual function bit [15:0] rand_fp16_val();
    if ($urandom_range(0, 99) < 15) begin
      return ($urandom_range(0, 1) ? 16'h8000 : 16'h0000);
    end else begin
      bit        sign = bit'($urandom_range(0, 1));
      bit [4:0]  exp  = 5'($urandom_range(10, 16)); // [2^-5, 4.0)
      bit [9:0]  frac = 10'($urandom_range(0, 1023));
      return {sign, exp, frac};
    end
  endfunction

  // 为单次 MATMUL/GEMM 任务初始化内存数据：
  // 在 X/W 有效区外额外预涂非零金丝雀值 (10.0 = 0x4900)，强测 N<=8 与非整块硬件零填充门控！
  virtual function void preload_random_job_mem(redmule_gemm_cfg_seq cfg);
    int unsigned x_elems     = cfg.m_size * cfg.n_size;
    int unsigned w_elems     = cfg.n_size * cfg.k_size;
    int unsigned z_elems     = cfg.m_size * cfg.k_size;
    int unsigned w_pad_elems = 16 * cfg.k_size;
    int unsigned x_pad_elems = ((cfg.m_size + 7) / 8) * 8 * (((cfg.n_size + 15) / 16) * 16);

    env.mem_model.clear();

    // 先在 X/W 扩展分块区涂满非零干扰值 10.0 (0x4900)，若硬件门控漏读必触发大误差
    for (int unsigned i = 0; i < x_pad_elems + 32; i++) begin
      env.mem_model.write_fp16(cfg.x_addr + i * 2, 16'h4900);
    end
    for (int unsigned i = 0; i < ((w_elems > w_pad_elems) ? w_elems : w_pad_elems) + 32; i++) begin
      env.mem_model.write_fp16(cfg.w_addr + i * 2, 16'h4900);
    end

    // 填入真实随机输入矩阵 X[M,N] 与 W[N,K]
    for (int unsigned i = 0; i < x_elems; i++) begin
      env.mem_model.write_fp16(cfg.x_addr + i * 2, rand_fp16_val());
    end
    for (int unsigned i = 0; i < w_elems; i++) begin
      env.mem_model.write_fp16(cfg.w_addr + i * 2, rand_fp16_val());
    end

    // GEMM 预装偏置矩阵 Y[M,K] (默认 y_offs=0 原地累加)；MATMUL 预涂 0xDEAD 毒化值
    for (int unsigned i = 0; i < z_elems; i++) begin
      bit [15:0] init_yz = (cfg.gemm_op == GEMM) ? rand_fp16_val() : 16'hDEAD;
      env.mem_model.write_fp16((cfg.z_addr + cfg.y_offs) + i * 2, init_yz);
    end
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

// -----------------------------------------------------------------------------
// 4. Phase 1 关键边界定向组合测试 (GEMM 偏置 + N<=8 补零 + 奇数 K + 2B 非对齐 + 0/20/60% 反压)
// -----------------------------------------------------------------------------
class redmule_gemm_boundary_test extends redmule_base_test;
  `uvm_component_utils(redmule_gemm_boundary_test)

  function new(string name = "redmule_gemm_boundary_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  protected virtual task run_directed_case(
    gemm_op_e    op,
    bit [15:0]   m,
    bit [15:0]   n,
    bit [15:0]   k,
    bit [5:0]    x_off,
    bit [5:0]    w_off,
    bit [5:0]    z_off,
    int unsigned stall_pct,
    bit          soft_clr
  );
    redmule_gemm_cfg_seq seq = redmule_gemm_cfg_seq::type_id::create("seq");
    if (!seq.randomize() with {
      gemm_op       == op;
      m_size        == m;
      n_size        == n;
      k_size        == k;
      x_byte_off    == x_off;
      w_byte_off    == w_off;
      z_byte_off    == z_off;
      do_soft_clear == soft_clr;
    }) begin
      `uvm_fatal("BOUND_TEST", "Failed to randomize directed boundary sequence!")
    end

    env.t_agent.drv.gnt_stall_pct = stall_pct;
    preload_random_job_mem(seq);
    seq.start(env.p_agent.sqr);
    wait_job_done_and_drained();
  endtask

  virtual task run_phase(uvm_phase phase);
    bit no_soft_clr = $test$plusargs("NO_SOFT_CLEAR");
    phase.raise_objection(this);

    // 场景 A: 8x8x8 GEMM 原地累加 (验证 Y 偏置读取 + M=8 满行下 Finding #5 最后 2 拍有效写回排空)
    run_directed_case(GEMM,   16'd8,  16'd8,  16'd8,  6'h00, 6'h00, 6'h00, 0,  1'b1);

    // 场景 B: 5x3x7 MATMUL (验证 N<=8 零填充门控 + 奇数 K=7 歪步长 + 2B 半字非对齐首地址 + 20% 反压)
    run_directed_case(MATMUL, 16'd5,  16'd3,  16'd7,  6'h02, 6'h06, 6'h0A, 20, !no_soft_clr);

    // 场景 C: 13x19x21 GEMM (验证 M>8/N>16/K>16 多分块非方阵 + 奇数 K=21 + 非对齐基址 + 60% 重度反压)
    run_directed_case(GEMM,   16'd13, 16'd19, 16'd21, 6'h04, 6'h02, 6'h06, 60, !no_soft_clr);

    // 场景 D: 1x1x1 最小退化单元素边界 + GEMM + 2B 非对齐
    run_directed_case(GEMM,   16'd1,  16'd1,  16'd1,  6'h02, 6'h02, 6'h02, 20, !no_soft_clr);

    env.t_agent.drv.gnt_stall_pct = 0;
    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 5. Phase 1 受约束随机回归测试 (CRV)：随机扫掠 P1-F1 ~ P1-F4 全部维度/对齐/算子/反压档位
//    默认每笔任务前执行 soft_clear (与官方 sw/redmule.c 一致)；加 +NO_SOFT_CLEAR 可复现 Finding #6
// -----------------------------------------------------------------------------
class redmule_phase1_crv_test extends redmule_base_test;
  `uvm_component_utils(redmule_phase1_crv_test)

  int unsigned num_jobs    = 12;
  bit          no_soft_clr = 1'b0;

  function new(string name = "redmule_phase1_crv_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    int unsigned plus_jobs;
    super.build_phase(phase);
    if ($value$plusargs("NUM_JOBS=%d", plus_jobs) && plus_jobs > 0) begin
      num_jobs = plus_jobs;
    end
    no_soft_clr = $test$plusargs("NO_SOFT_CLEAR");
  endfunction

  virtual task run_phase(uvm_phase phase);
    int unsigned stall_choices[3] = '{0, 20, 60};
    phase.raise_objection(this);

    for (int unsigned j = 0; j < num_jobs; j++) begin
      redmule_gemm_cfg_seq seq = redmule_gemm_cfg_seq::type_id::create($sformatf("crv_seq_%0d", j));
      int unsigned         stall_sel = stall_choices[$urandom_range(0, 2)];
      int unsigned         plus_stall;

      if ($value$plusargs("GNT_STALL_PCT=%d", plus_stall)) begin
        stall_sel = plus_stall;
      end

      if (!seq.randomize() with {
        do_soft_clear == ((j == 0) ? 1'b1 : !no_soft_clr);
      }) begin
        `uvm_fatal("CRV_TEST", $sformatf("Randomization failed at job %0d!", j))
      end

      env.t_agent.drv.gnt_stall_pct = stall_sel;
      `uvm_info("CRV_TEST",
                $sformatf("=== Starting CRV Job %0d/%0d (gnt_stall=%0d%%) ===",
                          j + 1, num_jobs, stall_sel),
                UVM_LOW)

      preload_random_job_mem(seq);
      seq.start(env.p_agent.sqr);
      wait_job_done_and_drained();
    end

    env.t_agent.drv.gnt_stall_pct = 0;
    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 6. UVM RAL 寄存器专项测试：
//    1) 复位值镜像校验 (所有 RW 配置寄存器)
//    2) 交替位翻转 (0xA5A55A5A / 0x5A5AA5A5) 读写与显式预测镜像核对
//    3) 全程仅通过 RAL 字段名配置并运行一笔 4x4 FP16 MATMUL (由 Scoreboard 自动比对)
// -----------------------------------------------------------------------------
class redmule_ral_reg_test extends redmule_base_test;
  `uvm_component_utils(redmule_ral_reg_test)

  function new(string name = "redmule_ral_reg_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual task run_phase(uvm_phase phase);
    uvm_status_e      status;
    uvm_reg_data_t    rd_data;
    uvm_reg           rw_regs[$];
    bit [31:0]        patterns[2] = '{32'hA5A5_5A5A, 32'h5A5A_A5A5};
    localparam bit [31:0] X_ADDR = 32'h1C01_0000;
    localparam bit [31:0] W_ADDR = 32'h1C01_1000;
    localparam bit [31:0] Z_ADDR = 32'h1C01_2000;
    bit [15:0] w_cols[4] = '{16'h3C00, 16'h4000, 16'h4200, 16'h4400};

    phase.raise_objection(this);

    // 1. 软复位 + 等待清零窗口 + 申请任务槽位 (避开 Finding #4 盲读 commit_trigger)
    env.reg_model.soft_clear.write(status, 32'h0);
    env.reg_model.reset();
    env.reg_model.status.read(status, rd_data);
    env.reg_model.status.read(status, rd_data);
    do begin
      env.reg_model.acquire.read(status, rd_data);
    end while (rd_data[31] == 1'b1);
    `uvm_info("RAL_TEST", $sformatf("Acquired job slot via RAL: id=%0d", rd_data), UVM_LOW)

    // 2. 对全部 8 个可读写配置寄存器做复位值与交替位翻转镜像校验
    rw_regs.push_back(env.reg_model.autotrigger);
    rw_regs.push_back(env.reg_model.mcnfig0);
    rw_regs.push_back(env.reg_model.mcnfig1);
    rw_regs.push_back(env.reg_model.mcnfig2);
    rw_regs.push_back(env.reg_model.x_addr);
    rw_regs.push_back(env.reg_model.w_addr);
    rw_regs.push_back(env.reg_model.z_addr);
    rw_regs.push_back(env.reg_model.mcnfig3);

    foreach (rw_regs[i]) begin
      rw_regs[i].mirror(status, UVM_CHECK);
    end
    `uvm_info("RAL_TEST", "All 8 RW configuration registers passed reset-value mirror check.", UVM_LOW)

    foreach (patterns[p]) begin
      foreach (rw_regs[i]) begin
        rw_regs[i].write(status, patterns[p]);
        rw_regs[i].mirror(status, UVM_CHECK);
      end
    end
    // 恢复 autotrigger_n = 0，避免影响后续单任务触发
    env.reg_model.autotrigger.write(status, 32'h0);
    env.reg_model.autotrigger.mirror(status, UVM_CHECK);
    `uvm_info("RAL_TEST", "All 8 RW configuration registers passed walking-pattern write/mirror check.", UVM_LOW)

    // 3. 预装 4x4 矩阵，全程通过 RAL 字段名配寄存器并触发计算
    env.mem_model.clear();
    for (int r = 0; r < 4; r++) begin
      for (int c = 0; c < 4; c++) begin
        int unsigned byte_off = (r * 4 + c) * 2;
        bit [15:0]   x_val    = (r == c) ? ((r < 2) ? 16'h4000 : 16'h3C00) : 16'h0000;
        env.mem_model.write_fp16(X_ADDR + byte_off, x_val);
        env.mem_model.write_fp16(W_ADDR + byte_off, w_cols[c]);
        env.mem_model.write_fp16(Z_ADDR + byte_off, 16'hDEAD);
      end
    end

    env.reg_model.x_addr.write(status, X_ADDR);
    env.reg_model.w_addr.write(status, W_ADDR);
    env.reg_model.z_addr.write(status, Z_ADDR);

    env.reg_model.mcnfig0.m_size.set(4);
    env.reg_model.mcnfig0.k_size.set(4);
    env.reg_model.mcnfig0.update(status);

    env.reg_model.mcnfig1.n_size.set(4);
    env.reg_model.mcnfig1.receive_x.set(0);
    env.reg_model.mcnfig1.send_x.set(0);
    env.reg_model.mcnfig1.receive_w.set(0);
    env.reg_model.mcnfig1.send_w.set(0);
    env.reg_model.mcnfig1.gemm_ops.set(MATMUL);
    env.reg_model.mcnfig1.gemm_input_fmt.set(Float16);
    env.reg_model.mcnfig1.gemm_output_fmt.set(Float16);
    env.reg_model.mcnfig1.update(status);

    env.reg_model.mcnfig2.write(status, 32'h0);
    env.reg_model.mcnfig3.write(status, 32'h0);
    env.reg_model.commit_trigger.write(status, 32'h0);

    wait_job_done_and_drained();
    `uvm_info("RAL_TEST", "End-to-end 4x4 MATMUL configured via RAL completed.", UVM_LOW)

    phase.drop_objection(this);
  endtask
endclass
