# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
"""What cdc_check.py may assume about croc_pcie_soc. Anything the design does
beyond this is a violation. Register names match both the RTL and the
netlist (synthesis renames some registers to the port they drive)."""
import re

TOP = 'croc_pcie_soc'
MIN_STAGES = 2

# ---- clocks: the three clock pins, asynchronous to each other
CLOCKS = {'clk_i': 'sys', 'jtag_tck_i': 'jtag', 'ref_clk_i': 'ref'}
# clocks made by a register: (register, domain, note)
DIVIDED = [
    (r'i_user\.i_pclk_gen\.\w*pclk\w*_reg', 'sys', 'the APB clock clk_apb = clk_i / 6, synchronous to clk_i'),
]
STATIC = {'testmode_i': 0}           # functional mode

# ---- ports: the domain an input is launched in, or 'async'
BIT = r'(_\d+_)?'                    # the netlist's ports are single bits
INPUTS = [
    (r'pcie_\w+_i' + BIT, 'sys'),    # the PCIe link side runs on clk_i
    (r'jtag_t(di|ms)_i', 'jtag'),
    (r'uart_rx_i|gpio_i' + BIT, 'async'),
    (r'rst_ni|jtag_trst_ni', 'async'),
]
OUTPUTS = [
    (r'jtag_tdo_o', 'jtag'),
    (r'(status|uart_tx|gpio|gpio_out_en|pcie_\w+)_o' + BIT, 'sys'),
]

# ---- SRAM macros
MACRO_RE = re.compile(r'RM_IHPSG13_1P_\w+')
MACRO_CLK = r'A_CLK'
MACRO_OUT = ('A_DOUT',)

# ---- buses with a synchronized qualifier (all in Croc's dmi_cdc)
# regs    name: (register, RTL reset value)
# req     launched together with the bus; synced: the end of its synchronizer
# ack     (register names `ack`, `ack_src`) the acknowledge as the sender sees
#         it, and the receiver's register it comes from
# qual    1 = the capturing side may look at the bus
# change  when the launching registers may change (<reg>_n: next value)
# enter   (must be impossible) the capturing side starts to look at the bus
#         without the synchronized request
# never   register states that exist only right after reset
CDC = r'i_croc\.i_dmi_jtag\.i_dmi_cdc\.'
BUSES = []
for ch, what in (('req', 'DMI request'), ('resp', 'DMI response')):
    base = CDC + rf'i_cdc_{ch}\.'
    # cdc_2phase_clearable: a request toggles; the receiver takes the data in
    # the cycle it sees the toggle; the sender waits for the acknowledge
    BUSES.append(dict(
        name=f'{what} data (2-phase)',
        src=base + r'i_src\.(data_src_q_\d+__|async_data_o\[\d+\]_)reg',
        regs=dict(req=(base + r'i_src\.(req_src_q|async_req_o)_reg', 0),
                  ack=(base + r'i_src\.i_sync\.(reg_q_2_|serial_o)_reg', 0),
                  ack_src=(base + r'i_dst\.(ack_dst_q|async_ack_o)_reg', 0),
                  sync=(base + r'i_dst\.i_sync\.(reg_q_2_|serial_o)_reg', 0),
                  sync_q=(base + r'i_dst\.req_synced_q1_reg', 0)),
        req='req', synced='sync',
        qual='(xor {sync} {sync_q})',
        change='(and (xor {req} {req_n}) (= {req} {ack}))'))
    # cdc_reset_ctrlr: each half sends its clear phase to the other one with a
    # 4-phase handshake; the receiver reads the phase while the request is up
    ctl = base + r'i_cdc_reset_ctrlr\.i_cdc_reset_ctrlr_half_{}\.i_state_transition_cdc_{}\.'
    for a, b in (('a', 'b'), ('b', 'a')):
        s, d = ctl.format(a, 'src'), ctl.format(b, 'dst')
        BUSES.append(dict(
            name=f'{what} channel, clear phase half {a} -> {b} (4-phase)',
            src=s + r'(data_src_q_\d+__|async_data_o\[\d+\]_)reg',
            regs=dict(req=(s + r'(req_src_q|async_req_o)_reg', 1),
                      st0=(s + r'state_q_0__reg', 0), st1=(s + r'state_q_1__reg', 0),
                      ack=(s + r'i_sync\.(reg_q_1_|serial_o)_reg', 0),
                      ack_src=(d + r'(ack_dst_q|async_ack_o)_reg', 0),
                      sync=(d + r'i_sync\.(reg_q_1_|serial_o)_reg', 0),
                      dst0=(d + r'state_q_0__reg', 0), dst1=(d + r'state_q_1__reg', 0)),
            req='req', synced='sync',
            # state 1 = WAIT_DOWNSTREAM_ACK: not acknowledged yet, so the
            # sender still holds the phase
            qual='(or {sync} (and {dst0} (not {dst1})))',
            enter='(and {dst0_n} (not {dst1_n}) (not (and {dst0} (not {dst1}))) (not {sync}))',
            change='(and (not {st0}) (not {st1}) (not {req}) {req_n})',
            never='(and (not {st0}) (not {st1}) {req})',
            async_reset='the reset of the sending side sets the phase at once. Harmless when no clear sequence '
                        'is running; a second reset within one is a known residual risk '
                        '(docs/verification/cdc_methodology.md)'))

