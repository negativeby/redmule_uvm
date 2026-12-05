// -----------------------------------------------------------------------------
// RedMulE UVM RAL 寄存器模型 (对齐 rtl/ctrl/redmule_regif.rdl)
// 注意：
//   - commit_trigger (0x00) 受 Finding #4 影响，读操作也会触发 swacc，标记为 WO 且禁止盲读测试。
//   - acquire / status / running_job / soft_clear / mopcnt 为动态或带副作用寄存器，不参与通用读写位测试。
// -----------------------------------------------------------------------------

class redmule_reg_commit_trigger extends uvm_reg;
  `uvm_object_utils(redmule_reg_commit_trigger)
  rand uvm_reg_field commit_trigger;

  function new(string name = "redmule_reg_commit_trigger");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    commit_trigger = uvm_reg_field::type_id::create("commit_trigger");
    commit_trigger.configure(this, 2, 0, "WO", 0, 2'h0, 1, 1, 0);
  endfunction
endclass

class redmule_reg_acquire extends uvm_reg;
  `uvm_object_utils(redmule_reg_acquire)
  uvm_reg_field acquire;

  function new(string name = "redmule_reg_acquire");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    acquire = uvm_reg_field::type_id::create("acquire");
    acquire.configure(this, 32, 0, "RO", 1, 32'h0, 1, 0, 0);
  endfunction
endclass

class redmule_reg_autotrigger extends uvm_reg;
  `uvm_object_utils(redmule_reg_autotrigger)
  rand uvm_reg_field autotrigger_n;

  function new(string name = "redmule_reg_autotrigger");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    autotrigger_n = uvm_reg_field::type_id::create("autotrigger_n");
    autotrigger_n.configure(this, 1, 0, "RW", 0, 1'b0, 1, 1, 0);
  endfunction
endclass

class redmule_reg_status extends uvm_reg;
  `uvm_object_utils(redmule_reg_status)
  uvm_reg_field status0;

  function new(string name = "redmule_reg_status");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    status0 = uvm_reg_field::type_id::create("status0");
    status0.configure(this, 32, 0, "RO", 1, 32'h0, 1, 0, 0);
  endfunction
endclass

class redmule_reg_running_job extends uvm_reg;
  `uvm_object_utils(redmule_reg_running_job)
  uvm_reg_field running_job;

  function new(string name = "redmule_reg_running_job");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    running_job = uvm_reg_field::type_id::create("running_job");
    running_job.configure(this, 8, 0, "RO", 1, 8'h0, 1, 0, 0);
  endfunction
endclass

class redmule_reg_soft_clear extends uvm_reg;
  `uvm_object_utils(redmule_reg_soft_clear)
  rand uvm_reg_field soft_clear;

  function new(string name = "redmule_reg_soft_clear");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    soft_clear = uvm_reg_field::type_id::create("soft_clear");
    soft_clear.configure(this, 2, 0, "WO", 0, 2'h0, 1, 1, 0);
  endfunction
endclass

class redmule_reg_mcnfig0 extends uvm_reg;
  `uvm_object_utils(redmule_reg_mcnfig0)
  rand uvm_reg_field m_size;
  rand uvm_reg_field k_size;

  function new(string name = "redmule_reg_mcnfig0");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    m_size = uvm_reg_field::type_id::create("m_size");
    k_size = uvm_reg_field::type_id::create("k_size");
    m_size.configure(this, 16,  0, "RW", 0, 16'h0, 1, 1, 0);
    k_size.configure(this, 16, 16, "RW", 0, 16'h0, 1, 1, 0);
  endfunction
endclass

class redmule_reg_mcnfig1 extends uvm_reg;
  `uvm_object_utils(redmule_reg_mcnfig1)
  rand uvm_reg_field n_size;
  rand uvm_reg_field receive_x;
  rand uvm_reg_field send_x;
  rand uvm_reg_field receive_w;
  rand uvm_reg_field send_w;
  rand uvm_reg_field gemm_ops;
  rand uvm_reg_field gemm_input_fmt;
  rand uvm_reg_field gemm_output_fmt;

  function new(string name = "redmule_reg_mcnfig1");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    n_size          = uvm_reg_field::type_id::create("n_size");
    receive_x       = uvm_reg_field::type_id::create("receive_x");
    send_x          = uvm_reg_field::type_id::create("send_x");
    receive_w       = uvm_reg_field::type_id::create("receive_w");
    send_w          = uvm_reg_field::type_id::create("send_w");
    gemm_ops        = uvm_reg_field::type_id::create("gemm_ops");
    gemm_input_fmt  = uvm_reg_field::type_id::create("gemm_input_fmt");
    gemm_output_fmt = uvm_reg_field::type_id::create("gemm_output_fmt");

    n_size.configure         (this, 16,  0, "RW", 0, 16'h0, 1, 1, 0);
    receive_x.configure      (this,  1, 16, "RW", 0,  1'b0, 1, 1, 0);
    send_x.configure         (this,  1, 17, "RW", 0,  1'b0, 1, 1, 0);
    receive_w.configure      (this,  1, 18, "RW", 0,  1'b0, 1, 1, 0);
    send_w.configure         (this,  1, 19, "RW", 0,  1'b0, 1, 1, 0);
    gemm_ops.configure       (this,  3, 20, "RW", 0,  3'h0, 1, 1, 0);
    gemm_input_fmt.configure (this,  2, 23, "RW", 0,  2'h0, 1, 1, 0);
    gemm_output_fmt.configure(this,  2, 25, "RW", 0,  2'h0, 1, 1, 0);
  endfunction
endclass

class redmule_reg_rw32 extends uvm_reg;
  `uvm_object_utils(redmule_reg_rw32)
  rand uvm_reg_field val;

  function new(string name = "redmule_reg_rw32");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    val = uvm_reg_field::type_id::create("val");
    val.configure(this, 32, 0, "RW", 0, 32'h0, 1, 1, 0);
  endfunction
endclass

class redmule_reg_mopcnt extends uvm_reg;
  `uvm_object_utils(redmule_reg_mopcnt)
  uvm_reg_field op_id_cnt;

  function new(string name = "redmule_reg_mopcnt");
    super.new(name, 32, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    op_id_cnt = uvm_reg_field::type_id::create("op_id_cnt");
    op_id_cnt.configure(this, 32, 0, "RO", 1, 32'h0000_000F, 1, 0, 0);
  endfunction
endclass

// -----------------------------------------------------------------------------
// 顶层寄存器块：汇总控制寄存器与任务配置寄存器
// -----------------------------------------------------------------------------
class redmule_reg_block extends uvm_reg_block;
  `uvm_object_utils(redmule_reg_block)

  rand redmule_reg_commit_trigger commit_trigger;
       redmule_reg_acquire        acquire;
  rand redmule_reg_autotrigger    autotrigger;
       redmule_reg_status         status;
       redmule_reg_running_job    running_job;
  rand redmule_reg_soft_clear     soft_clear;

  rand redmule_reg_mcnfig0        mcnfig0;
  rand redmule_reg_mcnfig1        mcnfig1;
  rand redmule_reg_rw32           mcnfig2;
  rand redmule_reg_rw32           x_addr;
  rand redmule_reg_rw32           w_addr;
  rand redmule_reg_rw32           z_addr;
       redmule_reg_mopcnt         mopcnt;
  rand redmule_reg_rw32           mcnfig3;

  function new(string name = "redmule_reg_block");
    super.new(name, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    default_map = create_map("default_map", 'h0, 4, UVM_LITTLE_ENDIAN, 0);

    commit_trigger = redmule_reg_commit_trigger::type_id::create("commit_trigger");
    commit_trigger.configure(this); commit_trigger.build();
    default_map.add_reg(commit_trigger, REG_COMMIT_TRIGGER, "WO");
    uvm_resource_db#(bit)::set({"REG::", commit_trigger.get_full_name()}, "NO_REG_TESTS", 1, this);

    acquire = redmule_reg_acquire::type_id::create("acquire");
    acquire.configure(this); acquire.build();
    default_map.add_reg(acquire, REG_ACQUIRE, "RO");
    uvm_resource_db#(bit)::set({"REG::", acquire.get_full_name()}, "NO_REG_TESTS", 1, this);

    autotrigger = redmule_reg_autotrigger::type_id::create("autotrigger");
    autotrigger.configure(this); autotrigger.build();
    default_map.add_reg(autotrigger, REG_AUTOTRIGGER, "RW");

    status = redmule_reg_status::type_id::create("status");
    status.configure(this); status.build();
    default_map.add_reg(status, REG_STATUS, "RO");
    uvm_resource_db#(bit)::set({"REG::", status.get_full_name()}, "NO_REG_TESTS", 1, this);

    running_job = redmule_reg_running_job::type_id::create("running_job");
    running_job.configure(this); running_job.build();
    default_map.add_reg(running_job, REG_RUNNING_JOB, "RO");
    uvm_resource_db#(bit)::set({"REG::", running_job.get_full_name()}, "NO_REG_TESTS", 1, this);

    soft_clear = redmule_reg_soft_clear::type_id::create("soft_clear");
    soft_clear.configure(this); soft_clear.build();
    default_map.add_reg(soft_clear, REG_SOFT_CLEAR, "WO");
    uvm_resource_db#(bit)::set({"REG::", soft_clear.get_full_name()}, "NO_REG_TESTS", 1, this);

    mcnfig0 = redmule_reg_mcnfig0::type_id::create("mcnfig0");
    mcnfig0.configure(this); mcnfig0.build();
    default_map.add_reg(mcnfig0, REG_MCNFIG0, "RW");

    mcnfig1 = redmule_reg_mcnfig1::type_id::create("mcnfig1");
    mcnfig1.configure(this); mcnfig1.build();
    default_map.add_reg(mcnfig1, REG_MCNFIG1, "RW");

    mcnfig2 = redmule_reg_rw32::type_id::create("mcnfig2");
    mcnfig2.configure(this); mcnfig2.build();
    default_map.add_reg(mcnfig2, REG_MCNFIG2, "RW");

    x_addr = redmule_reg_rw32::type_id::create("x_addr");
    x_addr.configure(this); x_addr.build();
    default_map.add_reg(x_addr, REG_X_ADDR, "RW");

    w_addr = redmule_reg_rw32::type_id::create("w_addr");
    w_addr.configure(this); w_addr.build();
    default_map.add_reg(w_addr, REG_W_ADDR, "RW");

    z_addr = redmule_reg_rw32::type_id::create("z_addr");
    z_addr.configure(this); z_addr.build();
    default_map.add_reg(z_addr, REG_Z_ADDR, "RW");

    mopcnt = redmule_reg_mopcnt::type_id::create("mopcnt");
    mopcnt.configure(this); mopcnt.build();
    default_map.add_reg(mopcnt, REG_MOPCNT, "RO");
    uvm_resource_db#(bit)::set({"REG::", mopcnt.get_full_name()}, "NO_REG_TESTS", 1, this);

    mcnfig3 = redmule_reg_rw32::type_id::create("mcnfig3");
    mcnfig3.configure(this); mcnfig3.build();
    default_map.add_reg(mcnfig3, REG_MCNFIG3, "RW");

    lock_model();
  endfunction
endclass
