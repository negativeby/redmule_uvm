# RedMulE UVM 验证问题与 RTL Errata 记录

本文档持续记录在 RedMulE (`redmule_mm_wrap`, 上游基线 [pulp-platform/redmule](https://github.com/pulp-platform/redmule) `v2.2.1` / commit `babc299`) 验证过程中发现的 **RTL 微架构缺陷/边界行为**、**规范文档陷阱** 以及 **验证平台自身修复的问题**。

---

## 一、RTL 缺陷与微架构边界发现 (RTL Errata & Findings)

### Finding #1：`M` 非 `Width(8)` 倍数时 Z 写回按 `Width` 行对齐产生越界清零写
- **发现阶段**：第 3B 步 `redmule_matmul_4x4_smoke_test` (`M=4, N=4, K=4`) 抓包实测
- **定位文件**：
  - `rtl/redmule_tiler.sv` (Line 305: `yz_tot_len = Width * x_rows_by_w_cols_iter_q`)
  - `rtl/redmule_scheduler.sv` (Lines 684, 688: `y_width` / `z_width` 误用了 `w_rows_iter` / `w_rows_lftovr` 而非 `x_rows_iter` / `x_rows_lftovr`)
- **实测现象**：
  - 预期 `4x4` FP16 结果矩阵 `Z` 仅占 4 行 × 8 字节 = 32B (`0x1c01_2000 ~ 0x1c01_201F`)。
  - `tcdm_monitor` 实际捕获 `WR=8` 拍写请求（`0x1c01_2000 ~ 0x1c01_2038`）：前 4 拍写入有效结果，后 4 拍（`0x1c01_2020 ~ 0x1c01_2038`）以有效字节掩码 `be=0x0000000ff` 向矩阵末尾之外的地址写入了 `0`。
- **根因分析**：
  - `z_rows_iter_q` 遍历的是 `M` 维度（上限 `x_rows_iter`），但 `redmule_scheduler.sv:688` 计算 `z_width` 时误拿 `z_rows_iter_q` 去比对 `w_rows_iter - 1` 与 `w_rows_lftovr`，同时 `redmule_tiler.sv:305` 的 `yz_tot_len` 也直接乘以硬件阵列高度 `Width=8`，导致 `M < 8` 时仍以满 `8` 行发射带有效 `be` 的 store 请求。
- **验证对策（严禁修改 RTL）**：
  - 在 `redmule_scoreboard.sv` 的 C2 内存越界写检查中显式识别并统计该硬件行为（`errata_f1_pad_beats` / `errata_f1_pad_bytes`，并在 `MATMUL` 下强校验写值必须为 `0`），把真正飞出对齐尾块的非法写与 Finding #1 严格隔离；同时提供 `+STRICT_OOB=1` 命令行开关以供负向复现演示。

### Finding #2：`redmule_regif.rdl` 注释将 `N` 与 `K` 维度写反
- **发现阶段**：核对 `golden-model/FP16` 与 `rtl/redmule_tiler.sv` 时发现
- **定位文件**：`rtl/ctrl/redmule_regif.rdl` (Lines 145, 205) vs `rtl/redmule_tiler.sv` (Lines 130~152) / `golden-model/FP16/scripts/matmul.py`
- **现象与影响**：
  - SystemRDL 注释把 `k_size` 写成 `cols of X, rows of W`，把 `n_size` 写成 `cols of W/Z`。
  - 实际硬件实现与黄金模型均为 **`X[M, N]`、`W[N, K]`、`Y/Z[M, K]`**（即 `N` 为内积归约维，`K` 为 `W/Z` 列数）。若照 RDL 注释配寄存器，非方阵矩阵必出错。

### Finding #3：`EnableReordering=0` 下 TCDM 响应通道仅支持严格 1 拍延迟
- **发现阶段**：核对 `redmule_streamer.sv` 与 `hci` 协议约束时发现
- **定位文件**：
  - `rtl/redmule_streamer.sv` (Lines 251~271)
  - `.bender/.../hci/rtl/core/hci_core_r_valid_filter.sv` (Lines 61~73)
  - `.bender/.../hci/rtl/core/hci_core_r_id_filter.sv` (Lines 85~103)
- **关键约束**：
  - 默认 `EnableReordering=0` 且 `MuxPriority=MUX_PRIORITY_DYNAMIC` 时，streamer 出口串联 `hci_core_r_valid_filter` 和 `hci_core_r_id_filter`（默认 `MULTICYCLE_SUPPORT=0`），在 `tcdm_target.req` 时即锁存 `wen_q` / `id_q` 且未用 `gnt` 门控，严格要求 `r_valid` 在 `req && gnt` 后 **1 拍返回**。
  - 因此默认模式下仅能通过拉低 `gnt` 施加总线反压；若需验证多周期 `r_valid` 延迟，需另行验证 `EnableReordering=1` 配置分支。

### Finding #4：`redmule_regif.sv` 对 `0x00 (COMMIT_TRIGGER)` 读操作未屏蔽 `swacc` 副作用，且 `SOFT_CLEAR` 存在 4 拍清零窗
- **发现阶段**：第 2 步核对 `redmule_regif.sv` 与 `hwpe_ctrl_target.sv`
- **定位文件**：
  - `rtl/ctrl/regif/redmule_regif.sv` (Line 109)
  - `.bender/.../hwpe-ctrl/rtl/hwpe_ctrl_target.sv` (Lines 260~309, 329~386)
- **现象与对策**：
  1. `decoded_reg_strb.hwpe_ctrl.commit_trigger` 未与 `decoded_req_is_wr` 相与，**读 `0x00` 同样会触发 `swacc` 脉冲**，后续第 5 步建 RAL 时必须将 `0x00` 标记为不可盲读的 `WO` / 特殊命令寄存器。
  2. 写 `SOFT_CLEAR (0x14)` 后，`soft_clear_swacc_q` 延迟 1 拍再展宽 `NB_CLEAR_CYCLES=3` 拍，连续 4 拍清零内部状态机；控制面序列在 `soft_clear` 后需间隔足够拍数再读 `ACQUIRE (0x04)`。

### Finding #5：完成中断 `evt_o` 未等待 `i_store_fifo` 排空即提前拉高（内存可见性序隐患）
- **发现阶段**：第 4B 步前 Verdi 波形走读（`1085ns` 处观察 `tcdm_if.add` 与 `misc_if.evt_o` 时序）
- **定位文件**：
  - `rtl/redmule_ctrl.sv` (Lines 182~190 vs Line 204: `assign evt_o = flgs_streamer_i.z_stream_sink_flags.done && ~set_offset_q;`)
  - `rtl/redmule_streamer.sv` (Lines 285~298, 361~373: `i_stream_sink` 后级串联深度为 2 的 `i_store_fifo`)
- **实测现象**：
  - 在 `4x4` MATMUL 波形中，当第 6 拍写请求（`0x1c01_2028`）刚握手切换至第 7 拍（`0x1c01_2030`）、且第 7/8 拍（`0x1c01_2030`、`0x1c01_2038`）尚未写到外部 TCDM 时，`evt_o` 在 `1085ns` 已提前拉高 1 拍。
- **根因分析**：
  - `i_stream_sink` 将最后一拍 Z 数据推入后级 2 深度的 `i_store_fifo` 时立即拉高 `z_stream_sink_flags.done`。RTL 作者在 `redmule_ctrl.sv:185` 修复 `busy_o` 门控时钟时专门补上了 `&& flgs_streamer_i.store_fifo_empty`，但第 204 行的 `evt_o` 直接连在 `z_stream_sink_flags.done` 上，漏加了 `store_fifo_empty` 门控。
  - 若在 `M=8`（最后两拍为真实有效结果行）或高概率 TCDM `gnt` 反压下，CPU 中断服务程序或验证 Scoreboard 在收到 `evt_o` 当拍立即读取 SRAM，将会读到尚未落地的陈旧内存数据（Memory Ordering Hazard）。
- **验证对策**：
  - `redmule_scoreboard.sv` 采用 **`evt_seen && (store_beats_seen == exp_store_beats)` 双条件门控退休机制**，统计记录提前中断次数（`F5_early_evt`），确保所有 Z 写事务真正写入 `mem_model` 后再触发 C1 黄金比对；`redmule_base_test::wait_job_done_and_drained()` 在捕获 `evt_o` 后继续等待 `busy_o == 0` 排空总线。

---

## 二、验证平台自身已修复问题记录 (Testbench Fixes)

| 编号 | 所在阶段 | 问题描述 | 修复方案 |
| :--- | :--- | :--- | :--- |
| **TB-01** | 第 2 步 | `uvm_tb_top.sv` 残留 `periph_if` `initial` 阻塞赋值，与 `periph_driver` 形成双驱动隐患 | 移除 `uvm_tb_top.sv` 中 `periph_if` 初始赋值，交由 `periph_driver` 单点驱动 |
| **TB-02** | 第 2 步 | 读寄存器时 `periph_seq_item.wdata` 随机化为垃圾值并被 `periph_driver` 驱上物理总线 | 增加 `(!is_write) -> soft (wdata == 32'h0)` 约束并在 Driver 读路径强制置 `0` |
| **TB-03** | 第 2B 步 | `periph_monitor` 采用阻塞等待 `r_valid`，无法处理背靠背流水线请求且缺乏复位清零 | 改造为 `pending_q` 请求/响应解耦队列，同拍先出队响应再入队请求并核对 `r_id` |
| **TB-04** | 第 3B 步 | SVA 检查器原先漏检 `periph_id` 与 `tcdm_r_opc` 稳定性 | 在 `redmule_sva_checker.sv` / `redmule_sva_bind.sv` 补齐两项断言信号 |
