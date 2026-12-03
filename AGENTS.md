# RedMulE UVM 验证项目上下文与交接规范

> **交接说明**：本文档已更新至完整可交接状态（截至第 4A 步完工）。新接手的账号/代理无需依赖历史对话，阅读本文件与 `verif/docs/vplan.md`、`verif/docs/issues.md` 即可无缝继续推进第 4B 步。

## 1. 项目目标与硬性红线
- **任务**：为 PULP RedMulE (`redmule_mm_wrap`, HWPE Memory-Mapped) 搭建工业级 UVM-1.2 验证平台。
- **官方参考仓库**：https://github.com/pulp-platform/redmule （本地基线为 tag `v2.2.1` / commit `babc299`）
- **严禁修改**：绝不修改 `rtl/`、`.bender/` 及上游其他源码文件；所有验证代码与文档必须放在 `verif/` 下；协议断言必须通过独立 `bind` 文件挂载。
- **仿真工具与命令**（Synopsys VCS O-2018.09-SP2 + Verdi）：
  - 编译：`make -C ~/redmule/verif/sim comp`（或 `cd ~/redmule/verif/sim && make comp`）
  - 仿真：`make -C ~/redmule/verif/sim sim TEST=<test_name>`（支持 `SEED=<n>`）
  - **防坑注意**：运行仿真必须在 `verif/sim/` 目录下执行，**切勿**在仓库根目录直接调用 `./verif/sim/simv`，否则会在根目录产生 `uvm_sim.fsdb`、`novas_dump.log` 等杂文件。
  - 若非交互 shell 中找不到 `vcs` 或 `libvfs.so`，请加载 `~/.bashrc` 第 120~148 行的 Synopsys EDA 环境变量（`VCS_HOME`、`VERDI_HOME`、`LD_LIBRARY_PATH`、`SNPSLMD_LICENSE_FILE=27000@ubt`）。

## 2. Git 与 GitHub 交接状态
- **当前工作分支**：`verif-uvm`（从官方 `devel` `babc299` 切出；`devel` 分支保持官方纯净原貌）。
- **远端配置**：
  - `upstream`：`https://github.com/pulp-platform/redmule.git`（只读上游，`push` 已禁用为 `DISABLED_READONLY_UPSTREAM` 防止误推）。
  - `origin`：`git@github.com:negativeby/redmule_uvm.git`（SSH 推送通道）。
- **本机 SSH 与全局 Git 配置**：
  - SSH Key：`~/.ssh/id_ed25519`（指纹 `SHA256:EY/t9dDO2Erx4QM8xw97k4DTUOF6mK70QQnMQ7Pcydk`），已实测 `ssh -T git@github.com` 认证成功（账号 `negativeby`）。
  - 已修复 `~/.gitconfig` 中 `user.email` 末尾空格为 `1249819946@qq.com`。
- **忽略规则**：
  - `.git/info/exclude` 已本地排除 `bender`、`vendor/` 及根目录误生成的仿真产物，避免将 20MB 工具链二进制推上 GitHub。
  - `verif/.gitignore` 已排除 `verif/sim/` 下的 `csrc/`、`simv*`、`*.log`、`*.fsdb`、`ucli.key`、`vc_hdrs.h` 等产物。
- **GitHub 首次推送待办（需用户在网页建空仓）**：
  - 经 `git ls-remote` 核实，`negativeby` 下尚未创建 `redmule_uvm` 仓库（本机亦无 `gh` CLI）。
  - 用户在 GitHub 网页新建空仓库 `redmule_uvm` 后，直接执行 `git push -u origin verif-uvm:main`（若仓库名不同，先 `git remote set-url origin git@github.com:negativeby/<repo>.git`）即可同步。
  - 用户希望像此前的 AXI 项目（`~/axi_xbar_uvm/README.md`，远端 `git@github.com:negativeby/axi_subsystem_uvm.git`）一样拥有独立的 GitHub 展示与问题记录页；后续可参考该风格维护验证文档与 `verif/docs/issues.md`。

## 3. 验证平台文件目录全景 (`verif/`)
- **文档与台账**：
  - `verif/docs/vplan.md`：Phase 1 (Core MVP) 与 Phase 2 (Full Sign-off) 两阶段验证计划。
  - `verif/docs/issues.md`：RTL Errata（Finding #1~#4）与平台自修记录（TB-01~TB-04）。
