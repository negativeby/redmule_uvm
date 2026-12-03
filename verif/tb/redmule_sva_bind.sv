module redmule_sva_bind;
  // bind 会将例化语句“贴”到 redmule_mm_wrap 内部，因此直接引用其自身参数与端口位宽
  bind redmule_mm_wrap redmule_sva_checker #(
    .PERIPH_IW ( $bits(target.id)  ),
    .DW        ( HCI_SIZE_tcdm.DW ),
    .UW        ( HCI_SIZE_tcdm.UW ),
    .IW        ( HCI_SIZE_tcdm.IW )
  ) i_redmule_sva_checker (
    .clk_i        ( clk_i        ),
    .rst_ni       ( rst_ni       ),
    .periph_req   ( target.req   ),
    .periph_gnt   ( target.gnt   ),
    .periph_add   ( target.add   ),
    .periph_wen   ( target.wen   ),
    .periph_be    ( target.be    ),
    .periph_data  ( target.data  ),
    .periph_id    ( target.id    ),
    .tcdm_req     ( tcdm.req     ),
    .tcdm_gnt     ( tcdm.gnt     ),
    .tcdm_add     ( tcdm.add     ),
    .tcdm_wen     ( tcdm.wen     ),
    .tcdm_be      ( tcdm.be      ),
    .tcdm_data    ( tcdm.data    ),
    .tcdm_id      ( tcdm.id      ),
    .tcdm_user    ( tcdm.user    ),
    .tcdm_r_valid ( tcdm.r_valid ),
    .tcdm_r_ready ( tcdm.r_ready ),
    .tcdm_r_data  ( tcdm.r_data  ),
    .tcdm_r_id    ( tcdm.r_id    ),
    .tcdm_r_user  ( tcdm.r_user  ),
    .tcdm_r_opc   ( tcdm.r_opc   )
  );
endmodule
