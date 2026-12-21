# Explicit SIMD kernels for the AV1 decoder's hottest loops (#575), in plain LLVM IR through Base.llvmcall.
#
# Julia's autovectorizer doesn't produce the transposes, shuffles and horizontal reductions these filters need, so they're
# written out as LLVM vector IR. The IR is target-independent (no x86 intrinsics): LLVM lowers it to AVX2 where the CPU
# has it (vpmaddwd, vphaddd, vpunpck*) and legalizes it to narrower vectors or scalars elsewhere, so it runs on every CPU
# Julia does. Each kernel computes exactly what the scalar code it replaces does, in the same integer arithmetic.

"`<n x i32> <i32 a, ...>`: an LLVM shuffle mask or constant vector of the given lanes."
av1_ir_lanes(v) = "<$(length(v)) x i32> <" * join(("i32 $x" for x in v), ", ") * ">"

"IR that splats the i32 `src` into the <8 x i32> `%name`."
av1_ir_splat8(name, src) = "%$(name)i = insertelement <8 x i32> poison, i32 $src, i32 0\n" *
                           "%$name = shufflevector <8 x i32> %$(name)i, <8 x i32> poison, <8 x i32> zeroinitializer\n"

"IR for `%name` = the in-lane sums of adjacent pairs of `a` and `b` (<8 x i32>), as vphaddd: [a0+a1, a2+a3, b0+b1, b2+b3 | a4+a5, ...]."
av1_ir_hadd8(name, a, b) =
    "%$(name)e = shufflevector <8 x i32> $a, <8 x i32> $b, $(av1_ir_lanes([0, 2, 8, 10, 4, 6, 12, 14]))\n" *
    "%$(name)o = shufflevector <8 x i32> $a, <8 x i32> $b, $(av1_ir_lanes([1, 3, 9, 11, 5, 7, 13, 15]))\n" *
    "%$name = add nsw <8 x i32> %$(name)e, %$(name)o\n"

"IR for `%name` (<8 x i32>) = the products of the <16 x i16> `a` and `b` summed in adjacent pairs (vpmaddwd)."
av1_ir_madd16(name, a, b) =
    "%$(name)a = sext <16 x i16> $a to <16 x i32>\n%$(name)b = sext <16 x i16> $b to <16 x i32>\n" *
    "%$(name)m = mul nsw <16 x i32> %$(name)a, %$(name)b\n" *
    "%$(name)e = shufflevector <16 x i32> %$(name)m, <16 x i32> poison, $(av1_ir_lanes(0:2:14))\n" *
    "%$(name)o = shufflevector <16 x i32> %$(name)m, <16 x i32> poison, $(av1_ir_lanes(1:2:15))\n" *
    "%$name = add nsw <8 x i32> %$(name)e, %$(name)o\n"

# The block warp's horizontal filter for one row (7.11.3.5): 8 outputs, output j the 8-tap filter at column f_j of
# AV1_Warped_Filters over samples j .. j + 7. Each multiply-add takes the outputs j and j + 4 (one per 128-bit half), and
# three rounds of pairwise sums leave the 8 outputs in order. Args: %0 the samples (UInt16, 15 of them), %1 the output
# (8 x Int16), %2 the rounding, %3 the shift, %4 .. %11 the filter columns f_0 .. f_7.
const AV1_IR_WARP_H = let o = ""
    for k in 0:3
        o *= "%cl$k = load <8 x i16>, ptr %$(4 + k), align 2\n%ch$k = load <8 x i16>, ptr %$(8 + k), align 2\n"
        o *= "%C$k = shufflevector <8 x i16> %cl$k, <8 x i16> %ch$k, $(av1_ir_lanes(0:15))\n"
        o *= "%dlp$k = getelementptr i16, ptr %0, i64 $k\n%dhp$k = getelementptr i16, ptr %0, i64 $(k + 4)\n"
        o *= "%dl$k = load <8 x i16>, ptr %dlp$k, align 2\n%dh$k = load <8 x i16>, ptr %dhp$k, align 2\n"
        o *= "%D$k = shufflevector <8 x i16> %dl$k, <8 x i16> %dh$k, $(av1_ir_lanes(0:15))\n"
        o *= av1_ir_madd16("r$k", "%C$k", "%D$k")
    end
    o * av1_ir_hadd8("t01", "%r0", "%r1") * av1_ir_hadd8("t23", "%r2", "%r3") * av1_ir_hadd8("t", "%t01", "%t23") *
        av1_ir_splat8("rnd", "%2") * av1_ir_splat8("sh", "%3") * """
        %acc = add nsw <8 x i32> %t, %rnd
        %res = ashr <8 x i32> %acc, %sh
        %out = trunc <8 x i32> %res to <8 x i16>
        store <8 x i16> %out, ptr %1, align 2
        ret void
        """
end

