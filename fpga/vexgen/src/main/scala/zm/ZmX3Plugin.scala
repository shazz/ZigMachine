package zm

// ZM-X v3 (PEREGRINE only, R85 improvement 7a "first-class true colour", docs/project/DECISIONS.md
// 2026-11-29): four RGB565 ops on custom-0 (opcode 0x0B), funct3 000, next to v2's funct7 8..11.
// ZmXPlugin and ZmX2Plugin are untouched, so their netlists are byte for byte what they were. A word
// is two RGB565 pixels (x in the low half); every op works on the six channel lanes R5 G6 B5 R5 G6 B5.
// The integer semantics are libs/zig/zmx3.zig's and cycles/zmx_twin.h's (zmx_565);
// tests/test_zmx3.py runs every op on the core against both.
//
//   funct7      funct3  op         rd, per channel x of rs1, y of rs2 (max 31 or 63)
//   0001100     000     add565s    min(x + y, max)
//   0001101     000     sub565s    max(x - y, 0)
//   0001110     000     avg565     (x + y) >> 1, floor
//   0001111     000     scale565   (x * (s + 1)) >> 8, s = rs2[7:0]
//
// The result is written from MEMORY, never EXECUTE, as v2's: the muxes and the six small
// multipliers stay behind a pipeline register, out of the execute result mux and its bypass.
// Every other custom-0 encoding stays illegal.

import spinal.core._
import vexriscv._
import vexriscv.plugin._

class ZmX3Plugin extends Plugin[VexRiscv] {
  object IS_ZMX3 extends Stageable(Bool)
  object ZMX3_RESULT extends Stageable(Bits(32 bits))

  override def setup(pipeline: VexRiscv): Unit = {
    import pipeline.config._
    val actions = List[(Stageable[_ <: BaseType], Any)](
      IS_ZMX3 -> True,
      REGFILE_WRITE_VALID -> True,
      BYPASSABLE_EXECUTE_STAGE -> False,
      BYPASSABLE_MEMORY_STAGE -> True,
      RS1_USE -> True,
      RS2_USE -> True
    )
    val d = pipeline.service(classOf[DecoderService])
    d.addDefault(IS_ZMX3, False)
    d.add(List(M"00011------------000-----0001011" -> actions)) // funct7 12..15
  }

  override def build(pipeline: VexRiscv): Unit = {
    import pipeline._
    import pipeline.config._

    execute plug new Area {
      import execute._
      insert(ZMX3_RESULT) := ZmX3Alu.result(input(RS1).asUInt, input(RS2).asUInt, input(INSTRUCTION)(26 downto 25))
    }

    memory plug new Area {
      import memory._
      when(arbitration.isValid && input(IS_ZMX3)) { output(REGFILE_WRITE_DATA) := input(ZMX3_RESULT) }
    }
  }
}

object ZmX3Alu {
  // (lsb, width) of the six channels, lane 0 (pixel x's blue) first
  val CH = Seq((0, 5), (5, 6), (11, 5), (16, 5), (21, 6), (27, 5))

  def chans(a: UInt, b: UInt)(f: (UInt, UInt, Int) => UInt): Bits =
    CH.reverse.map { case (at, w) => f(a(at + w - 1 downto at), b(at + w - 1 downto at), w).resize(w).asBits }.reduce(_ ## _)

  // op = funct7's low two bits (the decoder only lets 00011xx through)
  def result(a: UInt, b: UInt, op: Bits): Bits = {
    val add = chans(a, b) { (x, y, w) =>
      val s = x +^ y
      Mux(s(w), U((1 << w) - 1, w bits), s(w - 1 downto 0))
    }
    val sub = chans(a, b)((x, y, _) => Mux(x < y, U(0, x.getWidth bits), x - y))
    val avg = chans(a, b)((x, y, w) => (x +^ y)(w downto 1))
    val k = b(7 downto 0).resize(9) + 1 // 1..256
    val scale = chans(a, b)((x, _, w) => (x * k)(w + 7 downto 8))
    op.mux(0 -> add, 1 -> sub, 2 -> avg, 3 -> scale)
  }
}
