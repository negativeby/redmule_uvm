// -----------------------------------------------------------------------------
// RedMulE Phase 1 功能覆盖率采集模块 (对齐 verif/docs/vplan.md P1-F1 ~ P1-F4)
// 订阅控制面 periph_monitor 广播，在每次 COMMIT_TRIGGER 提交任务时自动采样：
//   - 算子类型 (MATMUL / GEMM)
//   - M / N / K 分块边界维度 (含 N<=8 零填充、奇数 K 非 4B 对齐行步长)
//   - X / W / Z 首地址对齐方式 (32B 对齐 / 4B 对齐 / 2B 非对齐)
//   - TCDM gnt 反压档位 (0% / 20% / 60%)
//   - 关键交叉覆盖率 (算子 x N 分块、算子 x M 分块)
// -----------------------------------------------------------------------------
class redmule_coverage extends uvm_subscriber #(periph_seq_item);
  `uvm_component_utils(redmule_coverage)

  // 可选句柄：读取当前 TCDM Slave Driver 的反压配置档位
  tcdm_slave_driver t_drv_ref;

  // 控制面影子寄存器 (跟踪每次任务提交前的配置)
  protected bit [31:0] sh_mcnfig0;
  protected bit [31:0] sh_mcnfig1;
  protected bit [31:0] sh_x_addr;
  protected bit [31:0] sh_w_addr;
  protected bit [31:0] sh_z_addr;

  // 采样缓存变量
  protected gemm_op_e    cov_op;
  protected bit [15:0]   cov_m;
  protected bit [15:0]   cov_n;
  protected bit [15:0]   cov_k;
  protected bit [1:0]    cov_x_align; // 0: 32B对齐, 1: 4B对齐, 2: 2B非对齐
  protected bit [1:0]    cov_w_align;
  protected bit [1:0]    cov_z_align;
  protected int unsigned cov_stall_pct;
  protected int unsigned sampled_jobs = 0;

  covergroup cg_phase1_job;
    option.per_instance = 1;

    cp_op: coverpoint cov_op {
      bins matmul = { MATMUL };
      bins gemm   = { GEMM   };
    }

    cp_m_size: coverpoint cov_m {
      bins m_1     = { 1 };
      bins m_2_7   = { [2:7] };
      bins m_8     = { 8 };
      bins m_9_15  = { [9:15] };
      bins m_16    = { 16 };
      bins m_17_48 = { [17:48] };
    }

    cp_n_size: coverpoint cov_n {
      bins n_1_8_pad = { [1:8] };
      bins n_9_15    = { [9:15] };
      bins n_16      = { 16 };
      bins n_17_48   = { [17:48] };
    }

    cp_k_size: coverpoint cov_k {
      bins k_1          = { 1 };
      bins k_2_15_odd   = { 3, 5, 7, 9, 11, 13, 15 };
      bins k_2_15_even  = { 2, 4, 6, 8, 10, 12, 14 };
      bins k_16         = { 16 };
      bins k_17_48_odd  = { 17, 19, 21, 23, 25, 27, 29, 31, 33, 35, 37, 39, 41, 43, 45, 47 };
      bins k_17_48_even = { 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40, 42, 44, 46, 48 };
    }

    cp_x_align: coverpoint cov_x_align {
      bins align_32B   = { 2'd0 };
      bins align_4B    = { 2'd1 };
      bins misalign_2B = { 2'd2 };
    }

    cp_w_align: coverpoint cov_w_align {
      bins align_32B   = { 2'd0 };
      bins align_4B    = { 2'd1 };
      bins misalign_2B = { 2'd2 };
    }

    cp_z_align: coverpoint cov_z_align {
      bins align_32B   = { 2'd0 };
      bins align_4B    = { 2'd1 };
      bins misalign_2B = { 2'd2 };
    }

    cp_gnt_stall: coverpoint cov_stall_pct {
      bins stall_0  = { 0  };
      bins stall_20 = { 20 };
      bins stall_60 = { 60 };
    }

    cx_op_n_pad:  cross cp_op, cp_n_size;
    cx_op_m_edge: cross cp_op, cp_m_size;
  endgroup

  function new(string name = "redmule_coverage", uvm_component parent = null);
    super.new(name, parent);
    cg_phase1_job = new();
  endfunction

  protected virtual function bit [1:0] classify_align(bit [31:0] addr);
    if (addr[4:0] == 5'h00)      return 2'd0; // 32B 对齐
    else if (addr[1:0] == 2'b00) return 2'd1; // 4B 对齐 (非 32B)
    else                         return 2'd2; // 2B 非对齐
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

  virtual function void write(periph_seq_item t);
    if (!t.is_write) return;

    case (t.addr)
      REG_MCNFIG0: sh_mcnfig0 = apply_be32(sh_mcnfig0, t.wdata, t.be);
      REG_MCNFIG1: sh_mcnfig1 = apply_be32(sh_mcnfig1, t.wdata, t.be);
      REG_X_ADDR:  sh_x_addr  = apply_be32(sh_x_addr,  t.wdata, t.be);
      REG_W_ADDR:  sh_w_addr  = apply_be32(sh_w_addr,  t.wdata, t.be);
      REG_Z_ADDR:  sh_z_addr  = apply_be32(sh_z_addr,  t.wdata, t.be);
      REG_SOFT_CLEAR: begin
        bit [1:0] clr_cmd = t.be[0] ? t.wdata[1:0] : 2'b00;
        if (clr_cmd == 2'b00 || clr_cmd == 2'b10) begin
          sh_mcnfig0 = 32'h0;
          sh_mcnfig1 = 32'h0;
          sh_x_addr  = 32'h0;
          sh_w_addr  = 32'h0;
          sh_z_addr  = 32'h0;
        end
      end
      REG_COMMIT_TRIGGER: begin
        bit [1:0] trig_cmd = t.be[0] ? t.wdata[1:0] : 2'b00;
        if (trig_cmd == 2'b00 || trig_cmd == 2'b01) begin
          cov_op        = gemm_op_e'(sh_mcnfig1[22:20]);
          cov_m         = sh_mcnfig0[15:0];
          cov_k         = sh_mcnfig0[31:16];
          cov_n         = sh_mcnfig1[15:0];
          cov_x_align   = classify_align(sh_x_addr);
          cov_w_align   = classify_align(sh_w_addr);
          cov_z_align   = classify_align(sh_z_addr);
          cov_stall_pct = (t_drv_ref != null) ? t_drv_ref.gnt_stall_pct : 0;
          cg_phase1_job.sample();
          sampled_jobs++;
        end
      end
      default: ;
    endcase
  endfunction

  virtual function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info("COV_SUM",
              $sformatf("Phase-1 Functional Coverage (jobs=%0d): total=%.1f%% [op=%.1f%%, M=%.1f%%, N=%.1f%%, K=%.1f%%, X_aln=%.1f%%, W_aln=%.1f%%, Z_aln=%.1f%%, stall=%.1f%%, op_x_N=%.1f%%, op_x_M=%.1f%%]",
                        sampled_jobs,
                        cg_phase1_job.get_inst_coverage(),
                        cg_phase1_job.cp_op.get_inst_coverage(),
                        cg_phase1_job.cp_m_size.get_inst_coverage(),
                        cg_phase1_job.cp_n_size.get_inst_coverage(),
                        cg_phase1_job.cp_k_size.get_inst_coverage(),
                        cg_phase1_job.cp_x_align.get_inst_coverage(),
                        cg_phase1_job.cp_w_align.get_inst_coverage(),
                        cg_phase1_job.cp_z_align.get_inst_coverage(),
                        cg_phase1_job.cp_gnt_stall.get_inst_coverage(),
                        cg_phase1_job.cx_op_n_pad.get_inst_coverage(),
                        cg_phase1_job.cx_op_m_edge.get_inst_coverage()),
              UVM_LOW)
  endfunction
endclass
