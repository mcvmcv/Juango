# CRC-32 (ISO 3309, as PNG uses) ----------------------------------------------------------------------

const CRC_TABLE = let t = Vector{UInt32}(undef, 256)
    for n in 0:255
        c = UInt32(n)
        for _ in 1:8
            c = (c & 1) != 0 ? 0xedb88320 ⊻ (c >> 1) : c >> 1
        end
        t[n+1] = c
    end
    t
end

function crc32(chunks::AbstractVector{UInt8}...)
    c = 0xffffffff
    @inbounds for b in chunks, x in b
        c = CRC_TABLE[((c ⊻ x) & 0xff) + 1] ⊻ (c >> 8)
    end
    return c ⊻ 0xffffffff
end
