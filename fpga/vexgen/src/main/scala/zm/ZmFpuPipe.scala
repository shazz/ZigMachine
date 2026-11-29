package zm

// --fpuPipe (PEREGRINE's RV32D core, R85 improvement 5): FpuPlugin's own FpuCore, but with a register
// stage (m2sPipe) on the command stream between the CPU's decode stage and the FPU's scheduler. Without
// it the decoded instruction runs, in one clock, through the FPU's command into the scheduler's
// scoreboard hazard and its target write (the D core's worst path out of context: -1.3 ns at 9 ns).
// The rest of the port is wired as FpuPlugin wires an internal FPU. A command is then scheduled a clock
// later; a commit (the writeback stage's load data) that arrives first waits for it (FpuCore's
// CommitArea halts until its command is pending), as with VexRiscv's SMP cluster's external FPUs.

import spinal.core._
import spinal.lib._
import vexriscv.ip.fpu.FpuCore
import vexriscv.plugin.FpuPlugin

object ZmFpuPipe {
  def attach(p: FpuPlugin): Unit = {
    p.port.setAsDirectionLess()
    val fpu = FpuCore(1, p.p).setName("FpuPlugin_fpu")
    fpu.io.port(0).cmd << p.port.cmd.m2sPipe()
    fpu.io.port(0).commit << p.port.commit
    fpu.io.port(0).rsp >> p.port.rsp
    fpu.io.port(0).completion <> p.port.completion
  }
}