- **DPI-C 黄金模型**：
  - `verif/dpi/redmule_dpi_ref.c`：IEEE-754 binary16 (FP16) RNE 逐级 FMA 参考模型与 ULP 误差计算。
  - `verif/dpi/redmule_dpi.svh`：DPI-C 导入声明（`redmule_fp16_fma` / `redmule_fp16_ref_gemm` / `redmule_fp16_ulp_diff`）。
- **顶层与非侵入式 SVA**：
  - `verif/tb/uvm_tb_top.sv`：100MHz 时钟/复位、DUT `redmule_mm_wrap` 例化、`periph_if`/`tcdm_if`/`misc_if` 例化与 `uvm_config_db` 注册。
  - `verif/tb/redmule_misc_if.sv`：`clk_i`、`rst_ni`、`busy_o`、`evt_o` 旁路接口。
  - `verif/tb/redmule_sva_checker.sv` & `verif/tb/redmule_sva_bind.sv`：独立 `bind` 协议断言（`periph` 请求稳定含 `id`、`tcdm` 请求稳定、`tcdm` 响应稳定含 `r_opc`）。
- **UVM 环境与双 Agent**：
  - `verif/env/redmule_verif_pkg.sv`：统一参数常量、虚拟接口类型别名与全量类文件 `include` 入口。
  - `verif/env/redmule_env.sv`：挂载 `p_agent`、`t_agent` 及共享 `mem_model`（通过 `uvm_config_db` 注入 `t_agent*`）。
  - `verif/env/periph_agent/`：`periph_seq_item.sv`、`periph_driver.sv`（TB=Master，原地回填 `rdata`）、`periph_monitor.sv`（`pending_q` 请求/响应解耦 + `r_id` 核对）、`periph_agent.sv`。
  - `verif/env/tcdm_slave_agent/`：`tcdm_seq_item.sv`、`tcdm_mem_model.sv`（字节寻址稀疏 SRAM，支持小端 FP16 与 288b/36b `be`）、`tcdm_slave_driver.sv`（TB=Reactive Slave，1 拍响应 + 可配 `gnt_stall_pct` 反压）、`tcdm_monitor.sv`（队列解耦 + `r_id`/`r_user` 核对 + 统计汇总）、`tcdm_slave_agent.sv`。
- **序列、用例与仿真入口**：
  - `verif/sequences/periph_seq_lib.sv`：`periph_base_seq`、`periph_reg_smoke_seq`、`redmule_matmul_4x4_smoke_seq`。
  - `verif/tests/redmule_tests.sv`：`redmule_base_test`、`redmule_periph_smoke_test`、`redmule_matmul_4x4_smoke_test`。
  - `verif/sim/Makefile`、`verif/sim/dut_flist.f`、`verif/sim/verif_flist.f`、`verif/.gitignore`。

## 4. 已核实的硬件关键事实与 RTL Errata 摘要 (详情见 `verif/docs/issues.md`)
- **寄存器地址与握手**：PeakRDL 偏移为 `0x00 ~ 0x3C`（切勿看旧 README 的 `0x40 ~ 0x54`）。`periph` 与 `tcdm` 的 `wen` 均为低有效（`0` 写 `1` 读），且**无论读还是写都必须返回 `r_valid`**。
- **精度连线 (`redmule_memory_scheduler.sv:318`)**：`gemm_input_fmt` 控制外部内存读写格式，`gemm_output_fmt` 控制内部 FPU 计算格式。
- **矩阵维度约定 (`Finding #2`)**：实际硬件为 **`X[M, N] * W[N, K] (+ Y[M, K]) -> Z[M, K]`**（`redmule_regif.rdl` 注释把 `N`/`K` 写反了，以 `redmule_tiler.sv` 与 `golden-model/FP16` 为准）。
- **高风险分块边界与 `M < Width` 越界写 (`Finding #1`)**：默认 `Height=8`, `Width=8`, `NumPipeRegs=1`, `DataW=256`, `TCDM_DW=288`（36-bit `be`），`EW=1`/`EHW=1`（无 ECC）。
  - `N <= 8` 会触发零填充门控（W 侧实际读满 `MinimumSizeN=16` 行）；奇数 `K` 会导致 FP16 行步长非 4B 对齐。
  - **已实测 RTL 行为**：当 `M` 非 `Width=8` 倍数（如 `M=4`）时，`redmule_tiler.sv:305` 与 `redmule_scheduler.sv:688`（`z_width` 误用 `w_rows_iter/lftovr`）会使 Z 写回发满 `Width=8` 次写请求，后 `8-M` 行以有效 `be` 写入 `0`；第 4B 步写 Scoreboard C2 越界检查时需显式识别隔离。
