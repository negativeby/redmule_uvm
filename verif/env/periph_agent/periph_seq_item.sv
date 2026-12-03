class periph_seq_item extends uvm_sequence_item;
  rand bit [31:0] addr;     // 寄存器偏移地址 (0x00 ~ 0x3C)
  rand bit        is_write; // 1 = 写寄存器, 0 = 读寄存器
  rand bit [3:0]  be;       // 字节使能，默认全有效 4'hF
  rand bit [31:0] wdata;    // 写数据
  rand bit [3:0]  id;       // 事务 ID，默认 4'h0
       bit [31:0] rdata;    // 读返回数据 (由 driver 或 monitor 采样填入)

  constraint c_default_be    { soft be == 4'hF; }
  constraint c_default_id    { soft id == 4'h0; }
  constraint c_rd_zero_wdata { (!is_write) -> soft (wdata == 32'h0); }

  `uvm_object_utils_begin(periph_seq_item)
    `uvm_field_int(addr,     UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(is_write, UVM_ALL_ON | UVM_BIN)
    `uvm_field_int(be,       UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(wdata,    UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(id,       UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(rdata,    UVM_ALL_ON | UVM_HEX)
  `uvm_object_utils_end

  function new(string name = "periph_seq_item");
    super.new(name);
  endfunction

  function string convert2string();
    return $sformatf("%s addr=0x%02h id=0x%0h be=0x%0h wdata=0x%08h rdata=0x%08h",
                     is_write ? "WR" : "RD", addr, id, be, wdata, rdata);
  endfunction
endclass
