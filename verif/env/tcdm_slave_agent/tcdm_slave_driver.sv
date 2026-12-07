// -----------------------------------------------------------------------------
// TCDM 从设备驱动器 (Reactive Slave)：被动监听 DUT 发出的访存请求并提供 1 拍响应
// -----------------------------------------------------------------------------
class tcdm_slave_driver extends uvm_driver #(tcdm_seq_item);
  `uvm_component_utils(tcdm_slave_driver)

  tcdm_vif_t     vif;
  misc_vif_t     misc_vif;
  tcdm_mem_model mem;

  // 可配置 gnt 反压概率 (0~99)，0 表示每拍均允许握手
  int unsigned gnt_stall_pct = 0;
  // 可配置 r_valid 响应延迟区间 (默认 1~1 拍满足 EnableReordering=0；EnableReordering=1 可配多拍可变延迟)
  int unsigned r_lat_min     = 1;
  int unsigned r_lat_max     = 1;
  // W_POSTED=1 时仅对读请求施加多拍延迟、写响应保持 1 拍 (避开 Finding #10 store_fifo_empty 误判；默认 0 可复现)
  bit          w_posted_1cyc = 1'b0;

  typedef struct {
    logic [TB_DW-1:0] data;
    logic [TB_IW-1:0] id;
    logic [TB_UW-1:0] user;
    logic             opc;
    longint unsigned  ready_cyc;
  } tcdm_rsp_t;

  protected tcdm_rsp_t       rsp_q[$];
  protected longint unsigned cyc_cnt = 0;

  function new(string name = "tcdm_slave_driver", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    int unsigned plus_stall;
    super.build_phase(phase);
    if (!uvm_config_db#(tcdm_vif_t)::get(this, "", "tcdm_vif", vif))
      `uvm_fatal("NOVIF", "tcdm_slave_driver failed to get tcdm_vif!")
    if (!uvm_config_db#(misc_vif_t)::get(this, "", "misc_vif", misc_vif))
      `uvm_fatal("NOVIF", "tcdm_slave_driver failed to get misc_vif!")
    if (!uvm_config_db#(tcdm_mem_model)::get(this, "", "mem_model", mem))
      `uvm_fatal("NOMEM", "tcdm_slave_driver failed to get mem_model!")

    void'(uvm_config_db#(int unsigned)::get(this, "", "gnt_stall_pct", gnt_stall_pct));
    if ($value$plusargs("GNT_STALL_PCT=%d", plus_stall)) begin
      gnt_stall_pct = (plus_stall > 95) ? 95 : plus_stall;
    end
    void'($value$plusargs("R_LAT_MIN=%d", r_lat_min));
    void'($value$plusargs("R_LAT_MAX=%d", r_lat_max));
    void'($value$plusargs("W_POSTED=%d",  w_posted_1cyc));
    if (r_lat_min < 1) r_lat_min = 1;
    if (r_lat_max < r_lat_min) r_lat_max = r_lat_min;
  endfunction

  virtual task drive_idle();
    vif.gnt      <= 1'b0;
    vif.r_valid  <= 1'b0;
    vif.r_data   <= '0;
    vif.r_id     <= '0;
    vif.r_user   <= '0;
    vif.r_opc    <= 1'b0;
    vif.r_ecc    <= '0;
    vif.egnt     <= '0;
    vif.r_evalid <= '0;
  endtask

  virtual task run_phase(uvm_phase phase);
    drive_idle();
    wait (misc_vif.rst_ni === 1'b1);

    forever begin
      @(posedge vif.clk);
      if (misc_vif.rst_ni !== 1'b1) begin
        rsp_q.delete();
        cyc_cnt = 0;
        drive_idle();
        continue;
      end
      cyc_cnt++;

      // 1. 采样当前时钟沿握手成功的请求 (req=1 且 gnt=1)
      if (vif.req === 1'b1 && vif.gnt === 1'b1) begin
        tcdm_rsp_t   rsp;
        int unsigned lat;
        rsp.data = '0;
        rsp.id   = vif.id;
        rsp.user = vif.user;
        rsp.opc  = 1'b0;

        if (!vif.wen && w_posted_1cyc) begin
          lat = 1;
        end else begin
          lat = (r_lat_max <= r_lat_min) ? r_lat_min : $urandom_range(r_lat_min, r_lat_max);
        end
        rsp.ready_cyc = cyc_cnt + (lat - 1);
        // 严格保证请求按接收顺序返回 (in-order completion, 满足 redmule_streamer ROB 约束)
        if (rsp_q.size() > 0 && rsp.ready_cyc < rsp_q[$].ready_cyc) begin
          rsp.ready_cyc = rsp_q[$].ready_cyc;
        end

        if (!vif.wen) begin
          // wen=0: DUT 写内存，按 36-bit be 逐字节更新 mem_model
          mem.write_beat(vif.add, vif.data, vif.be);
        end else begin
          // wen=1: DUT 读内存，从 mem_model 取回 288-bit 数据
          mem.read_beat(vif.add, rsp.data);
        end
        rsp_q.push_back(rsp);
      end

      // 2. 驱动响应通道：空闲或当前响应已被 DUT 接收 (r_ready=1) 且队首延迟到期时推进下一笔
      if (vif.r_valid !== 1'b1 || vif.r_ready === 1'b1) begin
        if (rsp_q.size() > 0 && rsp_q[0].ready_cyc <= cyc_cnt) begin
          tcdm_rsp_t next_rsp = rsp_q.pop_front();
          vif.r_valid <= 1'b1;
          vif.r_data  <= next_rsp.data;
          vif.r_id    <= next_rsp.id;
          vif.r_user  <= next_rsp.user;
          vif.r_opc   <= next_rsp.opc;
        end else begin
          vif.r_valid <= 1'b0;
          vif.r_data  <= '0;
          vif.r_id    <= '0;
          vif.r_user  <= '0;
          vif.r_opc   <= 1'b0;
        end
      end

      // 3. 决定下一拍的 gnt 授权 (多拍可变延迟下允许最多 16 笔在途请求，队列满或反压时拉低 gnt)
      begin
        bit next_gnt;
        if (rsp_q.size() >= 16 || (r_lat_max == 1 && vif.r_valid === 1'b1 && vif.r_ready !== 1'b1 && rsp_q.size() > 0)) begin
          next_gnt = 1'b0;
        end else if (gnt_stall_pct == 0) begin
          next_gnt = 1'b1;
        end else begin
          next_gnt = ($urandom_range(0, 99) >= gnt_stall_pct);
        end
        vif.gnt  <= next_gnt;
        vif.egnt <= {hci_package::DEFAULT_EHW{next_gnt}};
      end
    end
  endtask
endclass
