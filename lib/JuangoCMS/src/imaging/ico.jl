# ICO output (Pillow's IcoImagePlugin `_save`, which Wagtail's format-ico uses): the image at each of the standard icon
# sizes it's at least as big as (each fitted in its square, keeping its proportions, as Pillow's thumbnail), each a PNG
# in the icon (the PNG-in-ICO form of Windows Vista and later).

const ICO_SIZES = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]

"An image fitted in `w`×`h` (keeping its proportions; never enlarged), as Pillow's `thumbnail`."
function ico_fit(img::Raster, w::Int, h::Int)
    iw, ih = img.width, img.height
    (iw <= w && ih <= h) && return img
    s = min(w / iw, h / ih)
    resize(img, (max(1, round(Int, iw * s)), max(1, round(Int, ih * s))))
end

"""
    save_as_ico(img; sizes = nothing) -> Vector{UInt8}

An ICO file of the image: by default at each of the sizes 16, 24, 32, 48, 64, 128 and 256 pixels square that it's at least
as big as (an image smaller than 16 pixels, or with no such size, at its own size, up to 256), each frame a PNG.
"""
function save_as_ico(img::Raster; sizes = nothing)
    want = sizes === nothing ? ICO_SIZES : [(Int(s[1]), Int(s[2])) for s in sizes]
    fit = [s for s in want if s[1] <= img.width && s[2] <= img.height && s[1] <= 256 && s[2] <= 256]
    isempty(fit) && (fit = [(min(img.width, 256), min(img.height, 256))])
    frames = Raster[]
    seen = Set{Tuple{Int,Int}}()
    for (w, h) in sort(unique(fit))
        f = ico_fit(img, w, h)
        (f.width, f.height) in seen && continue
        push!(seen, (f.width, f.height)); push!(frames, f)
    end
    pngs = [save_as_png(f) for f in frames]
    io = IOBuffer()
    write(io, htol(UInt16(0)), htol(UInt16(1)), htol(UInt16(length(frames))))          # ICONDIR: reserved, type 1 (icon), count
    offset = 6 + 16 * length(frames)
    for (f, p) in zip(frames, pngs)                                                       # ICONDIRENTRY each
        write(io, UInt8(f.width >= 256 ? 0 : f.width), UInt8(f.height >= 256 ? 0 : f.height), UInt8(0), UInt8(0),
              htol(UInt16(1)), htol(UInt16(32)), htol(UInt32(length(p))), htol(UInt32(offset)))
        offset += length(p)
    end
    for p in pngs
        write(io, p)
    end
    take!(io)
end
