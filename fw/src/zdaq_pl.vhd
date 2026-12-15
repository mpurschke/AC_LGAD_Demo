library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library unisim;
use unisim.vcomponents.all;

library xpm;
use xpm.vcomponents.all;

-- PL part of the two-Zybo DAQ demo. Sits in the block design as a module
-- reference next to the PS7. The same bitstream runs on both boards; SW3 picks
-- the role.
--
-- Two clock domains:
--   clk_ts : shared clock from the MMCM (125 MHz). Timestamp, triggers, events.
--            Clock master: from this board's sysclk. Consumer: from the HDMI RX
--            clock, i.e. the master's clock.
--   s_axi_aclk : the PS clock FCLK0 (100 MHz). Registers, MMCM reset, RGB LED.
--                The event stream crosses into it through an async AXI-Stream
--                FIFO in the block design.
-- The AXI side never depends on the MMCM, so a missing clock (a consumer without
-- HDMI cable) cannot hang the processor on a register access.
--
-- HDMI (master TX -> consumer RX), DC coupled, no TMDS coding:
--   clock : the master's clk_ts, inverted (ODDR D1=0 D2=1), so the consumer's
--           rising edge falls in the middle of the data bits
--   d0    : SYNC, a toggle: every change zeroes the consumer's timestamp
--   d1    : TRIGGER, a toggle: every change is one trigger on the consumer
-- Toggles instead of pulses: the consumer samples at an unknown but fixed phase,
-- and a toggle can be seen one clock early or late but never lost or doubled.
-- The master sends a SYNC with every clear (START) and zeroes its own timestamp
-- in the same clock; it forwards its triggers (all sources) while FWD bit0 is set.
-- A consumer repeats what it receives on its own TX (for a chain of boards).
-- SYNC and TRIGGER take the same path on the consumer, so the timestamps of a
-- forwarded trigger agree to 0 (+-1 if the data is sampled near its edge).
-- No delay or phase correction: the offset is found offline.
--
-- MMCM: CLKIN1 = sysclk, CLKIN2 = HDMI RX clock, CLKINSEL = SW3. It is reset
-- from the AXI side when SW3 changes and every LOCK_RETRY AXI clocks while it is
-- not locked (cable plugged in later, master reconfigured).
--
-- Switches: SW3 = clock master (on), SW1..0 = board id (also the IP address
-- 192.168.80.100 + id). BTN0 = one trigger, BTN1 = trigger train while held,
-- Pmod JE1 = hardware trigger (3.3 V LVCMOS, rising edge), plus a pulser.
-- LEDs: LD0 = trigger (50 ms flash), LD1 = run enabled, LD2 = drops since clear,
-- LD3 = heartbeat of the shared clock. RGB LD6: red = MMCM not locked,
-- blue = clock master, green = consumer.
--
-- Registers (byte offsets):
--   0x00 VERSION      RO  0x5A44nnnn
--   0x04 CONTROL      RW  bit0 enable; bit1 clear (write 1: zero timestamp, numbers, counters,
--                         and on the master send a SYNC; reads 0)
--   0x08 STATUS       RO  bit0 master (SW3), bit1 MMCM locked, bits 5..4 board id, bit8 enable,
--                         bit9 drops since clear, bit10 SYNC seen since clear (master: sent),
--                         bit11 HDMI TX hot plug (a receiver is connected)
--   0x0C INPUTS       RO  bits 3..0 switches, bits 11..8 buttons (raw, synchronized)
--   0x10 TRAIN_PERIOD RW  clocks of the shared clock between train triggers (default 1_250_000 = 10 ms)
--   0x14 TRIG_SRC     RW  trigger sources: bit0 buttons, bit1 Pmod JE1, bit2 pulser,
--                         bit3 HDMI (consumer) (default 0xB)
--   0x18 TRIG_COUNT   RO  triggers while enabled
--   0x1C EVT_COUNT    RO  events sent
--   0x20 DROP_COUNT   RO  triggers dropped
--   0x24 SOFT_TRIG    WO  write anything: one trigger
--   0x28 PULSE_PERIOD RW  clocks of the shared clock between pulser triggers (default 125_000 = 1 kHz)
--   0x2C FWD          RW  bit0 master: forward triggers over HDMI d1 (default 1)
entity zdaq_pl is
  generic (
    DEBOUNCE_TICK : positive := 125_000;     -- 1 ms at 125 MHz; small in simulation
    LOCK_RETRY    : positive := 1_000_000    -- 10 ms at 100 MHz; small in simulation
  );
  port (
    sysclk    : in  std_logic;                        -- 125 MHz, K17
    btn       : in  std_logic_vector(3 downto 0);
    sw        : in  std_logic_vector(3 downto 0);
    je_trig   : in  std_logic;                        -- Pmod JE1, hardware trigger
    led       : out std_logic_vector(3 downto 0);
    led6_r    : out std_logic;
    led6_g    : out std_logic;
    led6_b    : out std_logic;
    eth_rst_b : out std_logic;                        -- Ethernet PHY reset, must be high

    -- HDMI: TX to the next board, RX from the clock master
    hdmi_tx_clk_p : out std_logic;
    hdmi_tx_clk_n : out std_logic;
    hdmi_tx_p     : out std_logic_vector(1 downto 0);
    hdmi_tx_n     : out std_logic_vector(1 downto 0);
    hdmi_tx_hpd   : in  std_logic;
    hdmi_rx_clk_p : in  std_logic;
    hdmi_rx_clk_n : in  std_logic;
    hdmi_rx_p     : in  std_logic_vector(1 downto 0);
    hdmi_rx_n     : in  std_logic_vector(1 downto 0);
    hdmi_rx_hpd   : out std_logic;

    -- event stream, on the shared clock
    m_axis_aclk    : out std_logic;
    m_axis_aresetn : out std_logic;
    m_axis_tdata   : out std_logic_vector(31 downto 0);
    m_axis_tvalid  : out std_logic;
    m_axis_tready  : in  std_logic;
    m_axis_tlast   : out std_logic;

    -- registers, on FCLK0
    s_axi_aclk    : in  std_logic;
    s_axi_aresetn : in  std_logic;
    s_axi_awaddr  : in  std_logic_vector(5 downto 0);
    s_axi_awprot  : in  std_logic_vector(2 downto 0);
    s_axi_awvalid : in  std_logic;
    s_axi_awready : out std_logic;
    s_axi_wdata   : in  std_logic_vector(31 downto 0);
    s_axi_wstrb   : in  std_logic_vector(3 downto 0);
    s_axi_wvalid  : in  std_logic;
    s_axi_wready  : out std_logic;
    s_axi_bresp   : out std_logic_vector(1 downto 0);
    s_axi_bvalid  : out std_logic;
    s_axi_bready  : in  std_logic;
    s_axi_araddr  : in  std_logic_vector(5 downto 0);
    s_axi_arprot  : in  std_logic_vector(2 downto 0);
    s_axi_arvalid : in  std_logic;
    s_axi_arready : out std_logic;
    s_axi_rdata   : out std_logic_vector(31 downto 0);
    s_axi_rresp   : out std_logic_vector(1 downto 0);
    s_axi_rvalid  : out std_logic;
    s_axi_rready  : in  std_logic
  );
