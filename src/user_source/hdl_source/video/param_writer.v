`include "../user_source/hdl_source/params/display_params.vh"

module param_writer #(
    parameter integer W1 = `V2_M10D_W1,
    parameter integer W2 = `V2_M10D_W2
)(
    input  wire        clk,             // = video_clk (25MHz)
    input  wire        rst,

    input  wire        i_clr_busy1,
    input  wire        i_clr_busy2,

    input  wire [4:0]  i_img_idx,
    input  wire [4:0]  i_img_cnt,
    input  wire        i_show_img,
    input  wire [3:0]  i_item,
    input  wire [2:0]  i_val,

    output reg         o_w1_en,
    output reg  [6:0]  o_w1_idx,
    output reg  [`V2_M9_GLYPH_W-1:0] o_w1_glyph,
    output reg         o_w2_en,
    output reg  [6:0]  o_w2_idx,
    output reg  [`V2_M9_GLYPH_W-1:0] o_w2_glyph,

    output wire        o_has_text
);

`include "../user_source/hdl_source/video/osd_param_glyph.vh"
`include "../user_source/hdl_source/video/osd_menu_glyph.vh"

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [5:0] ix  = {1'b0, i_img_idx} + 6'd1;
wire [5:0] cnt = {1'b0, i_img_cnt};

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [1:0] nd;
    input [5:0] v;
    begin nd = (v >= 6'd10) ? 2'd2 : 2'd1; end
endfunction

function [7:0] dec_tens;
    input [5:0] v;
    begin dec_tens = (v >= 6'd30) ? "3" : (v >= 6'd20) ? "2" : (v >= 6'd10) ? "1" : "0"; end
endfunction

function [7:0] dec_ones;
    input [5:0] v;
    begin
        dec_ones = 8'h30 + (v - ((v >= 6'd30) ? 6'd30 : (v >= 6'd20) ? 6'd20 : (v >= 6'd10) ? 6'd10 : 6'd0));
    end
endfunction

function [7:0] dig_at;
    input [5:0] v;
    input [1:0] p;
    begin
        if (nd(v) == 2'd2) dig_at = (p == 2'd0) ? dec_tens(v) : dec_ones(v);
        else               dig_at = dec_ones(v);
    end
endfunction

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [3:0] nm_len;
    input [3:0] it;
    begin nm_len = (it == 3'd0) ? 4'd2 :
                   (it == 3'd1) ? 4'd2 :
                   (it == 3'd2) ? 4'd3 :
                   (it == 3'd3) ? 4'd2 :
                   (it == 3'd4) ? 4'd2 :
                   (it == 3'd5) ? 4'd3 :
                   (it == 3'd6) ? 4'd2 :
                   (it == 3'd7) ? 4'd2 :
                   (it == 4'd8) ? 4'd2 :
                   (it == 4'd9) ? 4'd2 :
                   (it == 4'd10) ? 4'd2 :
                   (it == 4'd11) ? 4'd4 :
                   (it == 4'd12) ? 4'd3 : 4'd2;
    end
endfunction

function [3:0] nv_len;
    input [3:0] it;
    begin nv_len = (it == 3'd0) ? 4'd3 :
                   (it == 3'd1) ? 4'd2 :        // +2 / -2 / 0
                   (it == 3'd2) ? 4'd5 :        // X1.25
                   (it == 3'd3) ? 4'd1 :
                   (it == 3'd6) ? 4'd2 :
                   (it == 3'd7) ? 4'd2 :
                   (it == 4'd12) ? 4'd1 :
                                              4'd1;
    end
endfunction

function [7:0] name_c;
    input [2:0] j;                          // 0..7
    begin
        case (i_item)
        3'd0: case (j) 3'd0: name_c = MC_FANG;  3'd1: name_c = MC_XIANG;
                     default: name_c = " "; endcase
        3'd1: case (j) 3'd0: name_c = MC_LIANG; 3'd1: name_c = MC_DU;
                     default: name_c = " "; endcase
        3'd2: case (j) 3'd0: name_c = MC_DUI;   3'd1: name_c = MC_BI; 3'd2: name_c = MC_DU;
                     default: name_c = " "; endcase
        4'd3: case (j) 3'd0: name_c = MC_YIN;   3'd1: name_c = MC_LIANG2;
                     default: name_c = " "; endcase
        3'd4: case (j) 3'd0: name_c = MC_ZI;    3'd1: name_c = MC_MU;
                     default: name_c = " "; endcase
        3'd5: case (j) 3'd0: name_c = MC_SHI;   3'd1: name_c = MC_JIAN; 3'd2: name_c = MC_CHUO;
                     default: name_c = " "; endcase
        3'd6: case (j) 3'd0: name_c = MC_FAN;   3'd1: name_c = MC_WEI;
                     default: name_c = " "; endcase
        3'd7: case (j) 3'd0: name_c = MC_SHUN;  3'd1: name_c = MC_XU;
                     default: name_c = " "; endcase
        4'd8: case (j) 3'd0: name_c = MC_ZHUAN; 3'd1: name_c = MC_CHANG;
                     default: name_c = " "; endcase
        4'd9: case (j) 3'd0: name_c = MC_BO;    3'd1: name_c = MC_XING;
                     default: name_c = " "; endcase
        4'd10: case (j) 3'd0: name_c = MC_BAO;  3'd1: name_c = MC_CUN;
                     default: name_c = " "; endcase
        4'd11: case (j) 3'd0: name_c = MC_QUAN; 3'd1: name_c = MC_BU;
                      3'd2: name_c = MC_BAO;  3'd3: name_c = MC_CUN;
                     default: name_c = " "; endcase
        default: case (j) 3'd0: name_c = MC_WEN; 3'd1: name_c = MC_JIAN2;
                      3'd2: name_c = MC_JIA;
                     default: name_c = " "; endcase
        endcase
    end
endfunction

function [7:0] val_c;
    input [2:0] k;                          // 0..4
    begin
        val_c = " ";
        case (i_item)
        2'd0: case (k)
              3'd0: val_c = i_val[0] ? MC_ZUO  : MC_YOU;
              3'd1: val_c = MC_DAO;
              3'd2: val_c = i_val[0] ? MC_YOU  : MC_ZUO;
              default: val_c = " ";
              endcase
        2'd1: case (k)
              3'd0: val_c = (i_val == 3'd2) ? "0" : ((i_val < 3'd2) ? "-" : "+");
              3'd1: val_c = (i_val == 3'd2) ? " " :
                            (8'h30 + ((i_val < 3'd2) ? (3'd2 - i_val) : (i_val - 3'd2)));
              default: val_c = " ";
              endcase
        2'd2: case (i_val)
              3'd0:    case (k) 3'd0: val_c = "X"; 3'd1: val_c = "0"; 3'd2: val_c = ".";
                              3'd3: val_c = "7"; default: val_c = "5"; endcase
              3'd1:    case (k) 3'd0: val_c = "X"; 3'd1: val_c = "1";
                              default: val_c = " "; endcase
              3'd2:    case (k) 3'd0: val_c = "X"; 3'd1: val_c = "1"; 3'd2: val_c = ".";
                              3'd3: val_c = "2"; default: val_c = "5"; endcase
              3'd3:    case (k) 3'd0: val_c = "X"; 3'd1: val_c = "1"; 3'd2: val_c = ".";
                              3'd3: val_c = "5"; default: val_c = " "; endcase
              default: case (k) 3'd0: val_c = "X"; 3'd1: val_c = "2";
                              default: val_c = " "; endcase
              endcase
        4'd3: case (k)
              3'd0: val_c = 8'h30 + {5'd0, i_val} + 8'd1;
              default: val_c = " ";
              endcase
        3'd6: case (k)
              3'd0: val_c = i_val[0] ? MC_QUAN : MC_DAN;
              3'd1: val_c = i_val[0] ? MC_BU   : MC_ZHANG;
              default: val_c = " ";
              endcase
        3'd7: case (k)
              3'd0: val_c = i_val[0] ? MC_FAN2 : MC_ZHENG;
              3'd1: val_c = MC_XIANG;
              default: val_c = " ";
              endcase
        3'd4, 3'd5, 4'd8, 4'd9, 4'd10, 4'd11: case (k)
              3'd0: val_c = i_val[0] ? MC_KAI : MC_GUAN;
              default: val_c = " ";
              endcase
        4'd12: case (k)
              3'd0: val_c = 8'h30 + {5'd0, i_val} + 8'd1;
              default: val_c = " ";
              endcase
        default: val_c = " ";
        endcase
    end
endfunction

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [7:0] line1_c;
    input [4:0] col;
    reg [4:0] p, n1, n2;
    begin
        n1 = {3'b000, nd(ix)};
        n2 = {3'b000, nd(cnt)};
        if (col <= 5'd1) begin
            line1_c = (col == 5'd0) ? MC_TU : MC_PIAN;
        end else if (col == 5'd2) begin
            line1_c = " ";
        end else begin
            p = col - 5'd3;
            if (p < n1)                     line1_c = dig_at(ix, p[1:0]);
            else if (p == n1)               line1_c = "/";
            else if (p <= (n1 + n2))        line1_c = dig_at(cnt, (p - n1 - 5'd1));
            else                            line1_c = " ";
        end
    end
endfunction

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [7:0] line2_c;
    input [4:0] col;
    reg [4:0] nm, nv, n1, n2, p0;
    begin
        nm = {1'b0, nm_len(i_item)};
        nv = {1'b0, nv_len(i_item)};
        n1 = {3'b000, nd(ix)};
        n2 = {3'b000, nd(cnt)};
        p0 = i_show_img ? (5'd3 + n1 + n2) : 5'd0;
        if (i_show_img && (col == 5'd0))          line2_c = MC_TU;
        else if (i_show_img && (col <= n1))       line2_c = dig_at(ix, col[1:0] - 5'd1);
        else if (i_show_img && (col == (5'd1 + n1)))  line2_c = "/";
        else if (i_show_img && (col <= (5'd1 + n1 + n2)))
                                                  line2_c = dig_at(cnt, col - 5'd2 - n1);
        else if (col == (p0 - 5'd1))              line2_c = " ";
        else if (col < (p0 + nm))            line2_c = name_c(col - p0);
        else if (col == (p0 + nm))           line2_c = " ";
        else if (col <= (p0 + nm + nv))      line2_c = val_c(col - p0 - nm - 5'd1);
        else                                 line2_c = " ";
    end
endfunction

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [17:0] cur = {i_show_img, i_img_idx, i_img_cnt, i_item, i_val};
reg  [17:0] cur_d;
always @(posedge clk or posedge rst) begin
    if (rst) cur_d <= 18'd0;
    else     cur_d <= cur;
end
wire changed = (cur != cur_d);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [1:0] S_IDLE = 2'd0, S_L2 = 2'd2;
reg [1:0] st;
reg [4:0] i;
reg       trig;

wire start = (st == S_IDLE) && trig && !i_clr_busy1 && !i_clr_busy2;

always @(posedge clk or posedge rst) begin
    if (rst) trig <= 1'b1;
    else if (changed) trig <= 1'b1;
    else if (start)   trig <= 1'b0;
end

always @(posedge clk or posedge rst) begin
    if (rst) begin
        st <= S_IDLE; i <= 5'd0;
        o_w1_en <= 1'b0; o_w1_idx <= 7'd0; o_w1_glyph <= {`V2_M9_GLYPH_W{1'b0}};
        o_w2_en <= 1'b0; o_w2_idx <= 7'd0; o_w2_glyph <= {`V2_M9_GLYPH_W{1'b0}};
    end else begin
        o_w1_en <= 1'b0; o_w2_en <= 1'b0;
        case (st)
        S_IDLE: if (start) begin
                    i  <= 5'd0;
                    st <= S_L2;
                end
        S_L2:   begin
                    o_w2_en    <= 1'b1;
                    o_w2_idx   <= {2'b00, i};
                    o_w2_glyph <= ga_menu(line2_c(i));
                    if (i == W2[4:0] - 5'd1) st <= S_IDLE;
                    else                     i  <= i + 5'd1;
                end
        default: st <= S_IDLE;
        endcase
    end
end

assign o_has_text = 1'b1;

endmodule
