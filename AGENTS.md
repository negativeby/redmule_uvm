# RedMulE UVM 验证项目上下文与协作规范

## 1. 项目目标与硬性红线
- **任务**：为 PULP RedMulE (`redmule_mm_wrap`, HWPE Memory-Mapped) 搭建工业级 UVM-1.2 验证平台。
- **官方参考仓库**：https://github.com/pulp-platform/redmule （本地 `devel` 分支基线为 tag `v2.2.1` / commit `babc299`）
- **严禁修改**：绝不修改 `rtl/` 与 `.bender/` 中的任何官方源码；所有验证代码、DPI-C 与文档必须放在 `verif/` 下（仅根目录 `README.md` 与 `AGENTS.md` 作为本验证仓展示与协作文档维护）；协议断言必须通过独立 `bind` 文件挂载。
- **仿真工具与命令**（Synopsys VCS O-2018.09-SP2 + Verdi）：
  - 编译：`make -C ~/redmule/verif/sim comp`
  - 仿真：`make -C ~/redmule/verif/sim sim TEST=<test_name>`（支持 `SEED=<n>`）
  - **防坑注意**：运行仿真必须在 `verif/sim/` 目录下执行，**切勿**在仓库根目录直接调用 `./verif/sim/simv`，否则会在根目录产生 `uvm_sim.fsdb`、`novas_dump.log` 等杂文件。
  - 若非交互 shell 中找不到 `vcs` 或 `libvfs.so`，请加载 `~/.bashrc` 第 120~148 行的 Synopsys EDA 环境变量（`VCS_HOME`、`VERDI_HOME`、`LD_LIBRARY_PATH`、`SNPSLMD_LICENSE_FILE=27000@ubt`）。

## 2. Git 与 GitHub 自动同步规范
- **分支策略**：
  - `verif-uvm`（当前开发分支，跟踪 `origin/main`）：已清理与 UVM 验证无关的上游目录（`doc/`、`golden-model/`、`scripts/`、`sw/`、`target/`、`.github/`、`.gitlab-ci.yml`、旧 `Makefile`/`bender_*.mk`），根目录保持工业级验证仓整洁结构（`rtl/`、`verif/`、`README.md`、`AGENTS.md`、`Bender.*`、`LICENSE_HW`）。
  - `devel`（本地保留的上游原始分支 `babc299`）：保持纯净，如需回溯上游参考脚本可通过 `git show devel:<path>` 查看。
- **远端配置**：
  - `origin`：`git@github.com:negativeby/redmule_uvm.git`（通过本机已认证 SSH Key 免密推送）。
  - `upstream`：`https://github.com/pulp-platform/redmule.git`（只读上游，`push` 已禁用为 `DISABLED_READONLY_UPSTREAM`）。
- **忽略规则**：
  - `.git/info/exclude` 已本地排除 `bender`、`vendor/` 及根目录误生成的仿真产物。
  - `verif/.gitignore` 已排除 `verif/sim/` 下的 `csrc/`、`simv*`、`*.log`、`*.fsdb`、`ucli.key`、`vc_hdrs.h` 等产物。
- **每次更新必须同步 GitHub**：
  - **每次完成阶段改动并编译仿真验证通过后，由助手同步更新 `AGENTS.md`、`README.md`（如有进展变化）和 `verif/docs/issues.md`（如有新发现），并直接执行 `git add`、`git commit` 与 `git push origin verif-uvm:main`**，推送后确认工作区干净且未混入任何仿真产物或二进制文件。

## 3. 验证平台文件目录全景 (`verif/`)
- **文档与台账**：
  - `verif/docs/vplan.md`：Phase 1 (Core MVP) 与 Phase 2 (Full Sign-off) 两阶段验证计划。
  - `verif/docs/issues.md`：RTL 实测缺陷（Finding #1/#5/#6/#7/#8/#10）、规范与配置约束（Finding #2/#3/#4/#9）及平台自修记录（TB-01~TB-05）。
- **DPI-C 黄金模型**：
  - `verif/dpi/redmule_dpi_ref.c`：IEEE-754 binary16 (FP16) RNE 逐级 FMA 参考模型与 ULP 误差计算。
  - `verif/dpi/redmule_dpi.svh`：DPI-C 导入声明（`redmule_fp16_fma` / `redmule_fp16_ref_gemm` / `redmule_fp16_ulp_diff`）。