end entity;

architecture rtl of zdaq_pl is
  constant VERSION : std_logic_vector(31 downto 0) := x"5A440005";

  attribute X_INTERFACE_INFO : string;
  attribute X_INTERFACE_PARAMETER : string;
  attribute X_INTERFACE_INFO of m_axis_aclk : signal is "xilinx.com:signal:clock:1.0 m_axis_aclk CLK";
  attribute X_INTERFACE_PARAMETER of m_axis_aclk : signal is
    "ASSOCIATED_BUSIF m_axis, ASSOCIATED_RESET m_axis_aresetn, FREQ_HZ 125000000";
  attribute X_INTERFACE_INFO of m_axis_aresetn : signal is "xilinx.com:signal:reset:1.0 m_axis_aresetn RST";
  attribute X_INTERFACE_PARAMETER of m_axis_aresetn : signal is "POLARITY ACTIVE_LOW";
  attribute X_INTERFACE_INFO of s_axi_aclk : signal is "xilinx.com:signal:clock:1.0 s_axi_aclk CLK";
  attribute X_INTERFACE_PARAMETER of s_axi_aclk : signal is
    "ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET s_axi_aresetn";
  -- plain pins in the block design, not interfaces
  attribute X_INTERFACE_IGNORE : string;
  attribute X_INTERFACE_IGNORE of hdmi_tx_clk_p, hdmi_tx_clk_n, hdmi_tx_p, hdmi_tx_n,
    hdmi_rx_clk_p, hdmi_rx_clk_n, hdmi_rx_p, hdmi_rx_n, hdmi_tx_hpd, hdmi_rx_hpd : signal is "true";

  -- clock
  signal sysclk_i, sysclk_b, rx_clk_i, rx_clk_b, clkfb, clkfb_b, clk0, clk_ts, locked : std_logic;
  signal rst_ts, locked_n : std_logic;
  signal mmcm_rst : std_logic := '1';
  signal clkinsel : std_logic := '1';
  signal sel_want : std_logic := '1';

  -- shared-clock domain
  signal btn_db, sw_db : std_logic_vector(3 downto 0);
  signal master : std_logic;
  signal trig : std_logic;
  signal enable_ts, clear_ts, soft_ts, fwd_ts : std_logic;
  signal period_ts, pulse_ts : std_logic_vector(31 downto 0);
  signal src_ts : std_logic_vector(3 downto 0);
  signal trig_cnt, evt_cnt, drop_cnt : unsigned(31 downto 0);
  signal dropped : std_logic;
  signal sync_seen : std_logic := '0';
  signal flash : unsigned(22 downto 0) := (others => '0');    -- 50 ms trigger flash
  signal beat  : unsigned(26 downto 0) := (others => '0');

  -- HDMI data, shared clock
  signal tx_sync, tx_trig : std_logic := '0';                 -- toggles
  signal tx_clk_o, tx_d_o : std_logic;
  signal tx_q : std_logic_vector(1 downto 0);
  signal rx_i : std_logic_vector(1 downto 0);
  signal rx1, rx2, rx3 : std_logic_vector(1 downto 0) := (others => '0');
  signal rx_sync, rx_sync_d, rx_trig : std_logic := '0';     -- one-clock pulses
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of rx1, rx2 : signal is "TRUE";
  attribute IOB : string;
  attribute IOB of rx1 : signal is "TRUE";

  -- AXI domain
  signal awready, wready, bvalid, arready, rvalid : std_logic := '0';
  signal rdata : std_logic_vector(31 downto 0) := (others => '0');
  signal r_enable : std_logic := '0';
  signal r_period : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(1_250_000, 32));
  signal r_pulse  : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(125_000, 32));
  signal r_src    : std_logic_vector(3 downto 0) := "1011";
  signal r_fwd    : std_logic := '1';
  signal clear_pls, soft_pls : std_logic := '0';
  signal sw_a, btn_a : std_logic_vector(3 downto 0);
  signal st_ts, st_a : std_logic_vector(3 downto 0);   -- status from the ts domain
  signal locked_a, hpd_a : std_logic;
  signal trig_a, evt_a, drop_a : std_logic_vector(31 downto 0);
  signal rst_cnt  : unsigned(7 downto 0) := (others => '1');
  signal wait_cnt : natural range 0 to LOCK_RETRY := 0;
  signal beat_a   : unsigned(2 downto 0) := (others => '0');
