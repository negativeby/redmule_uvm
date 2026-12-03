class tcdm_slave_agent extends uvm_agent;
  `uvm_component_utils(tcdm_slave_agent)

  tcdm_slave_driver drv;
  tcdm_monitor      mon;
  uvm_analysis_port #(tcdm_seq_item) ap;

  function new(string name = "tcdm_slave_agent", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap  = new("ap", this);
    mon = tcdm_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      drv = tcdm_slave_driver::type_id::create("drv", this);
    end
  endfunction

  virtual function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    mon.ap.connect(ap);
  endfunction
endclass