- **顶层与非侵入式 SVA**：
  - `verif/tb/uvm_tb_top.sv`：100MHz 时钟/复位、DUT `redmule_mm_wrap` 例化、`periph_if`/`tcdm_if`/`misc_if` 例化与 `uvm_config_db` 注册。
  - `verif/tb/redmule_misc_if.sv`：`clk_i`、`rst_ni`、`busy_o`、`evt_o` 旁路接口。
  - `verif/tb/redmule_sva_checker.sv` & `verif/tb/redmule_sva_bind.sv`：独立 `bind` 协议断言（`periph` 请求稳定含 `id`、`tcdm` 请求稳定、`tcdm` 响应稳定含 `r_opc`）。
- **UVM 环境、计分板与双 Agent**：
  - `verif/env/redmule_verif_pkg.sv`：统一参数常量、寄存器偏移常量、虚拟接口类型别名与全量类文件 `include` 入口。
  - `verif/env/redmule_scoreboard.sv`：全自动计分板，实现 **C1**（DPI-C 逐元素 ULP 比对）、**C2**（字节级越界写保护，显式隔离 Finding #1 并支持 `PLUSARGS=+STRICT_OOB=1` 负向复现）、**C4**（兼容 Finding #5 的 `evt_seen && stores_drained` 双条件退休、任务/中断守恒与超时看门狗）。
  - `verif/env/redmule_coverage.sv`：Phase 1 & Phase 2 功能覆盖率采集器（订阅 `p_agent.ap`，`cg_phase1_job` + `cg_phase2_ext`）。
  - `verif/env/redmule_env.sv`：挂载 `p_agent`、`t_agent`、`scb`、`cov`、`reg_model`/`reg_adapter`/`reg_predictor` 及共享 `mem_model`。
  - `verif/env/ral/`：`redmule_reg_model.sv`（14 个寄存器与 `redmule_reg_block`，规避 `Finding #4` 盲读）、`periph_reg_adapter.sv`（`reg2bus`/`bus2reg` 双向适配器）。
  - `verif/env/periph_agent/`：`periph_seq_item.sv`、`periph_driver.sv`（TB=Master，原地回填 `rdata`）、`periph_monitor.sv`（`pending_q` 请求/响应解耦 + `r_id` 核对）、`periph_agent.sv`。
  - `verif/env/tcdm_slave_agent/`：`tcdm_seq_item.sv`、`tcdm_mem_model.sv`（字节寻址稀疏 SRAM，支持小端 FP16 与 288b/36b `be`）、`tcdm_slave_driver.sv`（TB=Reactive Slave，1 拍响应 + 可配 `gnt_stall_pct` 反压）、`tcdm_monitor.sv`（队列解耦 + `r_id`/`r_user` 核对 + 统计汇总）、`tcdm_slave_agent.sv`。
- **序列、用例与仿真入口**：
  - `verif/sequences/periph_seq_lib.sv`：`periph_base_seq`、`periph_reg_smoke_seq`、`redmule_matmul_4x4_smoke_seq`、`redmule_gemm_cfg_seq`（Phase 1 通用参数化/受约束随机配置序列）。
  - `verif/tests/redmule_tests.sv`：`redmule_base_test`、`redmule_periph_smoke_test`、`redmule_matmul_4x4_smoke_test`、`redmule_gemm_boundary_test`、`redmule_phase1_crv_test`（支持 `+NUM_JOBS`、`+GNT_STALL_PCT`、`+NO_SOFT_CLEAR`、`+STRICT_OOB`）。
  - `verif/sim/Makefile`、`verif/sim/run_regress.sh`、`verif/sim/cov_hier.cfg`、`verif/sim/cov_exclude.el`、`verif/sim/dut_flist.f`、`verif/sim/verif_flist.f`、`verif/.gitignore`。

## 4. 已核实的硬件关键事实与 RTL Errata 摘要 (详情见 `verif/docs/issues.md`)
- **寄存器地址与握手**：PeakRDL 偏移为 `0x00 ~ 0x3C`。`periph` 与 `tcdm` 的 `wen` 均为低有效（`0` 写 `1` 读），且**无论读还是写都必须返回 `r_valid`**。
- **精度连线 (`redmule_memory_scheduler.sv:318`)**：`gemm_input_fmt` 控制外部内存读写格式，`gemm_output_fmt` 控制内部 FPU 计算格式。
- **矩阵维度约定 (`Finding #2`)**：实际硬件为 **`X[M, N] * W[N, K] (+ Y[M, K]) -> Z[M, K]`**（`redmule_regif.rdl` 注释把 `N`/`K` 写反了，以 `redmule_tiler.sv` 为准）。
- **高风险分块边界与 `M < Width` 越界写 (`Finding #1`)**：默认 `Height=8`, `Width=8`, `NumPipeRegs=1`, `DataW=256`, `TCDM_DW=288`（36-bit `be`），`EW=1`/`EHW=1`（无 ECC）。
  - `N <= 8` 会触发零填充门控（W 侧实际读满 `MinimumSizeN=16` 行）；奇数 `K` 会导致 FP16 行步长非 4B 对齐。
  - **已实测 RTL 行为**：当 `M` 非 `Width=8` 倍数（如 `M=4`）时，`redmule_tiler.sv:305` 与 `redmule_scheduler.sv:688`（`z_width` 误用 `w_rows_iter/lftovr`）会使 Z 写回发满 `Width=8` 次写请求，后 `8-M` 行以有效 `be` 写入 `0`；第 4B 步写 Scoreboard C2 越界检查时需显式识别隔离。
