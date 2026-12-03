# RedMulE (HWPE Memory-Mapped) IP Verification Plan (vPlan V2.1 - Phased)

## 1. 被测设计 (DUT) 与配置基线
- **DUT 顶层**: `redmule_mm_wrap` (HWPE Memory-Mapped)
- **硬件参数**: `Height=8`, `Width=8`, `NumPipeRegs=1`, `DataW=256`, `TCDM_DW=288`, `MisalignedAccessSupport=1`, `EnableReordering=0`, `NB_CONTEXT=2`
- **关键常量**: 单拍向量宽 `D=16` (FP16), `MinimumSizeN=16` (`N <= 8` 触发零填充门控)
- **接口**: 控制面 `hwpe_ctrl_intf_periph` (`0x00~0x3C`)、数据面 `hci_core_intf` (288-bit, 36-bit `be`)、状态 `busy_o`/`evt_o`

## 2. Phase 1：核心闭环验证目标 (Core MVP)
聚焦 FP16 主干通路，率先搭通完整工业级 UVM 架构与全部自动检查防线：
- **P1-F1 控制与单任务流**: 寄存器读写 (`0x00~0x3C`)、`soft_clear`、`acquire` 申请与单任务完整生命周期。
- **P1-F2 核心算子**: `MATMUL` (不读旧 Z) 与 `GEMM` (必读旧 Z)，内存预装合法随机 FP16 浮点数。
- **P1-F3 分块器维度边界**: 覆盖 `M`: `{1, 2..7, 8, 9..15, 16, 17..48}`、`N`: `{1..8(零填充), 9..15, 16, 17..48}`、`K`: `{1..15(奇偶), 16, 17..48(含奇数歪地址)}`。
- **P1-F4 非对齐基址与反压**: `w_cols_offset=0`, `y_offs=0`；随机覆盖 32B 对齐与 2B/4B 非对齐首地址；注入三档 TCDM `gnt` 反压 (0%/20%/60%) 与 1~5 拍随机响应延迟。
- **P1-Check 自动检查 (全配齐)**:
  - **C1**: DPI-C FP16 参考模型 + Scoreboard 端到端比对 (支持合理 ULP 舍入容差)。
  - **C2**: 内存越界写保护 (校验每次写握手所有 `be[i]==1` 地址严格落在合法 Z 区间)。
  - **C3**: 非侵入式 `bind` SVA 断言 (监控 `periph` 与 `tcdm` 握手期间信号稳定)。
  - **C4**: 任务提交数与 `evt_o` 中断数守恒 + Watchdog 超时保护。
- **Phase 1 验收线**: 50~100 随机种子 0 Error / 0 越界 / 0 SVA 违例，Phase 1 覆盖率 100%。

## 3. Phase 2：进阶扩展目标 (Full Sign-off)
复用 Phase 1 平台，按模块增量解锁高级特性：
- **P2-F1 双上下文调度**: `NB_CONTEXT=2` 背靠背 (Back-to-Back) 双任务连续下发与满队列 `acquire` 阻塞验证。
- **P2-F2 极值算子扩展**: 补全 `ADDMAX/ADDMIN/MULMAX/MULMIN/MAXMIN/MINMAX` 并核查 Watchlist 观察项 1 (`N<=8` 补零与极值算子交互)。
- **P2-F3 混合精度扩展**: 补全 `Float8 / Float16Alt(BF16) / Float8Alt` 合法格式组合 (核对 `castin/castout` 与 `redmule_memory_scheduler` 连线)。
- **P2-F4 子矩阵偏移**: 覆盖 `w_cols_offset` (`7/16/17`) 与非零 `y_offs`。
- **Phase 2 验收线**: 200+ 随机种子自动化回归 0 Error，全特性功能覆盖率 100%。
