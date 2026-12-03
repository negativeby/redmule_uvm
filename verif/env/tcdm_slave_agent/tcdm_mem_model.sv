// -----------------------------------------------------------------------------
// 字节寻址 TCDM 稀疏内存模型：供 tcdm_slave_driver、Test 与 Scoreboard 共享
// -----------------------------------------------------------------------------
class tcdm_mem_model extends uvm_object;
  `uvm_object_utils(tcdm_mem_model)

  // 使用关联数组模拟 32 位地址空间的片上 SRAM（按字节存储，省内存且支持任意基址）
  protected bit [7:0] mem[bit [31:0]];

  function new(string name = "tcdm_mem_model");
    super.new(name);
  endfunction

  // 清空内存
  virtual function void clear();
    mem.delete();
  endfunction

  // 单字节读写
  virtual function void write_byte(bit [31:0] addr, bit [7:0] val);
    mem[addr] = val;
  endfunction

  virtual function bit [7:0] read_byte(bit [31:0] addr);
    return mem.exists(addr) ? mem[addr] : 8'h00;
  endfunction

  // FP16 半字读写 (小端序：低字节在 addr，高字节在 addr+1)
  virtual function void write_fp16(bit [31:0] addr, bit [15:0] val);
    mem[addr]     = val[7:0];
    mem[addr + 1] = val[15:8];
  endfunction

  virtual function bit [15:0] read_fp16(bit [31:0] addr);
    return {read_byte(addr + 1), read_byte(addr)};
  endfunction

  // TCDM 单拍 288-bit (36 字节) 读/写服务
  virtual function void read_beat(input bit [31:0] addr, output bit [TB_DW-1:0] rdata);
    rdata = '0;
    for (int unsigned b = 0; b < TB_DW/8; b++) begin
      rdata[b*8 +: 8] = read_byte(addr + b);
    end
  endfunction

  virtual function void write_beat(
    input bit [31:0]        addr,
    input bit [TB_DW-1:0]   wdata,
    input bit [TB_DW/8-1:0] be
  );
    for (int unsigned b = 0; b < TB_DW/8; b++) begin
      if (be[b]) begin
        mem[addr + b] = wdata[b*8 +: 8];
      end
    end
  endfunction
endclass
