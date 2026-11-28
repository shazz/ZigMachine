package zm

// ZM-X v2 (PEREGRINE only, docs/project/DECISIONS.md 2026-11-28): four packed byte-lane ops on
// custom-0 (opcode 0x0B), funct3 000, next to ZmXPlugin's v1 (which this plugin leaves untouched,
// so a v1 netlist is byte for byte what it was). The integer semantics are libs/zig/zmx.zig's and
// cycles/zmx_twin.h's (zmx_lanes2); tests/test_zmx2.py runs every op on the core against both.
//
//   funct7      funct3  op         rd, per byte lane i (lane 0 in the low bits)
//   0001000     000     min8u      min(a, b), unsigned
//   0001001     000     max8u      max(a, b), unsigned
//   0001010     000     key8       a != 0 ? a : b (sprite a over plane b, colour 0 transparent)
//   0001011     000     perm8      b.lane[i] < 4 ? a.lane[b.lane[i]] : 0 (a byte shuffle)
//
// The result is written from MEMORY, never EXECUTE (even in a `zmxEarly` core): the four muxes
// stay behind a pipeline register, out of the execute result mux and its bypass (the core's
// critical cone, CYCLES.md "Branch prediction and the clock"). A dependent instruction right
// behind one waits a cycle. Every other custom-0 encoding stays illegal.

import spinal.core._
import vexriscv._
import vexriscv.plugin._

class ZmX2Plugin extends Plugin[VexRiscv] {
  object IS_ZMX2 extends Stageable(Bool)
  object ZMX2_RESULT extends Stageable(Bits(32 bits))

  override def setup(pipeline: VexRiscv): Unit = {
    import pipeline.config._
    val actions = List[(Stageable[_ <: BaseType], Any)](
      IS_ZMX2 -> True,
      REGFILE_WRITE_VALID -> True,
      BYPASSABLE_EXECUTE_STAGE -> False,
      BYPASSABLE_MEMORY_STAGE -> True,
      RS1_USE -> True,
      RS2_USE -> True
    )
    val d = pipeline.service(classOf[DecoderService])
    d.addDefault(IS_ZMX2, False)
    d.add(List(M"00010------------000-----0001011" -> actions)) // funct7 8..11
  }

  override def build(pipeline: VexRiscv): Unit = {
    import pipeline._
    import pipeline.config._

    execute plug new Area {
      import execute._
      insert(ZMX2_RESULT) := ZmX2Alu.result(input(RS1).asUInt, input(RS2).asUInt, input(INSTRUCTION)(26 downto 25))
    }

    memory plug new Area {
      import memory._
      when(arbitration.isValid && input(IS_ZMX2)) { output(REGFILE_WRITE_DATA) := input(ZMX2_RESULT) }
    }
  }
}

object ZmX2Alu {
  def lane(x: UInt, i: Int): UInt = x(8 * i + 7 downto 8 * i)

  // op = funct7's low two bits (the decoder only lets 00010xx through)
  def result(a: UInt, b: UInt, op: Bits): Bits = {
    val min8u = ZmXAlu.lanes(a, b)((x, y) => Mux(x < y, x, y).asBits)
    val max8u = ZmXAlu.lanes(a, b)((x, y) => Mux(x < y, y, x).asBits)
    val key8 = ZmXAlu.lanes(a, b)((x, y) => Mux(x =/= 0, x, y).asBits)
    val perm8 = ZmXAlu.msbFirst { i =>
      val sel = lane(b, i)
      Mux(sel < 4, Vec((0 to 3).map(lane(a, _))).read(sel(1 downto 0)), U(0, 8 bits)).asBits
    }
    op.mux(0 -> min8u, 1 -> max8u, 2 -> key8, 3 -> perm8)
  }
}
