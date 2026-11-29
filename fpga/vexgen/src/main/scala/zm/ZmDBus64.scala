package zm

// --double (RV32D, PEREGRINE only): FpuPlugin's fld/fsd move 64 bits through the D$, so the D$ is
// built 64 bits wide on both sides (DataCacheConfig: the register-file word must fit a memory word).
// The SoC around ZIGGY is 32-bit Wishbone (the posted-store bridge, the prefetch refill path, the video
// snoop, the IO fence, ZMCycles: soc/zm_board_mem.py), so this bridge turns the 64-bit D$ bus back into
// the 32-bit Wishbone that DataCacheMemBus.toWishbone gives a 32-bit D$, beat for beat:
//   - a line refill is the same 8-beat burst (CTI 010 ... 111, the address counting the line's words);
//     two 32-bit beats make one 64-bit response, the second beat's clock, as the 32-bit D$ hears its last;
//   - a store or uncached load of 1, 2 or 4 bytes is ONE beat at its own word (address bit 2 picks the
//     lane), so an IO register's neighbour is never touched;
//   - an 8-byte access (fld/fsd) is two classic beats, the low word first, CYC held between them.
// An uncached single-beat read answers its word in both lanes; the D$ takes the lane its address names.
// `brk` (tests/test_f64.py's ZM_RTL_BREAK mutants only, vexgen `brk=<name>`): "" is the bridge; a name
// breaks one rule (wide_one_beat, halves_swapped, io_both_words), and the tests must catch it.

import spinal.core._
import spinal.lib._
import spinal.lib.bus.wishbone.Wishbone
import vexriscv.ip.DataCacheMemBus

object ZmDBus64 {
  def toWishbone32(mem: DataCacheMemBus, brk: String = ""): Wishbone = new Area {
    val p = mem.p
    assert(p.memDataWidth == 64 && p.cpuDataWidth == 64 && p.bytePerLine == 32, "ZmDBus64: a 64-bit D$, 32-byte lines")
    val bus = Wishbone(p.getWishboneConfig().copy(addressWidth = 30, dataWidth = 32, selWidth = 4))
    val cmd = mem.cmd
    val beat = Reg(UInt(3 bits)) init (0)
    val burst = cmd.isBurst
    val wide = !burst && (if (brk == "wide_one_beat") False else if (brk == "io_both_words") !cmd.wr else cmd.size === 3)
    val paired = burst || wide
    val last = burst ? (beat === 7) | (wide ? (beat === 1) | True)
    val word = burst ? beat | (wide ? (cmd.address(4 downto 3) @@ beat(0 downto 0)) | cmd.address(4 downto 2))
    val high = word(0)
    val done = cmd.valid && (bus.ACK || bus.ERR)

    bus.CYC := cmd.valid
    bus.STB := cmd.valid
    bus.WE := cmd.wr
    bus.ADR := cmd.address(31 downto 5) @@ word
    bus.CTI := burst ? (last ? B"111" | B"010") | B"000"
    bus.BTE := B"00"
    bus.SEL := cmd.wr ? (high ? cmd.mask(7 downto 4) | cmd.mask(3 downto 0)) | B"1111"
    bus.DAT_MOSI := high ? cmd.data(63 downto 32) | cmd.data(31 downto 0)
    cmd.ready := done && last
    when(done) { beat := last ? U(0, 3 bits) | beat + 1 }

    val lowWord = RegNextWhen(bus.DAT_MISO, done && !high)
    val lowErr = RegNextWhen(bus.ERR, done && !high)
    mem.rsp.valid := RegNext(done && !cmd.wr && (!paired || high)) init (False)
    val pair = if (brk == "halves_swapped") lowWord ## bus.DAT_MISO else bus.DAT_MISO ## lowWord
    mem.rsp.data := RegNext(paired ? pair | (bus.DAT_MISO ## bus.DAT_MISO))
    mem.rsp.error := RegNext(bus.ERR || (paired && lowErr))
  }.bus
}
