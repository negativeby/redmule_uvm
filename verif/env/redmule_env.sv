class redmule_env extends uvm_env;
  `uvm_component_utils(redmule_env)

  periph_agent       p_agent;
  tcdm_slave_agent   t_agent;
  tcdm_mem_model     mem_model;
  redmule_scoreboard scb;
  // 后续第 5 步将在此挂载: coverage, ral

  function new(string name = "redmule_env", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mem_model = tcdm_mem_model::type_id::create("mem_model");
    uvm_config_db#(tcdm_mem_model)::set(this, "t_agent*", "mem_model", mem_model);
    uvm_config_db#(tcdm_mem_model)::set(this, "scb",      "mem_model", mem_model);

    p_agent = periph_agent::type_id::create("p_agent", this);
    t_agent = tcdm_slave_agent::type_id::create("t_agent", this);
    scb     = redmule_scoreboard::type_id::create("scb", this);
  endfunction

  virtual function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    p_agent.ap.connect(scb.periph_imp);
    t_agent.ap.connect(scb.tcdm_imp);
  endfunction
endclass
