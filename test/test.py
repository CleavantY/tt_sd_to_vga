"""Cocotb boundary checks for one complete 640x480 VGA scan.

Works with the normal Tiny Tapeout RTL and gate-level test flows:
no access to internal counter registers is required.
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer

H_TOTAL = 800
V_TOTAL = 525


def expected_vga(x, y):
    """Reference model, independent of DUT internal signal names."""
    hsync_n = not (656 <= x < 752)
    vsync_n = not (490 <= y < 492)
    white = (160 <= x < 480) and (120 <= y < 360)
    # [7]HS, [6:4] B0/G0/R0, [3]VS, [2:0] B1/G1/R1
    return ((int(hsync_n) << 7) |
            (int(white) << 6) | (int(white) << 5) | (int(white) << 4) |
            (int(vsync_n) << 3) |
            (int(white) << 2) | (int(white) << 1) | int(white))


@cocotb.test()
async def vga_timing_and_pattern(dut):
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    dut.clk.value = 0

    cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())  # 25 MHz
    await ClockCycles(dut.clk, 5)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    await Timer(1, unit="ns")

    # The time immediately after reset is coordinate (0,0).
    # Advance to checkpoints, including ALL four edges of both sync pulses,
    # corners of the white rectangle, blanking and frame rollover.
    points = {
        (0, 0), (159, 120), (160, 119), (160, 120),
        (479, 120), (480, 120), (160, 359), (160, 360),
        (479, 359), (480, 359), (639, 120), (640, 120),
        (655, 0), (656, 0), (751, 0), (752, 0), (799, 0),
        (0, 1), (655, 120), (656, 120), (751, 120), (752, 120),
        (0, 479), (0, 480), (0, 489), (0, 490),
        (0, 491), (0, 492), (0, 524),
    }

    # Linear time index includes an extra full-frame point to check wrap.
    indices = sorted((y * H_TOTAL + x, x, y) for x, y in points)
    indices.append((H_TOTAL * V_TOTAL, 0, 0))
    current_index = 0

    for index, x, y in indices:
        cycles = index - current_index
        if cycles:
            await ClockCycles(dut.clk, cycles)
            # Gate-level cells use unit delays; HSYNC may need several
            # nanoseconds to propagate from the counter flops.
            # Sample ~25 ns after the last rising edge, safely before
            # the next rising edge at 40 ns.
            await FallingEdge(dut.clk)
            await Timer(5, unit="ns")
        current_index = index

        actual = int(dut.uo_out.value)
        expected = expected_vga(x, y)
        assert actual == expected, (
            f"At (x={x}, y={y}) expected 0x{expected:02x}, got 0x{actual:02x}"
        )
        assert int(dut.uio_oe.value) == 0x6B, "SPI IO direction mask is wrong"
        assert int(dut.uio_out.value) == 0x03, "SPI must be idle (CS high, SCK low)"

    dut._log.info("VGA sync edges, active area, test pattern and frame wrap PASS")


# @cocotb.test()
# async def spi_byte_mode0_full_duplex(dut):
#     """External-pin-only test. Also works against the GL netlist.

#     Master sends 0xA5 over MOSI, SPI slave sends 0x3C over MISO.
#     We check eight rising SCK sample edges, CS, done, and RX byte.
#     SPI operates at 6.25 MHz when system clock is 25 MHz.
#     """
#     tx = 0xA5
#     rx = 0x3C
#     DEBUG = 0x80  # uio_in[7] selects RX-byte debug output on VGA pins

#     dut.ena.value = 1
#     dut.ui_in.value = tx
#     dut.uio_in.value = DEBUG | (((rx >> 7) & 1) << 2)
#     dut.rst_n.value = 0
#     dut.clk.value = 0
#     cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())

#     await ClockCycles(dut.clk, 5)
#     await FallingEdge(dut.clk)
#     dut.rst_n.value = 1
#     # Allow the reset outputs to settle in RTL and gate-level simulation.
#     await Timer(5, unit="ns")
#     assert int(dut.uio_oe.value) == 0x6B # 0110 1001
#     assert (int(dut.uio_out.value) & 1) == 1, "CS must be high at idle"

#     # uio_in[4] is a 1-cycle start pulse. Keep the first MISO bit stable.
#     dut.uio_in.value = DEBUG | 0x10 | (((rx >> 7) & 1) << 2)
#     await ClockCycles(dut.clk, 1)
#     await FallingEdge(dut.clk)
#     dut.uio_in.value = DEBUG | (((rx >> 7) & 1) << 2)

#     prev_sck = 0
#     sampled = 0
#     fell = 0
#     last_rising_cycle = None
#     saw_done = False

#     # At each system clock falling edge, sample 5 ns later.
#     # This is 25 ns after the preceding posedge: avoids the same
#     # gate-level propagation race as our earlier HSYNC test.
#     for cycle in range(90):
#         await FallingEdge(dut.clk)
#         await Timer(5, unit="ns")
#         pins = int(dut.uio_out.value)
#         sck = (pins >> 3) & 1
#         mosi = (pins >> 1) & 1
#         cs_n = pins & 1
#         busy = (pins >> 5) & 1
#         done = (pins >> 6) & 1

#         if sck and not prev_sck:
#             if last_rising_cycle is not None:
#                 assert cycle - last_rising_cycle == 4, (
#                     "SCK period must be four 25 MHz clocks (6.25 MHz)"
#                 )
#             last_rising_cycle = cycle
#             assert busy == 1 and cs_n == 0, "Chip select lost during transfer"
#             assert sampled < 8, "Unexpected extra SCK rising edge"
#             bit = (tx >> (7 - sampled)) & 1
#             assert mosi == bit, (
#                 f"MOSI bit {sampled}: expected {bit}, got {mosi}"
#             )
#             sampled += 1

#         if not sck and prev_sck:
#             fell += 1
#             # In SPI mode 0 the slave changes MISO after SCK falls,
#             # leaving it stable before the NEXT rising edge.
#             if sampled < 8:
#                 next_miso = (rx >> (7 - sampled)) & 1
#                 dut.uio_in.value = DEBUG | (next_miso << 2)

#         prev_sck = sck
#         if done:
#             assert sampled == 8 and fell == 8, (
#                 f"Only {sampled} rising / {fell} falling edges"
#             )
#             assert busy == 0 and cs_n == 1 and sck == 0
#             # Debug mode puts RX data on the eight uo_out pins.
#             got = int(dut.uo_out.value)
#             assert got == rx, f"RX expected 0x{rx:02x}, got 0x{got:02x}"
#             saw_done = True
#             break

#     assert saw_done, "SPI engine never generated done"
#     dut._log.info("SPI mode-0 byte exchange: MOSI A5 / MISO 3C PASS")
