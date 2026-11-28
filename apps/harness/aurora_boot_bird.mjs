// AURORA BOOT's two bakes (docs/boot/AURORA_BOOT.md): cart 161 `aurora_boot`, KESTREL's hovering falcon (the
// default), and cart 169 `aurora_boot_peregrine` (`--peregrine`), the same player and film with the PEREGRINE
// board's stooping falcon and name (tools/boot/aurora_bake.py --bird peregrine). Each harness run pins ONE bake
// against its own reference; OTHER is the other bird's cart, which the "otherbird" mutant boots in its place.
import { readFile } from "node:fs/promises";

const PEG = process.argv.includes("--peregrine");
const tag = (p) => (p ? "aurora_boot_peregrine" : "aurora_boot");

export const TAG = tag(PEG);
export const DIR = `apps/zig/assets/screens/aurora_boot/${PEG ? "peregrine/" : ""}`; // aurora_ref.json + aurora_meta.zig
export const CART = `site/carts/demo-${TAG}.wasm`;
export const OTHER = `site/carts/demo-${tag(!PEG)}.wasm`;
export const DISK = `site/carts/demo-${TAG}.zmd`;
export const ref = JSON.parse(await readFile(DIR + "aurora_ref.json", "utf8")); // the baker's reference
const metaSrc = await readFile(DIR + "aurora_meta.zig", "utf8"); // the constants the cart compiles against
export const meta = Object.fromEntries([...metaSrc.matchAll(/pub const (\w+): (?:u32|i32) = (\d+);/g)].map((m) => [m[1], +m[2]]));
