class redmule_env extends uvm_env;
  `uvm_component_utils(redmule_env)

  periph_agent     p_agent;
  tcdm_slave_agent t_agent;
  tcdm_mem_model   mem_model;
  // 后续第 4~5 步将在此逐步挂载: scoreboard, coverage, ral

  function new(string name = "redmule_env", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mem_model = tcdm_mem_model::type_id::create("mem_model");
    uvm_config_db#(tcdm_mem_model)::set(this, "t_agent*", "mem_model", mem_model);

    p_agent = periph_agent::type_id::create("p_agent", this);
    t_agent = tcdm_slave_agent::type_id::create("t_agent", this);
  endfunction
endclass
