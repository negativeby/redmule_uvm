# RedMulE (HWPE Memory-Mapped) UVM-1.2 Verification Platform

基于 SystemVerilog 与 UVM-1.2 为 PULP **RedMulE**（`redmule_mm_wrap`）搭建的 IP 验证平台。

> **上游基线说明**：`rtl/` 源码来自开源仓库 [pulp-platform/redmule](https://github.com/pulp-platform/redmule)（tag `v2.2.1` / commit `babc299`，遵循 `LICENSE_HW`）。本仓库不修改 `rtl/` 与 `.bender/` 中的官方源码，所有验证代码、DPI-C 参考模型、独立 `bind` SVA 断言与文档均放在 [`verif/`](verif/) 目录下。

---

## 1. 被测设计 (DUT) 配置与接口基线

待测顶层为 `redmule_mm_wrap`（HWPE Memory-Mapped 模式），当前 Phase 1 基线参数如下：

| 配置项 | 参数值 | 说明 |
| :--- | :--- | :--- |
| **阵列规模** | `Height = 8`, `Width = 8`, `NumPipeRegs = 1` | 单拍计算向量宽 `D = 16` (FP16)，`MinimumSizeN = 16` |
| **数据位宽** | `DataW = 256`, `TCDM_DW = 288` (`36-bit be`) | `MisalignedAccessSupport = 1`（多 32-bit 支持非对齐拼接） |
| **调度与多上下文** | `EnableReordering = 0`, `NB_CONTEXT = 2` | 默认关闭乱序重排，支持双任务队列上下文 |
| **ECC 配置** | `EW = 1`, `EHW = 1` | 非 ECC 模式 |
| **矩阵维度语义** | `X[M, N] × W[N, K] (+ Y[M, K]) → Z[M, K]` | 以 `redmule_tiler.sv` 实际硬件实现为准（见 Finding #2） |

对外物理接口分为三组：
- **控制面 `hwpe_ctrl_intf_periph`**（32-bit，PeakRDL 寄存器偏移 `0x00 ~ 0x3C`）：TB 作为 Master 发起配置读写，`wen` 低有效（`0` 写 `1` 读），读写均返回 `r_valid`。
- **数据面 `hci_core_intf`**（288-bit / 36-bit `be`）：DUT 作为 Master 主动读写片上 SRAM，TB 作为 Reactive Slave 被动响应，`wen` 低有效，读写均需返回 `r_valid`。
- **状态旁路 `redmule_misc_if`**：`clk_i`（100 MHz）、`rst_ni`、`busy_o` 与完成中断脉冲 `evt_o`。

---

## 2. UVM 验证平台架构与目录全景

```text
redmule_uvm/
├── rtl/                         # 官方 RedMulE RTL (v2.2.1 原样只读)
├── Bender.yml / Bender.lock     # 上游 RTL 依赖清单与版本锁
├── LICENSE_HW                   # Solderpad Hardware License v0.51
├── AGENTS.md                    # 项目协作规范与实时进度看板
└── verif/
    ├── docs/
    │   ├── vplan.md             # Phase 1 (Core MVP) & Phase 2 (Full Sign-off) 验证计划
    │   └── issues.md            # RTL Errata 缺陷台账与平台自修记录
    ├── dpi/
    │   ├── redmule_dpi_ref.c    # C99 IEEE-754 binary16 (FP16) RNE 逐级 FMA 黄金模型 & ULP 计算
    │   └── redmule_dpi.svh      # SystemVerilog DPI-C 导入声明
    ├── tb/
    │   ├── uvm_tb_top.sv        # 时钟/复位、DUT 例化、三组物理接口与 uvm_config_db 绑定
    │   ├── redmule_misc_if.sv   # clk_i / rst_ni / busy_o / evt_o 旁路接口
    │   ├── redmule_sva_checker.sv / redmule_sva_bind.sv  # 独立非侵入式 bind 协议断言
    ├── env/
    │   ├── redmule_verif_pkg.sv   # 参数常量、寄存器偏移、虚接口类型别名与类文件包含入口
    │   ├── redmule_scoreboard.sv  # 自动计分板 (C1 DPI-C 比对 / C2 越界写检查 / C4 中断守恒与看门狗)
    │   ├── redmule_coverage.sv    # Phase 1 & Phase 2 功能覆盖率采集 (算子/维度/对齐/精度/偏移/背靠背队列)
    │   ├── redmule_env.sv         # 顶层环境：挂载 p_agent、t_agent、scb、cov、RAL 与共享 mem_model
    │   ├── ral/                   # UVM RAL 寄存器模型与控制面总线适配器 (redmule_reg_model / periph_reg_adapter)
    │   ├── periph_agent/          # 控制面 Master Agent (seq_item / driver / monitor / agent)
    │   └── tcdm_slave_agent/      # 数据面 Reactive Slave Agent (seq_item / mem_model / slave_driver / monitor / agent)
    ├── sequences/
    │   └── periph_seq_lib.sv    # 控制面基础/冒烟序列与参数化受约束随机配置序列 (redmule_gemm_cfg_seq)
    ├── tests/
    │   └── redmule_tests.sv     # 全量 12 类测试 (冒烟/边界/CRV/RAL/双上下文/极值/混合精度/子矩阵偏移/Phase2 CRV/中途复位/FP16特殊值)
    └── sim/
        ├── Makefile             # VCS + Verdi + DPI-C (C99) 编译/仿真/一键回归/EnableReordering=1 回归/波形入口 (默认 COV=1)
        ├── run_regress.sh       # 默认配置全量 15 组多种子回归脚本 (~396 笔任务)，自动校验 UVM 计数并调用 urg 合并覆盖率
        ├── cov_hier.cfg         # VCS 代码覆盖率层级过滤配置 (仅统计 uvm_tb_top.i_dut)
        ├── cov_exclude.el       # 正式 URG 豁免文件 (仅豁免 redmule_mm_wrap 内绑死为 0 的 4 个隐藏外部流接口)
        ├── dut_flist.f          # 纯 RTL 依赖文件列表
        └── verif_flist.f        # UVM 验证环境文件列表
```

### 主要验证组件说明
1. **双总线 Monitor（`periph_monitor` / `tcdm_monitor`）**：
   - 使用 `pending_q[$]` 队列解耦请求握手（`req && gnt`）与响应握手（`r_valid` / `r_valid && r_ready`），同拍先处理响应再入队新请求，支持背靠背访问，包含 `r_id`/`r_user` 检查、响应停顿统计与复位清零。
2. **共享 SRAM 模型与从设备驱动（`tcdm_mem_model` + `tcdm_slave_driver`）**：
   - 使用字节寻址关联数组模拟片上 TCDM，向测试与 Scoreboard 提供小端 FP16 读写，向 Slave Driver 提供 288-bit / 36-bit `be` 读写，支持可配 `gnt_stall_pct` 反压。
3. **DPI-C FP16 参考模型（`redmule_dpi_ref.c`）**：
   - 按 IEEE-754 binary16 RNE 规则实现逐级 FMA 参考计算（`MATMUL` / `GEMM`）与 ULP 误差统计。
4. **计分板、RAL 与 `bind` 断言（`redmule_scoreboard` / `redmule_reg_block` / `redmule_sva_checker`）**：
   - `redmule_scoreboard` 订阅控制面/数据面 TLM 端口与 `evt_o`，执行 C1 逐元素 ULP 比对、C2 字节级越界写检查（支持 `+STRICT_OOB=1`）及 C4 任务/中断守恒与超时看门狗。
   - `redmule_reg_block` + `periph_reg_adapter` + `uvm_reg_predictor` 实现控制面寄存器的显式预测镜像管理，并规避 `commit_trigger` 读触发副作用。
   - `redmule_sva_checker` 通过独立 `bind` 挂载，检查控制面与数据面停顿期间的信号稳定性。

---

## 3. 仿真与波形实测捕获的 RTL 缺陷

以下 6 项均为仿真黑盒运行或 Verdi 波形检查中直接捕获的 RTL 行为缺陷，详细复现与根因剖析见 **[`verif/docs/issues.md`](verif/docs/issues.md)**（另附 4 项规范文档与接口约束说明）：

| 编号 | 发现方式与场景 | 定位文件 | 核心现象与复现命令 |
| :--- | :--- | :--- | :--- |
| **Finding #1** | 4×4 冒烟抓包实测 (`WR=8`) | `rtl/redmule_tiler.sv:305`<br>`rtl/redmule_scheduler.sv:688` | `M` 非 `Width(8)` 倍数时，Z 写回按满 8 行发射，后 `8-M` 行以有效 `be` 向矩阵外写 `0`（复现：`PLUSARGS=+STRICT_OOB=1`） |
| **Finding #5** | Verdi 波形时序走读 | `rtl/redmule_ctrl.sv:204`<br>`rtl/redmule_streamer.sv:361` | `evt_o` 未等 2 深度 `i_store_fifo` 排空，最后 2 拍写回尚未落地 TCDM 时中断已提前拉高 |
| **Finding #6** | CRV 连续任务回归 | `rtl/redmule_scheduler.sv:211`<br>`rtl/redmule_top.sv:674` | `x_shift_offs_q` 漏接任务结束复位 `cntrl_scheduler_i.rst`，`M % 8 == 1` 后未软复位直接跑下一任务必错（复现：`PLUSARGS=+NO_SOFT_CLEAR`） |
| **Finding #7** | CRV 随机反压回归 (`SEED=1`) | `rtl/redmule_scheduler.sv:801`<br>`rtl/x_buffer/redmule_x_buffer.sv:200` | TCDM `gnt` 反压或读延迟使 `i_x_pad` 晚满时，调度器在 `full` 后仅 1 拍即释放停顿，抢跑于 `FAST_FILL` 拷贝完成前（复现：`TEST=redmule_phase1_crv_test SEED=1`） |
| **Finding #8** | `8x4x8` 全负数极值探针 | `rtl/x_buffer/redmule_x_buffer.sv`<br>`rtl/redmule_tiler.sv:266-290` | `N < 16` 或非 8 倍数时硬件尾列补 `0.0`，在 `ADDMAX`/`MINMAX` 遇到全负数输入时，`0.0` 覆盖真实负极大值（复现：`TEST=redmule_extreme_ops_test PLUSARGS=+TEST_NEG_PAD=1`） |
| **Finding #10** | `EnableReordering=1` 多拍写响应 | `rtl/redmule_top.sv:755`<br>`rtl/redmule_ctrl.sv:184` | 多周期写响应返回前 `store_fifo_empty` 误判为空使 `busy_o` 提前拉低，迟到写响应触发上游内置 `$fatal` 断言（复现：`simv_reorder +R_LAT_MIN=1 +R_LAT_MAX=6`） |

**附：联调与规范核对注意事项**（详见 [`verif/docs/issues.md`](verif/docs/issues.md) 第二节）：
- RDL 注释与硬件实现差异：`N`/`K` 维度含义在 RDL 注释中互换，`Float8` (E5M2) 与 `Float8Alt` (E4M3) 描述在 RDL 注释中互换；
- 控制面与数据面约束：`commit_trigger` 读操作也会触发 `swacc` 需防盲读，`soft_clear` 存在 4 拍清零窗；`EnableReordering=0` 下 `r_valid` 须在 `req && gnt` 后 1 拍返回；
- 默认 `FpFormat=FP16` 参数下关闭了 `FP16ALT` (BF16)，且 FP8 转换路径未收窄 32B 步长与写 `be`（每 32B 高 16B 被补写 `0x00`）。

---

## 4. 阶段路线与当前进度

对照验证计划 **[`verif/docs/vplan.md`](verif/docs/vplan.md)**，Phase 1 与 Phase 2 全部既定验证项已完成：

- [x] **阶段一**：两阶段验证计划 `verif/docs/vplan.md` 定稿
- [x] **第 1 步**：`uvm_tb_top`、三组物理接口、独立 `bind` SVA、VCS/Verdi `Makefile` 跑通
- [x] **第 2 步**：控制面 `periph_agent`、序列库拆分、单驱动清理与流水线 Monitor 跑通
- [x] **第 3 步**：数据面 `tcdm_slave_agent` + `tcdm_mem_model` 闭环，4×4 FP16 MATMUL 端到端跑通（`RD=20, WR=8, pending=0`）
- [x] **第 4A 步**：建立 `verif/docs/issues.md` 台账，接入 C99 DPI-C FP16 黄金模型（4×4 输出 **0 ULP** 完全匹配）
- [x] **第 4B 步**：搭建 `redmule_scoreboard.sv`（C1 自动比对 + C2 字节级越界写保护/Finding #1 隔离 + C4 中断守恒/Finding #5 排空同步与 Watchdog）
- [x] **第 4C 步**：增加 `redmule_gemm_cfg_seq`、边界测试 `redmule_gemm_boundary_test` 与随机回归测试 `redmule_phase1_crv_test`（5 种子 60 任务 0% 反压通过，并记录 Finding #6、#7）
- [x] **第 5A 步**：搭建 UVM RAL 寄存器模型、总线适配器与显式预测器，通过 `redmule_ral_reg_test` 复位值/读写镜像校验与 RAL 端到端冒烟测试
- [x] **第 5B 步**：增加 `redmule_coverage.sv` 功能覆盖率采集模块，40 任务随机回归达到 100% 算子/维度分块/地址对齐覆盖（0 Error, 0 ULP），Phase 1 平台主干闭环完成
- [x] **Phase 2 P2-F1**：新增 `redmule_dual_ctx_b2b_test`，验证双上下文（`NB_CONTEXT=2`）背靠背调度、重复 `acquire` 保护、满队列阻塞与槽位回收滚动续发（3/3 全 0 ULP 通过）
- [x] **Phase 2 P2-F2**：扩展 DPI-C 参考模型与计分板支持全部 6 种极值算子（`ADDMAX`/`ADDMIN`/`MULMAX`/`MULMIN`/`MAXMIN`/`MINMAX`），`redmule_extreme_ops_test` 在 `8x16x16` 下 6/6 全 0 ULP 通过，并记录补零极值污染（Finding #8）
- [x] **Phase 2 P2-F3**：扩展 DPI-C 与计分板支持 `Float8`（E5M2）与 `Float8Alt`（E4M3）混合精度路径，`redmule_mixed_prec_test` 6/6 全 0 ULP 通过，并记录相关约束与接口细节（见 [`issues.md`](verif/docs/issues.md)）
- [x] **Phase 2 P2-F4**：新增 `redmule_submatrix_offset_test`，验证非零 `y_offs` 非原地 `GEMM`（源 `Y` 完整保真）与 `w_cols_offset = 16 / 7 / 17`（含奇数 `K=21`）环回写回（6/6 全 0 ULP 通过）
- [x] **深度回归与覆盖率收敛（Step 1~3）**：开启 DUT 级 VCS 代码覆盖率（`cov_hier.cfg`）与正式豁免文件（`cov_exclude.el`）；升级 `cg_phase2_ext` 增加 5 项 Cross 交叉覆盖与 `at_least=2~5` 门槛；新增 `redmule_phase2_crv_test`（3 种子 270 笔混合背靠背随机）、`redmule_midflight_reset_test`（中途硬复位与 `soft_clear` 恢复）与 `redmule_fp16_special_val_test`（次正规数/溢出 `±Inf`/抵消 `±0`/`qNaN`/`sNaN` 全算子 11/11 0 ULP）。`make regress` **15/15 组测试（约 396 笔任务）全 0 Error / 0 ULP 通过**，URG 合并功能覆盖率 **99.41%**（`cg_phase1_job = 99.17%`，`cg_phase2_ext = 99.65%`），DUT 实例级代码覆盖率收敛至 **`Line 90.09% / Cond 79.28% / Toggle 59.94% / FSM 78.67% / Branch 77.48%`**（`redmule_ctrl` Line/Branch 100%、`redmule_scheduler` FSM 100%、`redmule_fma` Cond 100% / Line 99.18%）
- [x] **多周期延迟与乱序重排模式（`EnableReordering=1`）**：`uvm_tb_top` 暴露 `TB_ENABLE_REORDERING` 参数、`tcdm_slave_driver` 扩展多周期可变响应延迟（`+R_LAT_MIN`/`+R_LAT_MAX`/`+W_POSTED`），`make regress_reorder COV=0` 4/4 组共 53 笔任务在 1~6 拍可变读延迟下全 0 ULP 通过，并捕获多周期写响应触发 `redmule_top.sv:755` 断言缺陷（Finding #10）

---

## 5. 编译与运行方式 (Synopsys VCS + Verdi)

所有仿真命令均须在 `verif/sim/` 目录下执行（或使用 `make -C`）：

```bash
# 1. 编译 DUT + UVM 环境 + DPI-C 参考模型 + SVA
make -C verif/sim comp

# 2. 一键编译、全量 15 组多种子回归与 URG 代码/功能覆盖率合并 (输出至 verif/sim/cov_report/)
make -C verif/sim regress

# 3. 编译并运行 EnableReordering=1 多周期可变延迟回归 (4 组 53 笔任务)
make -C verif/sim regress_reorder COV=0

# 4. Phase 1 冒烟、边界、RAL 与随机回归测试 (单测运行)
make -C verif/sim sim TEST=redmule_periph_smoke_test
make -C verif/sim sim TEST=redmule_matmul_4x4_smoke_test
make -C verif/sim sim TEST=redmule_gemm_boundary_test
make -C verif/sim sim TEST=redmule_ral_reg_test
make -C verif/sim sim TEST=redmule_phase1_crv_test SEED=2 PLUSARGS="+NUM_JOBS=40 +GNT_STALL_PCT=0"

# 5. Phase 2 扩展测试 (双上下文 / 极值算子 / 混合精度 / 子矩阵偏移 / 复位恢复 / 特殊值)
make -C verif/sim sim TEST=redmule_dual_ctx_b2b_test
make -C verif/sim sim TEST=redmule_extreme_ops_test
make -C verif/sim sim TEST=redmule_mixed_prec_test
make -C verif/sim sim TEST=redmule_submatrix_offset_test
make -C verif/sim sim TEST=redmule_midflight_reset_test
make -C verif/sim sim TEST=redmule_fp16_special_val_test

# 6. 打开 Verdi 查看波形 (在 verif/sim 目录下执行)
cd verif/sim && make wave
```
