module state_codec #(
    parameter PAY_BYTES = 100
)(
    input  wire [7:0]        i_idx,

    input  wire [4:0]        i_img_idx,
    input  wire              i_scope,
    input  wire              i_sw_rev,
    input  wire              i_save_en,
    input  wire signed [2:0] i_g_br,
    input  wire [2:0]        i_g_ct,
    input  wire              i_g_dir,
    input  wire              i_sub_en,
    input  wire              i_ts_en,
    input  wire              i_trans_en,
    input  wire              i_wave_en,

    input  wire [4:0]        i_dump_idx,
    input  wire signed [2:0] i_d_br,
    input  wire [2:0]        i_d_ct,
    input  wire              i_d_dir,
    input  wire              i_d_br_ovr,
    input  wire              i_d_ct_ovr,
    input  wire              i_d_dir_ovr,
    input  wire [2:0]        i_d_vol,
    input  wire              i_d_vol_ovr,
    input  wire [2:0]        i_g_vol,

    // idx 100 = 'G' / 101 = 'S' / 102 = {valid,4'b0,last_sel}
    input  wire [127:0]      i_gif_tbl,
    input  wire [2:0]        i_gif_sel,
    input  wire              i_gif_valid,
    input  wire              i_gif_save_en,

    output reg  [7:0]        o_byte
);

always @(*) begin
    case (i_idx)
    8'd0:    o_byte = {i_img_idx, i_scope, i_sw_rev, i_save_en};
    8'd1:    o_byte = {i_g_br, i_g_ct, i_g_dir, 1'b0};
    8'd66:   o_byte = {4'b0, i_wave_en, i_trans_en, i_ts_en, i_sub_en};
    8'd99:   o_byte = {5'b0, i_g_vol};
    8'd100:  o_byte = 8'h47;                       // 'G'
    8'd101:  o_byte = 8'h53;                       // 'S'
    8'd102:  o_byte = {i_gif_valid, 3'b0, i_gif_save_en, i_gif_sel};
    8'd119:  o_byte = 8'h00;
    default: begin
        case (i_idx)
        8'd103:  o_byte = i_gif_tbl[7:0];
        8'd104:  o_byte = i_gif_tbl[15:8];
        8'd105:  o_byte = i_gif_tbl[23:16];
        8'd106:  o_byte = i_gif_tbl[31:24];
        8'd107:  o_byte = i_gif_tbl[39:32];
        8'd108:  o_byte = i_gif_tbl[47:40];
        8'd109:  o_byte = i_gif_tbl[55:48];
        8'd110:  o_byte = i_gif_tbl[63:56];
        8'd111:  o_byte = i_gif_tbl[71:64];
        8'd112:  o_byte = i_gif_tbl[79:72];
        8'd113:  o_byte = i_gif_tbl[87:80];
        8'd114:  o_byte = i_gif_tbl[95:88];
        8'd115:  o_byte = i_gif_tbl[103:96];
        8'd116:  o_byte = i_gif_tbl[111:104];
        8'd117:  o_byte = i_gif_tbl[119:112];
        8'd118:  o_byte = i_gif_tbl[127:120];
        default: begin
            if (i_idx >= 8'd67 && i_idx < 8'd99)
                o_byte = {4'b0, i_d_vol_ovr, i_d_vol};
            else if (i_idx[0] == 1'b0) o_byte = {i_d_br_ovr, i_d_ct_ovr, i_d_dir_ovr, 5'b0};
            else                       o_byte = {i_d_br, i_d_ct, i_d_dir, 1'b0};
        end
        endcase
    end
    endcase
end

endmodule
