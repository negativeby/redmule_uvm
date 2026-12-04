# RedMulE (HWPE Memory-Mapped) UVM-1.2 Verification Platform

基于 SystemVerilog 与 UVM-1.2 为 PULP **RedMulE**（Reduced-Precision Matrix Multiplication Engine，顶层模块 `redmule_mm_wrap`）搭建的工业级 IP 验证平台。

> **上游基线声明**：被测硬件 `rtl/` 完整源自开源仓库 [pulp-platform/redmule](https://github.com/pulp-platform/redmule)（tag `v2.2.1` / commit `babc299`，遵循 `LICENSE_HW`），本验证项目严格遵循**非侵入式验证原则**——不修改 `rtl/` 与 `.bender/` 中的任何一行官方源码，所有验证组件、DPI-C 黄金模型、独立 `bind` SVA 断言及文档均位于 [`verif/`](verif/) 目录下。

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
    │   ├── redmule_verif_pkg.sv   # 统一常量、寄存器偏移、虚接口类型别名与类文件打包入口
    │   ├── redmule_scoreboard.sv  # 自动计分板 (C1 DPI-C 比对 / C2 越界写保护 / C4 中断守恒与看门狗)
    │   ├── redmule_env.sv         # 顶层环境：挂载 p_agent、t_agent、scb 与共享 mem_model
    │   ├── periph_agent/          # 控制面 Master Agent (seq_item / driver / queue-decoupled monitor / agent)
    │   └── tcdm_slave_agent/      # 数据面 Reactive Slave Agent (seq_item / mem_model / slave_driver / monitor / agent)
    ├── sequences/
    │   └── periph_seq_lib.sv    # periph_base_seq、寄存器冒烟与 4x4 MATMUL 配置序列
    ├── tests/
    │   └── redmule_tests.sv     # base_test、periph_smoke_test、matmul_4x4_smoke_test
    └── sim/
        ├── Makefile             # VCS + Verdi + DPI-C (C99) 编译/仿真/波形入口
        ├── dut_flist.f          # 纯 RTL 依赖文件列表
        └── verif_flist.f        # UVM 验证环境文件列表
```

### 核心组件设计亮点
1. **队列解耦双 Monitor（`periph_monitor` / `tcdm_monitor`）**：
   - 采用 `pending_q[$]` 解耦请求握手（`req && gnt`）与响应握手（`r_valid` / `r_valid && r_ready`），同拍严格先核销响应再入队新请求，天然兼容背靠背流水线访存，内置孤儿响应告警、`r_id`/`r_user` 一致性校验与中途复位清零。
2. **字节级共享 SRAM 与 Reactive Slave（`tcdm_mem_model` + `tcdm_slave_driver`）**：
   - 稀疏关联数组按字节建模片上 TCDM，同时向 Test/Scoreboard 提供小端 FP16 半字读写，向 Slave Driver 提供 288-bit / 36-bit `be` 掩码读写，内置可配 `gnt_stall_pct` 总线反压开关与 `r_ready=0` 响应阻塞保护。
3. **硬件对齐的 DPI-C IEEE-754 FP16 黄金模型（`redmule_dpi_ref.c`）**：
   - 完整实现正规数、Subnormal、$\pm 0$、$\infty$、NaN 与 RNE 舍入，按硬件沿 $n = 0 \dots N-1$ 逐次 FMA 舍入顺序计算 `MATMUL` / `GEMM` 参考输出，并提供 `redmule_fp16_ulp_diff` 精确度量 ULP 误差。
4. **全自动计分板与非侵入式 `bind` 断言（`redmule_scoreboard` + `redmule_sva_checker`）**：
   - `redmule_scoreboard` 订阅控制面/数据面双路 TLM 端口与 `evt_o`，自动快照输入并执行 **C1**（DPI-C 逐元素 ULP 核对）、**C2**（36-bit `be` 字节级越界写保护，隔离统计 Finding #1 并支持 `+STRICT_OOB=1` 负向抓包）、**C4**（`evt_seen && stores_drained` 双门控退休机制 + 任务/中断守恒与超时看门狗）。
   - `redmule_sva_checker` 通过 VCS 双 `-top` 非侵入式挂载至 `redmule_mm_wrap`，实时监控控制面与数据面停顿期间信号稳定性。

---

## 3. RTL 缺陷与微架构发现摘要 (RTL Errata)

详细根因剖析、源码行号及验证平台自身修复记录（`TB-01 ~ TB-04`）见 **[`verif/docs/issues.md`](verif/docs/issues.md)**：

| 编号 | 类别 | 定位文件 | 核心现象与影响 |
| :--- | :--- | :--- | :--- |
| **Finding #1** | RTL 越界写行为 | `rtl/redmule_tiler.sv:305`<br>`rtl/redmule_scheduler.sv:688` | 当 `M` 非 `Width(8)` 倍数（如 `M=4`）时，`z_width` 误用 `w_rows_iter/lftovr` 且 `yz_tot_len` 固定乘 `Width`，导致 Z 写回发满 8 行，后 `8-M` 行以有效 `be` 向矩阵外写 `0` |
| **Finding #2** | 文档/规范陷阱 | `rtl/ctrl/redmule_regif.rdl:145,205` | SystemRDL 注释把 `N`/`K` 维度含义写反；实际硬件为 `X[M,N] × W[N,K] → Z[M,K]` |
| **Finding #3** | 协议时序约束 | `rtl/redmule_streamer.sv:251-271` | `EnableReordering=0` 下出口 `r_valid_filter` / `r_id_filter` 要求 `r_valid` 在 `req && gnt` 后严格 1 拍返回，反压须通过 `gnt` 施加 |
| **Finding #4** | 寄存器副作用 | `rtl/ctrl/regif/redmule_regif.sv:109` | `0x00 (COMMIT_TRIGGER)` 未过滤写使能，**读 `0x00` 也会触发 `swacc`**（建 RAL 须防盲读）；`SOFT_CLEAR (0x14)` 存在 4 拍清零窗 |
| **Finding #5** | 中断可见性序隐患 | `rtl/redmule_ctrl.sv:204`<br>`rtl/redmule_streamer.sv:361` | `evt_o` 直接取自 `i_stream_sink` 的 `done` 信号而未等待 2 深度的 `i_store_fifo` 排空，导致**最后 2 拍写回尚未落地 TCDM 时中断已提前拉高** |
| **Finding #6** | 跨任务状态污染 | `rtl/redmule_scheduler.sv:211`<br>`rtl/redmule_top.sv:674` | `x_shift_offs_q` 漏接任务结束复位 `cntrl_scheduler_i.rst`（仅接 `SOFT_CLEAR`），导致 `M % 8 == 1` 任务后不软复位直接跑下一任务时结果错误（支持 `+NO_SOFT_CLEAR` 复现） |
| **Finding #7** | 反压 `x_buffer` 竞态 | `rtl/redmule_scheduler.sv:801`<br>`rtl/x_buffer/redmule_x_buffer.sv:200` | TCDM `gnt` 反压使 `i_x_pad` 晚满时，调度器在 `full` 后仅 1 拍即释放停顿并重置写指针，抢跑于 `FAST_FILL` 拷贝完成前导致部分行结果错误 |

---

## 4. 阶段路线与当前进度

对照验证计划 **[`verif/docs/vplan.md`](verif/docs/vplan.md)**，当前处于 **Phase 1 (Core MVP)** 推进中：

- [x] **阶段一**：两阶段验证计划 `verif/docs/vplan.md` 定稿
- [x] **第 1 步**：`uvm_tb_top`、三组物理接口、独立 `bind` SVA、VCS/Verdi `Makefile` 跑通
- [x] **第 2 步**：控制面 `periph_agent`、序列库拆分、单驱动清理与流水线 Monitor 跑通
- [x] **第 3 步**：数据面 `tcdm_slave_agent` + `tcdm_mem_model` 闭环，4×4 FP16 MATMUL 端到端跑通（`RD=20, WR=8, pending=0`）
- [x] **第 4A 步**：建立 `verif/docs/issues.md` 台账，接入 C99 DPI-C FP16 黄金模型（4×4 输出 **0 ULP** 完全匹配）
- [x] **第 4B 步**：搭建 `redmule_scoreboard.sv`（C1 自动比对 + C2 字节级越界写保护/Finding #1 隔离 + C4 中断守恒/Finding #5 排空同步与 Watchdog）
- [x] **第 4C 步**：扩展 `redmule_gemm_cfg_seq`、边界定向用例 `redmule_gemm_boundary_test` 与受约束随机用例 `redmule_phase1_crv_test`（5 种子 60 任务 0% 反压基线全 **0 ULP** 通过，并借随机回归抓出 **Finding #6 & #7**）
- [ ] **第 5 步（下一步）**：UVM RAL 寄存器模型（规避 `0x00` 读触发副作用）与功能/代码覆盖率收敛，随后扩展至 Phase 2

---

## 5. 编译与运行方式 (Synopsys VCS + Verdi)

所有仿真命令均须在 `verif/sim/` 目录下执行（或使用 `make -C`）：

```bash
# 1. 编译 DUT + UVM 环境 + DPI-C 黄金模型 + SVA
make -C verif/sim comp

# 2. 运行控制面寄存器冒烟测试
make -C verif/sim sim TEST=redmule_periph_smoke_test

# 3. 运行 4x4 FP16 MATMUL 端到端冒烟测试 (含 DPI-C 0 ULP 校验)
make -C verif/sim sim TEST=redmule_matmul_4x4_smoke_test

# 4. 打开 Verdi 查看波形 (在 verif/sim 目录下执行)
cd verif/sim && make wave
```
