// Copyright (c) 2026 HsiangTW1031
// SPDX-License-Identifier: MIT
//
// Random test of pcie_rx_fifo_sram against a queue: phases with different
// write / read rates (0 to 100 %), so that the FIFO runs full, empty and in
// between, and flushes. Checked every cycle: data and order, count, full;
// that an entry is never stuck; and the rate of a long run.
module tb_rx_fifo;
  logic clk = 0, rst_n = 0, clr = 0, wr_en = 0, rd_en = 0, full, empty;
  logic [33:0] din, dout;
  logic [11:0] count;
  always #8 clk = ~clk;
  pcie_rx_fifo_sram dut (.*);

  logic [33:0] q[$];
  int errors = 0, n_wr = 0, n_rd = 0, n_full = 0, n_clr = 0, wait_cnt = 0, max_wait = 0;
  int wr_pct = 50, rd_pct = 50;
  bit flush_ok = 1;
  function automatic void err(string s);
    if (errors < 10) $display("ERROR @%0t %s", $time, s);
    errors++;
  endfunction

  always @(posedge clk) if (rst_n) begin
    if (count != 12'(q.size()))             err($sformatf("count %0d, %0d stored", count, q.size()));
    if (full != (q.size() == 2048))         err("full");
    if (!empty && q.size() == 0)            err("not empty, nothing stored");
    if (!empty && q.size() > 0 && dout !== q[0]) err($sformatf("dout %h, expected %h", dout, q[0]));
    wait_cnt = (empty && q.size() > 0) ? wait_cnt + 1 : 0;
    if (wait_cnt > max_wait) max_wait = wait_cnt;
    if (wait_cnt > 6) err("entry stuck");
    if (full) n_full++;
    if (clr) begin q.delete(); n_clr++; end
    else begin
      automatic bit w = wr_en && !full, r = rd_en && !empty;
      if (r) begin void'(q.pop_front()); n_rd++; end
      if (w) begin q.push_back(din); n_wr++; end
    end
    wr_en <= $urandom_range(99) < wr_pct;
    rd_en <= $urandom_range(99) < rd_pct;
    din   <= {2'($urandom), 32'($urandom)};
    clr   <= flush_ok && $urandom_range(9999) == 0;
  end

  initial begin
    int r0;
    int min_rate = 500;
    repeat (4) @(posedge clk); #1 rst_n = 1;
    repeat (150) begin
      case ($urandom_range(5))
        0: begin wr_pct = 100; rd_pct = $urandom_range(30); end
        1: begin wr_pct = $urandom_range(30); rd_pct = 100; end
        2: begin wr_pct = 100; rd_pct = 100; end
        3: begin wr_pct = 5; rd_pct = 100; end
        default: begin wr_pct = $urandom_range(100); rd_pct = $urandom_range(100); end
      endcase
      repeat ($urandom_range(6000, 200)) @(posedge clk);
    end
    // both sides at 100 %: no gap, whatever the phase and the fill level
    flush_ok = 0;
    repeat (40) begin
      wr_pct = $urandom_range(1) * 100; rd_pct = 100 - wr_pct;
      repeat ($urandom_range(100, 1)) @(posedge clk);
      wr_pct = 100; rd_pct = 0; repeat ($urandom_range(60, 30)) @(posedge clk);
      rd_pct = 100; repeat (20) @(posedge clk);
      r0 = n_rd; repeat (500) @(posedge clk);
      if (n_rd - r0 < min_rate) min_rate = n_rd - r0;
      wr_pct = 0; repeat (200) @(posedge clk);
    end
    if (min_rate < 500) err($sformatf("only %0d reads in 500 cycles", min_rate));
    $display("writes %0d, reads %0d, cycles full %0d, flushes %0d, longest wait %0d cycles, at least %0d reads in 500 cycles",
             n_wr, n_rd, n_full, n_clr, max_wait, min_rate);
    $display("RESULT %s, %0d errors", errors == 0 ? "PASS" : "FAIL", errors);
    $finish;
  end
endmodule
