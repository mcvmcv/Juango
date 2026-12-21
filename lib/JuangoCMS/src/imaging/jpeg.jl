# JPEG, through libjpeg-turbo's TurboJPEG API (JpegTurbo_jll), in memory ---------------------------------------
#
# Decoded with libjpeg's defaults (the accurate integer DCT, fancy upsampling), as Pillow's; the EXIF orientation and
# the Adobe marker (whose CMYK is stored inverted) are read from the markers before the first scan here.

const TJINIT_COMPRESS = Cint(0)
const TJINIT_DECOMPRESS = Cint(1)
const TJPARAM_STOPONWARNING = Cint(0)
const TJPARAM_QUALITY = Cint(3)
const TJPARAM_SUBSAMP = Cint(4)
const TJPARAM_JPEGWIDTH = Cint(5)
const TJPARAM_JPEGHEIGHT = Cint(6)
const TJPARAM_PRECISION = Cint(7)
const TJPARAM_COLORSPACE = Cint(8)
const TJPARAM_OPTIMIZE = Cint(11)
const TJPARAM_PROGRESSIVE = Cint(12)
const TJPF_RGB = Cint(0)
const TJPF_GRAY = Cint(6)
const TJPF_CMYK = Cint(11)
const TJCS_GRAY = Cint(2)
const TJCS_CMYK = Cint(3)
const TJCS_YCCK = Cint(4)
const TJSAMP_420 = Cint(2)
const TJSAMP_GRAY = Cint(3)
const TJERR_WARNING = Cint(0)

tj_error(h::Ptr{Cvoid}) = unsafe_string(ccall((:tj3GetErrorStr, libturbojpeg), Cstring, (Ptr{Cvoid},), h))
tj_set!(h::Ptr{Cvoid}, param::Cint, value::Integer) =
    ccall((:tj3Set, libturbojpeg), Cint, (Ptr{Cvoid}, Cint, Cint), h, param, value) == 0 ||
        throw(ErrorException("libjpeg-turbo: " * tj_error(h)))
tj_get(h::Ptr{Cvoid}, param::Cint) = Int(ccall((:tj3Get, libturbojpeg), Cint, (Ptr{Cvoid}, Cint), h, param))

# The EXIF orientation in an APP1 segment, or 1.
function exif_orientation(seg::AbstractVector{UInt8})
    length(seg) >= 14 && seg[1:6] == b"Exif\0\0" || return 1
    t = view(seg, 7:length(seg))
    length(t) >= 8 || return 1
    little = t[1] == UInt8('I')
    r16(i) = little ? Int(le16(t, i)) : Int(be16(t, i))
    r32(i) = little ? Int(le32(t, i)) : Int(be32(t, i))
    ifd = r32(5) + 1
    ifd + 1 <= length(t) || return 1
    n = r16(ifd)
    for e in 0:(n - 1)
        p = ifd + 2 + 12e
        p + 11 <= length(t) || break
        if r16(p) == 0x0112
            o = r16(p + 8)
            return 1 <= o <= 8 ? o : 1
        end
    end
    return 1
end

# The markers before the first scan: (EXIF orientation, whether there's an Adobe APP14 marker).
function jpeg_markers(b::Vector{UInt8})
    orientation = 1
    adobe = false
    pos = 3
    n = length(b)
    while pos + 3 <= n
        b[pos] == 0xff || break
        marker = b[pos+1]
        if marker == 0xff
            pos += 1
            continue
        end
        (marker == 0xda || marker == 0xd9) && break
        if marker == 0x01 || 0xd0 <= marker <= 0xd7
            pos += 2
            continue
        end
        len = Int(be16(b, pos + 2))
        len >= 2 || break
        seg = view(b, (pos + 4):min(pos + 1 + len, n))
        if marker == 0xe1 && orientation == 1
            orientation = exif_orientation(seg)
        elseif marker == 0xee
            adobe |= length(seg) >= 5 && seg[1:5] == b"Adobe"
        end
        pos += 2 + len
    end
    orientation, adobe
end

