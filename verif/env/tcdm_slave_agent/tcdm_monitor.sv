// -----------------------------------------------------------------------------
// TCDM 总线监视器：队列解耦采样请求与响应握手，广播给 Scoreboard 与覆盖率模块
// -----------------------------------------------------------------------------
class tcdm_monitor extends uvm_monitor;
  `uvm_component_utils(tcdm_monitor)

  tcdm_vif_t vif;
  misc_vif_t misc_vif;
  uvm_analysis_port #(tcdm_seq_item) ap;

  int unsigned rd_cnt      = 0;
  int unsigned wr_cnt      = 0;
  int unsigned r_stall_cnt = 0;

  protected tcdm_seq_item pending_q[$];

  function new(string name = "tcdm_monitor", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (!uvm_config_db#(tcdm_vif_t)::get(this, "", "tcdm_vif", vif))
      `uvm_fatal("NOVIF", "tcdm_monitor failed to get tcdm_vif!")
    if (!uvm_config_db#(misc_vif_t)::get(this, "", "misc_vif", misc_vif))
      `uvm_fatal("NOVIF", "tcdm_monitor failed to get misc_vif!")
  endfunction

  virtual task run_phase(uvm_phase phase);
    wait (misc_vif.rst_ni === 1'b1);

    forever begin
      @(posedge vif.clk);

      if (misc_vif.rst_ni !== 1'b1) begin
        pending_q.delete();
        continue;
      end

      // 1. 先处理本拍完成的响应握手 (r_valid=1 且 r_ready=1)，保证同拍旧响应+新请求不串位
      if (vif.r_valid === 1'b1 && vif.r_ready !== 1'b1) begin
        r_stall_cnt++;
      end
      if (vif.r_valid === 1'b1 && vif.r_ready === 1'b1) begin
        if (pending_q.size() == 0) begin
          `uvm_error("TCDM_MON", "Observed unexpected tcdm r_valid with no pending request!")
        end else begin
          tcdm_seq_item rsp_tr = pending_q.pop_front();
          if (vif.r_id !== rsp_tr.id) begin
            `uvm_error("TCDM_MON",
                       $sformatf("tcdm r_id mismatch: exp=0x%0h got=0x%0h", rsp_tr.id, vif.r_id))
          end
          if (vif.r_user !== rsp_tr.user) begin
            `uvm_error("TCDM_MON",
                       $sformatf("tcdm r_user mismatch: exp=0x%0h got=0x%0h", rsp_tr.user, vif.r_user))
          end
          rsp_tr.rdata = vif.r_data;
          rsp_tr.r_opc = vif.r_opc;
          `uvm_info("TCDM_MON", $sformatf("Captured: %s", rsp_tr.convert2string()), UVM_HIGH)
          ap.write(rsp_tr);
        end
      end

      // 2. 再采样本拍新握手的请求 (req=1 且 gnt=1)
      if (vif.req === 1'b1 && vif.gnt === 1'b1) begin
        tcdm_seq_item req_tr = tcdm_seq_item::type_id::create("req_tr");
        req_tr.addr     = vif.add;
        req_tr.is_write = ~vif.wen;
        req_tr.be       = vif.be;
        req_tr.wdata    = vif.data;
        req_tr.id       = vif.id;
        req_tr.user     = vif.user;
        pending_q.push_back(req_tr);

        if (req_tr.is_write) wr_cnt++;
        else                 rd_cnt++;
      end
    end
  endtask

  virtual function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info("TCDM_MON",
              $sformatf("Summary: RD=%0d, WR=%0d, pending=%0d, r_stalls=%0d",
                        rd_cnt, wr_cnt, pending_q.size(), r_stall_cnt),
              UVM_LOW)
    if (pending_q.size() != 0) begin
      `uvm_error("TCDM_MON",
                 $sformatf("%0d TCDM requests never received a response!", pending_q.size()))
    end
  endfunction
endclass
