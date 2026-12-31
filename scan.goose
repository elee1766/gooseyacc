// SIMD byte-class scanner generator for `%scan` directives.
// Emits a single-pass `simd for` classifier (AVX2 / AVX-512 auto-dispatched)
// plus 8-byte SWAR + `ctz` `find_<class>` and `skip_<class>` helpers.
import .types;

fn emit_upper_name(dst: u8[>..]&, s: const u8[:]) {
    for c in s {
        dst.push(if c >= 'a' && c <= 'z' { c - 'a' + 'A' } else { c });
    }
}

fn emit_scan_module(pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    guard g.scan_classes.len > 0 else { return; }

    if !cfg.no_lines {
        outs.out.append("\n// simd scan\n");
    }

    // Per-class single-byte and 8-byte-broadcast bitmask constants
    for sc in g.scan_classes {
        let bit_val: u64 = (1 as u64) << sc.bit;
        let mask8:   u64 = bit_val * 0x0101010101010101;
        outs.out.append("let ");
        cfg.emit_upper_prefix(outs.out);
        outs.out.append("_SCAN_");
        emit_upper_name(outs.out, pool.get(sc.name));
        format(outs.out, ": u8 = ", bit_val, ";\n");

        outs.out.append("let ");
        cfg.emit_upper_prefix(outs.out);
        outs.out.append("_SCAN_");
        emit_upper_name(outs.out, pool.get(sc.name));
        format(outs.out, "_8: u64 = ", mask8, ";\n");
    }

    // Single-pass `simd for` classifier over the entire input slice
    outs.out.append("\nfn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_scan_build(src: const u8[:], cls: distinct u8[:]) {\n");
    outs.out.append("    simd for i in src.len {\n");
    outs.out.append("        let c = src[i];\n");
    outs.out.append("        var m: u8 = 0;\n");
    for sc in g.scan_classes {
        let bit_val: u32 = (1 as u32) << sc.bit;
        outs.out.append("        if ");
        for k in 0..sc.len {
            if k > 0 { outs.out.append(" || "); }
            let rg = g.scan_ranges[sc.off + k];
            if rg.lo == rg.hi {
                format(outs.out, "c == ", rg.lo);
            } else if rg.lo == 0 {
                format(outs.out, "c <= ", rg.hi);
            } else if rg.hi == 255 {
                format(outs.out, "c >= ", rg.lo);
            } else {
                format(outs.out, "(c >= ", rg.lo, " && c <= ", rg.hi, ")");
            }
        }
        format(outs.out, " { m |= ", bit_val, "; }\n");
    }
    outs.out.append("        cls[i] = m;\n");
    outs.out.append("    }\n}\n\n");

    // Multi-core + SIMD classifier (`par for` over chunks × `simd for` per chunk)
    outs.out.append("fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_scan_build_par(src: const u8[:], cls: distinct u8[:]) {\n");
    outs.out.append("    if src.len < 65536 {\n        ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_scan_build(src, cls);\n        return;\n    }\n");
    outs.out.append("    const NCHUNKS: i64 = 64;\n");
    outs.out.append("    par for c in NCHUNKS {\n");
    outs.out.append("        let s = src.chunk(c, NCHUNKS);\n");
    outs.out.append("        let d = cls.chunk(c, NCHUNKS);\n        ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_scan_build(s, d);\n");
    outs.out.append("    }\n}\n\n");

    // Unaligned 8-byte load helper (1 slice check, 0 per-byte checks -> single 64-bit load under -O2)
    outs.out.append("inline fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_scan_u64le(b: const u8[:], at: i64) -> u64 {\n");
    outs.out.append("    let s = b[at..at + 8];\n");
    outs.out.append("    s[0]\n");
    outs.out.append("        | ((s[1] as u64) << 8)\n");
    outs.out.append("        | ((s[2] as u64) << 16)\n");
    outs.out.append("        | ((s[3] as u64) << 24)\n");
    outs.out.append("        | ((s[4] as u64) << 32)\n");
    outs.out.append("        | ((s[5] as u64) << 40)\n");
    outs.out.append("        | ((s[6] as u64) << 48)\n");
    outs.out.append("        | ((s[7] as u64) << 56)\n");
    outs.out.append("}\n\n");

    // Per-class `find_<name>` and `skip_<name>` helpers
    for sc in g.scan_classes {
        let cname = pool.get(sc.name);

        // find_<name>: advance until a byte matching <name> is found (or cls.len)
        outs.out.append("inline fn ");
        cfg.emit_prefix(outs.out);
        format(outs.out, "_find_", cname, "(cls: const u8[:], start: u32) -> u32 {\n");
        outs.out.append("    var pos: i64 = start;\n");
        outs.out.append("    let lim = cls.len - 8;\n");
        outs.out.append("    while pos <= lim {\n");
        outs.out.append("        let w = ");
        cfg.emit_prefix(outs.out);
        outs.out.append("_scan_u64le(cls, pos) & ");
        cfg.emit_upper_prefix(outs.out);
        outs.out.append("_SCAN_");
        emit_upper_name(outs.out, cname);
        outs.out.append("_8;\n");
        outs.out.append("        if w != 0 {\n");
        outs.out.append("            return (pos + (ctz(w) >> 3)) as! u32;\n");
        outs.out.append("        }\n");
        outs.out.append("        pos += 8;\n");
        outs.out.append("    }\n");
        outs.out.append("    while pos < cls.len && (cls[pos] & ");
        cfg.emit_upper_prefix(outs.out);
        outs.out.append("_SCAN_");
        emit_upper_name(outs.out, cname);
        outs.out.append(") == 0 {\n");
        outs.out.append("        pos += 1;\n");
        outs.out.append("    }\n");
        outs.out.append("    return pos as! u32;\n}\n\n");

        // skip_<name>: advance while bytes match <name> (fast-paths immediate mismatch)
        outs.out.append("inline fn ");
        cfg.emit_prefix(outs.out);
        format(outs.out, "_skip_", cname, "(cls: const u8[:], start: u32) -> u32 {\n");
        outs.out.append("    var pos: i64 = start;\n");
        outs.out.append("    if pos < cls.len && (cls[pos] & ");
        cfg.emit_upper_prefix(outs.out);
        outs.out.append("_SCAN_");
        emit_upper_name(outs.out, cname);
        outs.out.append(") == 0 {\n");
        outs.out.append("        return pos as! u32;\n");
        outs.out.append("    }\n");
        outs.out.append("    let lim = cls.len - 8;\n");
        outs.out.append("    while pos <= lim {\n");
        outs.out.append("        let w = (~");
        cfg.emit_prefix(outs.out);
        outs.out.append("_scan_u64le(cls, pos)) & ");
        cfg.emit_upper_prefix(outs.out);
        outs.out.append("_SCAN_");
        emit_upper_name(outs.out, cname);
        outs.out.append("_8;\n");
        outs.out.append("        if w != 0 {\n");
        outs.out.append("            return (pos + (ctz(w) >> 3)) as! u32;\n");
        outs.out.append("        }\n");
        outs.out.append("        pos += 8;\n");
        outs.out.append("    }\n");
        outs.out.append("    while pos < cls.len && (cls[pos] & ");
        cfg.emit_upper_prefix(outs.out);
        outs.out.append("_SCAN_");
        emit_upper_name(outs.out, cname);
        outs.out.append(") != 0 {\n");
        outs.out.append("        pos += 1;\n");
        outs.out.append("    }\n");
        outs.out.append("    return pos as! u32;\n}\n\n");
    }
}
