typedef uvm_sequencer #(periph_seq_item) periph_sequencer;

class periph_agent extends uvm_agent;
  `uvm_component_utils(periph_agent)

  periph_sequencer sqr;
  periph_driver    drv;
  periph_monitor   mon;
  uvm_analysis_port #(periph_seq_item) ap;

  function new(string name = "periph_agent", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap  = new("ap", this);
    mon = periph_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = periph_sequencer::type_id::create("sqr", this);
      drv = periph_driver::type_id::create("drv", this);
    end
  endfunction

  virtual function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    mon.ap.connect(ap);
    if (get_is_active() == UVM_ACTIVE) begin
      drv.seq_item_port.connect(sqr.seq_item_export);
    end
  endfunction
endclass
