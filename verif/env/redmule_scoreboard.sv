// -----------------------------------------------------------------------------
// RedMulE 工业级自动计分板 (Scoreboard)
// 职责：
//   - C1 (端到端数值比对): 监听控制面寄存器配置与 COMMIT_TRIGGER，自动快照内存输入并调用
//                          DPI-C 黄金模型 (redmule_fp16_ref_gemm)，在写回排空后逐元素比对 ULP。
//   - C2 (内存越界写检查): 逐拍逐字节校验 TCDM 写请求 (be[b]==1) 是否严格落在合法 Z 区间；
//                          显式识别隔离 RTL Finding #1 (M 非 8 倍数尾块补零写)，支持 +STRICT_OOB=1。
//   - C4 (中断守恒与看门狗): 校验任务提交数、退休数与 evt_o 脉冲严格守恒，内置超时看门狗；
//                          兼容 RTL Finding #5 (evt_o 早于 i_store_fifo 最后 2 拍写排空)。
// -----------------------------------------------------------------------------

`uvm_analysis_imp_decl(_periph)
`uvm_analysis_imp_decl(_tcdm)

class redmule_job_item;
  int unsigned      job_id;
  bit [15:0]        m_size;
  bit [15:0]        n_size;
  bit [15:0]        k_size;
  bit [31:0]        x_addr;
  bit [31:0]        w_addr;
  bit [31:0]        z_addr;
  bit [31:0]        y_offs;
  bit [15:0]        w_cols_offset;
  gemm_op_e         gemm_ops;
  gemm_fmt_e        gemm_input_fmt;
  gemm_fmt_e        gemm_output_fmt;

  int unsigned      m_padded;
  int unsigned      exp_store_beats;
  int unsigned      store_beats_seen = 0;
  bit               evt_seen         = 1'b0;
  bit               golden_ready     = 1'b0;
  bit               is_fp8_cast      = 1'b0;
  shortint unsigned z_gold[];
  byte unsigned     z_gold_fp8[];
endclass

