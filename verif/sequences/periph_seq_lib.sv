// -----------------------------------------------------------------------------
// 控制面基类序列：封装统一的寄存器写/读辅助任务
// -----------------------------------------------------------------------------
class periph_base_seq extends uvm_sequence #(periph_seq_item);
  `uvm_object_utils(periph_base_seq)

  function new(string name = "periph_base_seq");
    super.new(name);
  endfunction

  virtual task write_reg(
    input bit [31:0] r_addr,
    input bit [31:0] r_wdata,
    input bit [3:0]  r_be = 4'hF,
    input bit [3:0]  r_id = 4'h0
  );
    periph_seq_item tr = periph_seq_item::type_id::create("tr");
    start_item(tr);
    if (!tr.randomize() with {
      addr     == r_addr;
      is_write == 1'b1;
      wdata    == r_wdata;
      be       == r_be;
      id       == r_id;
    }) begin
      `uvm_fatal("PERIPH_SEQ", "Randomization failed for write_reg!")
    end
    finish_item(tr);
  endtask

  virtual task read_reg(
    input  bit [31:0] r_addr,
    output bit [31:0] r_rdata,
    input  bit [3:0]  r_id = 4'h0
  );
    periph_seq_item tr = periph_seq_item::type_id::create("tr");
    start_item(tr);
    if (!tr.randomize() with {
      addr     == r_addr;
      is_write == 1'b0;
      id       == r_id;
    }) begin
      `uvm_fatal("PERIPH_SEQ", "Randomization failed for read_reg!")
    end
    finish_item(tr);
    r_rdata = tr.rdata;
  endtask
endclass

// -----------------------------------------------------------------------------
// 1. 控制面寄存器冒烟序列：读 acquire(0x04)，写并回读 X_ADDR(0x2C)
// -----------------------------------------------------------------------------
class periph_reg_smoke_seq extends periph_base_seq;
  `uvm_object_utils(periph_reg_smoke_seq)

  function new(string name = "periph_reg_smoke_seq");
    super.new(name);
  endfunction

  virtual task body();
    bit [31:0] acq_id;
    bit [31:0] rd_val;

    // 步骤 1: 读 acquire (0x04)，向 DUT 申请第 0 号任务槽位
    read_reg(REG_ACQUIRE, acq_id);
    `uvm_info("PERIPH_SEQ", $sformatf("Step 1: Read acquire(0x04) = 0x%08h", acq_id), UVM_LOW)
    if (acq_id !== 32'h0000_0000)
      `uvm_error("PERIPH_SEQ", $sformatf("Expected acquire=0x0, got 0x%08h!", acq_id))

    // 步骤 2: 往 X_ADDR (0x2C) 写入测试地址 0x1C01_0000
    write_reg(REG_X_ADDR, 32'h1C01_0000);
    `uvm_info("PERIPH_SEQ", "Step 2: Wrote X_ADDR(0x2C) = 0x1C010000", UVM_LOW)

    // 步骤 3: 回读 X_ADDR (0x2C)，确认硬件寄存器通路正常
    read_reg(REG_X_ADDR, rd_val);
    `uvm_info("PERIPH_SEQ", $sformatf("Step 3: Read back X_ADDR(0x2C) = 0x%08h", rd_val), UVM_LOW)
    if (rd_val !== 32'h1C01_0000)
      `uvm_error("PERIPH_SEQ", $sformatf("Readback of X_ADDR(0x2C) mismatch: got 0x%08h!", rd_val))
  endtask
endclass

// -----------------------------------------------------------------------------
// 2. 4x4 FP16 MATMUL 端到端冒烟配置序列 (Z[M,K] = X[M,N] * W[N,K])
// -----------------------------------------------------------------------------
class redmule_matmul_4x4_smoke_seq extends periph_base_seq;
  `uvm_object_utils(redmule_matmul_4x4_smoke_seq)

  bit [31:0] x_addr = 32'h1C01_0000;
  bit [31:0] w_addr = 32'h1C01_1000;
  bit [31:0] z_addr = 32'h1C01_2000;

  function new(string name = "redmule_matmul_4x4_smoke_seq");
    super.new(name);
  endfunction

  virtual task body();
    bit [31:0] acq_id;
    bit [31:0] status_val;

    // 1. 软复位并读取两次 STATUS (留足 >4 拍清零窗口)
    write_reg(REG_SOFT_CLEAR, 32'h0000_0000);
    read_reg(REG_STATUS, status_val);
    read_reg(REG_STATUS, status_val);

    // 2. 申请任务槽位
    do begin
      read_reg(REG_ACQUIRE, acq_id);
    end while (acq_id[31] == 1'b1);
    `uvm_info("MATMUL_SEQ", $sformatf("Acquired job ID = %0d", acq_id), UVM_LOW)

    // 3. 配置基址与矩阵维度 (M=4, N=4, K=4, OP=MATMUL=0, IN/OUT=Float16=1)
    write_reg(REG_X_ADDR,  x_addr);
    write_reg(REG_W_ADDR,  w_addr);
    write_reg(REG_Z_ADDR,  z_addr);
    write_reg(REG_MCNFIG0, (32'd4 << 16) | 32'd4);
    write_reg(REG_MCNFIG1, (32'd4 << 0) | (32'd0 << 20) | (32'd1 << 23) | (32'd1 << 25));
    write_reg(REG_MCNFIG2, 32'h0000_0000);
    write_reg(REG_MCNFIG3, 32'h0000_0000);

    // 4. 提交并触发计算
    write_reg(REG_COMMIT_TRIGGER, 32'h0000_0000);
    `uvm_info("MATMUL_SEQ", "Triggered 4x4 FP16 MATMUL job!", UVM_LOW)
  endtask
endclass

// -----------------------------------------------------------------------------
// 3. Phase 1 通用参数化 / 受约束随机配置序列 (覆盖 P1-F1 ~ P1-F4)
//    支持 MATMUL/GEMM、全部分块边界维度、32B/4B/2B 对齐/非对齐首地址
// -----------------------------------------------------------------------------
class redmule_gemm_cfg_seq extends periph_base_seq;
  `uvm_object_utils(redmule_gemm_cfg_seq)

  rand bit        do_soft_clear;
  rand gemm_op_e  gemm_op;
  rand bit [15:0] m_size;
  rand bit [15:0] n_size;
  rand bit [15:0] k_size;

  rand bit [5:0]  x_byte_off;
  rand bit [5:0]  w_byte_off;
  rand bit [5:0]  z_byte_off;

  bit [31:0] x_region_base = 32'h1C01_0000;
  bit [31:0] w_region_base = 32'h1C02_0000;
  bit [31:0] z_region_base = 32'h1C03_0000;
  bit [31:0] y_offs        = 32'h0000_0000;
  bit [15:0] w_cols_offset = 16'h0000;

  bit [31:0] x_addr;
  bit [31:0] w_addr;
  bit [31:0] z_addr;

  // P1-F1 / P1-F2: 默认按官方 HAL 惯例每笔任务前执行 soft_clear (规避 RTL Finding #6: x_shift_offs_q 漏接 rst)，
  // 可通过约束覆盖或 +NO_SOFT_CLEAR=1 复现 Finding #6 跨任务状态污染
  constraint c_op_sel {
    soft do_soft_clear == 1'b1;
    soft gemm_op dist { MATMUL := 50, GEMM := 50 };
  }

  // P1-F3: 分块器高风险边界维度分布
  //   M: {1, 2..7, 8, 9..15, 16, 17..48}
  //   N: {1..8(MinimumSizeN=16 零填充), 9..15, 16, 17..48}
  //   K: {1, 2..15(奇偶), 16, 17..48(多块奇偶行步长)}
  constraint c_dim_bounds {
    soft m_size dist {
      16'd1       := 15,
      [16'd2 :7]  := 20,
      16'd8       := 15,
      [16'd9 :15] := 20,
      16'd16      := 15,
      [16'd17:48] := 15
    };
    soft n_size dist {
      [16'd1 :8]  := 30,
      [16'd9 :15] := 20,
      16'd16      := 20,
      [16'd17:48] := 30
    };
    soft k_size dist {
      16'd1       := 10,
      [16'd2 :15] := 35,
      16'd16      := 15,
      [16'd17:48] := 40
    };
  }

  // P1-F4: 首地址对齐与非对齐分布 (32B 对齐 / 4B 对齐 / 2B 半字非对齐)
  constraint c_addr_align {
    x_byte_off[0] == 1'b0;
    w_byte_off[0] == 1'b0;
    z_byte_off[0] == 1'b0;
    x_byte_off[5] == 1'b0;
    w_byte_off[5] == 1'b0;
    z_byte_off[5] == 1'b0;

    soft x_byte_off[4:1] dist { 4'h0 := 40, [4'h2:4'hE]:/ 60 };
    soft w_byte_off[4:1] dist { 4'h0 := 40, [4'h1:4'hF]:/ 60 };
    soft z_byte_off[4:1] dist { 4'h0 := 40, [4'h1:4'hF]:/ 60 };
  }

  function new(string name = "redmule_gemm_cfg_seq");
    super.new(name);
  endfunction

  function void post_randomize();
    x_addr = x_region_base + x_byte_off;
    w_addr = w_region_base + w_byte_off;
    z_addr = z_region_base + z_byte_off;
  endfunction

  virtual task body();
    bit [31:0] acq_id;
    bit [31:0] status_val;
    bit [31:0] mcfg0;
    bit [31:0] mcfg1;

    if (do_soft_clear) begin
      write_reg(REG_SOFT_CLEAR, 32'h0000_0000);
      read_reg(REG_STATUS, status_val);
      read_reg(REG_STATUS, status_val);
    end

    do begin
      read_reg(REG_ACQUIRE, acq_id);
    end while (acq_id[31] == 1'b1);

    mcfg0 = ({16'h0, k_size} << 16) | {16'h0, m_size};
    mcfg1 = {16'h0, n_size}
          | ({29'h0, gemm_op} << 20)
          | (32'(Float16) << 23)
          | (32'(Float16) << 25);

    write_reg(REG_X_ADDR,  x_addr);
    write_reg(REG_W_ADDR,  w_addr);
    write_reg(REG_Z_ADDR,  z_addr);
    write_reg(REG_MCNFIG0, mcfg0);
    write_reg(REG_MCNFIG1, mcfg1);
    write_reg(REG_MCNFIG2, y_offs);
    write_reg(REG_MCNFIG3, {16'h0, w_cols_offset});

    write_reg(REG_COMMIT_TRIGGER, 32'h0000_0000);
    `uvm_info("GEMM_SEQ",
              $sformatf("Triggered %s: M=%0d N=%0d K=%0d X=0x%08h W=0x%08h Z=0x%08h (soft_clr=%0b)",
                        gemm_op.name(), m_size, n_size, k_size, x_addr, w_addr, z_addr, do_soft_clear),
              UVM_MEDIUM)
  endtask
endclass
