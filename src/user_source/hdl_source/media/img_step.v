module img_step (
    input  wire [4:0] i_cur,
    input  wire [4:0] i_cnt,
    input  wire       i_rev,

    output wire [4:0] o_next
);

assign o_next = (i_cnt == 5'd0) ? 5'd0 :
                i_rev
                  ? ((i_cur == 5'd0)           ? (i_cnt - 5'd1) : (i_cur - 5'd1))
                  : ((i_cur == (i_cnt - 5'd1)) ? 5'd0           : (i_cur + 5'd1));

endmodule