class redmule_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(redmule_scoreboard)

  uvm_analysis_imp_periph #(periph_seq_item, redmule_scoreboard) periph_imp;
  uvm_analysis_imp_tcdm   #(tcdm_seq_item,   redmule_scoreboard) tcdm_imp;

  misc_vif_t     misc_vif;
  tcdm_mem_model mem;

  // 可配置参数 (支持 uvm_config_db 或命令行 Plusargs 覆盖)
  int unsigned max_ulp_tol         = 0;
  int unsigned watchdog_max_cycles = 200000;
  bit          strict_oob_err      = 1'b0;

  // 控制面影子寄存器组
  protected bit [31:0] sh_mcnfig0;
  protected bit [31:0] sh_mcnfig1;
  protected bit [31:0] sh_mcnfig2;
  protected bit [31:0] sh_mcnfig3;
  protected bit [31:0] sh_x_addr;
  protected bit [31:0] sh_w_addr;
  protected bit [31:0] sh_z_addr;

  // 活跃任务队列与统计计数器
  protected redmule_job_item active_job_q[$];
  protected int unsigned     watchdog_cyc_cnt        = 0;
  protected int unsigned     committed_jobs_cnt      = 0;
  protected int unsigned     aborted_jobs_cnt        = 0;
  protected int unsigned     aborted_after_evt_cnt   = 0;
  protected int unsigned     retired_jobs_cnt        = 0;
  protected int unsigned     total_evt_cnt           = 0;
  protected int unsigned     max_observed_ulp        = 0;
  protected int unsigned     valid_wr_bytes          = 0;
  protected int unsigned     oob_err_bytes           = 0;
  protected int unsigned     errata_f1_pad_beats     = 0;
  protected int unsigned     errata_f1_pad_bytes     = 0;
  protected int unsigned     errata_f5_early_evt_cnt = 0;
  protected int unsigned     errata_f9_fp8_pad_bytes = 0;

  function new(string name = "redmule_scoreboard", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    int unsigned plus_val;
    super.build_phase(phase);
    periph_imp = new("periph_imp", this);
    tcdm_imp   = new("tcdm_imp",   this);

    if (!uvm_config_db#(misc_vif_t)::get(this, "", "misc_vif", misc_vif))
      `uvm_fatal("NOVIF", "redmule_scoreboard failed to get misc_vif!")
    if (!uvm_config_db#(tcdm_mem_model)::get(this, "", "mem_model", mem))
      `uvm_fatal("NOMEM", "redmule_scoreboard failed to get mem_model!")

    void'(uvm_config_db#(int unsigned)::get(this, "", "max_ulp_tol", max_ulp_tol));
    void'(uvm_config_db#(int unsigned)::get(this, "", "watchdog_max_cycles", watchdog_max_cycles));
    if ($value$plusargs("MAX_ULP_TOL=%d", plus_val)) max_ulp_tol    = plus_val;
    if ($value$plusargs("STRICT_OOB=%d",  plus_val)) strict_oob_err = (plus_val != 0);

    reset_shadow_regs();
  endfunction

  protected virtual function void reset_shadow_regs();
    sh_mcnfig0 = 32'h0;
    sh_mcnfig1 = 32'h0;
    sh_mcnfig2 = 32'h0;
    sh_mcnfig3 = 32'h0;
    sh_x_addr  = 32'h0;
    sh_w_addr  = 32'h0;
    sh_z_addr  = 32'h0;
  endfunction

  protected virtual function bit [31:0] apply_be32(
    bit [31:0] old_val,
    bit [31:0] wdata,
    bit [3:0]  be
  );
    bit [31:0] res = old_val;
    for (int i = 0; i < 4; i++) begin
      if (be[i]) res[i*8 +: 8] = wdata[i*8 +: 8];
    end
    return res;
  endfunction

  // ---------------------------------------------------------------------------
  // 1. 订阅控制面事务：更新影子寄存器，捕获 COMMIT_TRIGGER 生成期望任务
  // ---------------------------------------------------------------------------
  virtual function void write_periph(periph_seq_item tr);
    if (!tr.is_write) begin
      if (tr.addr == REG_COMMIT_TRIGGER) begin
        `uvm_warning("SCB_ERRATA_F4",
                     "Detected READ to COMMIT_TRIGGER(0x00)! RTL Finding #4 triggers unintended swacc.")
      end
      return;
    end

    case (tr.addr)
      REG_MCNFIG0: sh_mcnfig0 = apply_be32(sh_mcnfig0, tr.wdata, tr.be);
      REG_MCNFIG1: sh_mcnfig1 = apply_be32(sh_mcnfig1, tr.wdata, tr.be);
      REG_MCNFIG2: sh_mcnfig2 = apply_be32(sh_mcnfig2, tr.wdata, tr.be);
      REG_X_ADDR:  sh_x_addr  = apply_be32(sh_x_addr,  tr.wdata, tr.be);
      REG_W_ADDR:  sh_w_addr  = apply_be32(sh_w_addr,  tr.wdata, tr.be);
      REG_Z_ADDR:  sh_z_addr  = apply_be32(sh_z_addr,  tr.wdata, tr.be);
      REG_MCNFIG3: sh_mcnfig3 = apply_be32(sh_mcnfig3, tr.wdata, tr.be);

      REG_SOFT_CLEAR: begin
        bit [1:0] clr_cmd = tr.be[0] ? tr.wdata[1:0] : 2'b00;
        if (clr_cmd == 2'b00 || clr_cmd == 2'b01) begin
          foreach (active_job_q[i]) begin
            if (active_job_q[i].evt_seen) aborted_after_evt_cnt++;
          end
          aborted_jobs_cnt += active_job_q.size();
          active_job_q.delete();
          watchdog_cyc_cnt = 0;
        end
        if (clr_cmd == 2'b00 || clr_cmd == 2'b10) begin
          reset_shadow_regs();
        end
      end

      REG_COMMIT_TRIGGER: begin
        bit [1:0] trig_cmd = tr.be[0] ? tr.wdata[1:0] : 2'b00;
        if (trig_cmd == 2'b00 || trig_cmd == 2'b01) begin
          enqueue_committed_job();
        end
      end

      default: ;
    endcase
  endfunction

  protected virtual function void enqueue_committed_job();
    redmule_job_item job = new();
    int unsigned d_elems      = TB_HEIGHT * (TB_NUM_PIPE_REGS + 1); // 16
    int unsigned x_rows_iter;
    int unsigned w_cols_iter_1;
    int unsigned w_cols_iter_2;

    job.job_id          = committed_jobs_cnt;
    job.m_size          = sh_mcnfig0[15:0];
    job.k_size          = sh_mcnfig0[31:16];
    job.n_size          = sh_mcnfig1[15:0];
    job.gemm_ops        = gemm_op_e'(sh_mcnfig1[22:20]);
    job.gemm_input_fmt  = gemm_fmt_e'(sh_mcnfig1[24:23]);
    job.gemm_output_fmt = gemm_fmt_e'(sh_mcnfig1[26:25]);
    job.y_offs          = sh_mcnfig2;
    job.w_cols_offset   = sh_mcnfig3[15:0];
    job.x_addr          = sh_x_addr;
    job.w_addr          = sh_w_addr;
    job.z_addr          = sh_z_addr;

    x_rows_iter         = (job.m_size + TB_WIDTH - 1) / TB_WIDTH;
    w_cols_iter_1       = ((job.k_size - job.w_cols_offset) + d_elems - 1) / d_elems;
    w_cols_iter_2       = (job.w_cols_offset != 0) ? ((job.w_cols_offset + d_elems - 1) / d_elems) : 0;
    job.m_padded        = x_rows_iter * TB_WIDTH;
    job.exp_store_beats = TB_WIDTH * x_rows_iter * (w_cols_iter_1 + w_cols_iter_2);

    committed_jobs_cnt++;
    active_job_q.push_back(job);

    `uvm_info("SCB_JOB",
              $sformatf("Enqueued Job #%0d: op=%s M=%0d N=%0d K=%0d X=0x%08h W=0x%08h Z=0x%08h y_offs=0x%08h exp_stores=%0d",
                        job.job_id, job.gemm_ops.name(), job.m_size, job.n_size, job.k_size,
                        job.x_addr, job.w_addr, job.z_addr, job.y_offs, job.exp_store_beats),
              UVM_MEDIUM)

    // 队首任务立即快照输入矩阵并计算黄金结果（防止 GEMM 原地覆盖 Y）
    if (active_job_q.size() == 1) begin
      snapshot_and_compute_golden(active_job_q[0]);
    end
  endfunction

  // 硬件默认 FpFormat=FP16 下，Float8/Float8Alt 仍按 32B/16元素步长排布，每 32B 仅低 16B 为有效 FP8 数据
  protected virtual function bit [31:0] fp8_elem_addr(
    bit [31:0]   base,
    int unsigned r,
    int unsigned c,
    int unsigned cols
  );
    return base + r * (cols * 2) + (c / 16) * 32 + (c % 16);
  endfunction

  protected virtual function void snapshot_and_compute_golden(redmule_job_item job);
    shortint unsigned x_arr[];
    shortint unsigned w_arr[];
    shortint unsigned y_arr[];
    byte unsigned     x_fp8[];
    byte unsigned     w_fp8[];
    byte unsigned     y_fp8[];
    bit [31:0]        y_base;
    int unsigned      m = job.m_size;
    int unsigned      n = job.n_size;
    int unsigned      k = job.k_size;

    if (m == 0 || n == 0 || k == 0) begin
      `uvm_error("SCB_CFG",
                 $sformatf("Job #%0d has zero dimension: M=%0d N=%0d K=%0d!", job.job_id, m, n, k))
      return;
    end

    if (job.gemm_output_fmt != Float16 ||
        !(job.gemm_input_fmt inside {Float16, Float8, Float8Alt})) begin
      `uvm_error("SCB_CFG",
                 $sformatf("Job #%0d unsupported format on FpFormat=FP16 DUT: op=%s in_fmt=%s out_fmt=%s",
                           job.job_id, job.gemm_ops.name(),
                           job.gemm_input_fmt.name(), job.gemm_output_fmt.name()))
      return;
    end

    y_base = job.z_addr + job.y_offs;

    if (job.gemm_input_fmt == Float16) begin
      job.is_fp8_cast = 1'b0;
      x_arr      = new[m * n];
      w_arr      = new[n * k];
      y_arr      = new[m * k];
      job.z_gold = new[m * k];

      for (int unsigned i = 0; i < m * n; i++) begin
        x_arr[i] = mem.read_fp16(job.x_addr + i * 2);
      end
      for (int unsigned i = 0; i < n * k; i++) begin
        w_arr[i] = mem.read_fp16(job.w_addr + i * 2);
      end
      for (int unsigned i = 0; i < m * k; i++) begin
        y_arr[i] = (job.gemm_ops != MATMUL) ? mem.read_fp16(y_base + i * 2) : 16'h0000;
      end

      redmule_fp16_ref_op(m, n, k, int'(job.gemm_ops), x_arr, w_arr, y_arr, job.z_gold);
    end else begin
      bit is_alt = (job.gemm_input_fmt == Float8Alt);
      job.is_fp8_cast = 1'b1;
      x_fp8          = new[m * n];
      w_fp8          = new[n * k];
      y_fp8          = new[m * k];
      job.z_gold_fp8 = new[m * k];

      for (int unsigned r = 0; r < m; r++) begin
        for (int unsigned c = 0; c < n; c++) begin
          x_fp8[r * n + c] = mem.read_byte(fp8_elem_addr(job.x_addr, r, c, n));
        end
      end
      for (int unsigned r = 0; r < n; r++) begin
        for (int unsigned c = 0; c < k; c++) begin
          w_fp8[r * k + c] = mem.read_byte(fp8_elem_addr(job.w_addr, r, c, k));
        end
      end
      for (int unsigned r = 0; r < m; r++) begin
        for (int unsigned c = 0; c < k; c++) begin
          y_fp8[r * k + c] = (job.gemm_ops != MATMUL) ?
                             mem.read_byte(fp8_elem_addr(y_base, r, c, k)) : 8'h00;
        end
      end

      redmule_fp8_ref_op(m, n, k, int'(job.gemm_ops), is_alt, x_fp8, w_fp8, y_fp8, job.z_gold_fp8);
    end

    job.golden_ready = 1'b1;
  endfunction

  // ---------------------------------------------------------------------------
  // 2. 订阅 TCDM 事务：执行 C2 越界写保护并统计每个任务的写回拍数
  // ---------------------------------------------------------------------------
  virtual function void write_tcdm(tcdm_seq_item tr);
    redmule_job_item cur_job;
    int unsigned     elem_bytes;
    bit [31:0]       z_base;
    bit [31:0]       z_valid_end;
    bit [31:0]       z_pad_end;
    bit              beat_has_f1_pad;

    if (!tr.is_write) return;

    if (active_job_q.size() == 0) begin
      `uvm_error("SCB_OOB",
                 $sformatf("Unexpected TCDM write addr=0x%08h be=0x%09h when no job is active!",
                           tr.addr, tr.be))
      return;
    end

    cur_job         = active_job_q[0];
    // 硬件默认 FpFormat=FP16 下，tiler 与 z_fifo_d.be 恒按 2B/元素槽位寻址 (含 Finding #9 FP8 模式)
    elem_bytes      = 2;
    z_base          = cur_job.z_addr;
    z_valid_end     = cur_job.z_addr + cur_job.m_size   * cur_job.k_size * elem_bytes;
    z_pad_end       = cur_job.z_addr + cur_job.m_padded * cur_job.k_size * elem_bytes;
    beat_has_f1_pad = 1'b0;

    for (int unsigned b = 0; b < TB_DW/8; b++) begin
      if (tr.be[b]) begin
        bit [31:0] byte_addr = tr.addr + b;
        bit [7:0]  byte_val  = tr.wdata[b*8 +: 8];

        if (byte_addr >= z_base && byte_addr < z_valid_end) begin
          if (cur_job.is_fp8_cast && (((byte_addr - z_base) % 32) >= 16)) begin
            // 显式识别 RTL Finding #9：redmule_castout 未收窄 be，每 32B 写回的高 16B 被补写 0x00
            errata_f9_fp8_pad_bytes++;
            if (strict_oob_err) begin
              oob_err_bytes++;
              `uvm_error("SCB_OOB",
                         $sformatf("[STRICT_OOB] Job #%0d Finding #9 FP8 upper-half pad write at 0x%08h (val=0x%02h)",
                                   cur_job.job_id, byte_addr, byte_val))
            end else if (byte_val !== 8'h00) begin
              oob_err_bytes++;
              `uvm_error("SCB_OOB",
                         $sformatf("Job #%0d Finding #9 FP8 upper-half pad write at 0x%08h expected 0x00, got 0x%02h!",
                                   cur_job.job_id, byte_addr, byte_val))
            end
          end else begin
            valid_wr_bytes++;
          end
        end else if (byte_addr >= z_valid_end && byte_addr < z_pad_end) begin
          // 显式识别已知 RTL Finding #1：M 非 Width(8) 倍数时尾行按 8 行对齐写回
          beat_has_f1_pad = 1'b1;
          errata_f1_pad_bytes++;
          if (strict_oob_err) begin
            oob_err_bytes++;
            `uvm_error("SCB_OOB",
                       $sformatf("[STRICT_OOB] Job #%0d Finding #1 tail-padding OOB write at 0x%08h (val=0x%02h), valid Z=[0x%08h..0x%08h)",
                                 cur_job.job_id, byte_addr, byte_val, z_base, z_valid_end))
          end else if (cur_job.gemm_ops == MATMUL && cur_job.m_size < TB_WIDTH && byte_val !== 8'h00) begin
            // 当 M < 8 (仅单 M 分块) 且清零后，i_x_pad 未写行保持为 0，尾块写回必为 0；
            // 当 M > 8 且 M%8 != 0 时，i_x_pad 残留上一分块旧 X 行，尾块会写出非零旧内积
            oob_err_bytes++;
            `uvm_error("SCB_OOB",
                       $sformatf("Job #%0d Finding #1 single-tile tail-padding write at 0x%08h expected 0x00 in MATMUL, got 0x%02h!",
                                 cur_job.job_id, byte_addr, byte_val))
          end
        end else begin
          oob_err_bytes++;
          `uvm_error("SCB_OOB",
                     $sformatf("Job #%0d ILLEGAL out-of-bounds write at 0x%08h (val=0x%02h)! Legal Z=[0x%08h..0x%08h)",
                               cur_job.job_id, byte_addr, byte_val, z_base, z_valid_end))
        end
      end
    end

    if (beat_has_f1_pad) errata_f1_pad_beats++;

    cur_job.store_beats_seen++;
    if (cur_job.store_beats_seen > cur_job.exp_store_beats) begin
      `uvm_error("SCB_OOB",
                 $sformatf("Job #%0d emitted extra store beat (%0d > exp %0d) at addr=0x%08h!",
                           cur_job.job_id, cur_job.store_beats_seen, cur_job.exp_store_beats, tr.addr))
    end

    try_retire_front_job();
  endfunction

  // ---------------------------------------------------------------------------
  // 3. 监听 evt_o 完成中断与 C4 超时看门狗
  // ---------------------------------------------------------------------------
  virtual task run_phase(uvm_phase phase);
    wait (misc_vif.rst_ni === 1'b1);

    forever begin
      @(posedge misc_vif.clk_i);

      if (misc_vif.rst_ni !== 1'b1) begin
        foreach (active_job_q[i]) begin
          if (active_job_q[i].evt_seen) aborted_after_evt_cnt++;
        end
        aborted_jobs_cnt += active_job_q.size();
        active_job_q.delete();
        reset_shadow_regs();
        watchdog_cyc_cnt = 0;
        continue;
      end

      // 捕获 evt_o 完成脉冲 (兼容 Finding #5: evt_o 可能早于最后 2 拍 TCDM 写完成)
      if (misc_vif.evt_o === 1'b1) begin
        bit matched = 1'b0;
        total_evt_cnt++;

        foreach (active_job_q[i]) begin
          if (!active_job_q[i].evt_seen) begin
            active_job_q[i].evt_seen = 1'b1;
            matched = 1'b1;
            if (active_job_q[i].store_beats_seen < active_job_q[i].exp_store_beats) begin
              errata_f5_early_evt_cnt++;
              `uvm_info("SCB_EVT",
                        $sformatf("Job #%0d evt_o asserted at %0t with %0d/%0d Z stores retired (Finding #5: %0d stores still in store FIFO).",
                                  active_job_q[i].job_id, $time,
                                  active_job_q[i].store_beats_seen,
                                  active_job_q[i].exp_store_beats,
                                  active_job_q[i].exp_store_beats - active_job_q[i].store_beats_seen),
                        UVM_LOW)
            end
            break;
          end
        end

        if (!matched) begin
          `uvm_error("SCB_EVT",
                     $sformatf("Observed spurious evt_o pulse at %0t with no pending job!", $time))
        end

        try_retire_front_job();
      end

      // C4 超时看门狗保护
      if (active_job_q.size() > 0) begin
        watchdog_cyc_cnt++;
        if (watchdog_cyc_cnt > watchdog_max_cycles) begin
          `uvm_fatal("SCB_WATCHDOG",
                     $sformatf("Watchdog timeout (%0d cycles)! Job #%0d hung (evt_seen=%0b, stores=%0d/%0d).",
                               watchdog_max_cycles, active_job_q[0].job_id,
                               active_job_q[0].evt_seen,
                               active_job_q[0].store_beats_seen,
                               active_job_q[0].exp_store_beats))
        end
      end else begin
        watchdog_cyc_cnt = 0;
      end
    end
  endtask

  // ---------------------------------------------------------------------------
  // 4. 任务退休与 C1 DPI-C 黄金结果逐元素比对
  //    仅当 evt_o 已到达 且 期望写回拍数已全部落地 mem_model 后执行比对
  // ---------------------------------------------------------------------------
  protected virtual function void try_retire_front_job();
    while (active_job_q.size() > 0 &&
           active_job_q[0].evt_seen &&
           active_job_q[0].store_beats_seen >= active_job_q[0].exp_store_beats) begin
      redmule_job_item done_job = active_job_q.pop_front();
      if (done_job.golden_ready) begin
        check_job_result(done_job);
      end
      retired_jobs_cnt++;
      watchdog_cyc_cnt = 0;

      // 若存在背靠背排队的下一笔任务，在当前任务写回完全排空后为其快照输入
      if (active_job_q.size() > 0 && !active_job_q[0].golden_ready) begin
        snapshot_and_compute_golden(active_job_q[0]);
      end
    end
  endfunction

  protected virtual function void check_job_result(redmule_job_item job);
    int unsigned err_cnt     = 0;
    int unsigned job_max_ulp = 0;

    for (int unsigned r = 0; r < job.m_size; r++) begin
      for (int unsigned c = 0; c < job.k_size; c++) begin
        int unsigned idx = r * job.k_size + c;
        if (!job.is_fp8_cast) begin
          bit [31:0]   elem_add = job.z_addr + idx * 2;
          bit [15:0]   got      = mem.read_fp16(elem_add);
          bit [15:0]   exp      = job.z_gold[idx];
          int unsigned ulp      = redmule_fp16_ulp_diff(got, exp);

          if (ulp > job_max_ulp)      job_max_ulp      = ulp;
          if (ulp > max_observed_ulp) max_observed_ulp = ulp;

          if (ulp > max_ulp_tol) begin
            err_cnt++;
            `uvm_error("SCB_CMP",
                       $sformatf("Job #%0d Z[%0d][%0d] (addr=0x%08h) mismatch: got=0x%04h exp=0x%04h ulp=%0d (tol=%0d)",
                                 job.job_id, r, c, elem_add, got, exp, ulp, max_ulp_tol))
          end
        end else begin
          bit          is_alt   = (job.gemm_input_fmt == Float8Alt);
          bit [31:0]   elem_add = fp8_elem_addr(job.z_addr, r, c, job.k_size);
          byte unsigned got     = mem.read_byte(elem_add);
          byte unsigned exp     = job.z_gold_fp8[idx];
          int unsigned ulp      = redmule_fp8_ulp_diff(got, exp, is_alt);

          if (ulp > job_max_ulp)      job_max_ulp      = ulp;
          if (ulp > max_observed_ulp) max_observed_ulp = ulp;

          if (ulp > max_ulp_tol) begin
            err_cnt++;
            `uvm_error("SCB_CMP",
                       $sformatf("Job #%0d (%s) Z[%0d][%0d] (addr=0x%08h) mismatch: got=0x%02h exp=0x%02h ulp=%0d (tol=%0d)",
                                 job.job_id, job.gemm_input_fmt.name(), r, c, elem_add, got, exp, ulp, max_ulp_tol))
          end
        end
      end
    end

    if (err_cnt == 0) begin
      `uvm_info("SCB_CMP",
                $sformatf("Job #%0d (%s %s %0dx%0dx%0d) PASSED C1/C2: all %0d elements match DPI-C golden (max_ulp=%0d, stores=%0d).",
                          job.job_id, job.gemm_ops.name(), job.gemm_input_fmt.name(),
                          job.m_size, job.n_size, job.k_size,
                          job.m_size * job.k_size, job_max_ulp, job.store_beats_seen),
                UVM_LOW)
    end
  endfunction

  // ---------------------------------------------------------------------------
  // 5. 仿真结束 C4 守恒检查与统计报告
  // ---------------------------------------------------------------------------
  virtual function void check_phase(uvm_phase phase);
    int unsigned expected_done = committed_jobs_cnt - aborted_jobs_cnt;
    int unsigned expected_evt  = expected_done + aborted_after_evt_cnt;
    super.check_phase(phase);

    if (active_job_q.size() != 0) begin
      `uvm_error("SCB_C4",
                 $sformatf("%0d committed job(s) did not complete before end of simulation! (front job #%0d: evt_seen=%0b, stores=%0d/%0d)",
                           active_job_q.size(), active_job_q[0].job_id,
                           active_job_q[0].evt_seen,
                           active_job_q[0].store_beats_seen,
                           active_job_q[0].exp_store_beats))
    end

    if (total_evt_cnt != expected_evt) begin
      `uvm_error("SCB_C4",
                 $sformatf("Job/Interrupt conservation violated: expected_evt=%0d (committed=%0d, aborted=%0d, aborted_after_evt=%0d), total_evt_cnt=%0d",
                           expected_evt, committed_jobs_cnt, aborted_jobs_cnt, aborted_after_evt_cnt, total_evt_cnt))
    end

    if (retired_jobs_cnt != expected_done) begin
      `uvm_error("SCB_C4",
                 $sformatf("Job retirement mismatch: expected_done=%0d, retired_jobs_cnt=%0d",
                           expected_done, retired_jobs_cnt))
    end
  endfunction

  virtual function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info("SCB_SUM",
              $sformatf("Summary: jobs(committed=%0d, retired=%0d, aborted=%0d, evt=%0d), max_ulp=%0d, valid_wr_bytes=%0d, oob_err_bytes=%0d, errata(F1_pad_beats=%0d/%0dB, F5_early_evt=%0d, F9_fp8_pad=%0dB)",
                        committed_jobs_cnt, retired_jobs_cnt, aborted_jobs_cnt, total_evt_cnt,
                        max_observed_ulp, valid_wr_bytes, oob_err_bytes,
                        errata_f1_pad_beats, errata_f1_pad_bytes, errata_f5_early_evt_cnt,
                        errata_f9_fp8_pad_bytes),
              UVM_LOW)
  endfunction

endclass
