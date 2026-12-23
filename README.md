# RedMulE (HWPE Memory-Mapped) UVM-1.2 Verification Platform

基于 SystemVerilog 与 UVM-1.2 为 PULP **RedMulE**（`redmule_mm_wrap`）搭建的 IP 验证平台。

> `rtl/` 源码来自开源仓库 [pulp-platform/redmule](https://github.com/pulp-platform/redmule)（tag `v2.2.1` / commit `babc299`，遵循 `LICENSE_HW`）。本仓库不修改 `rtl/` 与 `.bender/` 中的官方源码，所有验证代码、DPI-C 参考模型、独立 `bind` SVA 断言与文档均放在 [`verif/`](verif/) 目录下。

---

## 1. 被测设计 (DUT) 配置与接口基线

待测顶层为 `redmule_mm_wrap`（HWPE Memory-Mapped 模式），验证参数配置如下：

| 配置项 | 参数值 | 说明 |
| :--- | :--- | :--- |
| **阵列规模** | `Height = 8`, `Width = 8`, `NumPipeRegs = 1` | 单拍计算向量宽 `D = 16` (FP16)，`MinimumSizeN = 16` |
| **数据位宽** | `DataW = 256`, `TCDM_DW = 288` (`36-bit be`) | `MisalignedAccessSupport = 1`（多 32-bit 支持非对齐拼接） |
| **调度与多上下文** | `EnableReordering = 0 / 1`, `NB_CONTEXT = 2` | 支持默认顺序模式与乱序重排模式，双任务队列上下文 |
| **ECC 配置** | `EW = 1`, `EHW = 1` | 非 ECC 模式 |
| **矩阵维度语义** | `X[M, N] × W[N, K] (+ Y[M, K]) → Z[M, K]` | 以 `redmule_tiler.sv` 实际硬件实现为准（见 Finding #2） |

对外物理接口分为三组：
- **控制面 `hwpe_ctrl_intf_periph`**（32-bit，PeakRDL 寄存器偏移 `0x00 ~ 0x3C`）：TB 作为 Master 发起配置读写，`wen` 低有效（`0` 写 `1` 读），读写均返回 `r_valid`。
- **数据面 `hci_core_intf`**（288-bit / 36-bit `be`）：DUT 作为 Master 主动读写片上 SRAM，TB 作为 Reactive Slave 被动响应，`wen` 低有效，读写均需返回 `r_valid`。
- **状态旁路 `redmule_misc_if`**：`clk_i`（100 MHz）、`rst_ni`、`busy_o` 与完成中断脉冲 `evt_o`。

---


### 主要验证组件说明
1. **双总线 Monitor（`periph_monitor` / `tcdm_monitor`）**：
   - 使用 `pending_q[$]` 队列解耦请求握手（`req && gnt`）与响应握手（`r_valid` / `r_valid && r_ready`），同拍先处理响应再入队新请求，支持背靠背访问，包含 `r_id`/`r_user` 检查、响应停顿统计与复位清零。
2. **共享 SRAM 模型与从设备驱动（`tcdm_mem_model` + `tcdm_slave_driver`）**：
   - 使用字节寻址关联数组模拟片上 TCDM，向测试与 Scoreboard 提供小端 FP16 读写，向 Slave Driver 提供 288-bit / 36-bit `be` 读写，支持可配 `gnt_stall_pct` 反压及 `EnableReordering=1` 下的多周期可变延迟（`+R_LAT_MIN` / `+R_LAT_MAX` / `+W_POSTED`）。
3. **DPI-C 浮点参考模型（`redmule_dpi_ref.c`）**：
   - 按 IEEE-754 binary16 RNE 规则实现逐级 FMA（`MATMUL`/`GEMM`）、6 种极值算子（`ADDMAX`/`ADDMIN`/`MULMAX`/`MULMIN`/`MAXMIN`/`MINMAX`）、FP8 混合精度（E5M2/E4M3 `castin/castout`）参考计算与 ULP 误差统计。
4. **计分板、RAL 与 `bind` 断言（`redmule_scoreboard` / `redmule_reg_block` / `redmule_sva_checker`）**：
   - `redmule_scoreboard` 订阅控制面/数据面 TLM 端口与 `evt_o`，执行 C1 逐元素 ULP 比对、C2 字节级越界写检查（支持 `+STRICT_OOB=1`）及 C4 任务/中断守恒与超时看门狗。
   - `redmule_reg_block` + `periph_reg_adapter` + `uvm_reg_predictor` 实现控制面寄存器的显式预测镜像管理，并规避 `commit_trigger` 读触发副作用。
   - `redmule_sva_checker` 通过独立 `bind` 挂载，检查控制面与数据面停顿期间的信号稳定性。

---

## 2. 仿真与波形实测捕获的 RTL 异常行为

以下 6 项均为仿真回归或 Verdi 波形检查中直接捕获的 DUT 异常现象，详细排查记录见 **[`verif/docs/issues.md`](verif/docs/issues.md)**：

| 编号 | 捕获场景 | 实测现象与复现开关 |
| :--- | :--- | :--- |
| **Finding #1** | 4×4 冒烟抓包 (`WR=8`) | `M` 非 8 的倍数时，DUT 仍按满 8 行发射带有效 `be` 的写请求，覆写结果区外内存（`PLUSARGS=+STRICT_OOB=1`） |
| **Finding #5** | Verdi 波形时序检查 | 完成中断 `evt_o` 拉高后，数据总线仍有最后 2 拍结果写回尚未发出（中断早于数据落地） |
| **Finding #6** | 多任务连续随机回归 | 上一笔 `M % 8 == 1` 且未执行 `soft_clear` 时，下一笔多块任务出错；单跑或软清零后恢复正常（`PLUSARGS=+NO_SOFT_CLEAR`） |
| **Finding #7** | 随机 `gnt` 反压回归 | 同种子 0% 反压全 0 ULP 通过；开启 20%/60% 反压后在 SVA 零违例、无丢包前提下出现局部行算错（`TEST=redmule_phase1_crv_test SEED=1`） |
| **Finding #8** | 全负数极值算子探针 | `N < 16` 自动补 `0.0` 在 `8×4×8` 全负数 `ADDMAX`/`MINMAX` 下覆盖真实负极大值（`TEST=redmule_extreme_ops_test PLUSARGS=+TEST_NEG_PAD=1`） |
| **Finding #10** | `EnableReordering=1` 多拍延迟 | 1~6 拍可变读/写响应延迟触发官方 RTL 内置 `$fatal`；仅保留读 1~6 拍延迟（`+W_POSTED=1`）后 53 笔全通过（`simv_reorder +R_LAT_MIN=1 +R_LAT_MAX=6`） |

**附：联调中核实的文档与配置约束**（详见 [`verif/docs/issues.md`](verif/docs/issues.md) 第二节）：
- RDL 寄存器文档注释中 `N`/`K` 维度含义写反、`Float8` (E5M2) 与 `Float8Alt` (E4M3) 描述写反；
- `commit_trigger` 读操作会误触发提交（RAL 设为 `WO` 禁盲读），`soft_clear` 存在 4 拍清零窗；默认 `EnableReordering=0` 要求 `r_valid` 在 `req && gnt` 后严格 1 拍返回；
- 默认配置关闭 BF16，FP8 模式下仍按 32B 步长读写（每 32B 低 16B 有效、高 16B 写回被补 `0x00`）。

---

## 3. 测试矩阵与覆盖率回归结果

对照验证计划 **[`verif/docs/vplan.md`](verif/docs/vplan.md)**，共实现 12 类 UVM 测试，覆盖默认顺序模式与 `EnableReordering=1` 多周期延迟模式：

| 测试类别 | 测试用例 | 验证要点 |
| :--- | :--- | :--- |
| **基础与寄存器** | `redmule_periph_smoke_test`<br>`redmule_matmul_4x4_smoke_test`<br>`redmule_ral_reg_test` | 控制面握手连通、4×4 FP16 端到端闭环、RAL 复位值/镜像校验与全程 RAL 驱动 |
| **边界与算子精度** | `redmule_gemm_boundary_test`<br>`redmule_extreme_ops_test`<br>`redmule_mixed_prec_test`<br>`redmule_fp16_special_val_test` | `1x1x1` / `5x3x7` / `8x8x8` / `13x19x21` 维度边界；全 6 种极值算子；FP8（E5M2/E4M3）混合精度；次正规数/`±Inf`/`±0`/`qNaN`/`sNaN` 极端数值 |
| **多上下文与偏移** | `redmule_dual_ctx_b2b_test`<br>`redmule_submatrix_offset_test` | `NB_CONTEXT=2` 背靠背队列、重复 `acquire` 保护与满队列阻塞；非原地 `y_offs` 与对齐/非对齐 `w_cols_offset` 环回写回 |
| **异常复位与 CRV** | `redmule_midflight_reset_test`<br>`redmule_phase1_crv_test`<br>`redmule_phase2_crv_test` | IDLE/COMPUTING/LOOPBACK/FINISHED 中途硬复位与 `soft_clear` 恢复；多种子受约束随机与背靠背混合特性回归 |

### 回归与 URG 覆盖率汇总

- **默认模式全量回归（`make -C verif/sim regress`）**：**15/15 PASS**（约 396 笔任务，0 `UVM_ERROR` / 0 `UVM_WARNING` / 0 ULP）。
- **乱序重排模式回归（`make -C verif/sim regress_reorder COV=0`）**：**4/4 PASS**（53 笔任务，1~6 拍可变读延迟，0 ULP）。
- **URG 合并覆盖率（仅统计 `uvm_tb_top.i_dut`，`cov_exclude.el` 仅豁免 4 个绑死为 0 的隐藏外部流接口）**：

| 指标 | 结果 | 说明 |
| :--- | :--- | :--- |
| **功能覆盖率（Group）** | **99.41%** | `cg_phase1_job = 99.17%`，`cg_phase2_ext = 99.65%`（含 5 项 Cross 交叉覆盖，`at_least = 2~5`） |
| **DUT 代码覆盖率** | **Line 90.09% / Cond 79.28% / Branch 77.48% / FSM 78.67% / Toggle 59.94%** | 核心模块：`redmule_ctrl` Line/Branch 100%；`redmule_scheduler` FSM 100%；`redmule_fma` Cond 100% / Line 99.18% |

---

## 4. 编译与运行方式 (Synopsys VCS + Verdi)

所有仿真命令均须在 `verif/sim/` 目录下执行（或使用 `make -C`）：

```bash
# 1. 编译 DUT + UVM 环境 + DPI-C 参考模型 + SVA
make -C verif/sim comp

# 2. 一键编译、全量 15 组多种子回归与 URG 代码/功能覆盖率合并 (输出至 verif/sim/cov_report/)
make -C verif/sim regress

# 3. 编译并运行 EnableReordering=1 多周期可变延迟回归 (4 组 53 笔任务)
make -C verif/sim regress_reorder COV=0

# 4. 基础、边界、RAL 与单上下文随机单测
make -C verif/sim sim TEST=redmule_periph_smoke_test
make -C verif/sim sim TEST=redmule_matmul_4x4_smoke_test
make -C verif/sim sim TEST=redmule_gemm_boundary_test
make -C verif/sim sim TEST=redmule_ral_reg_test
make -C verif/sim sim TEST=redmule_phase1_crv_test SEED=2 PLUSARGS="+NUM_JOBS=40 +GNT_STALL_PCT=0"

# 5. 扩展特性与压力单测 (双上下文 / 极值算子 / 混合精度 / 子矩阵偏移 / 复位恢复 / 特殊值 / 混合 CRV)
make -C verif/sim sim TEST=redmule_dual_ctx_b2b_test
make -C verif/sim sim TEST=redmule_extreme_ops_test
make -C verif/sim sim TEST=redmule_mixed_prec_test
make -C verif/sim sim TEST=redmule_submatrix_offset_test
make -C verif/sim sim TEST=redmule_midflight_reset_test
make -C verif/sim sim TEST=redmule_fp16_special_val_test
make -C verif/sim sim TEST=redmule_phase2_crv_test SEED=1 PLUSARGS="+NUM_PAIRS=45"

# 6. 打开 Verdi 查看波形 (在 verif/sim 目录下执行)
cd verif/sim && make wave
```
