package zm

// LiteX's VexRiscv `standard` (pythondata-cpu-vexriscv GenCoreDefault with its
// defaults: rv32im, single-cycle mul/div, static prediction, small CSRs, 32-byte
// lines, Wishbone buses) with the I$/D$ size and way count as parameters. Only
// the plugins `standard` uses are kept, so with the defaults the netlist is the
// same core as LiteX's VexRiscv.v, regenerated from third_party/VexRiscv.
//
//   sbt "runMain zm.GenZm --iCacheSize 16384 --iWays 2 --outputFile VexRiscv_I16w2"

import spinal.core._
import spinal.core.internals.{PhaseAllocateNames, PhaseContext}
import vexriscv._
import vexriscv.ip.fpu.FpuParameter
import vexriscv.ip.{DataCacheConfig, InstructionCacheConfig}
import vexriscv.plugin.CsrAccess.WRITE_ONLY
import vexriscv.plugin._

case class ZmArgs(
    iCacheSize: Int = 4096,
    iWays: Int = 1,
    dCacheSize: Int = 4096,
    dWays: Int = 1,
    seal: Boolean = false,
    relaxedPc: Boolean = false,
    prediction: String = "STATIC", // NONE | STATIC | DYNAMIC_TARGET (fpga/README.md "Timing under openXC7")
    historyRamSizeLog2: Int = 10, // DYNAMIC_TARGET's BTB: 2^n entries (TIMING_FABLE.md pass 3: 8 routes)
    fpu: Boolean = false, // RV32F, single precision only (fpga/CYCLES.md "f32 FPU")
    double: Boolean = false, // RV32D too (PEREGRINE only): a 64-bit D$ behind ZmDBus64's 32-bit Wishbone
    fpuPipe: Boolean = false, // a register on the CPU -> FpuCore command (ZmFpuPipe.scala): the D core's timing
    roundPipe: Boolean = false, // FpuParameter.roundPipe (vexgen/patches/fpucore_round_pipe.patch)
    addPipe: Boolean = false, // FpuParameter.addPipe (vexgen/patches/fpucore_timing111.patch): the adder's shift count
    mulPipe: Boolean = false, // FpuParameter.mulPipe (the same patch): the multiplier's exponent forms a stage early
    backPipe: Boolean = false, // FpuParameter.backPipe (the same patch): the rounding's overflow/underflow compares
    mergePipe: Boolean = false, // FpuParameter.mergePipe (the same patch): roundPipe's count per merge input
    singleFast: Boolean = false, // FpuParameter.singleFast (the same patch): f32 fdiv/fsqrt at the f32 core's cycles on the D core
    divDirect: Boolean = false, // FpuParameter.divDirect (the same patch): no register on the divider's/root's result
    dMux: Boolean = false, // DataCacheConfig.earlyDataMux: the D$'s way mux in MEMORY, registered (the 64-bit load path)
    brk: String = "", // a ZmDBus64 or FpuCore (zmBrk) break-test mutant (tests/test_f64.py, ZM_RTL_BREAK=1), never a release core
    prefix: String = "", // prepended to every module name: a second core in the same SoC (the sound CPU)
    noDiv: Boolean = false, // Zmmul: MUL/MULH only, DIV/REM trap (the sound CPU: docs/hardware/FPGA_SOUND_CPU.md)
    zmx: Boolean = false, // ZM-X v1 custom ops (docs/hardware/studies/KESTREL_NEXT_ISA.md): ZmXPlugin + ZmMulPlugin's mulsh
    zmxEarly: Boolean = false, // ZmXPlugin writes in EXECUTE (bypassed at once) instead of MEMORY
    zmx2: Boolean = false, // ZM-X v2's packed byte ops (min8u/max8u/key8/perm8), PEREGRINE only (ZmX2Plugin)
    zmx3: Boolean = false, // ZM-X v3's RGB565 ops (add565s/sub565s/avg565/scale565), PEREGRINE only (ZmX3Plugin)
    dTcm: Boolean = false, // a tightly coupled data port (ZmTcm.scala): the BARD scratchpad study
    earlyBranch: Boolean = false, // branches resolved in EXECUTE, not MEMORY (docs/hardware/studies/BARD_CPI_STUDY.md)
    shiftEarly: Boolean = false, // the barrel shifter's result in EXECUTE (bypassable at once)
    outputFile: String = "VexRiscv",
    targetDirectory: String = "."
)

