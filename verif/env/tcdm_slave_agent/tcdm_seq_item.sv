class tcdm_seq_item extends uvm_sequence_item;
  // 请求通道字段 (由 DUT 发起，Slave 采样)
  bit [31:0]          addr;     // 访存基地址
  bit                 is_write; // 1 = 写内存 (~tcdm.wen), 0 = 读内存
  bit [TB_DW/8-1:0]   be;       // 36-bit 字节写使能
  bit [TB_DW-1:0]     wdata;    // 288-bit 写数据
  bit [TB_IW-1:0]     id;       // 请求 ID
  bit [TB_UW-1:0]     user;     // 请求 User 标签

  // 响应通道字段 (由 Slave 返回给 DUT)
  bit [TB_DW-1:0]     rdata;    // 288-bit 读返回数据
  bit                 r_opc;    // 响应错误标志 (默认 0 表示正常)

  `uvm_object_utils_begin(tcdm_seq_item)
    `uvm_field_int(addr,     UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(is_write, UVM_ALL_ON | UVM_BIN)
    `uvm_field_int(be,       UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(wdata,    UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(id,       UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(user,     UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(rdata,    UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(r_opc,    UVM_ALL_ON | UVM_BIN)
  `uvm_object_utils_end

  function new(string name = "tcdm_seq_item");
    super.new(name);
  endfunction

  function string convert2string();
    return $sformatf("%s addr=0x%08h id=0x%0h user=0x%0h be=0x%09h %s=0x%072h",
                     is_write ? "WR" : "RD",
                     addr, id, user, be,
                     is_write ? "wdata" : "rdata",
                     is_write ? wdata : rdata);
  endfunction
endclass
