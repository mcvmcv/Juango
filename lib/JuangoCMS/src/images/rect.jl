# --- rectangles and vectors (Wagtail's wagtail.images.rect) --------------------------------------------------------

"A point or size: `v.x`, `v.y`, and iterable as `(x, y)`."
struct Vec2
    x::Float64
    y::Float64
end
Vec2(t::Tuple) = Vec2(t[1], t[2])
Base.iterate(v::Vec2, s = 1) = s == 1 ? (v.x, 2) : s == 2 ? (v.y, 3) : nothing
Base.length(::Vec2) = 2
Base.getindex(v::Vec2, i::Integer) = (v.x, v.y)[i]
Base.Tuple(v::Vec2) = (v.x, v.y)
Base.:(==)(a::Vec2, b::Vec2) = a.x == b.x && a.y == b.y
Base.:(==)(a::Vec2, b::Tuple) = (a.x, a.y) == b
Base.:(==)(a::Tuple, b::Vec2) = b == a
Base.show(io::IO, v::Vec2) = print(io, "Vector(x: ", trunc(Int, v.x), ", y: ", trunc(Int, v.y), ")")

"""
    Rect(left, top, right, bottom)

A rectangle in image coordinates, iterable as its four sides; `rect_width`, `rect_height`, `rect_size` and
`rect_centroid` (in templates `r.width`, `r.height`, `r.size`, `r.centroid`, `r.x`, `r.y`). `Rect.from_point` is `rect_from_point(x, y, width, height)`.
"""
struct Rect
    left::Float64
    top::Float64
    right::Float64
    bottom::Float64
end
Rect(t::Union{Tuple,AbstractVector}) = Rect(t[1], t[2], t[3], t[4])
Rect(r::Rect) = r
"A rectangle of the size centred on (x, y) (Wagtail's `Rect.from_point`)."
rect_from_point(x, y, width, height) = Rect(x - width / 2, y - height / 2, x + width / 2, y + height / 2)

Base.iterate(r::Rect, s = 1) = s <= 4 ? ((r.left, r.top, r.right, r.bottom)[s], s + 1) : nothing
Base.length(::Rect) = 4
Base.getindex(r::Rect, i::Integer) = (r.left, r.top, r.right, r.bottom)[i]
Base.Tuple(r::Rect) = (r.left, r.top, r.right, r.bottom)
Base.:(==)(a::Rect, b::Rect) = Tuple(a) == Tuple(b)
Base.:(==)(a::Rect, b::Tuple) = Tuple(a) == b
Base.show(io::IO, r::Rect) = print(io, "Rect(left: ", trunc(Int, r.left), ", top: ", trunc(Int, r.top), ", right: ",
                                   trunc(Int, r.right), ", bottom: ", trunc(Int, r.bottom), ")")

rect_size(r::Rect) = Vec2(r.right - r.left, r.bottom - r.top)
rect_centroid(r::Rect) = Vec2((r.left + r.right) / 2, (r.top + r.bottom) / 2)
"The rectangle resized about its centre."
with_size(r::Rect, sz) = (c = rect_centroid(r); Rect(c[1] - sz[1] / 2, c[2] - sz[2] / 2, c[1] + sz[1] / 2, c[2] + sz[2] / 2))
"The rectangle moved to centre on the point."
with_centroid(r::Rect, c) = (s = rect_size(r); Rect(c[1] - s[1] / 2, c[2] - s[2] / 2, c[1] + s[1] / 2, c[2] + s[2] / 2))

rect_width(r::Rect) = r.right - r.left
rect_height(r::Rect) = r.bottom - r.top
# (no getproperty method: see the getproperty load regression; templates get the computed attributes from tattr)
function rect_attr(r::Rect, s::Symbol)
    s === :width && return rect_width(r)
    s === :height && return rect_height(r)
    s === :size && return rect_size(r)
    s === :centroid && return rect_centroid(r)
    (s === :x || s === :centroid_x) && return rect_centroid(r).x
    (s === :y || s === :centroid_y) && return rect_centroid(r).y
    getfield(r, s)
end
Juango.tattr(r::Rect, ::Val{S}) where {S} =
    S in (:left, :top, :right, :bottom, :width, :height, :size, :centroid, :x, :y, :centroid_x, :centroid_y) ? rect_attr(r, S) : Juango.NOTFOUND
Juango.tattr(v::Vec2, ::Val{S}) where {S} = S in (:x, :y) ? getfield(v, S) : Juango.NOTFOUND

"Left and top rounded down, right and bottom up."
round_rect(r::Rect) = Rect(floor(r.left), floor(r.top), ceil(r.right), ceil(r.bottom))

"The rectangle moved so `other` covers it completely."
function move_to_clamp(r::Rect, other)
    o = Rect(other)
    l, t, rt, b = Tuple(r)
    if l < o.left
        rt -= l - o.left; l = o.left
    end
    if t < o.top
        b -= t - o.top; t = o.top
    end
    if rt > o.right
        l -= rt - o.right; rt = o.right
    end
    if b > o.bottom
        t -= b - o.bottom; b = o.bottom
    end
    Rect(l, t, rt, b)
end

"The rectangle moved so it covers `other` completely."
function move_to_cover(r::Rect, other)
    o = Rect(other)
    l, t, rt, b = Tuple(r)
    if l > o.left
        rt -= l - o.left; l = o.left
    end
    if t > o.top
        b -= t - o.top; t = o.top
    end
    if rt < o.right
        l += o.right - rt; rt = o.right
    end
    if b < o.bottom
        t += o.bottom - b; b = o.bottom
    end
    Rect(l, t, rt, b)
end

"The bounding box of the rectangle's corners after an `ImageTransform`."
function transform_rect(r::Rect, tr)
    pts = [transform_vector(tr, Vec2(x, y)) for (x, y) in ((r.left, r.top), (r.right, r.top), (r.left, r.bottom), (r.right, r.bottom))]
    Rect(minimum(p.x for p in pts), minimum(p.y for p in pts), maximum(p.x for p in pts), maximum(p.y for p in pts))
end