- **TCDM 响应延迟约束 (`Finding #3`)**：`EnableReordering=0` 下，`hci_core_r_valid_filter` / `hci_core_r_id_filter` 默认 `MULTICYCLE_SUPPORT=0`，要求 `r_valid` 在 `req && gnt` 后严格 **1 拍返回**（仅允许拉低 `gnt` 施加反压）；测多拍 `r_valid` 延迟需另行核实 `EnableReordering=1`。
- **寄存器副作用陷阱 (`Finding #4`)**：`redmule_regif.sv:109` 未对 `0x00 (COMMIT_TRIGGER)` 过滤写使能，**读 `0x00` 也会触发 `swacc`**（第 5 步建 RAL 须防盲读）；写 `SOFT_CLEAR (0x14)` 后有 4 拍清零窗，须间隔足够拍数再读 `ACQUIRE (0x04)`。

## 5. 当前精确进度与交接后下一步
- **已完成（截至第 4A 步，均已提交在本地 `verif-uvm` 分支）**：
  - 阶段一：`verif/docs/vplan.md` 定稿。
  - 第 1 步：`uvm_tb_top`、3 个接口、非侵入式 `bind` SVA、VCS/Verdi Makefile 基建跑通。
  - 第 2 步：`periph_agent` 搭建与规范化重构（`periph_seq_lib` 拆分、单驱动、读 `wdata` 归零、队列解耦 Monitor、SVA 补全、工程垃圾清理）。
  - 第 3 步（3A + 3B）：`tcdm_slave_agent` + `tcdm_mem_model` 闭环，`redmule_matmul_4x4_smoke_test` 端到端跑通（`RD=20, WR=8, pending=0`）。
  - 第 4A 步：新建 `verif/docs/issues.md` 与 `verif/dpi/redmule_dpi_ref.c` / `redmule_dpi.svh`，接入 VCS C99 编译，4×4 测试通过 DPI-C 黄金模型 0 ULP 比对。
- **交接已验证基线**（均实测 `UVM_ERROR : 0`、`UVM_WARNING : 0`、`UVM_FATAL : 0`）：
  - `make -C ~/redmule/verif/sim comp`
  - `make -C ~/redmule/verif/sim sim TEST=redmule_periph_smoke_test`
  - `make -C ~/redmule/verif/sim sim TEST=redmule_matmul_4x4_smoke_test`
- **接手后的下一步路线（Phase 1 收敛）**：
  1. **第 4B 步**：搭建 `verif/env/redmule_scoreboard.sv`（订阅 `p_agent.ap`、`t_agent.ap` 与 `misc_vif.evt_o`），实现 **C1**（DPI-C 自动比对）、**C2**（内存越界写检查，兼容记录 Finding #1）、**C4**（任务提交与 `evt_o` 守恒 + Watchdog），并将比对逻辑从 `redmule_tests.sv` 剥离。
  2. **第 4C 步**：扩展 `GEMM`（带偏置 `Y`）、Phase 1 维度边界（`M/N/K` 非方阵、`N<=8`、奇数 `K`）、非对齐首地址与 `gnt` 反压（`0%/20%/60%`）受约束随机回归。
  3. **第 5 步**：搭建 UVM RAL 寄存器模型（注意避开 `0x00` 读副作用）与功能/代码覆盖率收敛，随后按 `vplan.md` 进入 Phase 2。

## 6. 协作与教学要求 (务必遵守)
- 使用中文回复，保持严肃严谨的验证导师风格，发现错误或隐患直接指出，不要盲目顺从。
- **慢节奏增量推进**：不要一次性吐出大量代码；每次只建 2~4 个文件，写完先解释关键设计、再编译运行确认结果。
- **先讲懂再动手**：遇到 UVM 新概念或硬件细节，用通俗易懂的方式讲透再写代码，并在阶段节点主动询问用户的理解情况。
- **每步同步记录**：每完成一个阶段，同步更新 `AGENTS.md` 与 `verif/docs/issues.md`（若用户已建好 GitHub 远端则及时 `git commit` & `git push`）。
