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
