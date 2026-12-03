class periph_driver extends uvm_driver #(periph_seq_item);
  `uvm_component_utils(periph_driver)

  periph_vif_t vif;
  misc_vif_t   misc_vif;

  function new(string name = "periph_driver", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(periph_vif_t)::get(this, "", "periph_vif", vif))
      `uvm_fatal("NOVIF", "periph_driver failed to get periph_vif!")
    if (!uvm_config_db#(misc_vif_t)::get(this, "", "misc_vif", misc_vif))
      `uvm_fatal("NOVIF", "periph_driver failed to get misc_vif!")
  endfunction

  virtual task run_phase(uvm_phase phase);
    drive_idle();
    wait (misc_vif.rst_ni === 1'b1);
    @(posedge vif.clk);

    forever begin
      while (misc_vif.rst_ni !== 1'b1) begin
        drive_idle();
        @(posedge vif.clk);
      end
      seq_item_port.get_next_item(req);
      drive_transfer(req);
      seq_item_port.item_done();
    end
  endtask

  virtual task drive_idle();
    vif.req  <= 1'b0;
    vif.add  <= 32'h0;
    vif.wen  <= 1'b1;
    vif.be   <= 4'h0;
    vif.data <= 32'h0;
    vif.id   <= 4'h0;
  endtask

  virtual task drive_transfer(periph_seq_item tr);
    // 1. 发起请求（读操作强制将写数据线置零，避免无效随机值污染波形）
    @(posedge vif.clk);
    if (misc_vif.rst_ni !== 1'b1) begin
      drive_idle();
      return;
    end
    vif.req  <= 1'b1;
    vif.add  <= tr.addr;
    vif.wen  <= ~tr.is_write; // 硬件协议：0 写，1 读
    vif.be   <= tr.be;
    vif.data <= tr.is_write ? tr.wdata : 32'h0;
    vif.id   <= tr.id;

    // 2. 等待握手 (req=1 且 gnt=1)
    do begin
      @(posedge vif.clk);
      if (misc_vif.rst_ni !== 1'b1) begin
        drive_idle();
        return;
      end
    end while (vif.gnt !== 1'b1);

    // 3. 握手完成后立刻撤回 req 并将请求总线归回空闲态
    drive_idle();

    // 4. 等待响应脉冲 r_valid
    do begin
      @(posedge vif.clk);
      if (misc_vif.rst_ni !== 1'b1) return;
    end while (vif.r_valid !== 1'b1);

    // 5. 若是读操作，采样返回数据并原地回填
    if (!tr.is_write) begin
      tr.rdata = vif.r_data;
    end
  endtask
endclass
