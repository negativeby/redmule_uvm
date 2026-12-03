class periph_monitor extends uvm_monitor;
  `uvm_component_utils(periph_monitor)

  periph_vif_t vif;
  misc_vif_t   misc_vif;
  uvm_analysis_port #(periph_seq_item) ap;

  function new(string name = "periph_monitor", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (!uvm_config_db#(periph_vif_t)::get(this, "", "periph_vif", vif))
      `uvm_fatal("NOVIF", "periph_monitor failed to get periph_vif!")
    if (!uvm_config_db#(misc_vif_t)::get(this, "", "misc_vif", misc_vif))
      `uvm_fatal("NOVIF", "periph_monitor failed to get misc_vif!")
  endfunction

  virtual task run_phase(uvm_phase phase);
    periph_seq_item pending_q[$];
    wait (misc_vif.rst_ni === 1'b1);

    forever begin
      @(posedge vif.clk);

      if (misc_vif.rst_ni !== 1'b1) begin
        pending_q.delete();
        continue;
      end

      // 1. 先采集本拍返回的响应，确保同拍“旧响应到达 + 新请求握手”时不会错配或丢包
      if (vif.r_valid === 1'b1) begin
        if (pending_q.size() == 0) begin
          `uvm_error("PERIPH_MON", "Observed unexpected periph r_valid with no pending request!")
        end else begin
          periph_seq_item rsp_tr = pending_q.pop_front();
          if (vif.r_id !== rsp_tr.id) begin
            `uvm_error("PERIPH_MON",
                       $sformatf("periph r_id mismatch: exp=0x%0h got=0x%0h", rsp_tr.id, vif.r_id))
          end
          rsp_tr.rdata = vif.r_data;
          `uvm_info("PERIPH_MON", $sformatf("Captured: %s", rsp_tr.convert2string()), UVM_LOW)
          ap.write(rsp_tr);
        end
      end

      // 2. 再采集本拍新握手的请求并压入队列等待后续响应
      if (vif.req === 1'b1 && vif.gnt === 1'b1) begin
        periph_seq_item req_tr = periph_seq_item::type_id::create("req_tr");
        req_tr.addr     = vif.add;
        req_tr.is_write = ~vif.wen;
        req_tr.be       = vif.be;
        req_tr.wdata    = vif.data;
        req_tr.id       = vif.id;
        pending_q.push_back(req_tr);
      end
    end
  endtask
endclass
