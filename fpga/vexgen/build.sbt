// Custom VexRiscv netlists for the cycles sim (CYCLES.md "Memory path"): the
// `standard` core LiteX ships, with the cache geometry as parameters.
// Built against the pinned submodule third_party/VexRiscv, as vexgen/gen.sh copies and patches it into
// build/vexgen_src/VexRiscv (vexgen/patches/); run through vexgen/gen.sh.
val spinalVersion = "1.13.0"

lazy val vexRiscv = RootProject(file("../build/vexgen_src/VexRiscv"))

lazy val root = (project in file("."))
  .settings(
    scalaVersion := "2.12.18",
    name := "zm-vexgen",
    libraryDependencies += compilerPlugin("com.github.spinalhdl" %% "spinalhdl-idsl-plugin" % spinalVersion),
    fork := true
  )
  .dependsOn(vexRiscv)
