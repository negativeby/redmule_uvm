class redmule_env extends uvm_env;
  `uvm_component_utils(redmule_env)

  periph_agent       p_agent;
  tcdm_slave_agent   t_agent;
  tcdm_mem_model     mem_model;
  redmule_scoreboard scb;
  redmule_coverage   cov;

  // UVM RAL 组件 (Explicit Prediction: 由 periph_monitor 经 reg_predictor 驱动镜像更新)
  redmule_reg_block                     reg_model;
  periph_reg_adapter                    reg_adapter;
  uvm_reg_predictor #(periph_seq_item)  reg_predictor;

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
    cov     = redmule_coverage::type_id::create("cov", this);

    reg_model = redmule_reg_block::type_id::create("reg_model");
    reg_model.build();
    reg_model.reset();
    reg_adapter   = periph_reg_adapter::type_id::create("reg_adapter");
    reg_predictor = uvm_reg_predictor#(periph_seq_item)::type_id::create("reg_predictor", this);
  endfunction

  virtual function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    p_agent.ap.connect(scb.periph_imp);
    p_agent.ap.connect(cov.analysis_export);
    t_agent.ap.connect(scb.tcdm_imp);
    cov.t_drv_ref = t_agent.drv;

    reg_model.default_map.set_sequencer(p_agent.sqr, reg_adapter);
    reg_model.default_map.set_auto_predict(1'b0);
    reg_predictor.map     = reg_model.default_map;
    reg_predictor.adapter = reg_adapter;
    p_agent.ap.connect(reg_predictor.bus_in);
  endfunction
endclass
