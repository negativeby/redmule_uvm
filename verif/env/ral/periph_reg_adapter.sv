// -----------------------------------------------------------------------------
// 控制面总线适配器 (Adapter)：在 UVM RAL 抽象读写与 periph_seq_item 之间双向转换
// -----------------------------------------------------------------------------
class periph_reg_adapter extends uvm_reg_adapter;
  `uvm_object_utils(periph_reg_adapter)

  function new(string name = "periph_reg_adapter");
    super.new(name);
    supports_byte_enable = 1'b1;
    // periph_driver 在 item_done() 前原地回填 req.rdata，无需独立 response 通道
    provides_responses   = 1'b0;
  endfunction

  virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
    periph_seq_item tr = periph_seq_item::type_id::create("tr");
    tr.addr     = rw.addr[31:0];
    tr.is_write = (rw.kind == UVM_WRITE);
    tr.wdata    = tr.is_write ? rw.data[31:0] : 32'h0;
    tr.be       = (rw.byte_en[3:0] != 4'h0) ? rw.byte_en[3:0] : 4'hF;
    tr.id       = 4'h0;
    return tr;
  endfunction

  virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
    periph_seq_item tr;
    if (!$cast(tr, bus_item)) begin
      `uvm_fatal("RAL_ADAPT", "bus2reg received non-periph_seq_item!")
    end
    rw.kind    = tr.is_write ? UVM_WRITE : UVM_READ;
    rw.addr    = tr.addr;
    rw.data    = tr.is_write ? tr.wdata : tr.rdata;
    rw.byte_en = tr.be;
    rw.status  = UVM_IS_OK;
  endfunction
endclass
