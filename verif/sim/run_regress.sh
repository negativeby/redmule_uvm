#!/usr/bin/env bash
set -u

# 仅清理旧测试运行数据，保留编译期 VCS 写入 simv.vdb 的 RTL 结构覆盖率元数据
rm -rf simv.vdb/snps/coverage/db/testdata/* cov_report regress_logs
mkdir -p regress_logs

# 格式: case_id|uvm_test|seed|plusargs
TESTS=(
  "periph_smoke|redmule_periph_smoke_test|1|"
  "matmul_4x4_smoke|redmule_matmul_4x4_smoke_test|1|"
  "gemm_boundary|redmule_gemm_boundary_test|1|"
  "ral_reg|redmule_ral_reg_test|1|"
  "phase1_crv_s2|redmule_phase1_crv_test|2|+NUM_JOBS=40 +GNT_STALL_PCT=0"
  "phase1_crv_s3|redmule_phase1_crv_test|3|+NUM_JOBS=40 +GNT_STALL_PCT=0"
  "dual_ctx_b2b|redmule_dual_ctx_b2b_test|1|"
  "extreme_ops|redmule_extreme_ops_test|1|"
  "mixed_prec|redmule_mixed_prec_test|1|"
  "submatrix_offset|redmule_submatrix_offset_test|1|"
  "phase2_crv_s1|redmule_phase2_crv_test|1|+NUM_PAIRS=45"
  "phase2_crv_s2|redmule_phase2_crv_test|2|+NUM_PAIRS=45"
  "phase2_crv_s3|redmule_phase2_crv_test|3|+NUM_PAIRS=45"
  "midflight_reset|redmule_midflight_reset_test|1|"
  "fp16_special_val|redmule_fp16_special_val_test|1|"
)

total_cnt=${#TESTS[@]}
pass_cnt=0
fail_cnt=0

echo "========================================================================"
echo " RedMulE UVM Regression Suite (${total_cnt} tests)"
echo "========================================================================"

for entry in "${TESTS[@]}"; do
  IFS='|' read -r case_id test_name seed plusargs <<< "$entry"
  log_file="regress_logs/${case_id}.log"

  # shellcheck disable=SC2086
  ./simv +UVM_TESTNAME="$test_name" +UVM_VERBOSITY=UVM_MEDIUM +ntb_random_seed="$seed" $plusargs \
    -cm line+cond+fsm+branch+tgl -cm_name "$case_id" -l "$log_file" >/dev/null 2>&1
  rc=$?

  if [[ $rc -eq 0 ]] \
     && grep -Eq 'UVM_ERROR\s*:\s*0$' "$log_file" \
     && grep -Eq 'UVM_WARNING\s*:\s*0$' "$log_file" \
     && grep -Eq 'UVM_FATAL\s*:\s*0$' "$log_file"; then
    pass_cnt=$((pass_cnt + 1))
    scb_info=$(grep -o 'Summary: .*' "$log_file" | tail -n 1 || true)
    printf "[PASS] %-18s (seed=%s) %s\n" "$case_id" "$seed" "$scb_info"
  else
    fail_cnt=$((fail_cnt + 1))
    printf "[FAIL] %-18s (seed=%s, rc=%d) -> see %s\n" "$case_id" "$seed" "$rc" "$log_file"
  fi
done

echo "------------------------------------------------------------------------"
echo " Regression Result: ${pass_cnt}/${total_cnt} PASSED, ${fail_cnt} FAILED"
echo "------------------------------------------------------------------------"

if command -v urg >/dev/null 2>&1 && [[ -d simv.vdb ]]; then
  urg_el_opt=""
  if [[ -f cov_exclude.el ]]; then
    urg_el_opt="-elfile cov_exclude.el"
  fi
  # shellcheck disable=SC2086
  urg -dir simv.vdb $urg_el_opt -format text -report cov_report >/dev/null 2>&1
  if [[ -f cov_report/dashboard.txt ]]; then
    echo " Merged Coverage Dashboard (cov_report/dashboard.txt):"
    sed -n '/Total Coverage Summary/,+3p' cov_report/dashboard.txt | sed 's/^/   /'
    echo "------------------------------------------------------------------------"
  fi
  if [[ -f cov_report/modlist.txt ]]; then
    echo " Core RedMulE Module Code Coverage (cov_report/modlist.txt):"
    awk '/^SCORE[[:space:]]+LINE/ && !hdr { print "   " $0; hdr=1; next } /redmule_/ && !/parameter/ { print "   " $0 }' cov_report/modlist.txt
    echo "------------------------------------------------------------------------"
  fi
  if [[ -f cov_report/groups.txt ]]; then
    echo " Merged Functional Coverage (cov_report/groups.txt):"
    grep -E "cg_phase1_job|cg_phase2_ext" cov_report/groups.txt | sed 's/^/   /'
    echo "------------------------------------------------------------------------"
  fi
fi

if [[ $fail_cnt -ne 0 ]]; then
  exit 1
fi
exit 0
