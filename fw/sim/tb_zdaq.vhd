library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Self-checking testbench for zdaq_pl: two boards, A = clock master, B = consumer,
-- connected by the HDMI lines as with the cable (A TX -> B RX).
-- Single-board part (A): registers over AXI-Lite, soft trigger, BTN0 with contact
-- bounce, BTN1 train, back-pressure with drops, clear, Pmod JE1, source mask, pulser.
-- Two-board part: B locks to A's clock (A starts late, so B needs the lock retry),
-- SYNC at A's clear, forwarded triggers with equal timestamps, forwarding off,
-- B's own triggers, B taking over its own clock with SW3.
-- Ends with "TB PASSED" or a failure.
entity tb_zdaq is
end entity;

architecture sim of tb_zdaq is
  constant TSYS_A : time := 8 ns;       -- 125 MHz sysclk
  constant TSYS_B : time := 8.002 ns;   -- the other board's oscillator, a bit off
  constant TAXI   : time := 10 ns;      -- 100 MHz FCLK0
  constant PERIOD : natural := 200;     -- train spacing in shared-clock cycles
  constant A_START : time := 30 us;     -- A's clock starts late

  type slv4_t  is array (0 to 1) of std_logic_vector(3 downto 0);
  type slv6_t  is array (0 to 1) of std_logic_vector(5 downto 0);
  type slv32_t is array (0 to 1) of std_logic_vector(31 downto 0);
  type slv2_t  is array (0 to 1) of std_logic_vector(1 downto 0);

  signal sysclk : std_logic_vector(0 to 1) := "00";
  signal aclk : std_logic := '0';
  signal aresetn : std_logic := '0';
  signal btn, sw : slv4_t := (others => (others => '0'));
  signal je : std_logic_vector(0 to 1) := "00";
  signal led : slv4_t;
  signal ld_r, ld_g, ld_b, eth : std_logic_vector(0 to 1);

  -- HDMI: A TX -> B RX; B TX and A RX unconnected (A RX pulled up as on the board)
  signal tx_clk_p, tx_clk_n, rx_clk_p, rx_clk_n : std_logic_vector(0 to 1);
  signal tx_p, tx_n, rx_p, rx_n : slv2_t;
  signal hpd_tx, hpd_rx : std_logic_vector(0 to 1);

  signal ts_clk, ts_rstn : std_logic_vector(0 to 1);
  signal tdata : slv32_t;
  signal tvalid, tlast : std_logic_vector(0 to 1);
  signal tready : std_logic_vector(0 to 1) := "11";

  signal awaddr, araddr : slv6_t := (others => (others => '0'));
  signal awvalid, wvalid, bready, arvalid, rready : std_logic_vector(0 to 1) := "00";
  signal awready, wready, bvalid, arready, rvalid : std_logic_vector(0 to 1);
  signal wdata, rdata : slv32_t := (others => (others => '0'));

  -- words seen on the streams; lastw(b)(i) = '1' if word i had TLAST
  type words_t is array (0 to 1023) of std_logic_vector(31 downto 0);
  type words2_t is array (0 to 1) of words_t;
  type last2_t is array (0 to 1) of std_logic_vector(0 to 1023);
  type nat2_t is array (0 to 1) of natural;
  signal words : words2_t;
  signal lastw : last2_t;
  signal nw : nat2_t := (0, 0);

  signal done : boolean := false;
  constant A : natural := 0;
  constant B : natural := 1;
