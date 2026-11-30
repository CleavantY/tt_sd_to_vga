"""Pin-only CMD0 tests for both RTL and unit-delay gate simulation."""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer


async def exercise_cmd0(dut, delay_bytes, r1):
    """Scripted SPI slave. r1=None simulates no response."""
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0x04  # pull-up model: MISO high
    dut.rst_n.value = 0
    dut.clk.value = 0
    cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())
    await ClockCycles(dut.clk, 5)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    await Timer(5, unit="ns")
    assert int(dut.uio_oe.value) == 0x6B
    assert int(dut.uio_out.value) == 0x03
    dut.uio_in.value = 0x14  # manual start + MISO high

    command = [0x40, 0, 0, 0, 0, 0x95]
    polls = 9 if r1 is None else delay_bytes + 1
    expected_selected = command + [0xff] * polls
    slave_bytes = [0xff] * (6 + delay_bytes)
    if r1 is not None:
        slave_bytes.append(r1)

    def next_miso(bit_index):
        byte_idx, offset = divmod(bit_index, 8)
        val = slave_bytes[byte_idx] if byte_idx < len(slave_bytes) else 0xff
        return (val >> (7 - offset)) & 1

    prev_sck, prev_cs = 0, 1
    last_rise = None
    last_fall = None
    pre_edges = tail_edges = selected_bits = 0
    selected_bytes = []
    assembled = 0
    selected_once = released = saw_busy = False

    for cycle in range(50000):
        await FallingEdge(dut.clk)
        await Timer(5, unit="ns")
        pins = int(dut.uio_out.value)
        cs, mosi, sck = pins & 1, (pins >> 1) & 1, (pins >> 3) & 1
        busy, done = (pins >> 5) & 1, (pins >> 6) & 1
        if busy:
            saw_busy = True
        if cycle == 7:
            dut.uio_in.value = 0x04  # release start after ample sync time
        if cs != prev_cs:
            assert sck == 0 and prev_sck == 0, "CS changed during SCK high"
            if cs == 0:
                assert not selected_once and pre_edges == 80
                selected_once = True
            else:
                assert selected_once and not released
                assert selected_bits == len(expected_selected) * 8
                released = True
                dut.uio_in.value = 0x04
        if sck and not prev_sck:
            assert busy and not done
            if last_fall is not None:
                assert cycle - last_fall >= 32, "SCK low phase too short"
            if last_rise is not None and (pre_edges + tail_edges + selected_bits) % 8:
                assert cycle - last_rise == 64, "Wrong intra-byte SCK period"
            last_rise = cycle
            if cs:
                assert mosi == 1
                if not selected_once:
                    if pre_edges == 0:
                        assert cycle >= 25000, "Power-up delay too short"
                    pre_edges += 1
                else:
                    assert released
                    tail_edges += 1
            else:
                assembled = (assembled << 1) | mosi
                selected_bits += 1
                if selected_bits % 8 == 0:
                    selected_bytes.append(assembled)
                    assert len(selected_bytes) <= len(expected_selected)
                    assert assembled == expected_selected[len(selected_bytes)-1]
                    assembled = 0
        if not sck and prev_sck:
            assert cycle - last_rise == 32, "Wrong SCK high phase"
            last_fall = cycle
            if not cs:
                dut.uio_in.value = next_miso(selected_bits) << 2
        prev_cs, prev_sck = cs, sck
        if done:
            assert saw_busy and not busy and cs == 1 and sck == 0
            assert pre_edges == 80 and tail_edges == 8
            assert selected_once and released
            assert selected_bytes == expected_selected
            dut.uio_in.value = 0x84  # select stored R1 only after transaction
            await Timer(10, unit="ns")
            expected_r1 = 0xff if r1 is None else r1
            assert int(dut.uo_out.value) == expected_r1
            for _ in range(8):
                await FallingEdge(dut.clk)
                await Timer(5, unit="ns")
                assert int(dut.uio_out.value) == 0x43  # sticky done, idle bus
            return
    assert False, "CMD0 did not complete within 50,000 system clocks"


@cocotb.test()
async def cmd0_success(dut):
    await exercise_cmd0(dut, delay_bytes=2, r1=0x01)


@cocotb.test()
async def cmd0_latest_response(dut):
    await exercise_cmd0(dut, delay_bytes=8, r1=0x01)


@cocotb.test()
async def cmd0_no_response(dut):
    await exercise_cmd0(dut, delay_bytes=0, r1=None)


@cocotb.test()
async def cmd0_error_response(dut):
    await exercise_cmd0(dut, delay_bytes=1, r1=0x05)
