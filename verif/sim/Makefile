DUT_FLIST   := $(CURDIR)/dut_flist.f
VERIF_FLIST := $(CURDIR)/verif_flist.f
DPI_SRCS    := $(CURDIR)/../dpi/redmule_dpi_ref.c

TOP_MOD     ?= uvm_tb_top
TEST        ?= redmule_base_test
SEED        ?= 1
COV         ?= 1

CM_OPTS     := -cm line+cond+fsm+branch+tgl

VCS_FLAGS   := -full64 -sverilog -ntb_opts uvm-1.2 -assert svaext -timescale=1ps/1ps \
               -debug_access+all -kdb -lca \
               -CFLAGS "-O2 -Wall -std=c99" \
               -LDFLAGS "-Wl,--no-as-needed -lpthread_yield -L/home/synopsys/vcs/O-2018.09-SP2/linux64/lib -lvfs -lsnpsmalloc -lm"

PLUSARGS    ?=
SIM_FLAGS   := +UVM_TESTNAME=$(TEST) +UVM_VERBOSITY=UVM_MEDIUM +ntb_random_seed=$(SEED) $(PLUSARGS)

ifeq ($(COV),1)
VCS_FLAGS   += $(CM_OPTS) -cm_hier $(CURDIR)/cov_hier.cfg
SIM_FLAGS   += $(CM_OPTS)
endif

.PHONY: all comp sim regress comp_reorder regress_reorder wave clean

all: comp sim

comp:
	vcs $(VCS_FLAGS) -f $(DUT_FLIST) -f $(VERIF_FLIST) $(DPI_SRCS) -top $(TOP_MOD) -top redmule_sva_bind -l vcs_compile.log

sim:
	./simv $(SIM_FLAGS) -l vcs_sim.log

regress: comp
	./run_regress.sh

comp_reorder:
	vcs $(VCS_FLAGS) -pvalue+$(TOP_MOD).TB_ENABLE_REORDERING=1 -o simv_reorder -f $(DUT_FLIST) -f $(VERIF_FLIST) $(DPI_SRCS) -top $(TOP_MOD) -top redmule_sva_bind -l vcs_compile_reorder.log

regress_reorder: comp_reorder
	@set -e; \
	mkdir -p regress_logs; \
	echo "=== EnableReordering=1 Multi-Cycle Variable Latency Regression ==="; \
	./simv_reorder +UVM_TESTNAME=redmule_gemm_boundary_test +UVM_VERBOSITY=UVM_MEDIUM +ntb_random_seed=1 +R_LAT_MIN=1 +R_LAT_MAX=6 +W_POSTED=1 -l regress_logs/reorder_boundary.log >/dev/null 2>&1; \
	grep -Eq 'UVM_ERROR\s*:\s*0$$' regress_logs/reorder_boundary.log && echo "[PASS] reorder_boundary   (RD_LAT=1..6, W_POSTED=1)" || (echo "[FAIL] reorder_boundary" && exit 1); \
	./simv_reorder +UVM_TESTNAME=redmule_dual_ctx_b2b_test +UVM_VERBOSITY=UVM_MEDIUM +ntb_random_seed=1 +R_LAT_MIN=2 +R_LAT_MAX=5 +W_POSTED=1 -l regress_logs/reorder_b2b.log >/dev/null 2>&1; \
	grep -Eq 'UVM_ERROR\s*:\s*0$$' regress_logs/reorder_b2b.log && echo "[PASS] reorder_b2b        (RD_LAT=2..5, W_POSTED=1)" || (echo "[FAIL] reorder_b2b" && exit 1); \
	./simv_reorder +UVM_TESTNAME=redmule_submatrix_offset_test +UVM_VERBOSITY=UVM_MEDIUM +ntb_random_seed=1 +R_LAT_MIN=1 +R_LAT_MAX=6 +W_POSTED=1 -l regress_logs/reorder_offset.log >/dev/null 2>&1; \
	grep -Eq 'UVM_ERROR\s*:\s*0$$' regress_logs/reorder_offset.log && echo "[PASS] reorder_offset     (RD_LAT=1..6, W_POSTED=1)" || (echo "[FAIL] reorder_offset" && exit 1); \
	./simv_reorder +UVM_TESTNAME=redmule_phase2_crv_test +UVM_VERBOSITY=UVM_MEDIUM +ntb_random_seed=2 +NUM_PAIRS=20 +R_LAT_MIN=1 +R_LAT_MAX=6 +W_POSTED=1 -l regress_logs/reorder_p2_crv.log >/dev/null 2>&1; \
	grep -Eq 'UVM_ERROR\s*:\s*0$$' regress_logs/reorder_p2_crv.log && echo "[PASS] reorder_p2_crv_40  (RD_LAT=1..6, W_POSTED=1)" || (echo "[FAIL] reorder_p2_crv_40" && exit 1)

wave:
	verdi -dbdir ./simv.daidir -ssf uvm_sim.fsdb &

clean:
	rm -rf csrc simv simv.daidir simv.cst simv.vdb simv_reorder* cov_report regress_logs ucli.key vc_hdrs.h novas* verdiLog *.fsdb *.log
