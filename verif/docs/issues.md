# RedMulE UVM 验证问题与 RTL Errata 记录

本文档记录在 RedMulE (`redmule_mm_wrap`, 上游基线 [pulp-platform/redmule](https://github.com/pulp-platform/redmule) `v2.2.1` / commit `babc299`) 验证过程中发现的 **仿真与波形实测 RTL 缺陷**、**规范文档差异与硬件配置约束** 以及 **验证平台自身修复的问题**。

---

## 一、仿真与波形实测捕获的 RTL 缺陷 (Simulation-Caught RTL Bugs)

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
  - 在 `redmule_scoreboard.sv` 的 C2 内存越界写检查中显式识别并统计该硬件行为（`errata_f1_pad_beats` / `errata_f1_pad_bytes`；当 `M < 8` 单分块时强校验 `MATMUL` 写值必为 `0`，当 `M > 8 && M % 8 != 0` 多分块时由于 `redmule_x_buffer.sv:104` 的 `i_x_pad` 未写行残留上一 M 分块旧 X 数据，尾块会写出非零旧内积），把真正飞出对齐尾块的非法写与 Finding #1 严格隔离；同时提供 `+STRICT_OOB=1` 命令行开关以供负向复现演示。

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

### Finding #6：`redmule_scheduler.sv` 中 `x_shift_offs_q` 漏接任务结束复位 `cntrl_scheduler_i.rst`（跨任务状态污染）
- **发现阶段**：第 4C 步 `redmule_phase1_crv_test` 多种子连续任务回归（`SEED=1` Job #2 `M=41` → Job #3/5、`SEED=2` Job #0 `M=33` → Job #1/3）
- **定位文件**：
  - `rtl/redmule_scheduler.sv` (Line 211: `else if (clear_i) x_shift_offs_q <= '0;` 漏掉了 `|| cntrl_scheduler_i.rst`)
  - `rtl/redmule_top.sv` (Line 674: `i_scheduler.clear_i` 仅连至 `target_clear`，只有软件写 `SOFT_CLEAR` 才拉高)
- **实测现象与根因**：
  - `redmule_scheduler.sv` 内其余所有迭代计数器均在 `clear_i || cntrl_scheduler_i.rst` 时清零，唯独第 211 行的 `x_shift_offs_q` 漏写了 `|| cntrl_scheduler_i.rst`。
  - 当上一笔任务的末 M 分块宽度为 1（`M % 8 == 1`，如 `M=33`/`M=41`）时，`flgs_x_buffer_i.full && flgs_x_buffer_i.empty` 同时拉高使 `x_shift_offs_q` 累加为非零值；若下一笔任务前未执行 `SOFT_CLEAR`，残留的 `x_shift_offs_q` 会污染 `check_x_full_en` (`Line 803`)，导致后续多块任务结果错误。
  - 上游官方 C 驱动 (`sw/redmule.c`) 每次运行前均调用 `hwpe_soft_clear()`，因而掩盖了该缺陷。
- **验证对策**：
  - `redmule_gemm_cfg_seq` 默认每笔任务前执行 `SOFT_CLEAR`（与官方 HAL 一致），并提供 `PLUSARGS=+NO_SOFT_CLEAR` 命令行开关以一键复现该跨任务状态污染缺陷。

### Finding #7：TCDM `gnt` 反压导致 `i_x_pad` 晚满时，`redmule_scheduler` 提前释放停顿引发 `x_buffer` 竞态
- **发现阶段**：第 4C 步 `redmule_phase1_crv_test` 随机反压回归（`SEED=1` Job #3 `MATMUL 28x40x38` @ `20%` 反压、Job #7 `MATMUL 6x18x21` @ `60%` 反压）
- **定位文件**：
  - `rtl/redmule_scheduler.sv` (Lines 253~258, 799~817: 注释假设 `full` 后仅需 1 拍更新输出)
  - `rtl/x_buffer/redmule_x_buffer.sv` (Lines 156~208: `PAD_EMPTY -> FAST_FILL` 需连续拷贝多列至 `i_x_buf`)
- **实测现象与根因**：
  - 实测 `tcdm_monitor` 确认 `r_stalls=0`、`pending=0` 且 `SVA_ERR=0`（彻底排除验证侧 Slave 协议错误）；同一套随机激励在 `PLUSARGS=+GNT_STALL_PCT=0` 下 `60/60` 全部 **0 ULP 通过**，但在 `20%/60%` 随机 `gnt` 反压下，当 `X` 读流被推迟至 `WAIT` 阶段 (`x_shift_cnt_q == 7`) 才凑满 `flags_o.full` 时，调度器在 `full` 后仅 1 拍即释放 `stall_engine` 并复位 `w_index_q`，抢跑于 `FAST_FILL` 拷贝完成之前，导致 `i_x_buf` 读出未更新的旧行数据。
- **验证对策**：
  - 在 `redmule_phase1_crv_test` 中支持 `PLUSARGS=+GNT_STALL_PCT=0` 跑 0% 反压纯净基线（60/60 全 0 ULP），默认 `0%/20%/60%` 混合反压回归可用于追踪与复现该硬件竞态（实测 `SEED=2~5` 共 48 任务在混合反压下 0 Error，`SEED=1` 稳定复现 Finding #7）。

### Finding #8：`N` 维零填充对极值算子（`ADDMAX` / `MINMAX` 等）结果产生污染
- **发现阶段**：Phase 2 `P2-F2` 极值算子测试 `redmule_extreme_ops_test`（`PLUSARGS=+TEST_NEG_PAD=1`，`8x4x8` 全负数输入）
- **定位机制**：
  - `rtl/x_buffer/redmule_x_buffer.sv` 与 `rtl/w_buffer/redmule_w_buffer.sv`（`N < MinimumSizeN(16)` 或非 `Height(8)` 整倍数时对尾列/尾行统一填充 `0.0`）
  - `rtl/redmule_tiler.sv` (Lines 266~290: 6 种极值算子均在 `stage_2` 执行 `FMIN`/`FMAX` 归约)
- **实测现象与根因**：
  - 硬件对未满 `MinimumSizeN=16` 或非 `Height=8` 倍数的 `N` 维采用补 `0.0` 处理。该机制对 `MATMUL`/`GEMM`（`0.0 * 0.0 + acc = acc`）无影响，但在极值算子下 `0.0` 并非 `max`（单位元应为 `-Inf`）或 `min`（单位元应为 `+Inf`）的单位元。
  - 实测 `ADDMAX 8x4x8` 全负数输入时，硬件将 `ni = 4..15` 补入的 `0.0 + 0.0 = 0.0` 参与了 `max` 归约，导致全部 64 个本应为负数的输出元素被覆盖为 `0x0000 (+0.0)`；在无补零的 `8x16x16` 维度下，全部 6 种极值算子均与 DPI-C 参考模型 0 ULP 匹配。
- **验证对策**：
  - `redmule_extreme_ops_test` 默认测试对齐维度 `8x16x16` 下全 6 种极值算子（6/6 全 0 ULP 通过），并提供 `PLUSARGS=+TEST_NEG_PAD=1` 开关用于复现该补零极值污染行为。

### Finding #10：`EnableReordering=1` 多周期写响应下 `i_store_fifo` 空标志误判触发 `redmule_top.sv:755` 致命断言
- **发现阶段**：`EnableReordering=1` 多周期可变响应延迟回归（`simv_reorder` + `+R_LAT_MIN=1 +R_LAT_MAX=6`）
- **定位文件**：
  - `rtl/redmule_top.sv` (Line 755: `$fell(busy_o) |-> flgs_streamer.store_fifo_empty` 触发 `$fatal`)
  - `rtl/redmule_ctrl.sv` (Lines 184~196: 依据 `store_fifo_empty` 从 `REDMULE_COMPUTING` 切入 `REDMULE_FINISHED -> REDMULE_IDLE` 并关断 `busy_o`)
  - `.bender/.../hci/rtl/core/hci_core_fifo.sv` (Line 311: `flags_o.empty = flags_incoming.empty & flags_outgoing.empty`)
- **实测现象与根因**：
  - 在 `EnableReordering=1` 下，写请求经 `i_store_fifo` (`hci_core_fifo`) 与 `hci_core_mux_ooo` 发出，内存返回的多周期写响应 `r_valid` 会回到 `i_store_fifo` 的 `i_fifo_incoming`。
  - 由于 `hci_core_fifo` 未跟踪在途写请求计数，当末笔 Z 写请求从 `i_fifo_outgoing` 发出但多周期写响应尚未返回时，`flags_outgoing.empty` 与 `flags_incoming.empty` 同时为 `1`，使 `store_fifo_empty` 提前变高、`redmule_ctrl` 切入 `FINISHED -> IDLE` 准备拉低 `busy_o`（关断门控时钟 `clk_acc`）。
  - 随后延迟 2~6 拍的写响应 `r_valid` 恰好到达并写入 `i_fifo_incoming`，将 `store_fifo_empty` 重新拉低为 `0`，在 `$fell(busy_o)` 当拍直接触发上游内置断言 `Fatal: [redmule] job finished with a non-empty store FIFO: Z stores lost`。
- **验证对策**：
  - 在 `tcdm_slave_driver.sv` 新增 `+R_LAT_MIN`/`+R_LAT_MAX` 与 `+W_POSTED=1`（读请求保持 1~6 拍多周期可变延迟、写响应保持 1 拍以通过 `make regress_reorder` 4/4 共 53 笔全 0 ULP 验证；不加 `+W_POSTED=1` 即默认复现 Finding #10）。

---

## 二、规范文档差异与硬件配置约束记录 (Spec & Config Notes)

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

### Finding #9：混合精度（`Float8` / `Float8Alt` / `Float16Alt`）步长、`be` 与文档映射约束
- **发现阶段**：Phase 2 `P2-F3` 混合精度接口审查与 `redmule_mixed_prec_test` 实测
- **定位文件**：
  - `rtl/ctrl/redmule_regif.rdl` (Lines 28, 30) 与 `.bender/.../fpnew/src/fpnew_pkg.sv` (Lines 56, 58)
  - `rtl/redmule_tiler.sv` (Lines 18, 301~307)、`rtl/redmule_streamer.sv` (Lines 34, 317, 343)、`rtl/redmule_castin.sv` (Lines 37, 53) 与 `rtl/redmule_castout.sv` (Lines 89~91)
- **现象与根因**：
  1. **RDL 注释与硬件编码互换**：`redmule_regif.rdl` 注释将 `Float8` 标为 E4M3、`Float8Alt` 标为 E5M2；实际 `redmule_tiler.sv:291-294` 将 `Float8` 映射至 `fpnew_pkg::FP8`（**E5M2**，bias=15），将 `Float8Alt` 映射至 `fpnew_pkg::FP8ALT`（**E4M3**，bias=7，且 `fpnew_classifier.sv` 按标准 IEEE 规则保留 `exp==4'hF` 为 Inf/NaN）。
  2. **FP8 模式下步长与写使能 `be` 未收窄**：默认 `FpFormat=FP16` 下，`redmule_tiler.sv` 仍按编译期常量 `FpWidth=16`（2 字节/元素）生成 32B 步长；`redmule_castin` 仅转换每 32B 读拍的低 16B，而 `redmule_castout` 写回时 `z_fifo_d.be = zstream2cast.be` 未收窄，导致每 32B 写拍中低 16B 为有效 FP8 结果，高 16B 被覆写为 `0x00`（实测 `redmule_mixed_prec_test` 6 笔任务共 896B 有效结果全 0 ULP，高半拍补零 896B；`PLUSARGS=+STRICT_OOB=1` 可直接拦截）。
  3. **默认配置不支持运行时 `Float16Alt` (BF16)**：默认 `FpFmtConfig = 6'b001101` 关闭了 `FP16ALT`（bit 4 为 `0`），且 `redmule_castin.sv` 按 `MIN_FMT=8` 切分输入、`redmule_streamer.sv:317` 硬编码比较 `fpnew_pkg::FP16` 来开关 `cast`。
- **验证对策**：
  - 在 `redmule_dpi_ref.c` 新增参数化 IEEE 转换与 `redmule_fp8_ref_op` / `redmule_fp8_ulp_diff`，在 `redmule_scoreboard.sv` 支持 `Float8` (E5M2) 与 `Float8Alt` (E4M3) 逐元素 0 ULP 比对，并对高半拍 `0x00` 覆写做隔离与数值校验（可用 `+STRICT_OOB=1` 负向复现）。

---

## 三、验证平台自身已修复问题记录 (Testbench Fixes)

| 编号 | 所在阶段 | 问题描述 | 修复方案 |
| :--- | :--- | :--- | :--- |
| **TB-01** | 第 2 步 | `uvm_tb_top.sv` 残留 `periph_if` `initial` 阻塞赋值，与 `periph_driver` 形成双驱动隐患 | 移除 `uvm_tb_top.sv` 中 `periph_if` 初始赋值，交由 `periph_driver` 单点驱动 |
| **TB-02** | 第 2 步 | 读寄存器时 `periph_seq_item.wdata` 随机化为垃圾值并被 `periph_driver` 驱上物理总线 | 增加 `(!is_write) -> soft (wdata == 32'h0)` 约束并在 Driver 读路径强制置 `0` |
| **TB-03** | 第 2B 步 | `periph_monitor` 采用阻塞等待 `r_valid`，无法处理背靠背流水线请求且缺乏复位清零 | 改造为 `pending_q` 请求/响应解耦队列，同拍先出队响应再入队请求并核对 `r_id` |
| **TB-04** | 第 3B 步 | SVA 检查器原先漏检 `periph_id` 与 `tcdm_r_opc` 稳定性 | 在 `redmule_sva_checker.sv` / `redmule_sva_bind.sv` 补齐两项断言信号 |
| **TB-05** | 深度覆盖 Step 3 | 在 `evt_o` 刚拉高、`i_store_fifo` 尚未排空（Finding #5 窗口）瞬间触发硬复位时，计分板 `check_phase` 误将已计入 `total_evt_cnt` 的中止任务多算误差 | 在 `redmule_scoreboard.sv` 新增 `aborted_after_evt_cnt` 精确区分“中断前中止”与“中断后写排空前中止” |