begin
  process
  begin
    wait for A_START;
    while not done loop
      sysclk(A) <= '1';  wait for TSYS_A/2;
      sysclk(A) <= '0';  wait for TSYS_A/2;
    end loop;
    wait;
  end process;
  sysclk(B) <= not sysclk(B) after TSYS_B/2 when not done;
  aclk <= not aclk after TAXI/2 when not done;

  rx_clk_p(B) <= tx_clk_p(A);  rx_clk_n(B) <= tx_clk_n(A);
  rx_p(B) <= tx_p(A);          rx_n(B) <= tx_n(A);
  rx_clk_p(A) <= '1';  rx_clk_n(A) <= '1';
  rx_p(A) <= "11";     rx_n(A) <= "11";
  hpd_tx(A) <= hpd_rx(B);  hpd_tx(B) <= '0';

  boards : for i in 0 to 1 generate
    dut : entity work.zdaq_pl
      generic map (DEBOUNCE_TICK => 4, LOCK_RETRY => 2000)
      port map (
        sysclk => sysclk(i), btn => btn(i), sw => sw(i), je_trig => je(i), led => led(i),
        led6_r => ld_r(i), led6_g => ld_g(i), led6_b => ld_b(i), eth_rst_b => eth(i),
        hdmi_tx_clk_p => tx_clk_p(i), hdmi_tx_clk_n => tx_clk_n(i),
        hdmi_tx_p => tx_p(i), hdmi_tx_n => tx_n(i), hdmi_tx_hpd => hpd_tx(i),
        hdmi_rx_clk_p => rx_clk_p(i), hdmi_rx_clk_n => rx_clk_n(i),
        hdmi_rx_p => rx_p(i), hdmi_rx_n => rx_n(i), hdmi_rx_hpd => hpd_rx(i),
        m_axis_aclk => ts_clk(i), m_axis_aresetn => ts_rstn(i),
        m_axis_tdata => tdata(i), m_axis_tvalid => tvalid(i), m_axis_tready => tready(i),
        m_axis_tlast => tlast(i),
        s_axi_aclk => aclk, s_axi_aresetn => aresetn,
        s_axi_awaddr => awaddr(i), s_axi_awprot => "000", s_axi_awvalid => awvalid(i),
        s_axi_awready => awready(i),
        s_axi_wdata => wdata(i), s_axi_wstrb => "1111", s_axi_wvalid => wvalid(i), s_axi_wready => wready(i),
        s_axi_bresp => open, s_axi_bvalid => bvalid(i), s_axi_bready => bready(i),
        s_axi_araddr => araddr(i), s_axi_arprot => "000", s_axi_arvalid => arvalid(i),
        s_axi_arready => arready(i),
        s_axi_rdata => rdata(i), s_axi_rresp => open, s_axi_rvalid => rvalid(i), s_axi_rready => rready(i));

    -- stream sink
    process (ts_clk(i))
    begin
      if rising_edge(ts_clk(i)) then
        if tvalid(i) = '1' and tready(i) = '1' then
          words(i)(nw(i)) <= tdata(i);
          lastw(i)(nw(i)) <= tlast(i);
          nw(i) <= nw(i) + 1;
        end if;
      end if;
    end process;
  end generate;

  process
    variable rd : nat2_t := (0, 0);        -- next word of each stream to check
    variable v : std_logic_vector(31 downto 0);
    variable ts_prev, ts, tsb : unsigned(63 downto 0);

    procedure axi_write(bd : natural; addr : natural; data : std_logic_vector(31 downto 0)) is
    begin
      wait until rising_edge(aclk);
      awaddr(bd) <= std_logic_vector(to_unsigned(addr, 6));  awvalid(bd) <= '1';
      wdata(bd)  <= data;  wvalid(bd) <= '1';  bready(bd) <= '1';
      loop
        wait until rising_edge(aclk);
        exit when awready(bd) = '1';
      end loop;
      awvalid(bd) <= '0';  wvalid(bd) <= '0';
      loop
        wait until rising_edge(aclk);
        exit when bvalid(bd) = '1';
      end loop;
      bready(bd) <= '0';
    end procedure;

    procedure axi_read(bd : natural; addr : natural; data : out std_logic_vector(31 downto 0)) is
    begin
      wait until rising_edge(aclk);
      araddr(bd) <= std_logic_vector(to_unsigned(addr, 6));  arvalid(bd) <= '1';  rready(bd) <= '1';
      loop
        wait until rising_edge(aclk);
        exit when arready(bd) = '1';
      end loop;
      arvalid(bd) <= '0';
      loop
        wait until rising_edge(aclk);
        exit when rvalid(bd) = '1';
      end loop;
      data := rdata(bd);
      rready(bd) <= '0';
    end procedure;

    procedure check_reg(bd : natural; addr : natural; expect : natural; what : string) is
      variable d : std_logic_vector(31 downto 0);
    begin
      axi_read(bd, addr, d);
      assert unsigned(d) = expect
        report what & ": got " & integer'image(to_integer(unsigned(d))) &
               ", expected " & integer'image(expect) severity failure;
    end procedure;

    procedure wait_lock(bd : natural; what : string) is
      variable d : std_logic_vector(31 downto 0);
    begin
      for t in 1 to 1000 loop
        axi_read(bd, 16#08#, d);
        exit when d(1) = '1';
        wait for 100 ns;
      end loop;
      assert d(1) = '1' report what & ": MMCM did not lock" severity failure;
    end procedure;

    -- wait for one complete event (8 words) on board bd and check it; returns its timestamp
    procedure check_event(bd : natural; num : natural; ts : out unsigned(63 downto 0)) is
      type tags_t is array (5 to 7) of std_logic_vector(31 downto 0);
      constant TAGS : tags_t := (x"FEEDC0DE", x"DECAFBAD", x"F0F0F0F0");
      constant WHO : string := "board " & integer'image(bd) & " event " & integer'image(num);
      variable k : natural;
    begin
      k := rd(bd);
      for t in 1 to 100000 loop
        exit when nw(bd) >= k + 8;
        wait for 8 ns;
      end loop;
      assert nw(bd) >= k + 8 report WHO & " did not arrive" severity failure;
      assert unsigned(words(bd)(k)) = 32 report WHO & ": length word wrong" severity failure;
      assert words(bd)(k+1) = (31 downto 2 => '0') & sw(bd)(1 downto 0)
        report WHO & ": board id wrong" severity failure;
      ts := unsigned(words(bd)(k+3)) & unsigned(words(bd)(k+2));
      assert unsigned(words(bd)(k+4)) = num
        report WHO & ": packet counter " & integer'image(to_integer(unsigned(words(bd)(k+4))))
        severity failure;
      for i in 5 to 7 loop
        assert words(bd)(k+i) = TAGS(i) report WHO & ": tag word " & integer'image(i) & " wrong" severity failure;
      end loop;
      for i in 0 to 7 loop
        assert (lastw(bd)(k+i) = '1') = (i = 7) report WHO & ": TLAST misplaced" severity failure;
      end loop;
      rd(bd) := k + 8;
    end procedure;

    procedure no_event(bd : natural; what : string) is
    begin
      wait for 2 us;
      assert nw(bd) = rd(bd) report what severity failure;
    end procedure;

    procedure press(bd : natural; i : natural; hold : time) is
    begin
      for k in 1 to 3 loop                -- contact bounce
        btn(bd)(i) <= '1';  wait for 30 ns;
        btn(bd)(i) <= '0';  wait for 20 ns;
      end loop;
      btn(bd)(i) <= '1';  wait for hold;
      btn(bd)(i) <= '0';  wait for 1 us;     -- debounce release
    end procedure;

  begin
    sw(A) <= "1010";                      -- clock master, board id 2
    sw(B) <= "0001";                      -- consumer, board id 1
    wait for 100 ns;
    aresetn <= '1';

    -- B has no clock until A starts: it must not lock, and the RGB shows red
    wait for 20 us;
    axi_read(B, 16#08#, v);
    assert v(1) = '0' report "B locked without a clock" severity failure;
    wait for A_START - now;

    -------------------------------------------------------------- single board (A)
    wait_lock(A, "A");
    check_reg(A, 16#00#, 16#5A440005#, "VERSION");
    check_reg(A, 16#14#, 16#B#, "TRIG_SRC default");
    check_reg(A, 16#2C#, 1, "FWD default");
    check_reg(A, 16#28#, 125_000, "PULSE_PERIOD default");
    check_reg(A, 16#10#, 1_250_000, "TRAIN_PERIOD default");
    axi_read(A, 16#08#, v);
    assert v(0) = '1' and v(5 downto 4) = "10" report "STATUS: master / board id wrong" severity failure;
    assert v(11) = '1' report "STATUS: A does not see B's hot plug" severity failure;

    axi_write(A, 16#10#, std_logic_vector(to_unsigned(PERIOD, 32)));
    axi_write(A, 16#04#, x"00000003");    -- enable + clear
    wait for 1 us;
    axi_read(A, 16#08#, v);
    assert v(10) = '1' report "STATUS: master did not mark its SYNC" severity failure;

    -- 1. soft trigger: event 0
    axi_write(A, 16#24#, x"00000001");
    check_event(A, 0, ts);
    report "soft trigger ok";

    -- 2. BTN0 with bounce: exactly one event
    press(A, 0, 1 us);
    check_event(A, 1, ts);
    no_event(A, "BTN0 gave more than one event");
    report "BTN0 ok";

    -- 3. BTN1 held for 3.5 periods: 4 events, PERIOD clocks apart
    press(A, 1, (7 * PERIOD * TSYS_A) / 2);
    check_event(A, 2, ts_prev);
    for k in 3 to 5 loop
      check_event(A, k, ts);
      assert ts - ts_prev = PERIOD
        report "train spacing " & integer'image(to_integer(ts - ts_prev)) severity failure;
      ts_prev := ts;
    end loop;
    no_event(A, "BTN1 gave too many events");
    report "BTN1 train ok";

    -- 4. back-pressure: trigger 6 gets stuck, 7 and 8 are dropped,
    --    the next event is number 9 (the gap shows the drops)
    tready(A) <= '0';
    for k in 1 to 3 loop
      axi_write(A, 16#24#, x"00000001");
      wait for 200 ns;
    end loop;
    tready(A) <= '1';
    check_event(A, 6, ts);
    axi_write(A, 16#24#, x"00000001");
    check_event(A, 9, ts);
    wait for 500 ns;
    check_reg(A, 16#18#, 10, "TRIG_COUNT");
    check_reg(A, 16#1C#, 8,  "EVT_COUNT");
    check_reg(A, 16#20#, 2,  "DROP_COUNT");
    axi_read(A, 16#08#, v);
    assert v(9) = '1' and v(8) = '1' report "STATUS: drop / enable bit wrong" severity failure;
    report "back-pressure ok";

    -- 5. clear: counters back to zero, next event is number 0 again
    axi_write(A, 16#04#, x"00000003");
    wait for 500 ns;
    check_reg(A, 16#18#, 0, "TRIG_COUNT after clear");
    check_reg(A, 16#20#, 0, "DROP_COUNT after clear");
    axi_write(A, 16#24#, x"00000001");
    check_event(A, 0, ts);
    assert ts < 1000 report "timestamp not cleared" severity failure;
    report "clear ok";

    -- 6. Pmod JE1: one event per rising edge, short or long pulse
    je(A) <= '1';  wait for 20 ns;  je(A) <= '0';
    check_event(A, 1, ts);
    je(A) <= '1';  wait for 2 us;   je(A) <= '0';
    check_event(A, 2, ts);
    no_event(A, "JE1 gave more than one event per pulse");
    report "Pmod JE1 ok";

    -- 7. source mask: only JE1 enabled, so BTN0 is ignored
    axi_write(A, 16#14#, x"00000002");
    press(A, 0, 1 us);
    no_event(A, "BTN0 triggered although masked");
    report "source mask ok";

    -- 8. pulser: 5 triggers exactly PULSE_PERIOD apart, then off
    axi_write(A, 16#28#, std_logic_vector(to_unsigned(100, 32)));
    axi_write(A, 16#14#, x"00000004");
    check_event(A, 3, ts_prev);
    for k in 4 to 7 loop
      check_event(A, k, ts);
      assert ts - ts_prev = 100
        report "pulser spacing " & integer'image(to_integer(ts - ts_prev)) severity failure;
      ts_prev := ts;
    end loop;
    axi_write(A, 16#14#, x"00000000");
    wait for 2 us;
    rd(A) := nw(A);                       -- skip events that came while switching off
    no_event(A, "pulser still running after switching it off");
    report "pulser ok";

    -------------------------------------------------------------- two boards
    -- 9. B locked to A's clock (it needed the lock retry: A started late)
    wait_lock(B, "B");
    axi_read(B, 16#08#, v);
    assert v(0) = '0' and v(5 downto 4) = "01" report "STATUS B: consumer / board id wrong" severity failure;
    assert v(11) = '0' report "STATUS B: hot plug set without a receiver" severity failure;
    rd(B) := nw(B);                       -- B's soft trigger tests come later; nothing yet
    report "consumer lock ok";

    -- 10. start as RCDAQ does: consumer first, then the master (its clear sends SYNC)
    axi_write(A, 16#14#, x"00000003");    -- A: buttons + JE1
    axi_write(B, 16#04#, x"00000003");
    wait for 1 us;
    axi_read(B, 16#08#, v);
    assert v(10) = '0' report "STATUS B: SYNC seen before the master's START" severity failure;
    axi_write(A, 16#04#, x"00000003");
    wait for 1 us;
    axi_read(B, 16#08#, v);
    assert v(10) = '1' report "STATUS B: SYNC not seen" severity failure;
    report "SYNC ok";

    -- 11. forwarded triggers: same timestamp on both boards
    axi_write(A, 16#24#, x"00000001");
    check_event(A, 0, ts);
    check_event(B, 0, tsb);
    assert tsb = ts report "forwarded soft trigger: A ts " & integer'image(to_integer(ts)) &
                           ", B ts " & integer'image(to_integer(tsb)) severity failure;
    je(A) <= '1';  wait for 20 ns;  je(A) <= '0';
    check_event(A, 1, ts);
    check_event(B, 1, tsb);
    assert tsb = ts report "forwarded JE1 trigger: timestamps differ" severity failure;
    axi_write(A, 16#14#, x"00000004");    -- A: pulser, 100 clocks
    for k in 2 to 6 loop
      check_event(A, k, ts);
      check_event(B, k, tsb);
      assert tsb = ts report "forwarded pulser trigger " & integer'image(k) & ": timestamps differ"
        severity failure;
    end loop;
    axi_write(A, 16#14#, x"00000000");
    wait for 2 us;
    rd(A) := nw(A);  rd(B) := nw(B);
    report "forwarded triggers ok, offset 0";

    -- 12. forwarding off: A's trigger stays on A
    axi_read(A, 16#18#, v);
    axi_write(A, 16#2C#, x"00000000");
    axi_write(A, 16#24#, x"00000001");
    check_event(A, to_integer(unsigned(v)), ts);
    no_event(B, "B got a trigger with forwarding off");
    axi_write(A, 16#2C#, x"00000001");
    report "forwarding off ok";

    -- 13. B's own triggers (soft, BTN0) stay on B
    axi_read(B, 16#18#, v);
    axi_write(B, 16#24#, x"00000001");
    check_event(B, to_integer(unsigned(v)), tsb);
    press(B, 0, 1 us);
    check_event(B, to_integer(unsigned(v)) + 1, tsb);
    no_event(A, "A got B's trigger");
    report "consumer's own triggers ok";

    -- 14. HDMI source masked on B: forwarded triggers ignored
    axi_write(B, 16#14#, x"00000003");
    axi_read(A, 16#18#, v);
    axi_write(A, 16#24#, x"00000001");
    check_event(A, to_integer(unsigned(v)), ts);
    no_event(B, "B took an HDMI trigger although masked");
    axi_write(B, 16#14#, x"0000000B");
    report "HDMI mask ok";

    -- 15. B switched to master: MMCM reset, relock on its own sysclk
    sw(B) <= "1001";
    wait for 5 us;
    wait_lock(B, "B as master");
    axi_read(B, 16#08#, v);
    assert v(0) = '1' report "STATUS B: not master after SW3" severity failure;
    rd(B) := nw(B);
    axi_write(B, 16#24#, x"00000001");
    wait for 2 us;
    assert nw(B) = rd(B) + 8 report "B as master: no event after soft trigger" severity failure;
    report "role switch ok";

    report "TB PASSED";
    done <= true;
    std.env.finish;       -- the MMCM model keeps running after the clocks stop
  end process;
end architecture;
