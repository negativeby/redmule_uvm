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

.PHONY: all comp sim regress wave clean

all: comp sim

comp:
	vcs $(VCS_FLAGS) -f $(DUT_FLIST) -f $(VERIF_FLIST) $(DPI_SRCS) -top $(TOP_MOD) -top redmule_sva_bind -l vcs_compile.log

sim:
	./simv $(SIM_FLAGS) -l vcs_sim.log

regress: comp
	./run_regress.sh

wave:
	verdi -dbdir ./simv.daidir -ssf uvm_sim.fsdb &

clean:
	rm -rf csrc simv simv.daidir simv.cst simv.vdb cov_report regress_logs ucli.key vc_hdrs.h novas* verdiLog *.fsdb *.log