begin
  eth_rst_b   <= '1';
  hdmi_rx_hpd <= '1';                 -- tell a source that we are here

  ---------------------------------------------------------------- clock
  -- both MMCM inputs through a BUFG: in switchover mode they must come from the same
  -- type of resource
  ibufg_i : IBUFG port map (I => sysclk, O => sysclk_i);
  bufg_sys : BUFG port map (I => sysclk_i, O => sysclk_b);
  ibufds_rx_clk : IBUFDS generic map (IOSTANDARD => "TMDS_33")
    port map (I => hdmi_rx_clk_p, IB => hdmi_rx_clk_n, O => rx_clk_i);
  bufg_rx : BUFG port map (I => rx_clk_i, O => rx_clk_b);

  mmcm_i : MMCME2_ADV
    generic map (
      BANDWIDTH       => "OPTIMIZED",
      CLKIN1_PERIOD   => 8.0,
      CLKIN2_PERIOD   => 8.0,
      DIVCLK_DIVIDE   => 1,
      CLKFBOUT_MULT_F => 8.0,        -- VCO 1000 MHz
      CLKOUT0_DIVIDE_F => 8.0        -- 125 MHz
    )
    port map (
      CLKIN1 => sysclk_b, CLKIN2 => rx_clk_b, CLKINSEL => clkinsel,
      CLKFBIN => clkfb_b, CLKFBOUT => clkfb, CLKOUT0 => clk0,
      LOCKED => locked, RST => mmcm_rst, PWRDWN => '0',
      DADDR => (others => '0'), DCLK => '0', DEN => '0', DI => (others => '0'), DWE => '0',
      PSCLK => '0', PSEN => '0', PSINCDEC => '0'
    );
  bufg_fb : BUFG port map (I => clkfb, O => clkfb_b);
  bufg_ts : BUFG port map (I => clk0,  O => clk_ts);

  rst_sync : xpm_cdc_async_rst
    generic map (DEST_SYNC_FF => 4, RST_ACTIVE_HIGH => 1)
    port map (src_arst => locked_n, dest_clk => clk_ts, dest_arst => rst_ts);
  locked_n <= not locked;

  m_axis_aclk    <= clk_ts;
  m_axis_aresetn <= not rst_ts;

  -- MMCM input select and reset, on the AXI clock (always running). SW3 is taken
  -- raw: a bouncing switch only gives a few more resets.
  process (s_axi_aclk)
  begin
    if rising_edge(s_axi_aclk) then
      if rst_cnt /= 0 then
        mmcm_rst <= '1';
      else
        mmcm_rst <= '0';
      end if;
      if sw_a(3) /= sel_want then
        sel_want <= sw_a(3);                    -- 1 = CLKIN1 = sysclk (master)
        rst_cnt  <= (others => '1');            -- ~2.5 us
        wait_cnt <= 0;
      elsif rst_cnt /= 0 then
        rst_cnt <= rst_cnt - 1;
        if rst_cnt = 128 then                   -- CLKINSEL may only change while RST is high
          clkinsel <= sel_want;
        end if;
      elsif locked_a = '1' then
        wait_cnt <= 0;
      elsif wait_cnt = LOCK_RETRY then
        rst_cnt  <= (others => '1');
        wait_cnt <= 0;
      else
        wait_cnt <= wait_cnt + 1;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------- shared-clock domain
  db_i : entity work.debounce
    generic map (N => 8, TICK => DEBOUNCE_TICK, STABLE => 8)
    port map (clk => clk_ts,
              din(3 downto 0) => btn, din(7 downto 4) => sw,
              dout(3 downto 0) => btn_db, dout(7 downto 4) => sw_db);
  master <= sw_db(3);

  tg_i : entity work.trig_gen
    port map (clk => clk_ts, rst => rst_ts, src_mask => src_ts,
              btn_single => btn_db(0), btn_train => btn_db(1), ext_in => je_trig,
              hdmi => rx_trig, soft => soft_ts,
              train_period => unsigned(period_ts), pulse_period => unsigned(pulse_ts), trig => trig);

  eg_i : entity work.evt_gen
    port map (clk => clk_ts, rst => rst_ts, clear => clear_ts, sync => rx_sync_d, enable => enable_ts,
              trig => trig, board_id => sw_db(1 downto 0),
              m_axis_tdata => m_axis_tdata, m_axis_tvalid => m_axis_tvalid,
              m_axis_tready => m_axis_tready, m_axis_tlast => m_axis_tlast,
              trig_count => trig_cnt, evt_count => evt_cnt, drop_count => drop_cnt,
              dropped => dropped);

  -- HDMI receive: 2 synchronizer stages (the first in the IOB), then toggle detect.
  -- rx_sync gets one more clock so that it reaches evt_gen with the same latency
  -- as rx_trig, which goes through trig_gen's output register.
  rx_buf : for i in 0 to 1 generate
    ibufds_rx : IBUFDS generic map (IOSTANDARD => "TMDS_33")
      port map (I => hdmi_rx_p(i), IB => hdmi_rx_n(i), O => rx_i(i));
  end generate;

  process (clk_ts)
  begin
    if rising_edge(clk_ts) then
      rx1 <= rx_i;  rx2 <= rx1;  rx3 <= rx2;
      if rst_ts = '1' or master = '1' then
        rx_sync <= '0';
        rx_trig <= '0';
      else
        rx_sync <= rx2(0) xor rx3(0);
        rx_trig <= rx2(1) xor rx3(1);
      end if;
      rx_sync_d <= rx_sync;

      -- transmit: the master sends its own SYNC and triggers, a consumer repeats
      if rst_ts = '1' then
        tx_sync <= '0';
        tx_trig <= '0';
      elsif master = '1' then
        if clear_ts = '1' then
          tx_sync <= not tx_sync;
        end if;
        if trig = '1' and fwd_ts = '1' then
          tx_trig <= not tx_trig;
        end if;
      else
        if rx_sync = '1' then
          tx_sync <= not tx_sync;
        end if;
        if rx_trig = '1' then
          tx_trig <= not tx_trig;
        end if;
      end if;

      if clear_ts = '1' then
        sync_seen <= master;
      elsif rx_sync_d = '1' then
        sync_seen <= '1';
      end if;
    end if;
  end process;

  -- HDMI transmit through ODDRs, so clock and data leave with the same timing
  tx_q <= tx_trig & tx_sync;
  oddr_clk : ODDR
    port map (C => clk_ts, CE => '1', D1 => '0', D2 => '1', R => '0', S => '0', Q => tx_clk_o);
  obufds_clk : OBUFDS generic map (IOSTANDARD => "TMDS_33")
    port map (I => tx_clk_o, O => hdmi_tx_clk_p, OB => hdmi_tx_clk_n);
  tx_buf : for i in 0 to 1 generate
    signal q : std_logic;
  begin
    oddr_d : ODDR
      port map (C => clk_ts, CE => '1', D1 => tx_q(i), D2 => tx_q(i), R => '0', S => '0', Q => q);
    obufds_d : OBUFDS generic map (IOSTANDARD => "TMDS_33")
      port map (I => q, O => hdmi_tx_p(i), OB => hdmi_tx_n(i));
  end generate;

  process (clk_ts)
  begin
    if rising_edge(clk_ts) then
      beat <= beat + 1;
      if trig = '1' then
        flash <= to_unsigned(6_250_000, flash'length);
      elsif flash /= 0 then
        flash <= flash - 1;
      end if;
    end if;
  end process;

  led(0) <= '1' when flash /= 0 else '0';
  led(1) <= enable_ts;
  led(2) <= dropped;
  led(3) <= beat(26);

  -- RGB on the AXI clock, so red still shows when the shared clock is missing;
  -- at 1/8 duty, full brightness is blinding
  process (s_axi_aclk)
  begin
    if rising_edge(s_axi_aclk) then
      beat_a <= beat_a + 1;
      led6_r <= (not locked_a) and beat_a(2) and beat_a(1) and beat_a(0);
      led6_b <= locked_a and sw_a(3) and beat_a(2) and beat_a(1) and beat_a(0);
      led6_g <= locked_a and not sw_a(3) and beat_a(2) and beat_a(1) and beat_a(0);
    end if;
  end process;

  ---------------------------------------------------------------- crossings
  -- AXI -> shared clock: quasi-static settings, and two pulses
  cdc_ctl : xpm_cdc_array_single
    generic map (WIDTH => 70, SRC_INPUT_REG => 1)
    port map (src_clk => s_axi_aclk, src_in(0) => r_enable, src_in(32 downto 1) => r_period,
              src_in(64 downto 33) => r_pulse, src_in(68 downto 65) => r_src, src_in(69) => r_fwd,
              dest_clk => clk_ts, dest_out(0) => enable_ts, dest_out(32 downto 1) => period_ts,
              dest_out(64 downto 33) => pulse_ts, dest_out(68 downto 65) => src_ts,
              dest_out(69) => fwd_ts);

  cdc_clear : xpm_cdc_pulse
    generic map (RST_USED => 0)
    port map (src_clk => s_axi_aclk, src_pulse => clear_pls, src_rst => '0',
              dest_clk => clk_ts, dest_pulse => clear_ts, dest_rst => '0');

  cdc_soft : xpm_cdc_pulse
    generic map (RST_USED => 0)
    port map (src_clk => s_axi_aclk, src_pulse => soft_pls, src_rst => '0',
              dest_clk => clk_ts, dest_pulse => soft_ts, dest_rst => '0');

  -- shared clock -> AXI: counters (gray coded), status bits, raw inputs
  cdc_trig : xpm_cdc_gray
    generic map (WIDTH => 32)
    port map (src_clk => clk_ts, src_in_bin => std_logic_vector(trig_cnt),
              dest_clk => s_axi_aclk, dest_out_bin => trig_a);
  cdc_evt : xpm_cdc_gray
    generic map (WIDTH => 32)
    port map (src_clk => clk_ts, src_in_bin => std_logic_vector(evt_cnt),
              dest_clk => s_axi_aclk, dest_out_bin => evt_a);
  cdc_drop : xpm_cdc_gray
    generic map (WIDTH => 32)
    port map (src_clk => clk_ts, src_in_bin => std_logic_vector(drop_cnt),
              dest_clk => s_axi_aclk, dest_out_bin => drop_a);

  st_ts <= sync_seen & dropped & enable_ts & '0';
  cdc_st : xpm_cdc_array_single
    generic map (WIDTH => 4, SRC_INPUT_REG => 0)
    port map (src_clk => clk_ts, src_in => st_ts, dest_clk => s_axi_aclk, dest_out => st_a);

  -- LOCKED, switches, buttons and hot plug come straight from asynchronous sources
  cdc_raw : xpm_cdc_array_single
    generic map (WIDTH => 10, SRC_INPUT_REG => 0)
    port map (src_clk => '0', src_in(0) => locked, src_in(4 downto 1) => sw,
              src_in(8 downto 5) => btn, src_in(9) => hdmi_tx_hpd, dest_clk => s_axi_aclk,
              dest_out(0) => locked_a, dest_out(4 downto 1) => sw_a, dest_out(8 downto 5) => btn_a,
              dest_out(9) => hpd_a);

  ---------------------------------------------------------------- AXI-Lite registers
  -- One write and one read at a time; the address is taken when both AW and W are valid.
  process (s_axi_aclk)
    variable a : natural;
  begin
    if rising_edge(s_axi_aclk) then
      clear_pls <= '0';
      soft_pls  <= '0';
      if s_axi_aresetn = '0' then
        awready  <= '0';
        wready   <= '0';
        bvalid   <= '0';
        r_enable <= '0';
        r_period <= std_logic_vector(to_unsigned(1_250_000, 32));
        r_pulse  <= std_logic_vector(to_unsigned(125_000, 32));
        r_src    <= "1011";
        r_fwd    <= '1';
      else
        if awready = '0' and s_axi_awvalid = '1' and s_axi_wvalid = '1' and bvalid = '0' then
          awready <= '1';
          wready  <= '1';
        elsif awready = '1' then                     -- handshake happens in this cycle
          awready <= '0';
          wready  <= '0';
          bvalid  <= '1';
          a := to_integer(unsigned(s_axi_awaddr(5 downto 2)));
          case a is
            when 1 =>
              r_enable  <= s_axi_wdata(0);
              clear_pls <= s_axi_wdata(1);
            when 4 => r_period <= s_axi_wdata;
            when 5 => r_src    <= s_axi_wdata(3 downto 0);
            when 10 => r_pulse <= s_axi_wdata;
            when 11 => r_fwd   <= s_axi_wdata(0);
            when 9 => soft_pls <= '1';
            when others => null;
          end case;
        end if;
        if bvalid = '1' and s_axi_bready = '1' then
          bvalid <= '0';
        end if;
      end if;
    end if;
  end process;

  process (s_axi_aclk)
    variable a : natural;
  begin
    if rising_edge(s_axi_aclk) then
      if s_axi_aresetn = '0' then
        arready <= '0';
        rvalid  <= '0';
      else
        if arready = '0' and s_axi_arvalid = '1' and rvalid = '0' then
          arready <= '1';
        elsif arready = '1' then
          arready <= '0';
          rvalid  <= '1';
          a := to_integer(unsigned(s_axi_araddr(5 downto 2)));
          case a is
            when 0 => rdata <= VERSION;
            when 1 => rdata <= (0 => r_enable, others => '0');
            when 2 => rdata <= (0 => sw_a(3), 1 => locked_a, 5 => sw_a(1), 4 => sw_a(0),
                                8 => st_a(1), 9 => st_a(2), 10 => st_a(3), 11 => hpd_a,
                                others => '0');
            when 3 => rdata <= x"00000" & btn_a & x"0" & sw_a;
            when 4 => rdata <= r_period;
            when 5 => rdata <= x"0000000" & r_src;
            when 10 => rdata <= r_pulse;
            when 11 => rdata <= (0 => r_fwd, others => '0');
            when 6 => rdata <= trig_a;
            when 7 => rdata <= evt_a;
            when 8 => rdata <= drop_a;
            when others => rdata <= (others => '0');
          end case;
        end if;
        if rvalid = '1' and s_axi_rready = '1' then
          rvalid <= '0';
        end if;
      end if;
    end if;
  end process;

  s_axi_awready <= awready;
  s_axi_wready  <= wready;
  s_axi_bresp   <= "00";
  s_axi_bvalid  <= bvalid;
  s_axi_arready <= arready;
  s_axi_rdata   <= rdata;
  s_axi_rresp   <= "00";
  s_axi_rvalid  <= rvalid;
end architecture;
