function [`V2_M9_GLYPH_W-1:0] ga_param;
    input [7:0] c;
    begin
        case (c)
        8'h20: ga_param = `V2_M9_GLYPH_W'd0;   // ' '
        8'h2F: ga_param = `V2_M9_GLYPH_W'd1;   // '/'
        8'h30: ga_param = `V2_M9_GLYPH_W'd2;   // '0'
        8'h31: ga_param = `V2_M9_GLYPH_W'd3;   // '1'
        8'h32: ga_param = `V2_M9_GLYPH_W'd4;   // '2'
        8'h33: ga_param = `V2_M9_GLYPH_W'd5;   // '3'
        8'h34: ga_param = `V2_M9_GLYPH_W'd6;   // '4'
        8'h35: ga_param = `V2_M9_GLYPH_W'd7;   // '5'
        8'h36: ga_param = `V2_M9_GLYPH_W'd8;   // '6'
        8'h37: ga_param = `V2_M9_GLYPH_W'd9;   // '7'
        8'h38: ga_param = `V2_M9_GLYPH_W'd10;   // '8'
        8'h39: ga_param = `V2_M9_GLYPH_W'd11;   // '9'
        8'h80: ga_param = `V2_M9_GLYPH_W'd12;
        8'h81: ga_param = `V2_M9_GLYPH_W'd13;
        default: ga_param = {`V2_M9_GLYPH_W{1'b0}};
        endcase
    end
endfunction
