// PLANES LAB: the preset pictures' names. No imports (config.zig, config_test.zig).
/// A preset picture (scenes.zig): each shows ONE blend effect on its own, planes 0 (8-bit picture),
/// 1 (true-colour layer, the effect) and 2 (the title, always ALPHA so its text stays readable).
pub const Scene = enum(u3) {
    none,
    add_glow,
    sub_shadow,
    mul_tint,
    tc_key,

    pub fn title(s: Scene) []const u8 {
        return switch (s) {
            .none => "",
            .add_glow => "ADD GLOW",
            .sub_shadow => "SUB SHADOW",
            .mul_tint => "MUL TINT",
            .tc_key => "TC KEY",
        };
    }
    pub fn caption(s: Scene) []const u8 {
        return switch (s) {
            .none => "",
            .add_glow => "TWO LIGHT POOLS ADDED OVER DARK TILES",
            .sub_shadow => "SOFT SHADOWS SUBTRACTED FROM THE FLOOR",
            .mul_tint => "WASH MULTIPLIED: WHITE = UNCHANGED",
            .tc_key => "KEYED HOLES SHOW THE RINGS BELOW",
        };
    }
};
