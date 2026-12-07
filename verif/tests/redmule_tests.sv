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
  virtual function void preload_random_job_mem(redmule_gemm_cfg_seq cfg, bit clear_mem = 1'b1);
    int unsigned x_elems     = cfg.m_size * cfg.n_size;
    int unsigned w_elems     = cfg.n_size * cfg.k_size;
    int unsigned z_elems     = cfg.m_size * cfg.k_size;
    int unsigned w_pad_elems = 16 * cfg.k_size;
    int unsigned x_pad_elems = ((cfg.m_size + 7) / 8) * 8 * (((cfg.n_size + 15) / 16) * 16);

    if (clear_mem) begin
      env.mem_model.clear();
    end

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

// -----------------------------------------------------------------------------
// 7. Phase 2 P2-F1：双上下文背靠背调度测试 (NB_CONTEXT=2 + 满队列阻塞 + 槽位滚动复用)
// -----------------------------------------------------------------------------
class redmule_dual_ctx_b2b_test extends redmule_base_test;
  `uvm_component_utils(redmule_dual_ctx_b2b_test)

  localparam bit [31:0] ERR_JOB_QUEUE_FULL = 32'hFFFF_FFFF;
  localparam bit [31:0] ERR_JOB_ACQUIRED   = 32'hFFFF_FFFE;

  function new(string name = "redmule_dual_ctx_b2b_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // 辅助任务：通过 RAL 将一笔任务的配置写入当前已 acquire 的上下文槽位并触发提交
  protected virtual task ral_cfg_and_commit(redmule_gemm_cfg_seq cfg);
    uvm_status_e status;
    env.reg_model.x_addr.write(status, cfg.x_addr);
    env.reg_model.w_addr.write(status, cfg.w_addr);
    env.reg_model.z_addr.write(status, cfg.z_addr);

    env.reg_model.mcnfig0.m_size.set(cfg.m_size);
    env.reg_model.mcnfig0.k_size.set(cfg.k_size);
    env.reg_model.mcnfig0.update(status);

    env.reg_model.mcnfig1.n_size.set(cfg.n_size);
    env.reg_model.mcnfig1.receive_x.set(0);
    env.reg_model.mcnfig1.send_x.set(0);
    env.reg_model.mcnfig1.receive_w.set(0);
    env.reg_model.mcnfig1.send_w.set(0);
    env.reg_model.mcnfig1.gemm_ops.set(cfg.gemm_op);
    env.reg_model.mcnfig1.gemm_input_fmt.set(Float16);
    env.reg_model.mcnfig1.gemm_output_fmt.set(Float16);
    env.reg_model.mcnfig1.update(status);

    env.reg_model.mcnfig2.write(status, cfg.y_offs);
    env.reg_model.mcnfig3.write(status, {16'h0, cfg.w_cols_offset});
    env.reg_model.commit_trigger.write(status, 32'h0);
  endtask

  // 辅助函数：构造一笔固定参数与独立地址段的任务描述
  protected virtual function redmule_gemm_cfg_seq make_job_cfg(
    string       name,
    gemm_op_e    op,
    int unsigned m,
    int unsigned n,
    int unsigned k,
    bit [31:0]   x_base,
    bit [31:0]   w_base,
    bit [31:0]   z_base
  );
    redmule_gemm_cfg_seq cfg = redmule_gemm_cfg_seq::type_id::create(name);
    cfg.gemm_op       = op;
    cfg.m_size        = m[15:0];
    cfg.n_size        = n[15:0];
    cfg.k_size        = k[15:0];
    cfg.x_addr        = x_base;
    cfg.w_addr        = w_base;
    cfg.z_addr        = z_base;
    cfg.y_offs        = 32'h0;
    cfg.w_cols_offset = 16'h0;
    return cfg;
  endfunction

  virtual task run_phase(uvm_phase phase);
    uvm_status_e         status;
    uvm_reg_data_t       acq_id0, acq_dup, acq_id1, acq_full, acq_id2;
    uvm_reg_data_t       hw_status, hw_running_id;
    redmule_gemm_cfg_seq job0, job1, job2;
    int unsigned         poll_cnt;

    phase.raise_objection(this);

    // 1. 预先在 3 块互不重叠的内存区域装好 3 笔任务的随机 FP16 矩阵
    //    Job 0 选 8x16x16 GEMM (运行足够长，确保下发 Job 1 时 Job 0 仍在执行)
    job0 = make_job_cfg("job0", GEMM,   8, 16, 16, 32'h1C01_0000, 32'h1C02_0000, 32'h1C03_0000);
    job1 = make_job_cfg("job1", MATMUL, 8,  8, 16, 32'h1C04_0000, 32'h1C05_0000, 32'h1C06_0000);
    job2 = make_job_cfg("job2", GEMM,   8, 12,  8, 32'h1C07_0000, 32'h1C08_0000, 32'h1C09_0000);

    preload_random_job_mem(job0, 1'b1);
    preload_random_job_mem(job1, 1'b0);
    preload_random_job_mem(job2, 1'b0);

    // 2. 软复位清空硬件上下文队列，等 2 次 status 读渡过 4 拍清零窗
    env.reg_model.soft_clear.write(status, 32'h0);
    env.reg_model.reset();
    env.reg_model.status.read(status, hw_status);
    env.reg_model.status.read(status, hw_status);

    // 3. 申请第 1 个槽位 (Job 0) + 验证未提交前重复 acquire 返回 0xFFFF_FFFE
    env.reg_model.acquire.read(status, acq_id0);
    if (acq_id0[31] !== 1'b0)
      `uvm_fatal("B2B_TEST", $sformatf("Expected valid Job 0 slot, got 0x%08h!", acq_id0))
    `uvm_info("B2B_TEST", $sformatf("[Step 1] Acquired slot for Job 0: id=%0d", acq_id0), UVM_LOW)

    env.reg_model.acquire.read(status, acq_dup);
    if (acq_dup !== ERR_JOB_ACQUIRED) begin
      `uvm_error("B2B_TEST", $sformatf("Double acquire before commit expected 0x%08h, got 0x%08h!",
                                       ERR_JOB_ACQUIRED, acq_dup))
    end else begin
      `uvm_info("B2B_TEST",
                $sformatf("[Step 1] Double-acquire guard verified: got 0x%08h (JOB_ACQUIRED).", acq_dup),
                UVM_LOW)
    end

    ral_cfg_and_commit(job0);
    `uvm_info("B2B_TEST", "[Step 1] Committed Job 0 (8x16x16 GEMM) — DUT starts running immediately.", UVM_LOW)

    // 4. 不等 Job 0 结束，背靠背申请第 2 个槽位 (Job 1) 并提交排队
    env.reg_model.acquire.read(status, acq_id1);
    if (acq_id1[31] !== 1'b0 || acq_id1 == acq_id0)
      `uvm_fatal("B2B_TEST", $sformatf("Expected distinct Job 1 slot, got 0x%08h (id0=%0d)!", acq_id1, acq_id0))
    `uvm_info("B2B_TEST", $sformatf("[Step 2] Back-to-back acquired slot for Job 1: id=%0d (busy_o=%0b)",
                                    acq_id1, misc_vif.busy_o), UVM_LOW)

    ral_cfg_and_commit(job1);
    `uvm_info("B2B_TEST", $sformatf("[Step 2] Committed Job 1 (8x8x16 MATMUL) while Job 0 is running (busy_o=%0b).",
                                    misc_vif.busy_o), UVM_LOW)

    // 5. 此时 NB_CONTEXT=2 已满，再次 acquire 必须返回 0xFFFF_FFFF (JOB_QUEUE_FULL)
    env.reg_model.acquire.read(status, acq_full);
    env.reg_model.status.read(status, hw_status);
    env.reg_model.running_job.read(status, hw_running_id);
    if (acq_full !== ERR_JOB_QUEUE_FULL) begin
      `uvm_error("B2B_TEST", $sformatf("Full-queue acquire expected 0x%08h, got 0x%08h (status=0x%08h, running=%0d)!",
                                       ERR_JOB_QUEUE_FULL, acq_full, hw_status, hw_running_id))
    end else begin
      `uvm_info("B2B_TEST",
                $sformatf("[Step 3] Queue-full blocking verified: acquire=0x%08h (status=0x%08h, running_job=%0d).",
                          acq_full, hw_status, hw_running_id),
                UVM_LOW)
    end

    // 6. 等第 1 个 evt_o (Job 0 完成，硬件无缝切入 Job 1)，轮询 acquire 验证槽位释放并滚动续发 Job 2
    do begin
      @(posedge misc_vif.clk_i);
    end while (misc_vif.evt_o !== 1'b1);
    `uvm_info("B2B_TEST", $sformatf("[Step 4] Observed 1st evt_o (Job 0 done) at %0t.", $time), UVM_LOW)

    poll_cnt = 0;
    do begin
      env.reg_model.acquire.read(status, acq_id2);
      poll_cnt++;
    end while (acq_id2[31] == 1'b1 && poll_cnt < 50);

    if (acq_id2[31] !== 1'b0) begin
      `uvm_fatal("B2B_TEST", $sformatf("Slot did not free within %0d polls after Job 0 evt_o (last=0x%08h)!",
                                       poll_cnt, acq_id2))
    end
    `uvm_info("B2B_TEST",
              $sformatf("[Step 4] Slot freed after %0d poll(s): acquired Job 2 id=%0d (busy_o=%0b).",
                        poll_cnt, acq_id2, misc_vif.busy_o),
              UVM_LOW)

    ral_cfg_and_commit(job2);
    `uvm_info("B2B_TEST", "[Step 4] Committed Job 2 (8x12x8 GEMM) back-to-back behind Job 1.", UVM_LOW)

    // 7. 等待 Job 1 与 Job 2 的 2 次 evt_o 全部到达且 busy_o 拉低排空
    do begin
      @(posedge misc_vif.clk_i);
    end while (misc_vif.evt_o !== 1'b1);
    `uvm_info("B2B_TEST", $sformatf("[Step 5] Observed 2nd evt_o (Job 1 done) at %0t.", $time), UVM_LOW)

    wait_job_done_and_drained();
    `uvm_info("B2B_TEST", "[Step 5] Observed 3rd evt_o (Job 2 done) and DUT drained.", UVM_LOW)

    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 8. Phase 2 P2-F2：6 种极值算子验证 (ADDMAX/ADDMIN/MULMAX/MULMIN/MAXMIN/MINMAX)
//    默认遍历对齐维度 (8x16x16)，支持 +TEST_NEG_PAD=1 探测 N<=8 零填充与负数极值交互
// -----------------------------------------------------------------------------
class redmule_extreme_ops_test extends redmule_base_test;
  `uvm_component_utils(redmule_extreme_ops_test)

  function new(string name = "redmule_extreme_ops_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // 生成严格负数 FP16 ([-4.0, -0.5])，用于探测 N<=8 补零是否污染负极大值
  protected virtual function bit [15:0] rand_neg_fp16_val();
    bit [4:0] exp  = 5'($urandom_range(14, 16));
    bit [9:0] frac = 10'($urandom_range(0, 1023));
    return {1'b1, exp, frac};
  endfunction

  protected virtual task run_single_op(
    gemm_op_e    op,
    int unsigned m,
    int unsigned n,
    int unsigned k,
    bit          all_neg
  );
    uvm_status_e   status;
    uvm_reg_data_t acq_id, hw_status;
    bit [31:0]     X_ADDR = 32'h1C01_0000;
    bit [31:0]     W_ADDR = 32'h1C02_0000;
    bit [31:0]     Z_ADDR = 32'h1C03_0000;

    env.mem_model.clear();
    for (int unsigned i = 0; i < m * n; i++) begin
      env.mem_model.write_fp16(X_ADDR + i * 2, all_neg ? rand_neg_fp16_val() : rand_fp16_val());
    end
    for (int unsigned i = 0; i < n * k; i++) begin
      env.mem_model.write_fp16(W_ADDR + i * 2, all_neg ? rand_neg_fp16_val() : rand_fp16_val());
    end
    for (int unsigned i = 0; i < m * k; i++) begin
      env.mem_model.write_fp16(Z_ADDR + i * 2, all_neg ? rand_neg_fp16_val() : rand_fp16_val());
    end

    env.reg_model.soft_clear.write(status, 32'h0);
    env.reg_model.reset();
    env.reg_model.status.read(status, hw_status);
    env.reg_model.status.read(status, hw_status);

    do begin
      env.reg_model.acquire.read(status, acq_id);
    end while (acq_id[31] == 1'b1);

    env.reg_model.x_addr.write(status, X_ADDR);
    env.reg_model.w_addr.write(status, W_ADDR);
    env.reg_model.z_addr.write(status, Z_ADDR);

    env.reg_model.mcnfig0.m_size.set(m[15:0]);
    env.reg_model.mcnfig0.k_size.set(k[15:0]);
    env.reg_model.mcnfig0.update(status);

    env.reg_model.mcnfig1.n_size.set(n[15:0]);
    env.reg_model.mcnfig1.receive_x.set(0);
    env.reg_model.mcnfig1.send_x.set(0);
    env.reg_model.mcnfig1.receive_w.set(0);
    env.reg_model.mcnfig1.send_w.set(0);
    env.reg_model.mcnfig1.gemm_ops.set(op);
    env.reg_model.mcnfig1.gemm_input_fmt.set(Float16);
    env.reg_model.mcnfig1.gemm_output_fmt.set(Float16);
    env.reg_model.mcnfig1.update(status);

    env.reg_model.mcnfig2.write(status, 32'h0);
    env.reg_model.mcnfig3.write(status, 32'h0);
    env.reg_model.commit_trigger.write(status, 32'h0);

    `uvm_info("EXTREME_TEST",
              $sformatf("Running %s (%0dx%0dx%0d, all_neg=%0b)...", op.name(), m, n, k, all_neg),
              UVM_LOW)
    wait_job_done_and_drained();
  endtask

  virtual task run_phase(uvm_phase phase);
    gemm_op_e ops[6] = '{ADDMAX, ADDMIN, MULMAX, MULMIN, MAXMIN, redmule_pkg::MINMAX};
    bit       test_neg_pad = 1'b0;

    phase.raise_objection(this);
    void'($value$plusargs("TEST_NEG_PAD=%d", test_neg_pad));

    // 1. 全 6 种极值算子在无补零对齐维度 (8x16x16) 下的功能与 0-ULP 校验
    foreach (ops[i]) begin
      run_single_op(ops[i], 8, 16, 16, 1'b0);
    end

    // 2. 可选负向边界探测：N=4 (触发硬件零填充) + 全负数输入
    if (test_neg_pad) begin
      `uvm_info("EXTREME_TEST", "Probing Watchlist #1: N=4 zero-padding with all-negative inputs...", UVM_LOW)
      run_single_op(ADDMAX, 8, 4, 8, 1'b1);
      run_single_op(redmule_pkg::MINMAX, 8, 4, 8, 1'b1);
    end

    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 9. Phase 2 P2-F3：混合精度测试 (Float8=E5M2 / Float8Alt=E4M3 -> 内部 FP16 -> FP8)
//    同时验证 redmule_castin / redmule_castout 硬件转换路径与 Finding #9 步长/be 行为
// -----------------------------------------------------------------------------
class redmule_mixed_prec_test extends redmule_base_test;
  `uvm_component_utils(redmule_mixed_prec_test)

  function new(string name = "redmule_mixed_prec_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // 生成合法且不易溢出的随机 FP8 (E5M2) / FP8ALT (E4M3) 值，包含 ±0.0 与正负数
  protected virtual function byte unsigned rand_fp8_val(bit is_alt);
    if ($urandom_range(0, 99) < 15) begin
      return ($urandom_range(0, 1) ? 8'h80 : 8'h00);
    end else if (!is_alt) begin
      // fpnew FP8 = E5M2 (bias=15): exp in [13..16] -> [0.25, 3.5]
      bit       sign = bit'($urandom_range(0, 1));
      bit [4:0] exp  = 5'($urandom_range(13, 16));
      bit [1:0] frac = 2'($urandom_range(0, 3));
      return {sign, exp, frac};
    end else begin
      // fpnew FP8ALT = E4M3 (bias=7): exp in [5..8] -> [0.25, 3.75]
      bit       sign = bit'($urandom_range(0, 1));
      bit [3:0] exp  = 4'($urandom_range(5, 8));
      bit [2:0] frac = 3'($urandom_range(0, 7));
      return {sign, exp, frac};
    end
  endfunction

  // 按硬件默认 FpFormat=FP16 下的 32B/16元素步长排布写入单个 FP8 元素 (每 32B 低 16B 有效)
  protected virtual function bit [31:0] fp8_addr(
    bit [31:0]   base,
    int unsigned r,
    int unsigned c,
    int unsigned cols
  );
    return base + r * (cols * 2) + (c / 16) * 32 + (c % 16);
  endfunction

  protected virtual task run_fp8_job(
    gemm_fmt_e   in_fmt,
    gemm_op_e    op,
    int unsigned m,
    int unsigned n,
    int unsigned k
  );
    uvm_status_e   status;
    uvm_reg_data_t acq_id, hw_status;
    bit            is_alt = (in_fmt == Float8Alt);
    bit [31:0]     X_ADDR = 32'h1C01_0000;
    bit [31:0]     W_ADDR = 32'h1C02_0000;
    bit [31:0]     Z_ADDR = 32'h1C03_0000;

    env.mem_model.clear();

    // 在每 32B 块的高 16B 填入非零毒化字节 0xA5，验证 redmule_castin 确实只读低 16B、
    // 且 redmule_castout 会将 Z 的高 16B 覆写为 0x00 (Finding #9)
    for (int unsigned b = 0; b < m * n * 2; b++) env.mem_model.write_byte(X_ADDR + b, 8'hA5);
    for (int unsigned b = 0; b < n * k * 2; b++) env.mem_model.write_byte(W_ADDR + b, 8'hA5);
    for (int unsigned b = 0; b < m * k * 2; b++) env.mem_model.write_byte(Z_ADDR + b, 8'hA5);

    for (int unsigned r = 0; r < m; r++) begin
      for (int unsigned c = 0; c < n; c++) begin
        env.mem_model.write_byte(fp8_addr(X_ADDR, r, c, n), rand_fp8_val(is_alt));
      end
    end
    for (int unsigned r = 0; r < n; r++) begin
      for (int unsigned c = 0; c < k; c++) begin
        env.mem_model.write_byte(fp8_addr(W_ADDR, r, c, k), rand_fp8_val(is_alt));
      end
    end
    for (int unsigned r = 0; r < m; r++) begin
      for (int unsigned c = 0; c < k; c++) begin
        byte unsigned yv = (op != MATMUL) ? rand_fp8_val(is_alt) : 8'hDE;
        env.mem_model.write_byte(fp8_addr(Z_ADDR, r, c, k), yv);
      end
    end

    env.reg_model.soft_clear.write(status, 32'h0);
    env.reg_model.reset();
    env.reg_model.status.read(status, hw_status);
    env.reg_model.status.read(status, hw_status);

    do begin
      env.reg_model.acquire.read(status, acq_id);
    end while (acq_id[31] == 1'b1);

    env.reg_model.x_addr.write(status, X_ADDR);
    env.reg_model.w_addr.write(status, W_ADDR);
    env.reg_model.z_addr.write(status, Z_ADDR);

    env.reg_model.mcnfig0.m_size.set(m[15:0]);
    env.reg_model.mcnfig0.k_size.set(k[15:0]);
    env.reg_model.mcnfig0.update(status);

    env.reg_model.mcnfig1.n_size.set(n[15:0]);
    env.reg_model.mcnfig1.receive_x.set(0);
    env.reg_model.mcnfig1.send_x.set(0);
    env.reg_model.mcnfig1.receive_w.set(0);
    env.reg_model.mcnfig1.send_w.set(0);
    env.reg_model.mcnfig1.gemm_ops.set(op);
    env.reg_model.mcnfig1.gemm_input_fmt.set(in_fmt);
    env.reg_model.mcnfig1.gemm_output_fmt.set(Float16);
    env.reg_model.mcnfig1.update(status);

    env.reg_model.mcnfig2.write(status, 32'h0);
    env.reg_model.mcnfig3.write(status, 32'h0);
    env.reg_model.commit_trigger.write(status, 32'h0);

    `uvm_info("MIXED_TEST",
              $sformatf("Running %s (%s -> FP16 -> %s) %0dx%0dx%0d...",
                        op.name(), in_fmt.name(), in_fmt.name(), m, n, k),
              UVM_LOW)
    wait_job_done_and_drained();
  endtask

  virtual task run_phase(uvm_phase phase);
    phase.raise_objection(this);

    // 1. Float8 (硬件 fpnew::FP8 = E5M2): MATMUL, GEMM, 以及多 K 分块 (K=32)
    run_fp8_job(Float8,    MATMUL, 8, 16, 16);
    run_fp8_job(Float8,    GEMM,   8, 16, 16);
    run_fp8_job(Float8,    GEMM,   8, 16, 32);

    // 2. Float8Alt (硬件 fpnew::FP8ALT = E4M3): MATMUL, GEMM, 以及极值算子 ADDMAX
    run_fp8_job(Float8Alt, MATMUL, 8, 16, 16);
    run_fp8_job(Float8Alt, GEMM,   8, 16, 16);
    run_fp8_job(Float8Alt, ADDMAX, 8, 16, 16);

    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 10. Phase 2 P2-F4：子矩阵偏移测试 (非零 y_offs 非原地 GEMM + w_cols_offset 环回)
//     严格按寄存器规范黑盒编写激励，验证非原地 Y 保真及对齐/非对齐列偏移环回写回
// -----------------------------------------------------------------------------
class redmule_submatrix_offset_test extends redmule_base_test;
  `uvm_component_utils(redmule_submatrix_offset_test)

  function new(string name = "redmule_submatrix_offset_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  protected virtual task run_offset_job(
    gemm_op_e    op,
    int unsigned m,
    int unsigned n,
    int unsigned k,
    bit [31:0]   y_offs,
    bit [15:0]   w_cols_off
  );
    uvm_status_e      status;
    uvm_reg_data_t    acq_id, hw_status;
    bit [31:0]        X_ADDR = 32'h1C01_0000;
    bit [31:0]        W_ADDR = 32'h1C02_0000;
    bit [31:0]        Z_ADDR = 32'h1C03_0000;
    bit [31:0]        Y_ADDR = Z_ADDR + y_offs;
    shortint unsigned y_snapshot[];

    env.mem_model.clear();
    y_snapshot = new[m * k];

    for (int unsigned i = 0; i < m * n; i++) begin
      env.mem_model.write_fp16(X_ADDR + i * 2, rand_fp16_val());
    end
    for (int unsigned i = 0; i < n * k; i++) begin
      env.mem_model.write_fp16(W_ADDR + i * 2, rand_fp16_val());
    end
    for (int unsigned i = 0; i < m * k; i++) begin
      bit [15:0] yv = (op != MATMUL) ? rand_fp16_val() : 16'h0000;
      y_snapshot[i] = yv;
      // 先在 Z 目标区填入毒化值 0xDEAD，若 y_offs!=0 则在独立的 Y_ADDR 放入真实偏置矩阵 Y
      env.mem_model.write_fp16(Z_ADDR + i * 2, 16'hDEAD);
      if (op != MATMUL) begin
        env.mem_model.write_fp16(Y_ADDR + i * 2, yv);
      end
    end

    env.reg_model.soft_clear.write(status, 32'h0);
    env.reg_model.reset();
    env.reg_model.status.read(status, hw_status);
    env.reg_model.status.read(status, hw_status);

    do begin
      env.reg_model.acquire.read(status, acq_id);
    end while (acq_id[31] == 1'b1);

    env.reg_model.x_addr.write(status, X_ADDR);
    env.reg_model.w_addr.write(status, W_ADDR);
    env.reg_model.z_addr.write(status, Z_ADDR);

    env.reg_model.mcnfig0.m_size.set(m[15:0]);
    env.reg_model.mcnfig0.k_size.set(k[15:0]);
    env.reg_model.mcnfig0.update(status);

    env.reg_model.mcnfig1.n_size.set(n[15:0]);
    env.reg_model.mcnfig1.receive_x.set(0);
    env.reg_model.mcnfig1.send_x.set(0);
    env.reg_model.mcnfig1.receive_w.set(0);
    env.reg_model.mcnfig1.send_w.set(0);
    env.reg_model.mcnfig1.gemm_ops.set(op);
    env.reg_model.mcnfig1.gemm_input_fmt.set(Float16);
    env.reg_model.mcnfig1.gemm_output_fmt.set(Float16);
    env.reg_model.mcnfig1.update(status);

    env.reg_model.mcnfig2.write(status, y_offs);
    env.reg_model.mcnfig3.write(status, {16'h0, w_cols_off});
    env.reg_model.commit_trigger.write(status, 32'h0);

    `uvm_info("OFFSET_TEST",
              $sformatf("Running %s %0dx%0dx%0d (y_offs=0x%08h, w_cols_offset=%0d)...",
                        op.name(), m, n, k, y_offs, w_cols_off),
              UVM_LOW)
    wait_job_done_and_drained();

    // 非原地 GEMM 额外核查：源偏置矩阵 Y (Z_ADDR + y_offs) 必须毫发无损
    if (op != MATMUL && y_offs != 32'h0) begin
      for (int unsigned i = 0; i < m * k; i++) begin
        bit [15:0] got_y = env.mem_model.read_fp16(Y_ADDR + i * 2);
        if (got_y !== y_snapshot[i]) begin
          `uvm_error("OFFSET_TEST",
                     $sformatf("Source Y[%0d] at 0x%08h was corrupted: got=0x%04h exp=0x%04h!",
                               i, Y_ADDR + i * 2, got_y, y_snapshot[i]))
        end
      end
      `uvm_info("OFFSET_TEST",
                $sformatf("Verified source Y buffer at 0x%08h (%0d elems) remains intact.",
                          Y_ADDR, m * k),
                UVM_LOW)
    end
  endtask

  virtual task run_phase(uvm_phase phase);
    phase.raise_objection(this);

    // 1. 纯非原地 GEMM (y_offs != 0, w_cols_offset = 0)
    run_offset_job(GEMM,   8, 16, 16, 32'h0000_1000, 16'd0);

    // 2. 分块对齐列偏移 (w_cols_offset = 16, K = 32): MATMUL 与非原地 GEMM
    run_offset_job(MATMUL, 8, 16, 32, 32'h0000_0000, 16'd16);
    run_offset_job(GEMM,   8, 16, 32, 32'h0000_1000, 16'd16);

    // 3. 非对齐列偏移 (w_cols_offset = 7 与 17, K = 32, 按 vplan P2-F4 边界要求)
    run_offset_job(GEMM,   8, 16, 32, 32'h0000_1000, 16'd7);
    run_offset_job(GEMM,   8, 16, 32, 32'h0000_0000, 16'd17);

    // 4. 组合边界：奇数 K=21 (非 4B 行步长) + 非对齐列偏移 w_cols_offset=7 + 非原地 y_offs
    run_offset_job(GEMM,   8, 16, 21, 32'h0000_1000, 16'd7);

    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 11. Phase 2 混合特性受约束随机回归 (CRV)：
//     将全 8 种算子 × 多分块/奇数维度 × 非原地 y_offs × w_cols_offset 环回 ×
//     双上下文背靠背排队全部混在一起随机组合，支持 +NUM_PAIRS=<n>
// -----------------------------------------------------------------------------
class redmule_phase2_crv_test extends redmule_base_test;
  `uvm_component_utils(redmule_phase2_crv_test)

  typedef struct {
    gemm_op_e  op;
    bit [15:0] m_size;
    bit [15:0] n_size;
    bit [15:0] k_size;
    bit [31:0] x_addr;
    bit [31:0] w_addr;
    bit [31:0] z_addr;
    bit [31:0] y_offs;
    bit [15:0] w_cols_offset;
  } p2_job_desc_t;

  function new(string name = "redmule_phase2_crv_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // 生成单笔混合特性随机任务描述
  protected virtual function p2_job_desc_t gen_random_p2_job(
    bit [31:0] x_base,
    bit [31:0] w_base,
    bit [31:0] z_base,
    bit        is_first_of_pair
  );
    p2_job_desc_t d;
    int unsigned  op_idx;
    int unsigned  m_pool_safe[5] = '{4, 8, 12, 16, 20}; // 避开 Finding #6 (M%8==1) 以测纯背靠背
    int unsigned  k_cat;
    int unsigned  woff_cat;
    gemm_op_e     all_ops[8] = '{MATMUL, GEMM, ADDMAX, ADDMIN, MULMAX, MULMIN, MAXMIN, redmule_pkg::MINMAX};

    op_idx   = $urandom_range(0, 7);
    d.op     = all_ops[op_idx];
    d.x_addr = x_base;
    d.w_addr = w_base;
    d.z_addr = z_base;

    // Job A 保证足够执行周期以便 Job B 在 busy_o==1 时真正背靠背入队
    if (is_first_of_pair) begin
      d.m_size = ( $urandom_range(0, 1) ) ? 16'd8 : 16'd16;
    end else begin
      d.m_size = m_pool_safe[$urandom_range(0, 4)][15:0];
    end

    // 极值算子选用 N 为 8 的倍数且 >=16 (避开已知 Finding #8 补零极值污染)
    if (d.op inside {MATMUL, GEMM}) begin
      int unsigned n_pool[5] = '{4, 8, 12, 16, 24};
      d.n_size = is_first_of_pair ? 16'd16 : n_pool[$urandom_range(0, 4)][15:0];
    end else begin
      d.n_size = ($urandom_range(0, 1)) ? 16'd16 : 16'd24;
    end

    // 均匀覆盖单 K 分块 / 多 K 偶分块 / 多 K 奇分块
    k_cat = $urandom_range(0, 2);
    case (k_cat)
      0: begin
        int unsigned ks[3] = '{8, 13, 16};
        d.k_size = ks[$urandom_range(0, 2)][15:0];
      end
      1: begin
        int unsigned ke[2] = '{24, 32};
        d.k_size = ke[$urandom_range(0, 1)][15:0];
      end
      default: begin
        int unsigned ko[3] = '{19, 21, 27};
        d.k_size = ko[$urandom_range(0, 2)][15:0];
      end
    endcase

    // 均匀覆盖 w_cols_offset = 0 / 16 (块对齐) / 非对齐环回
    if (d.k_size > 16) begin
      woff_cat = $urandom_range(0, 2);
      if (woff_cat == 0) begin
        d.w_cols_offset = 16'd0;
      end else if (woff_cat == 1) begin
        d.w_cols_offset = 16'd16;
      end else begin
        int unsigned cand;
        do begin
          cand = $urandom_range(1, d.k_size - 1);
        end while ((cand % 16) == 0);
        d.w_cols_offset = cand[15:0];
      end
    end else begin
      if ($urandom_range(0, 1) == 0) begin
        d.w_cols_offset = 16'd0;
      end else begin
        d.w_cols_offset = 16'($urandom_range(1, d.k_size - 1));
      end
    end

    // 非 MATMUL 算子 50% 原地、50% 非原地 (y_offs = 0x2000)
    if (d.op == MATMUL) begin
      d.y_offs = 32'h0;
    end else begin
      d.y_offs = ($urandom_range(0, 1)) ? 32'h0000_2000 : 32'h0;
    end

    return d;
  endfunction

  protected virtual function void preload_p2_job(
    p2_job_desc_t            d,
    ref shortint unsigned    y_snap[]
  );
    bit [31:0] y_addr = d.z_addr + d.y_offs;
    y_snap = new[d.m_size * d.k_size];

    for (int unsigned i = 0; i < d.m_size * d.n_size; i++) begin
      env.mem_model.write_fp16(d.x_addr + i * 2, rand_fp16_val());
    end
    for (int unsigned i = 0; i < d.n_size * d.k_size; i++) begin
      env.mem_model.write_fp16(d.w_addr + i * 2, rand_fp16_val());
    end
    for (int unsigned i = 0; i < d.m_size * d.k_size; i++) begin
      bit [15:0] yv = (d.op != MATMUL) ? rand_fp16_val() : 16'h0000;
      y_snap[i] = yv;
      env.mem_model.write_fp16(d.z_addr + i * 2, 16'hDEAD);
      if (d.op != MATMUL) begin
        env.mem_model.write_fp16(y_addr + i * 2, yv);
      end
    end
  endfunction

  protected virtual task ral_acquire_cfg_commit(p2_job_desc_t d);
    uvm_status_e   status;
    uvm_reg_data_t acq_id;

    do begin
      env.reg_model.acquire.read(status, acq_id);
    end while (acq_id[31] == 1'b1);

    env.reg_model.x_addr.write(status, d.x_addr);
    env.reg_model.w_addr.write(status, d.w_addr);
    env.reg_model.z_addr.write(status, d.z_addr);

    env.reg_model.mcnfig0.write(status, ({16'h0, d.k_size} << 16) | {16'h0, d.m_size});
    env.reg_model.mcnfig1.write(status, {16'h0, d.n_size}
                                      | ({29'h0, d.op} << 20)
                                      | (32'(Float16) << 23)
                                      | (32'(Float16) << 25));
    env.reg_model.mcnfig2.write(status, d.y_offs);
    env.reg_model.mcnfig3.write(status, {16'h0, d.w_cols_offset});
    env.reg_model.commit_trigger.write(status, 32'h0);
  endtask

  protected virtual function void check_source_y_intact(
    p2_job_desc_t         d,
    ref shortint unsigned y_snap[]
  );
    bit [31:0] y_addr = d.z_addr + d.y_offs;
    if (d.op == MATMUL || d.y_offs == 32'h0) return;
    for (int unsigned i = 0; i < d.m_size * d.k_size; i++) begin
      bit [15:0] got_y = env.mem_model.read_fp16(y_addr + i * 2);
      if (got_y !== y_snap[i]) begin
        `uvm_error("P2_CRV",
                   $sformatf("Out-of-place source Y[%0d] at 0x%08h corrupted: got=0x%04h exp=0x%04h!",
                             i, y_addr + i * 2, got_y, y_snap[i]))
      end
    end
  endfunction

  virtual task run_phase(uvm_phase phase);
    int unsigned      num_pairs = 30; // 默认 30 对 = 60 笔背靠背混合任务
    uvm_status_e      status;
    uvm_reg_data_t    hw_status;
    shortint unsigned y_snap_a[], y_snap_b[];

    phase.raise_objection(this);
    void'($value$plusargs("NUM_PAIRS=%d", num_pairs));
    `uvm_info("P2_CRV", $sformatf("Starting Phase-2 Mixed-Feature CRV: %0d B2B pairs (%0d jobs)...",
                                  num_pairs, num_pairs * 2), UVM_LOW)

    for (int unsigned p = 0; p < num_pairs; p++) begin
      p2_job_desc_t ja, jb;

      env.mem_model.clear();
      ja = gen_random_p2_job(32'h1C01_0000, 32'h1C02_0000, 32'h1C03_0000, 1'b1);
      jb = gen_random_p2_job(32'h1C05_0000, 32'h1C06_0000, 32'h1C07_0000, 1'b0);

      preload_p2_job(ja, y_snap_a);
      preload_p2_job(jb, y_snap_b);

      // 每对任务前软复位清空硬件上下文与影子寄存器
      env.reg_model.soft_clear.write(status, 32'h0);
      env.reg_model.reset();
      env.reg_model.status.read(status, hw_status);
      env.reg_model.status.read(status, hw_status);

      `uvm_info("P2_CRV",
                $sformatf("Pair %0d/%0d: JobA(%s %0dx%0dx%0d y_off=0x%0h w_off=%0d) + B2B JobB(%s %0dx%0dx%0d y_off=0x%0h w_off=%0d)",
                          p + 1, num_pairs,
                          ja.op.name(), ja.m_size, ja.n_size, ja.k_size, ja.y_offs, ja.w_cols_offset,
                          jb.op.name(), jb.m_size, jb.n_size, jb.k_size, jb.y_offs, jb.w_cols_offset),
                UVM_MEDIUM)

      // 连续背靠背提交 Job A 与 Job B (不等待 Job A 结束)
      ral_acquire_cfg_commit(ja);
      ral_acquire_cfg_commit(jb);

      // 等待 2 次 evt_o 脉冲全部到来并等 busy_o 拉低排空
      do begin
        @(posedge misc_vif.clk_i);
      end while (misc_vif.evt_o !== 1'b1);
      wait_job_done_and_drained();

      check_source_y_intact(ja, y_snap_a);
      check_source_y_intact(jb, y_snap_b);
    end

    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 12. Step 3 测试 A：运行中打断复位与恢复测试 (软复位 soft_clear + 硬复位 rst_ni)
//     验证 DUT 在 IDLE / COMPUTING / LOOPBACK / FINISHED 阶段被打断复位后不死锁、
//     不串染新任务，同时补齐 redmule_ctrl 与 redmule_x_buffer 的 FSM 跳转盲区
// -----------------------------------------------------------------------------
class redmule_midflight_reset_test extends redmule_base_test;
  `uvm_component_utils(redmule_midflight_reset_test)

  function new(string name = "redmule_midflight_reset_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // 辅助：拉低硬复位 rst_ni 持续 hold_cycles 拍并同步清空 RAL 镜像
  protected virtual task pulse_hard_reset(int unsigned hold_cycles = 5);
    @(negedge misc_vif.clk_i);
    misc_vif.rst_req = 1'b1;
    repeat (hold_cycles) @(posedge misc_vif.clk_i);
    @(negedge misc_vif.clk_i);
    misc_vif.rst_req = 1'b0;
    env.reg_model.reset();
    repeat (3) @(posedge misc_vif.clk_i);
  endtask

  // 辅助：预装并提交一笔任务（不等待结束）
  protected virtual task start_fp16_job(
    gemm_op_e    op,
    int unsigned m,
    int unsigned n,
    int unsigned k,
    bit [15:0]   w_cols_off = 16'd0
  );
    uvm_status_e   status;
    uvm_reg_data_t acq_id;
    bit [31:0]     X_ADDR = 32'h1C01_0000;
    bit [31:0]     W_ADDR = 32'h1C02_0000;
    bit [31:0]     Z_ADDR = 32'h1C03_0000;

    env.mem_model.clear();
    for (int unsigned i = 0; i < m * n; i++) env.mem_model.write_fp16(X_ADDR + i * 2, rand_fp16_val());
    for (int unsigned i = 0; i < n * k; i++) env.mem_model.write_fp16(W_ADDR + i * 2, rand_fp16_val());
    for (int unsigned i = 0; i < m * k; i++) begin
      env.mem_model.write_fp16(Z_ADDR + i * 2, (op != MATMUL) ? rand_fp16_val() : 16'hDEAD);
    end

    do begin
      env.reg_model.acquire.read(status, acq_id);
    end while (acq_id[31] == 1'b1);

    env.reg_model.x_addr.write(status, X_ADDR);
    env.reg_model.w_addr.write(status, W_ADDR);
    env.reg_model.z_addr.write(status, Z_ADDR);
    env.reg_model.mcnfig0.write(status, ({16'h0, k[15:0]} << 16) | {16'h0, m[15:0]});
    env.reg_model.mcnfig1.write(status, {16'h0, n[15:0]}
                                      | ({29'h0, op} << 20)
                                      | (32'(Float16) << 23)
                                      | (32'(Float16) << 25));
    env.reg_model.mcnfig2.write(status, 32'h0);
    env.reg_model.mcnfig3.write(status, {16'h0, w_cols_off});
    env.reg_model.commit_trigger.write(status, 32'h0);
  endtask

  virtual task run_phase(uvm_phase phase);
    uvm_status_e   status;
    uvm_reg_data_t hw_status;

    phase.raise_objection(this);

    // 场景 1：IDLE 状态下触发硬复位 (击中 REDMULE_IDLE -> REDMULE_LATCH_RST)
    `uvm_info("RST_TEST", "[Case 1] Hard reset while DUT is IDLE...", UVM_LOW)
    pulse_hard_reset(4);

    // 场景 2：COMPUTING 早期 (busy_o==1 且处于 X/W 读取计算期) 触发硬复位 -> 立刻跑正常恢复任务
    `uvm_info("RST_TEST", "[Case 2] Mid-flight hard reset during COMPUTING (16x24x32 GEMM)...", UVM_LOW)
    start_fp16_job(GEMM, 16, 24, 32, 16'd0);
    wait (misc_vif.busy_o === 1'b1);
    repeat (25) @(posedge misc_vif.clk_i);
    pulse_hard_reset(6);

    `uvm_info("RST_TEST", "[Case 2] Running recovery job (8x16x16 GEMM) after COMPUTING hard reset...", UVM_LOW)
    start_fp16_job(GEMM, 8, 16, 16, 16'd0);
    wait_job_done_and_drained();

    // 场景 3：LOOPBACK / COMPUTING 中段 (w_cols_offset=16 双阶段任务) 触发硬复位 -> 跑恢复任务
    `uvm_info("RST_TEST", "[Case 3] Mid-flight hard reset during w_cols_offset=16 job...", UVM_LOW)
    start_fp16_job(GEMM, 8, 16, 32, 16'd16);
    wait (misc_vif.busy_o === 1'b1);
    repeat (65) @(posedge misc_vif.clk_i);
    pulse_hard_reset(6);

    `uvm_info("RST_TEST", "[Case 3] Running recovery job (8x16x16 MATMUL)...", UVM_LOW)
    start_fp16_job(MATMUL, 8, 16, 16, 16'd0);
    wait_job_done_and_drained();

    // 场景 4：在刚收到 evt_o、i_store_fifo 尚未排空 (REDMULE_FINISHED) 当拍触发硬复位 -> 跑恢复任务
    `uvm_info("RST_TEST", "[Case 4] Hard reset right at evt_o (REDMULE_FINISHED -> LATCH_RST)...", UVM_LOW)
    start_fp16_job(MATMUL, 8, 16, 16, 16'd0);
    do begin
      @(posedge misc_vif.clk_i);
    end while (misc_vif.evt_o !== 1'b1);
    // 刚捕到 evt_o 时立刻硬复位（此时任务正处于 FINISHED 排空阶段）
    pulse_hard_reset(5);

    `uvm_info("RST_TEST", "[Case 4] Running recovery job (8x16x16 ADDMAX)...", UVM_LOW)
    start_fp16_job(ADDMAX, 8, 16, 16, 16'd0);
    wait_job_done_and_drained();

    // 场景 5：COMPUTING 早期发软件 soft_clear 打断正在运行的任务 -> 4 拍清零窗后跑恢复任务
    `uvm_info("RST_TEST", "[Case 5] Mid-flight soft_clear during COMPUTING (16x24x32 GEMM)...", UVM_LOW)
    start_fp16_job(GEMM, 16, 24, 32, 16'd0);
    wait (misc_vif.busy_o === 1'b1);
    repeat (20) @(posedge misc_vif.clk_i);
    env.reg_model.soft_clear.write(status, 32'h0);
    env.reg_model.reset();
    env.reg_model.status.read(status, hw_status);
    env.reg_model.status.read(status, hw_status);
    repeat (4) @(posedge misc_vif.clk_i);

    `uvm_info("RST_TEST", "[Case 5] Running recovery job (8x16x16 GEMM) after mid-flight soft_clear...", UVM_LOW)
    start_fp16_job(GEMM, 8, 16, 16, 16'd0);
    wait_job_done_and_drained();

    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// 13. Step 3 测试 B：IEEE-754 FP16 极端浮点数值专项测试
//     系统注入 Subnormal / Overflow(±Inf) / Underflow(±0.0) / qNaN / sNaN / 大数抵消，
//     直击 redmule_fma / redmule_noncomp / fpnew_classifier / fpnew_rounding 分支盲区
// -----------------------------------------------------------------------------
class redmule_fp16_special_val_test extends redmule_base_test;
  `uvm_component_utils(redmule_fp16_special_val_test)

  function new(string name = "redmule_fp16_special_val_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // 从 IEEE-754 FP16 特殊数值池中抽取边界值
  protected virtual function bit [15:0] pick_special_fp16(int unsigned mode);
    bit [15:0] subnorm_pool[10] = '{
      16'h0001, 16'h0002, 16'h01FF, 16'h03FE, 16'h03FF, // 正次正规数
      16'h8001, 16'h8002, 16'h81FF, 16'h83FE, 16'h83FF  // 负次正规数
    };
    bit [15:0] extreme_pool[14] = '{
      16'h0000, 16'h8000, // +0.0, -0.0
      16'h0001, 16'h83FF, // 最小/最大次正规数
      16'h0400, 16'h8400, // 最小正规数 (±2^-14)
      16'h3C00, 16'hBC00, // +1.0, -1.0
      16'h7BFF, 16'hFBFF, // 最大正规数 (±65504.0, 触发上溢 Inf)
      16'h7C00, 16'hFC00, // +Inf, -Inf
      16'h7E00, 16'h7C01  // qNaN, sNaN
    };
    bit [15:0] cancel_pool[8] = '{
      16'h5C00, 16'hDC00, // +256.0, -256.0
      16'h4800, 16'hC800, // +8.0, -8.0
      16'h0400, 16'h8400, // ±2^-14 (与大数相加测试粘滞位与截断)
      16'h0000, 16'h8000  // +0.0, -0.0
    };

    case (mode)
      0: return subnorm_pool[$urandom_range(0, 9)];
      1: return extreme_pool[$urandom_range(0, 13)];
      default: return cancel_pool[$urandom_range(0, 7)];
    endcase
  endfunction

  protected virtual task run_special_op(
    gemm_op_e    op,
    int unsigned mode,
    string       desc
  );
    uvm_status_e   status;
    uvm_reg_data_t acq_id, hw_status;
    int unsigned   m = 8, n = 16, k = 16;
    bit [31:0]     X_ADDR = 32'h1C01_0000;
    bit [31:0]     W_ADDR = 32'h1C02_0000;
    bit [31:0]     Z_ADDR = 32'h1C03_0000;

    env.mem_model.clear();
    for (int unsigned i = 0; i < m * n; i++) env.mem_model.write_fp16(X_ADDR + i * 2, pick_special_fp16(mode));
    for (int unsigned i = 0; i < n * k; i++) env.mem_model.write_fp16(W_ADDR + i * 2, pick_special_fp16(mode));
    for (int unsigned i = 0; i < m * k; i++) begin
      env.mem_model.write_fp16(Z_ADDR + i * 2, (op != MATMUL) ? pick_special_fp16(mode) : 16'hDEAD);
    end

    env.reg_model.soft_clear.write(status, 32'h0);
    env.reg_model.reset();
    env.reg_model.status.read(status, hw_status);
    env.reg_model.status.read(status, hw_status);

    do begin
      env.reg_model.acquire.read(status, acq_id);
    end while (acq_id[31] == 1'b1);

    env.reg_model.x_addr.write(status, X_ADDR);
    env.reg_model.w_addr.write(status, W_ADDR);
    env.reg_model.z_addr.write(status, Z_ADDR);
    env.reg_model.mcnfig0.write(status, ({16'h0, k[15:0]} << 16) | {16'h0, m[15:0]});
    env.reg_model.mcnfig1.write(status, {16'h0, n[15:0]}
                                      | ({29'h0, op} << 20)
                                      | (32'(Float16) << 23)
                                      | (32'(Float16) << 25));
    env.reg_model.mcnfig2.write(status, 32'h0);
    env.reg_model.mcnfig3.write(status, 32'h0);
    env.reg_model.commit_trigger.write(status, 32'h0);

    `uvm_info("FP16_SPEC", $sformatf("Running %s [%s] (8x16x16)...", op.name(), desc), UVM_LOW)
    wait_job_done_and_drained();
  endtask

  virtual task run_phase(uvm_phase phase);
    gemm_op_e ops[6] = '{GEMM, ADDMAX, ADDMIN, MULMAX, MAXMIN, redmule_pkg::MINMAX};
    phase.raise_objection(this);

    // 1. 次正规数与下溢路径 (Subnormal -> Underflow / Carry to MinNormal)
    run_special_op(GEMM,   0, "Subnormal");
    run_special_op(ADDMAX, 0, "Subnormal");
    run_special_op(ADDMIN, 0, "Subnormal");

    // 2. 大数正负抵消与粘滞位舍入路径 (Exact Cancellation / Signed Zero)
    run_special_op(GEMM,   2, "Cancellation");
    run_special_op(MATMUL, 2, "Cancellation");

    // 3. 全极端特殊值池 (±0 / Subnormal / ±Max / ±Inf / qNaN / sNaN) 扫全算子
    foreach (ops[i]) begin
      run_special_op(ops[i], 1, "Extreme_Inf_NaN_Subnorm");
    end

    phase.drop_objection(this);
  endtask
endclass
