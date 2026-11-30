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
    dut.ui_in.value = 1
    dut.uio_in.value = 4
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
        assert int(dut.uio_oe.value) == 0xEB, "SPI IO direction mask is wrong"


    dut._log.info("VGA sync edges, active area, test pattern and frame wrap PASS")