- **TCDM 响应延迟约束 (`Finding #3`)**：`EnableReordering=0` 下，`hci_core_r_valid_filter` / `hci_core_r_id_filter` 默认 `MULTICYCLE_SUPPORT=0`，要求 `r_valid` 在 `req && gnt` 后严格 **1 拍返回**（仅允许拉低 `gnt` 施加反压）；测多拍 `r_valid` 延迟需另行核实 `EnableReordering=1`。
- **寄存器副作用陷阱 (`Finding #4`)**：`redmule_regif.sv:109` 未对 `0x00 (COMMIT_TRIGGER)` 过滤写使能，**读 `0x00` 也会触发 `swacc`**（第 5 步建 RAL 须防盲读）；写 `SOFT_CLEAR (0x14)` 后有 4 拍清零窗，须间隔足够拍数再读 `ACQUIRE (0x04)`。
- **完成中断提前触发隐患 (`Finding #5`)**：`redmule_ctrl.sv:204` 将 `evt_o` 直接连在 `z_stream_sink_flags.done` 上，未像 `busy_o` (`redmule_ctrl.sv:185`) 那样门控 `store_fifo_empty`，导致最后 2 拍 Z 写请求仍在 `i_store_fifo` (`FIFO_DEPTH=2`) 中尚未写向 TCDM 时，`evt_o` 已提前拉高；Scoreboard 与 Test 必须等写回排空（`store_beats_seen == exp_store_beats` / `busy_o == 0`）后再检查内存。
- **跨任务 `x_shift_offs_q` 漏复位 (`Finding #6`)**：`redmule_scheduler.sv:211` 仅在 `clear_i` (`SOFT_CLEAR`) 时清零 `x_shift_offs_q`，漏接 `cntrl_scheduler_i.rst`，导致 `M % 8 == 1` 后若不软复位会污染下一笔多块任务；默认每笔任务前执行 `SOFT_CLEAR`（可用 `+NO_SOFT_CLEAR` 复现）。
- **TCDM `gnt` 反压下 `x_buffer` 晚填充竞态 (`Finding #7`)**：`redmule_scheduler.sv:801-803` + `redmule_x_buffer.sv:200-208`，当 `gnt` 反压使 `i_x_pad` 晚满时，调度器提前释放 `stall_engine` 抢跑于 `FAST_FILL` 拷贝完成前，引发局部行计算错误（`SEED=1` 混合反压可复现，`+GNT_STALL_PCT=0` 全 60 任务 0 ULP 通过）。

