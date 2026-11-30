"""Pin-level SDHC model and full playback tests (RTL and gate level).

The model drives MISO after falling SCK, receives MOSI at rising SCK,
checks command packets and CS boundaries, and supplies real 512-byte blocks.
It does not depend on RTL hierarchy or shortened design timers.
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer, ValueChange
from cocotb.utils import get_sim_time

FIRST = 2048
FRAME0 = bytes(b for y in range(12) for b in ((0x81, 0x42) if y % 2 == 0 else (0x18, 0x24)))
FRAME1 = bytes(b ^ 0xff for b in FRAME0)
FRAME_CLOCKS = 800 * 525


class SDCard:
    def __init__(self, dut, reject_cmd8=False):
        self.dut = dut
        self.reject_cmd8 = reject_cmd8
        self.commands = []
        self.reads = []
        self.init_step = 0
        self.acmd41_count = 0
        self.failed_read = False
        self.error_seen = False
        self.startup_clocks = 0
        self.trailing_clocks = 0
        self.first_clock = None
        self.start_time = None

    def reply(self, packet):
        cmd = packet[0] & 0x3f
        arg = int.from_bytes(bytes(packet[1:5]), 'big')
        assert packet[0] == (0x40 | cmd)
        assert packet[5] == {0: 0x95, 8: 0x87}.get(cmd, 0x01)
        self.commands.append((cmd, arg))
        # One 0xff response-latency byte, then R1 and any extra bytes.
        if self.init_step == 0:
            assert (cmd, arg) == (0, 0)
            if not self.reject_cmd8 and self.commands.count((0, 0)) == 1:
                return [0xff] * 9  # first CMD0 attempt times out
            self.init_step = 1
            return [0xff, 0x01]
        if self.init_step == 1:
            assert (cmd, arg) == (8, 0x1aa)
            self.init_step = 2
            if self.reject_cmd8:
                return [0xff, 0x05]
            return [0xff, 0x01, 0, 0, 1, 0xaa]
        if self.init_step == 2:
            assert (cmd, arg) == (55, 0)
            self.init_step = 3
            return [0xff, 0x01]
        if self.init_step == 3:
            assert (cmd, arg) == (41, 0x40000000)
            self.acmd41_count += 1
            if self.acmd41_count == 1:
                self.init_step = 2
                return [0xff, 0x01]
            self.init_step = 4
            return [0xff, 0x00]
        if self.init_step == 4:
            assert (cmd, arg) == (58, 0)
            self.init_step = 5
            return [0xff, 0x00, 0xc0, 0xff, 0x80, 0x00]
        assert cmd == 17, f'Unexpected command {cmd}'
        # Exact first four commands are also checked by the test.
        if len(self.reads) < 4:
            assert arg == [FIRST, FIRST+1, FIRST+1, FIRST][len(self.reads)], f'Unexpected LBA {arg}'
        self.reads.append(arg)
        # Inject one data-error token on the second image; it must retry same LBA.
        if arg == FIRST+1 and not self.failed_read:
            self.failed_read = True
            return [0xff, 0, 0xff, 0x0b]
        pixels = FRAME0 if arg == FIRST else FRAME1
        marker = 0xa0 if arg == FIRST else 0xa1
        payload = pixels + bytes([marker]) + bytes(512-25)
        assert len(payload) == 512
        return [0xff, 0, 0xff, 0xff, 0xfe, *payload, 0x12, 0x34]

    async def run(self):
        dut = self.dut
        prev_cs, prev_sck = 1, 0
        bits, assembled, selected = 0, 0, []
        outgoing = [0xff]*6
        last_rise = last_fall = None
        dut.uio_in.value = 4
        while True:
            # Wait for external pin transitions, not every 25 MHz clock.
            await ValueChange(dut.uio_out)
            await Timer(10, unit='ns')  # gate-level pin settling
            pins = int(dut.uio_out.value)
            self.error_seen |= bool(pins & 0x80)
            cs, sck, mosi = pins & 1, (pins >> 3) & 1, (pins >> 1) & 1
            now = float(get_sim_time(unit='ns'))
            if cs != prev_cs:
                assert not sck and not prev_sck, 'CS changed while SCK high'
                if not cs:
                    if not self.commands:
                        assert self.startup_clocks == 80, 'Wrong startup clocks'
                    else:
                        assert self.trailing_clocks == 8, 'Missing deselected trailing clocks'
                    bits, assembled, selected = 0, 0, []
                    outgoing = [0xff]*6
                    self.trailing_clocks = 0
                    dut.uio_in.value = 4
                else:
                    assert bits % 8 == 0, 'CS released mid-byte'
                    assert len(selected) == len(outgoing), (selected[:6], len(selected), len(outgoing))
                    dut.uio_in.value = 4
            if sck and not prev_sck:
                if self.first_clock is None:
                    self.first_clock = now
                    assert now - self.start_time >= 1_000_000, 'Power delay too short'
                if last_fall is not None:
                    assert now - last_fall >= 1200, 'SPI low phase too short'
                last_rise = now
                if cs:
                    assert mosi == 1
                    if not self.commands:
                        self.startup_clocks += 1
                    else:
                        self.trailing_clocks += 1
                else:
                    assembled = (assembled << 1) | mosi
                    bits += 1
                    if bits % 8 == 0:
                        selected.append(assembled)
                        if len(selected) == 6:
                            outgoing += self.reply(selected)
                        elif len(selected) > 6:
                            assert assembled == 0xff, 'Expected dummy MOSI byte'
                        assembled = 0
            if not sck and prev_sck:
                assert last_rise is not None and now - last_rise >= 1200, 'SPI high phase too short'
                last_fall = now
                if not cs:
                    byte, offset = divmod(bits, 8)
                    val = outgoing[byte] if byte < len(outgoing) else 0xff
                    dut.uio_in.value = ((val >> (7-offset)) & 1) << 2
            prev_cs, prev_sck = cs, sck


async def reset(dut):
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 4
    dut.rst_n.value = 0
    dut.clk.value = 0
    cocotb.start_soon(Clock(dut.clk, 40, unit='ns').start())
    await ClockCycles(dut.clk, 5)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    await Timer(5, unit='ns')
    assert int(dut.uio_oe.value) == 0xeb
    assert int(dut.uio_out.value) & 0x0b == 3
    assert int(dut.uo_out.value) == 0x88  # black until first valid image


def expected_pixel(frame, x, y):
    sync = (int(not 656 <= x < 752) << 7) | (int(not 490 <= y < 492) << 3)
    if frame is None or x >= 640 or y >= 480:
        return sync
    px, py = x//40, y//40
    bit = (frame[py*2 + px//8] >> (7-px%8)) & 1
    return sync | (0x77 if bit else 0)


@cocotb.test()
async def sdhc_playback(dut):
    await reset(dut)
    model = SDCard(dut)
    model.start_time = float(get_sim_time(unit='ns'))
    task = cocotb.start_soon(model.run())
    # First frame is loaded before the first VGA boundary. The second image
    # must wait exactly 5 complete refreshes. Include all source pixels and
    # several scale edges; frame 0 must stay black, frame 5 must still be A.
    points = []
    for fr, expected in ((0, None), (1, FRAME0), (5, FRAME0), (6, FRAME1)):
        coords = {(0, 0), (39, 39), (40, 40), (319, 0), (320, 0),
                  (639, 479), (640, 479), (656, 100), (0, 490)}
        if fr in (1, 6):
            coords.update((x*40, y*40) for y in range(12) for x in range(16))
            coords.update((x*40+39, y*40+39) for y in range(12) for x in range(16))
        for x, y in coords:
            points.append((fr*FRAME_CLOCKS + y*800 + x, x, y, expected))
    now = 0
    try:
        for index, x, y, frame in sorted(points, key=lambda p: p[0]):
            if index != now:
                await ClockCycles(dut.clk, index-now)
                await FallingEdge(dut.clk)
                await Timer(5, unit='ns')
            now = index
            got = int(dut.uo_out.value)
            exp = expected_pixel(frame, x, y)
            assert got == exp, f'At frame {index//FRAME_CLOCKS}, ({x},{y}): got {got:02x}, expected {exp:02x}'
            assert bool(int(dut.uio_out.value) & 0x40) == (frame is not None)
        assert model.commands[:8] == [(0,0),(0,0),(8,0x1aa),(55,0),(41,0x40000000),(55,0),(41,0x40000000),(58,0)]
        assert model.reads[:4] == [FIRST,FIRST+1,FIRST+1,FIRST], model.reads
        assert model.failed_read and model.error_seen
        assert not (int(dut.uio_out.value) & 0x80), 'Read retry did not clear error'
    finally:
        task.cancel()


@cocotb.test()
async def unsupported_card(dut):
    await reset(dut)
    model = SDCard(dut, reject_cmd8=True)
    model.start_time = float(get_sim_time(unit='ns'))
    task = cocotb.start_soon(model.run())
    try:
        await ClockCycles(dut.clk, 60000)  # 2.4 ms, enough for CMD0 and CMD8
        await FallingEdge(dut.clk)
        await Timer(5, unit='ns')
        assert model.commands == [(0,0),(8,0x1aa)]
        assert int(dut.uio_out.value) == 0x83  # error, CS/MOSI high, idle
        assert model.trailing_clocks == 8
        assert int(dut.uo_out.value) & 0x77 == 0  # no image committed
    finally:
        task.cancel()