object GenZm {
  def parse(args: Array[String]): ZmArgs = {
    val p = new scopt.OptionParser[ZmArgs]("GenZm") {
      opt[Int]("iCacheSize").action((v, c) => c.copy(iCacheSize = v))
      opt[Int]("iWays").action((v, c) => c.copy(iWays = v))
      opt[Int]("dCacheSize").action((v, c) => c.copy(dCacheSize = v))
      opt[Int]("dWays").action((v, c) => c.copy(dWays = v))
      opt[Unit]("seal").action((_, c) => c.copy(seal = true))
      opt[Unit]("relaxedPc").action((_, c) => c.copy(relaxedPc = true))
      opt[String]("prediction").action((v, c) => c.copy(prediction = v))
      opt[Int]("historyRamSizeLog2").action((v, c) => c.copy(historyRamSizeLog2 = v))
      opt[Unit]("fpu").action((_, c) => c.copy(fpu = true))
      opt[Unit]("double").action((_, c) => c.copy(fpu = true, double = true))
      opt[Unit]("fpuPipe").action((_, c) => c.copy(fpuPipe = true))
      opt[Unit]("roundPipe").action((_, c) => c.copy(roundPipe = true))
      opt[Unit]("addPipe").action((_, c) => c.copy(addPipe = true))
      opt[Unit]("mulPipe").action((_, c) => c.copy(mulPipe = true))
      opt[Unit]("backPipe").action((_, c) => c.copy(backPipe = true))
      opt[Unit]("mergePipe").action((_, c) => c.copy(mergePipe = true))
      opt[Unit]("singleFast").action((_, c) => c.copy(singleFast = true))
      opt[Unit]("divDirect").action((_, c) => c.copy(divDirect = true))
      opt[Unit]("dMux").action((_, c) => c.copy(dMux = true))
      opt[String]("brk").action((v, c) => c.copy(brk = v))
      opt[String]("prefix").action((v, c) => c.copy(prefix = v))
      opt[Unit]("noDiv").action((_, c) => c.copy(noDiv = true))
      opt[Unit]("zmx").action((_, c) => c.copy(zmx = true))
      opt[Unit]("zmxEarly").action((_, c) => c.copy(zmx = true, zmxEarly = true))
      opt[Unit]("zmx2").action((_, c) => c.copy(zmx = true, zmx2 = true))
      opt[Unit]("zmx3").action((_, c) => c.copy(zmx = true, zmx2 = true, zmx3 = true))
      opt[Unit]("dTcm").action((_, c) => c.copy(dTcm = true))
      opt[Unit]("earlyBranch").action((_, c) => c.copy(earlyBranch = true))
      opt[Unit]("shiftEarly").action((_, c) => c.copy(shiftEarly = true))
      opt[String]("outputFile").action((v, c) => c.copy(outputFile = v))
      opt[String]("targetDirectory").action((v, c) => c.copy(targetDirectory = v))
    }
    p.parse(args, ZmArgs()).get
  }

  // NONE: no prediction at all, a taken branch costs the flush. It removes the
  // decode-stage I$-word -> static target -> fetch PC cone (fpga/TIMING_FABLE.md),
  // for +8 % sys fmax over a seed sweep and +16-25 % cycles (fpga/CYCLES.md).
  def branchPrediction(name: String): BranchPrediction = name match {
    case "NONE" => NONE
    case "STATIC" => STATIC
    case "DYNAMIC_TARGET" => DYNAMIC_TARGET
    case other => throw new IllegalArgumentException(s"--prediction $other: NONE, STATIC or DYNAMIC_TARGET")
  }

  def iBus(a: ZmArgs) = new IBusCachedPlugin(
    resetVector = null,
    relaxedPcCalculation = a.relaxedPc, // fmax: a register between the PC and the I$ (one more fetch stage)
    prediction = branchPrediction(a.prediction),
    historyRamSizeLog2 = a.historyRamSizeLog2,
    compressedGen = false,
    memoryTranslatorPortConfig = null,
    config = InstructionCacheConfig(
      cacheSize = a.iCacheSize, bytePerLine = 32, wayCount = a.iWays, addressWidth = 32,
      cpuDataWidth = 32, memDataWidth = 32, catchIllegalAccess = true, catchAccessFault = true,
      asyncTagMemory = false, twoCycleRam = false, twoCycleCache = true
    )
  )

  def dBus(a: ZmArgs) = { val p = dBusPlain(a); if (a.dTcm) ZmTcm.add(p) else p }

  def dBusPlain(a: ZmArgs) = new DBusCachedPlugin(
    dBusCmdMasterPipe = true,
    dBusCmdSlavePipe = true,
    dBusRspSlavePipe = false,
    relaxedMemoryTranslationRegister = false,
    config = new DataCacheConfig(
      cacheSize = a.dCacheSize, bytePerLine = 32, wayCount = a.dWays, addressWidth = 32,
      cpuDataWidth = dWidth(a), memDataWidth = dWidth(a), catchAccessError = true, catchIllegal = true,
      catchUnaligned = true, withLrSc = false, withAmo = false, earlyWaysHits = true, earlyDataMux = a.dMux
    ),
    memoryTranslatorPortConfig = null,
    csrInfo = true
  )

  def dWidth(a: ZmArgs): Int = if (a.double) 64 else 32

