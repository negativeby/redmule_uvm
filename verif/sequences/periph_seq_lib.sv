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
    read_reg(32'h04, acq_id);
    `uvm_info("PERIPH_SEQ", $sformatf("Step 1: Read acquire(0x04) = 0x%08h", acq_id), UVM_LOW)
    if (acq_id !== 32'h0000_0000)
      `uvm_error("PERIPH_SEQ", $sformatf("Expected acquire=0x0, got 0x%08h!", acq_id))

    // 步骤 2: 往 X_ADDR (0x2C) 写入测试地址 0x1C01_0000
    write_reg(32'h2C, 32'h1C01_0000);
    `uvm_info("PERIPH_SEQ", "Step 2: Wrote X_ADDR(0x2C) = 0x1C010000", UVM_LOW)

    // 步骤 3: 回读 X_ADDR (0x2C)，确认硬件寄存器通路正常
    read_reg(32'h2C, rd_val);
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
    write_reg(32'h14, 32'h0000_0000);
    read_reg(32'h0C, status_val);
    read_reg(32'h0C, status_val);

    // 2. 申请任务槽位
    do begin
      read_reg(32'h04, acq_id);
    end while (acq_id[31] == 1'b1);
    `uvm_info("MATMUL_SEQ", $sformatf("Acquired job ID = %0d", acq_id), UVM_LOW)

    // 3. 配置基址与矩阵维度 (M=4, N=4, K=4, OP=MATMUL=0, IN/OUT=Float16=1)
    write_reg(32'h2C, x_addr);
    write_reg(32'h30, w_addr);
    write_reg(32'h34, z_addr);
    write_reg(32'h20, (32'd4 << 16) | 32'd4);
    write_reg(32'h24, (32'd4 << 0) | (32'd0 << 20) | (32'd1 << 23) | (32'd1 << 25));
    write_reg(32'h28, 32'h0000_0000);
    write_reg(32'h3C, 32'h0000_0000);

    // 4. 提交并触发计算
    write_reg(32'h00, 32'h0000_0000);
    `uvm_info("MATMUL_SEQ", "Triggered 4x4 FP16 MATMUL job!", UVM_LOW)
  endtask
endclass