## 5. 当前精确进度与下一步路线
- **已完成（截至第 4C 步）**：
  - 阶段一：`verif/docs/vplan.md` 定稿。
  - 第 1 步：`uvm_tb_top`、3 个接口、非侵入式 `bind` SVA、VCS/Verdi Makefile 基建跑通。
  - 第 2 步：`periph_agent` 搭建与规范化重构（`periph_seq_lib` 拆分、单驱动、读 `wdata` 归零、队列解耦 Monitor、SVA 补全）。
  - 第 3 步（3A + 3B）：`tcdm_slave_agent` + `tcdm_mem_model` 闭环，`redmule_matmul_4x4_smoke_test` 端到端跑通（`RD=20, WR=8, pending=0`）。
  - 第 4A 步：新建 `verif/docs/issues.md` 与 `verif/dpi/redmule_dpi_ref.c` / `redmule_dpi.svh`，接入 VCS C99 编译，4×4 测试通过 DPI-C 黄金模型 0 ULP 比对。
  - 第 4B 步：搭建 `verif/env/redmule_scoreboard.sv`（完成 C1 自动比对、C2 越界写保护与 `+STRICT_OOB=1` 开关、C4 守恒与 Watchdog），剥离 `redmule_tests.sv` 手工核对，记录 Verdi 波形抓到的 `Finding #5`。
  - 第 4C 步：搭建 `redmule_gemm_cfg_seq`、`redmule_gemm_boundary_test`（`8x8x8 GEMM`、`5x3x7 MATMUL`、`13x19x21 GEMM`、`1x1x1 GEMM` 全 0 ULP 通过）与 `redmule_phase1_crv_test`（5 种子 60 任务 0% 反压全 0 ULP 通过；混合反压与 `+NO_SOFT_CLEAR` 记录 RTL `Finding #6 & #7`）。
  - 第 5A 步：搭建 UVM RAL（`redmule_reg_model.sv`、`periph_reg_adapter.sv`、`uvm_reg_predictor` 显式预测）并跑通 `redmule_ral_reg_test`（8 个配置寄存器复位值/交替位翻转镜像核对 + 全程 RAL 驱动 4x4 MATMUL 0 ULP 通过）。
  - 第 5B 步：新增 `verif/env/redmule_coverage.sv` 采集 Phase 1 功能覆盖率，40 任务随机回归 0 Error / 0 ULP 通过（`op/M/N/K/X_aln/W_aln/Z_aln` 均达 100%，边界用例 `stall` 达 100%）；Phase 1 平台主干完成。
  - Phase 2 P2-F1：新增 `redmule_dual_ctx_b2b_test`，基于 RAL 验证双上下文（`NB_CONTEXT=2`）背靠背任务下发、未提交重复 `acquire` 保护（`0xFFFF_FFFE`）、满队列阻塞（`0xFFFF_FFFF`）与槽位释放后滚动续发第 3 笔任务（3/3 全 0 ULP 通过）。
  - Phase 2 P2-F2：扩展 `redmule_dpi_ref.c`（`redmule_fp16_ref_op`）与 `redmule_scoreboard.sv` 支持全部 6 种极值算子（`ADDMAX`/`ADDMIN`/`MULMAX`/`MULMIN`/`MAXMIN`/`MINMAX`），新增 `redmule_extreme_ops_test`（`8x16x16` 6/6 全 0 ULP 通过；`+TEST_NEG_PAD=1` 复现并记录 RTL `Finding #8`）。
  - Phase 2 P2-F3：扩展 `redmule_dpi_ref.c`（`redmule_fp8_ref_op` / `redmule_fp8_ulp_diff`）与 `redmule_scoreboard.sv` 支持 `Float8`（硬件 E5M2）与 `Float8Alt`（硬件 E4M3）混合精度路径（`castin -> FP16 -> castout`），新增 `redmule_mixed_prec_test`（6/6 共 896 元素全 0 ULP 通过；记录 RDL 注释互换、FP8 步长/`be` 未收窄及默认关闭 BF16 为 `Finding #9`）。
  - Phase 2 P2-F4：新增 `redmule_submatrix_offset_test`，按寄存器规范黑盒验证非零 `y_offs` 非原地 `GEMM`（含源 `Y` 完整保真检查）以及对齐/非对齐列偏移 `w_cols_offset = 16 / 7 / 17` 环回写回与奇数 `K=21` 组合边界（6/6 共 1320 元素全 0 ULP 通过）。
  - 深度回归与覆盖率收敛（Step 1~3）：新增 `verif/sim/cov_hier.cfg`（DUT 级 `-cm line+cond+fsm+branch+tgl`）、`verif/sim/cov_exclude.el`（豁免 `redmule_mm_wrap` 4 个绑死外部流接口）、升级 `cg_phase2_ext`（5 项 Cross 交叉覆盖 + `at_least=2~5`）、新增 `redmule_phase2_crv_test`（3 种子 270 笔背靠背混合特性随机）、`redmule_midflight_reset_test`（中途硬复位/`soft_clear` 打断恢复，顺手修复计分板 `TB-05`）与 `redmule_fp16_special_val_test`（Subnormal/Inf/NaN/Cancellation 11/11 全 0 ULP）；`make -C ~/redmule/verif/sim regress` 15/15 组测试（~396 笔任务）全 0 Error / 0 ULP 通过，URG 合并功能覆盖率 `99.41%`（`cg_phase1_job = 99.17%`、`cg_phase2_ext = 99.65%`），DUT 实例级代码覆盖率收敛至 `Line 90.09% / Cond 79.28% / Toggle 59.94% / FSM 78.67% / Branch 77.48%`（`redmule_ctrl` Line/Branch 100%, FSM 75%；`redmule_scheduler` FSM 100%；`redmule_fma` Cond 100%, Line 99.18%）。
  - 多周期可变延迟与乱序重排模式（`EnableReordering=1`）：`uvm_tb_top` 暴露 `TB_ENABLE_REORDERING`、`tcdm_slave_driver` 支持 `+R_LAT_MIN`/`+R_LAT_MAX`/`+W_POSTED`；`make -C ~/redmule/verif/sim regress_reorder COV=0` 4/4 共 53 笔任务在 1~6 拍可变读延迟下全 0 ULP 通过，并捕获多周期写响应触发 `rtl/redmule_top.sv:755` 致命断言（Finding #10）。