# ---- synchronized signals that meet in one cone: why the skew between them
# (one cycle either way) does no harm
CONVERGE = [
    (CDC + r'.*',
     'clear sequence and data handshake of dmi_cdc: the clear phases go in lock step, '
     'and a channel is isolated on both sides before it is cleared'),
]

# ---- resets
RST_SYNC = r'i_rstgen\.i_rstgen_bypass\.(synch_regs_q_3_|\w+)_reg'
TCK = r'i_croc\.i_dmi_jtag\.'
RESETS = [
    dict(dom='sys', src=RST_SYNC, sync=True),
    dict(dom='sys', src=r'rst_ni', only=r'i_rstgen\.i_rstgen_bypass\.\w+_reg',
         why='the reset synchronizer itself'),
    dict(dom='jtag', src=r'jtag_trst_ni',
         why='IEEE 1149.1 test reset: the probe holds TMS at 1 while it releases TRST',
         release={'jtag_tms_i': 1}, may_change=[
             (CDC + r'.*\.i_sync\.reg_q_0__reg',
              'first stage of a synchronizer: made for a violated setup or hold time'),
             (CDC + r'.*\.i_state_transition_cdc_src\.state_q_0__reg',
              'one bit; if it is late, the sender starts to wait for the acknowledge one TCK cycle later; the '
              'first clear phase is on the wires already, request and phase reset to it'),
             (CDC + r'i_cdc_(req|resp)\.s_(src|dst)_isolate_ack_q_reg',
              'one bit; if it is late, the clear sequence waits one TCK cycle more'),
             (TCK + r'(i_dmi_jtag_tap\.)?td_o_reg', 'the TDO pin: not read in Test-Logic-Reset'),
         ]),
]

# ---- registers cdc_check.py breaks on purpose (--self-test)
SELF_TEST = dict(
    gpio0=r'i_croc\.i_gpio\.gen_gpios\[3\]\.i_sync\.reg_q_0__reg',
    gpio1=r'i_croc\.i_gpio\.gen_gpios\[3\]\.i_sync\.(reg_q_1_|serial_o)_reg',
    uart0=r'i_croc\.i_uart\.i_uart_rx\.i_sync\.reg_q_0__reg',
    uart1=r'i_croc\.i_uart\.i_uart_rx\.i_sync\.(reg_q_1_|serial_o)_reg',
    req0=CDC + r'i_cdc_req\.i_dst\.i_sync\.reg_q_0__reg',
    ack_src_jtg=TCK + r'state_q_0__reg',
    ack_src=TCK + r'state_q_0__reg',
    victim_sys=r'i_croc\.i_gpio\.gen_gpios\[3\]\.serial_q_reg',   # not on a crossing, few readers
    data_dst=CDC + r'i_cdc_req\.i_dst\.data_(dst_q_5__|o\[5\]_)reg',
    data_src=CDC + r'i_cdc_req\.i_src\.(data_src_q_5__|async_data_o\[5\]_)reg',
    ack0=CDC + r'i_cdc_req\.i_src\.i_sync\.reg_q_0__reg',
    req_src=CDC + r'i_cdc_req\.i_src\.(req_src_q|async_req_o)_reg',
    pclk=r'i_user\.i_pclk_gen\.\w*pclk\w*_reg',
    port='status_o',
    rst0=r'i_rstgen\.i_rstgen_bypass\.synch_regs_q_0__reg',
)