function decode_jpeg(data::Vector{UInt8})
    orientation, adobe = jpeg_markers(data)
    h = ccall((:tj3Init, libturbojpeg), Ptr{Cvoid}, (Cint,), TJINIT_DECOMPRESS)
    h == C_NULL && throw(OutOfMemoryError())
    try
        ccall((:tj3DecompressHeader, libturbojpeg), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t), h, data, length(data)) == 0 ||
            throw(ImageDecodeError("corrupt jpeg image: " * tj_error(h)))
        W = tj_get(h, TJPARAM_JPEGWIDTH); H = tj_get(h, TJPARAM_JPEGHEIGHT)
        cs = tj_get(h, TJPARAM_COLORSPACE)
        tj_get(h, TJPARAM_PRECISION) == 8 || throw(UnsupportedImageFormat("jpeg with $(tj_get(h, TJPARAM_PRECISION))-bit samples"))
        ch = cs == TJCS_GRAY ? 1 : (cs == TJCS_CMYK || cs == TJCS_YCCK) ? 4 : 3
        out = Vector{UInt8}(undef, W * H * ch)
        pf = ch == 1 ? TJPF_GRAY : ch == 4 ? TJPF_CMYK : TJPF_RGB
        rc = ccall((:tj3Decompress8, libturbojpeg), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t, Ptr{UInt8}, Cint, Cint),
                   h, data, length(data), out, W * ch, pf)
        # (a warning, such as extraneous bytes, leaves a whole image, as Pillow takes it; a truncated file is an error)
        if rc != 0
            ccall((:tj3GetErrorCode, libturbojpeg), Cint, (Ptr{Cvoid},), h) == TJERR_WARNING &&
                !occursin("Premature end", tj_error(h)) || throw(ImageDecodeError("corrupt jpeg image: " * tj_error(h)))
        end
        if ch == 4
            # CMYK to RGB as Pillow's: an Adobe file's CMYK is stored inverted
            rgb = Vector{UInt8}(undef, W * H * 3)
            for i in 0:(W * H - 1)
                k = Int(out[4i+4]); adobe || (k = 255 - k)
                for c in 1:3
                    v = Int(out[4i+c]); adobe || (v = 255 - v)
                    t = v * k + 128
                    rgb[3i+c] = UInt8((t + (t >> 8)) >> 8)
                end
            end
            out = rgb; ch = 3
        end
        return Raster(W, H, ch, out; format = :jpeg, orientation)
    finally
        ccall((:tj3Destroy, libturbojpeg), Cvoid, (Ptr{Cvoid},), h)
    end
end

"""
    save_as_jpeg(img; quality=85, progressive=false, optimize=true) -> Vector{UInt8}

Encode as a JFIF JPEG with libjpeg-turbo, as Pillow's `save(..., "JPEG", quality=, progressive=, optimize=)`: grey
images as one component, others as YCbCr with 4:2:0 chroma. Alpha is dropped (composite onto a background first).
`optimize` computes Huffman tables for the image; `progressive` writes libjpeg's standard progressive scans.
"""
function save_as_jpeg(r::Raster; quality::Integer = 85, progressive::Bool = false, optimize::Bool = true)
    img = convert_channels(r, r.channels <= 2 ? 1 : 3)
    h = ccall((:tj3Init, libturbojpeg), Ptr{Cvoid}, (Cint,), TJINIT_COMPRESS)
    h == C_NULL && throw(OutOfMemoryError())
    buf = Ref{Ptr{UInt8}}(C_NULL)
    len = Ref{Csize_t}(0)
    try
        tj_set!(h, TJPARAM_QUALITY, clamp(quality, 1, 100))
        tj_set!(h, TJPARAM_SUBSAMP, img.channels == 1 ? TJSAMP_GRAY : TJSAMP_420)
        tj_set!(h, TJPARAM_OPTIMIZE, optimize)
        tj_set!(h, TJPARAM_PROGRESSIVE, progressive)
        ccall((:tj3Compress8, libturbojpeg), Cint,
              (Ptr{Cvoid}, Ptr{UInt8}, Cint, Cint, Cint, Cint, Ref{Ptr{UInt8}}, Ref{Csize_t}),
              h, img.data, img.width, img.width * img.channels, img.height, img.channels == 1 ? TJPF_GRAY : TJPF_RGB, buf, len) == 0 ||
            throw(ErrorException("libjpeg-turbo: " * tj_error(h)))
        return unsafe_wrap(Array, buf[], Int(len[])) |> copy
    finally
        buf[] == C_NULL || ccall((:tj3Free, libturbojpeg), Cvoid, (Ptr{Cvoid},), buf[])
        ccall((:tj3Destroy, libturbojpeg), Cvoid, (Ptr{Cvoid},), h)
    end
end