- **已验证基线**（均实测 `UVM_ERROR : 0`、`UVM_WARNING : 0`、`UVM_FATAL : 0`、`max_ulp=0`）：
  - `make -C ~/redmule/verif/sim regress`（15/15 默认模式全量回归 + URG 代码与功能覆盖率合并）
  - `make -C ~/redmule/verif/sim regress_reorder COV=0`（4/4 `EnableReordering=1` 多周期可变延迟回归，53 笔全 0 ULP）
  - `make -C ~/redmule/verif/sim sim TEST=redmule_phase2_crv_test SEED=1 PLUSARGS="+NUM_PAIRS=45"`（90/90 背靠背混合特性任务全 0 ULP 通过）
  - `make -C ~/redmule/verif/sim sim TEST=redmule_midflight_reset_test`（5 场景运行中打断复位与恢复 0 ULP 通过）
  - `make -C ~/redmule/verif/sim sim TEST=redmule_fp16_special_val_test`（11 组极端 FP16 数值全 0 ULP 通过）
  - `make -C ~/redmule/verif/sim comp`
  - `make -C ~/redmule/verif/sim sim TEST=redmule_periph_smoke_test`
  - `make -C ~/redmule/verif/sim sim TEST=redmule_matmul_4x4_smoke_test`
  - `make -C ~/redmule/verif/sim sim TEST=redmule_gemm_boundary_test`
  - `make -C ~/redmule/verif/sim sim TEST=redmule_ral_reg_test`
  - `make -C ~/redmule/verif/sim sim TEST=redmule_dual_ctx_b2b_test`（3 笔背靠背任务全 0 ULP 通过）
  - `make -C ~/redmule/verif/sim sim TEST=redmule_extreme_ops_test`（6 种极值算子 `8x16x16` 全 0 ULP 通过）
  - `make -C ~/redmule/verif/sim sim TEST=redmule_mixed_prec_test`（`Float8`/E5M2 与 `Float8Alt`/E4M3 6/6 全 0 ULP 通过）
  - `make -C ~/redmule/verif/sim sim TEST=redmule_submatrix_offset_test`（非原地 `y_offs` 与 `w_cols_offset=16/7/17` 6/6 全 0 ULP 通过）
  - `make -C ~/redmule/verif/sim sim TEST=redmule_phase1_crv_test SEED=2 PLUSARGS="+NUM_JOBS=40 +GNT_STALL_PCT=0"`（40/40 全 0 ULP 通过）
  - 缺陷复现命令：`PLUSARGS=+STRICT_OOB=1`（Finding #1 / #9）、`PLUSARGS=+NO_SOFT_CLEAR`（Finding #6）、`TEST=redmule_phase1_crv_test SEED=1`（Finding #7）、`TEST=redmule_extreme_ops_test PLUSARGS=+TEST_NEG_PAD=1`（Finding #8）、`./simv_reorder +UVM_TESTNAME=redmule_gemm_boundary_test +R_LAT_MIN=1 +R_LAT_MAX=6`（Finding #10）
- **项目状态**：**开发与深度覆盖率收敛全部完工并冻结**，下一步转入系统复盘走读（代码走读、Verdi 波形实战、简历与面试复盘）。

## 6. 协作与教学要求 (务必遵守)
- 使用中文回复，保持严谨务实的验证导师风格，发现错误或隐患直接指出，不要盲目顺从。
- **GitHub 文档与提交语气朴实**：`README.md`、`issues.md` 与 commit message 保持平实客观的工程描述，避免夸大或浮夸措辞。
- **先讲懂再动手，慢节奏增量推进**：每个新模块先讲清概念和设计思路、征得确认后再写代码；每次只建 2~4 个文件，写完后带用户走读核心代码并编译运行确认结果。
- **讲解避开生硬地址堆砌**：尽量使用寄存器语义名称（如 `x_addr`、`mcnfig0`、`commit_trigger`）并从实际日志/波形现象切入讲解。
- **每步同步 Git**：每完成一个阶段并验证通过后，自动更新 `AGENTS.md` / `README.md` / `verif/docs/issues.md` 并执行 `git commit` & `git push origin verif-uvm:main`。