# The block warp's vertical filter for one output row: output j the 8-tap filter at column f_j over the column j of 8
# consecutive rows of the horizontal output (rows of 8 x Int16). The 8 filter columns are transposed as pairs of taps
# (a 4x4 transpose of 32-bit pairs in each 128-bit half), so each multiply-add covers one pair of taps for all 8 outputs.
# Args: %0 the first row, %1 the output (8 x Int32), %2 the rounding, %3 the shift, %4 .. %11 the filter columns.
const AV1_IR_WARP_V = let o = ""
    for j in 0:7
        o *= "%c$j = load <4 x i32>, ptr %$(j + 4), align 2\n"
    end
    for j in 0:3
        o *= "%A$j = shufflevector <4 x i32> %c$j, <4 x i32> %c$(j+4), $(av1_ir_lanes(0:7))\n"
    end
    lo, hi = av1_ir_lanes([0, 8, 1, 9, 4, 12, 5, 13]), av1_ir_lanes([2, 10, 3, 11, 6, 14, 7, 15])
    qlo, qhi = av1_ir_lanes([0, 1, 8, 9, 4, 5, 12, 13]), av1_ir_lanes([2, 3, 10, 11, 6, 7, 14, 15])
    o *= "%L0 = shufflevector <8 x i32> %A0, <8 x i32> %A1, $lo\n%H0 = shufflevector <8 x i32> %A0, <8 x i32> %A1, $hi\n"
    o *= "%L1 = shufflevector <8 x i32> %A2, <8 x i32> %A3, $lo\n%H1 = shufflevector <8 x i32> %A2, <8 x i32> %A3, $hi\n"
    o *= "%Q0 = shufflevector <8 x i32> %L0, <8 x i32> %L1, $qlo\n%Q1 = shufflevector <8 x i32> %L0, <8 x i32> %L1, $qhi\n"
    o *= "%Q2 = shufflevector <8 x i32> %H0, <8 x i32> %H1, $qlo\n%Q3 = shufflevector <8 x i32> %H0, <8 x i32> %H1, $qhi\n"
    # data: lanes 2j, 2j + 1 of pair p = rows 2p and 2p + 1 at column j; [row[0:7] | row[4:11]] makes it an in-lane unpack
    unpack = av1_ir_lanes([0, 16, 1, 17, 2, 18, 3, 19, 8, 24, 9, 25, 10, 26, 11, 27])
    for p in 0:3
        o *= "%C$p = bitcast <8 x i32> %Q$p to <16 x i16>\n"
        for (nm, row) in (("a", 2p), ("b", 2p + 1))
            o *= "%$nm$(p)p = getelementptr i16, ptr %0, i64 $(8row)\n%$nm$(p)q = getelementptr i16, ptr %0, i64 $(8row + 4)\n"
            o *= "%$nm$(p)l = load <8 x i16>, ptr %$nm$(p)p, align 2\n%$nm$(p)h = load <8 x i16>, ptr %$nm$(p)q, align 2\n"
            o *= "%$nm$(p)x = shufflevector <8 x i16> %$nm$(p)l, <8 x i16> %$nm$(p)h, $(av1_ir_lanes(0:15))\n"
        end
        o *= "%D$p = shufflevector <16 x i16> %a$(p)x, <16 x i16> %b$(p)x, $unpack\n"
        o *= av1_ir_madd16("m$p", "%C$p", "%D$p")
    end
    o * av1_ir_splat8("rnd", "%2") * av1_ir_splat8("sh", "%3") * """
        %s01 = add nsw <8 x i32> %m0, %m1
        %s23 = add nsw <8 x i32> %m2, %m3
        %s = add nsw <8 x i32> %s01, %s23
        %acc = add nsw <8 x i32> %s, %rnd
        %res = ashr <8 x i32> %acc, %sh
        store <8 x i32> %res, ptr %1, align 4
        ret void
        """
end

const AV1_P16 = Ptr{Int16}
@inline av1_warp_hrow!(src::Ptr{UInt16}, out::Ptr{Int16}, rnd::Int32, sh::Int32, f0::Ptr{Int16}, f1::Ptr{Int16}, f2::Ptr{Int16},
                       f3::Ptr{Int16}, f4::Ptr{Int16}, f5::Ptr{Int16}, f6::Ptr{Int16}, f7::Ptr{Int16}) =
    Base.llvmcall(AV1_IR_WARP_H, Cvoid, Tuple{Ptr{UInt16},Ptr{Int16},Int32,Int32,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16},
                  src, out, rnd, sh, f0, f1, f2, f3, f4, f5, f6, f7)