  // --seal (rtl/seal/README.md): U-mode, illegal CSR/xRET from U trapped,
  // mscratch for the trap handler's stack swap, and the window translator.
  def csr(a: ZmArgs) = {
    val small = CsrPluginConfig.small(mtvecInit = null).copy(mtvecAccess = WRITE_ONLY, ecallGen = true, wfiGenAsNop = true)
    if (a.seal) small.copy(userGen = true, catchIllegalAccess = true, mscratchGen = true) else small
  }

  // RV32F (and D with --double): a 25x18 DSP48E1 takes a 24 x 17 unsigned mantissa product, so the
  // multiplier is split in two DSPs a single mantissa (3 x 4 tiles a double); the register file is synchronous (BRAM).
  def fpuPlugin(a: ZmArgs): List[Plugin[VexRiscv]] =
    if (!a.fpu) Nil
    else List(new FpuPlugin(externalFpu = a.fpuPipe, p = fpuParameter(a)))

  def fpuParameter(a: ZmArgs) = FpuParameter(
    withDouble = a.double, mulWidthA = 24, mulWidthB = 17, roundPipe = a.roundPipe,
    addPipe = a.addPipe, mulPipe = a.mulPipe, backPipe = a.backPipe, mergePipe = a.mergePipe, singleFast = a.singleFast, divDirect = a.divDirect, zmBrk = a.brk
  )

  def translator(a: ZmArgs): Plugin[VexRiscv] =
    if (a.seal) new ZmSealPlugin(ioRange = _.msb) else new StaticMemoryTranslatorPlugin(ioRange = _.msb)

  def pipeline(a: ZmArgs): List[Plugin[VexRiscv]] = List(
    translator(a),
    new DecoderSimplePlugin(catchIllegalInstruction = true),
    new RegFilePlugin(regFileReadyKind = plugin.SYNC, zeroBoot = false),
    new IntAluPlugin,
    new SrcPlugin(separatedAddSub = false, executeInsertion = true),
    new FullBarrelShifterPlugin(earlyInjection = a.shiftEarly),
    new HazardSimplePlugin(
      bypassExecute = true, bypassMemory = true, bypassWriteBack = true, bypassWriteBackBuffer = true,
      pessimisticUseSrc = false, pessimisticWriteRegFile = false, pessimisticAddressMatch = false
    ),
    new BranchPlugin(earlyBranch = a.earlyBranch, catchAddressMisaligned = true),
    new CsrPlugin(csr(a)),
    if (a.zmx) new ZmMulPlugin else new MulPlugin
  ) ++ (if (a.zmx) List(new ZmXPlugin(early = a.zmxEarly)) else Nil) ++
    (if (a.zmx2) List(new ZmX2Plugin) else Nil) ++
    (if (a.zmx3) List(new ZmX3Plugin) else Nil) ++
    (if (a.noDiv) Nil else List(new DivPlugin)) ++ List(
    new ExternalInterruptArrayPlugin(
      machineMaskCsrId = 0xbc0, machinePendingsCsrId = 0xfc0,
      supervisorMaskCsrId = 0x9c0, supervisorPendingsCsrId = 0xdc0
    )
  ) ++ fpuPlugin(a)

  def main(args: Array[String]): Unit = {
    val a = parse(args)
    val config = SpinalConfig(
      defaultConfigForClockDomains = ClockDomainConfig(resetKind = spinal.core.SYNC),
      netlistFileName = a.outputFile + ".v",
      targetDirectory = a.targetDirectory,
      globalPrefix = a.prefix
    )
    config.phasesInserters += { array =>
      array.insert(array.indexWhere(_.isInstanceOf[PhaseAllocateNames]) + 1, new ForceRamBlockPhase)
    }
    config.generateVerilog {
      val cpuConfig = VexRiscvConfig(iBus(a) :: dBus(a) :: pipeline(a))
      val cpu = new VexRiscv(cpuConfig)
      cpu.rework {
        for (p <- cpuConfig.plugins) p match {
          case p: IBusCachedPlugin =>
            p.iBus.setAsDirectionLess()
            spinal.lib.master(p.iBus.toWishbone()).setName("iBusWishbone")
          case p: DBusCachedPlugin =>
            p.dBus.setAsDirectionLess()
            val wb = if (a.double) ZmDBus64.toWishbone32(p.dBus, a.brk) else p.dBus.toWishbone()
            spinal.lib.master(wb).setName("dBusWishbone")
          case p: FpuPlugin if a.fpuPipe => ZmFpuPipe.attach(p)
          case _ =>
        }
      }
      cpu
    }
  }
}

// As GenCoreDefault: (* ram_style = "block" *) on every synchronous RAM.
class ForceRamBlockPhase extends spinal.core.internals.Phase {
  override def impl(pc: PhaseContext): Unit = pc.walkBaseNodes {
    case mem: Mem[_] =>
      var asyncRead = false
      mem.dlcForeach[MemPortStatement] {
        case _: MemReadAsync => asyncRead = true
        case _ =>
      }
      if (!asyncRead) mem.addAttribute("ram_style", "block")
    case _ =>
  }
  override def hasNetlistImpact: Boolean = false
}