@inline av1_warp_vrow!(src::Ptr{Int16}, out::Ptr{Int32}, rnd::Int32, sh::Int32, f0::Ptr{Int16}, f1::Ptr{Int16}, f2::Ptr{Int16},
                       f3::Ptr{Int16}, f4::Ptr{Int16}, f5::Ptr{Int16}, f6::Ptr{Int16}, f7::Ptr{Int16}) =
    Base.llvmcall(AV1_IR_WARP_V, Cvoid, Tuple{Ptr{Int16},Ptr{Int32},Int32,Int32,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16,AV1_P16},
                  src, out, rnd, sh, f0, f1, f2, f3, f4, f5, f6, f7)

# The CDEF filter (7.15.3) away from the frame's edges, 16 samples at once in 16 bits: `nseg` runs of `16 ÷ nseg`
# samples (two rows of a luma 8x8 block, or the four rows of a 4x4 chroma block). Every quantity fits in 16 bits: the
# samples (12 bits at most), their differences, and the sum of the constrained differences times the taps (at most
# 8 * 240 + 4 * 240 + 12 * 64 in magnitude at 12 bits). A zero strength gives a zero threshold, which constrains every
# difference to 0, so it needs no test. Args: %0 .. %(nseg-1) the runs' sources, then their destinations, then the 12
# taps' offsets (i64 samples: the primary taps p1 .. p4, the secondary s1 .. s8), then (i16) priStr, priAdj, secStr,
# secAdj and the taps' weights pt0, pt1, st0, st1.
function av1_ir_cdef(nseg::Int)
    len = 16 ÷ nseg
    vt = "<$len x i16>"
    o = ""
    arg(i) = "%$i"
    offs = 2nseg
    par = offs + 12
    joinv(nm, parts) = if nseg == 2
        "%$nm = shufflevector $vt %$(parts[1]), $vt %$(parts[2]), $(av1_ir_lanes(0:15))\n"
    else
        "%$(nm)J1 = shufflevector $vt %$(parts[1]), $vt %$(parts[2]), $(av1_ir_lanes(0:7))\n" *
        "%$(nm)J2 = shufflevector $vt %$(parts[3]), $vt %$(parts[4]), $(av1_ir_lanes(0:7))\n" *
        "%$nm = shufflevector <8 x i16> %$(nm)J1, <8 x i16> %$(nm)J2, $(av1_ir_lanes(0:15))\n"
    end
    splat16(nm, src) = "%$(nm)i = insertelement <16 x i16> poison, i16 $src, i32 0\n" *
                       "%$nm = shufflevector <16 x i16> %$(nm)i, <16 x i16> poison, <16 x i32> zeroinitializer\n"
    for s in 0:(nseg - 1)
        o *= "%x$s = load $vt, ptr $(arg(s)), align 2\n"
    end
    o *= joinv("x", ["x$s" for s in 0:(nseg - 1)])
    for (k, nm) in enumerate(("p1", "p2", "p3", "p4", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8"))
        for s in 0:(nseg - 1)
            o *= "%$(nm)p$s = getelementptr i16, ptr $(arg(s)), i64 $(arg(offs + k - 1))\n%$(nm)l$s = load $vt, ptr %$(nm)p$s, align 2\n"
        end
        o *= joinv(nm, ["$(nm)l$s" for s in 0:(nseg - 1)])
    end
    for (i, nm) in enumerate(("pri", "padj", "sec", "sadj", "pt0", "pt1", "st0", "st1"))
        o *= splat16(nm, arg(par + i - 1))
    end
    o *= "%zero = shufflevector <16 x i16> zeroinitializer, <16 x i16> poison, <16 x i32> zeroinitializer\n"
    for (nm, thr, adj) in (("p1", "pri", "padj"), ("p2", "pri", "padj"), ("p3", "pri", "padj"), ("p4", "pri", "padj"),
                           ("s1", "sec", "sadj"), ("s2", "sec", "sadj"), ("s3", "sec", "sadj"), ("s4", "sec", "sadj"),
                           ("s5", "sec", "sadj"), ("s6", "sec", "sadj"), ("s7", "sec", "sadj"), ("s8", "sec", "sadj"))
        o *= """
        %$(nm)d = sub <16 x i16> %$nm, %x
        %$(nm)n = icmp slt <16 x i16> %$(nm)d, %zero
        %$(nm)m = sub <16 x i16> %zero, %$(nm)d
        %$(nm)a = select <16 x i1> %$(nm)n, <16 x i16> %$(nm)m, <16 x i16> %$(nm)d
        %$(nm)s = ashr <16 x i16> %$(nm)a, %$adj
        %$(nm)t = sub <16 x i16> %$thr, %$(nm)s
        %$(nm)g = icmp sgt <16 x i16> %$(nm)t, %zero
        %$(nm)u = select <16 x i1> %$(nm)g, <16 x i16> %$(nm)t, <16 x i16> %zero
        %$(nm)h = icmp slt <16 x i16> %$(nm)u, %$(nm)a
        %$(nm)v = select <16 x i1> %$(nm)h, <16 x i16> %$(nm)u, <16 x i16> %$(nm)a
        %$(nm)w = sub <16 x i16> %zero, %$(nm)v
        %$(nm)c = select <16 x i1> %$(nm)n, <16 x i16> %$(nm)w, <16 x i16> %$(nm)v
        """
    end
    o *= """
    %pa = add <16 x i16> %p1c, %p2c
    %pb = add <16 x i16> %p3c, %p4c
    %sa1 = add <16 x i16> %s1c, %s2c
    %sa2 = add <16 x i16> %s3c, %s4c
    %sa = add <16 x i16> %sa1, %sa2
    %sb1 = add <16 x i16> %s5c, %s6c
    %sb2 = add <16 x i16> %s7c, %s8c
    %sb = add <16 x i16> %sb1, %sb2
    %wpa = mul <16 x i16> %pa, %pt0
    %wpb = mul <16 x i16> %pb, %pt1
    %wsa = mul <16 x i16> %sa, %st0
    %wsb = mul <16 x i16> %sb, %st1
    %sum1 = add <16 x i16> %wpa, %wpb
    %sum2 = add <16 x i16> %wsa, %wsb
    %sum = add <16 x i16> %sum1, %sum2
    %neg = icmp slt <16 x i16> %sum, %zero
    %negi = sext <16 x i1> %neg to <16 x i16>
    %r8 = add <16 x i16> %sum, <$(join(fill("i16 8", 16), ", "))>
    %r9 = add <16 x i16> %r8, %negi
    %r = ashr <16 x i16> %r9, <$(join(fill("i16 4", 16), ", "))>
    %y = add <16 x i16> %x, %r
    """
    prev_mx, prev_mn = "%x", "%x"
    for (i, nm) in enumerate(("p1", "p2", "p3", "p4", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8"))
        o *= "%mxc$i = icmp sgt <16 x i16> %$nm, $prev_mx\n%mx$i = select <16 x i1> %mxc$i, <16 x i16> %$nm, <16 x i16> $prev_mx\n"
        o *= "%mnc$i = icmp slt <16 x i16> %$nm, $prev_mn\n%mn$i = select <16 x i1> %mnc$i, <16 x i16> %$nm, <16 x i16> $prev_mn\n"
        prev_mx, prev_mn = "%mx$i", "%mn$i"
    end
    o *= """
    %lc = icmp slt <16 x i16> %y, $prev_mn
    %y1 = select <16 x i1> %lc, <16 x i16> $prev_mn, <16 x i16> %y
    %hc = icmp sgt <16 x i16> %y1, $prev_mx
    %out = select <16 x i1> %hc, <16 x i16> $prev_mx, <16 x i16> %y1
    """
    for s in 0:(nseg - 1)
        o *= "%o$s = shufflevector <16 x i16> %out, <16 x i16> poison, $(av1_ir_lanes((s * len):(s * len + len - 1)))\n"
        o *= "store $vt %o$s, ptr $(arg(nseg + s)), align 2\n"
    end
    o * "ret void\n"
end
const AV1_IR_CDEF2 = av1_ir_cdef(2)
const AV1_IR_CDEF4 = av1_ir_cdef(4)
const AV1_CDEF_ARGS2 = Tuple{Ptr{UInt16},Ptr{UInt16},Ptr{UInt16},Ptr{UInt16},ntuple(_ -> Int, 12)...,ntuple(_ -> Int16, 8)...}
const AV1_CDEF_ARGS4 = Tuple{ntuple(_ -> Ptr{UInt16}, 8)...,ntuple(_ -> Int, 12)...,ntuple(_ -> Int16, 8)...}
"Two runs of 8 samples of the CDEF filter (av1_ir_cdef): sources a, b, destinations da, db, offsets `o`, parameters `T`."
@inline av1_cdef16x2!(a::Ptr{UInt16}, b::Ptr{UInt16}, da::Ptr{UInt16}, db::Ptr{UInt16}, o::NTuple{12,Int}, T::NTuple{8,Int16}) =
    Base.llvmcall(AV1_IR_CDEF2, Cvoid, AV1_CDEF_ARGS2, a, b, da, db, o..., T...)
"Four runs of 4 samples of the CDEF filter (av1_ir_cdef)."
@inline av1_cdef16x4!(a::Ptr{UInt16}, b::Ptr{UInt16}, c::Ptr{UInt16}, e::Ptr{UInt16}, da::Ptr{UInt16}, db::Ptr{UInt16},
                      dc::Ptr{UInt16}, de::Ptr{UInt16}, o::NTuple{12,Int}, T::NTuple{8,Int16}) =
    Base.llvmcall(AV1_IR_CDEF4, Cvoid, AV1_CDEF_ARGS4, a, b, c, e, da, db, dc, de, o..., T...)
