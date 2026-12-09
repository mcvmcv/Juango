# --- SVG images: sized, cropped and resized by rewriting the root element (Willow's SvgImage) ------------------------
#
# An SVG is never rasterised: a crop sets the root's viewBox, a resize its width and height. Sizes follow browsers:
# a missing or relative width falls back to the height, then the viewBox, then 300×150.

struct SvgError <: Exception
    msg::String
end
Base.showerror(io::IO, e::SvgError) = print(io, "SvgError: ", e.msg)

mutable struct SvgDoc
    text::String
    tagrange::UnitRange{Int}                 # the root <svg ...> start tag
    attrs::Vector{Pair{String,String}}
    width::Float64
    height::Float64
    view_box::NTuple{4,Float64}
    preserve_aspect_ratio::String
end

const SVG_ROOT_RE = r"<svg(?=[\s>/])[^>]*>"s
const SVG_ATTR_RE = r"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(\"[^\"]*\"|'[^']*')"
const SVG_NUMBER = raw"([+-]?(?:\d*\.)?\d+(?:[Ee][+-]?\d+)?)"
const SVG_VIEW_BOX_RE = Regex("^" * SVG_NUMBER * raw"(?:,\s*|\s+)" * SVG_NUMBER * raw"(?:,\s*|\s+)" * SVG_NUMBER *
                              raw"(?:,\s*|\s+)" * SVG_NUMBER * "\$")
const SVG_PAR_RE = r"^none$|^x(Min|Mid|Max)Y(Min|Mid|Max)(\s+(meet|slice))?$"
const SVG_UNIT_RE = r"(?:em|ex|px|in|cm|mm|pt|pc|%)$"
const SVG_COEFFICIENTS = Dict("mm" => 1 / 25.4, "cm" => 1 / 2.54, "in" => 1.0, "pt" => 1 / 72.0, "pc" => 1 / 6.0)

svg_attr(d::SvgDoc, k) = (i = findfirst(p -> p.first == k, d.attrs); i === nothing ? nothing : d.attrs[i].second)
function set_svg_attr!(d::SvgDoc, k, v)
    i = findfirst(p -> p.first == k, d.attrs)
    i === nothing ? push!(d.attrs, k => v) : (d.attrs[i] = k => v)
end

function svg_parse_size(raw)
    v = strip(raw)
    m = match(SVG_UNIT_RE, v)
    unit = m === nothing ? nothing : m.match
    amount = tryparse(Float64, unit === nothing ? v : v[1:end-length(unit)])
    amount === nothing && throw(SvgError("Unable to parse value from '$raw'"))
    amount <= 0 && throw(SvgError("Negative or 0 sizes are invalid ($amount)"))
    amount, unit
end
svg_to_px(size, unit; dpi = 96, font_size_px = 16) =
    unit === nothing || unit == "px" ? size : unit == "em" ? size * font_size_px : unit == "ex" ? size * font_size_px / 2 :
    size * dpi * SVG_COEFFICIENTS[unit]

xml_unescape(s) = replace(s, "&quot;" => "\"", "&apos;" => "'", "&lt;" => "<", "&gt;" => ">", "&amp;" => "&")
xml_escape_attr(s) = replace(s, "&" => "&amp;", "\"" => "&quot;", "<" => "&lt;", ">" => "&gt;")

"Parse an SVG's root element and its size."
function SvgDoc(bytes::AbstractVector{UInt8})
    text = String(copy(bytes))
    m = match(SVG_ROOT_RE, text)
    m === nothing && throw(SvgError("no <svg> element"))
    tag = m.match
    attrs = Pair{String,String}[String(a[1]) => xml_unescape(String(a[2][2:end-1])) for a in eachmatch(SVG_ATTR_RE, tag)]
    d = SvgDoc(text, m.offset:(m.offset + ncodeunits(tag) - 1), attrs, 0.0, 0.0, (0.0, 0.0, 0.0, 0.0), "xMidYMid meet")
    vb = svg_attr(d, "viewBox")
    view_box = nothing
    if vb !== nothing && !isempty(vb)
        mm = match(SVG_VIEW_BOX_RE, strip(vb))
        mm === nothing && throw(SvgError("Unable to parse viewBox value '$vb'"))
        view_box = Tuple(parse.(Float64, mm.captures))
    end
    par = strip(something(svg_attr(d, "preserveAspectRatio"), ""))
    if !isempty(par)
        occursin(SVG_PAR_RE, par) || throw(SvgError("Unable to parse preserveAspectRatio value '$par'"))
        d.preserve_aspect_ratio = par
    end
    wa = svg_attr(d, "width"); ha = svg_attr(d, "height")
    width, wu = wa === nothing || isempty(wa) ? (nothing, nothing) : svg_parse_size(wa)
    height, hu = ha === nothing || isempty(ha) ? (nothing, nothing) : svg_parse_size(ha)
    if width === nothing
        width, wu = height, hu
    elseif height === nothing
        height, hu = width, wu
    elseif wu == "%"
        width, wu = height, hu
    elseif hu == "%"
        height, hu = width, wu
    end
    if (width === nothing && height === nothing) || (wu == "%" && hu == "%")
        d.width, d.height = view_box === nothing ? (300.0, 150.0) : (view_box[3], view_box[4])
    else
        d.width = svg_to_px(width, wu); d.height = svg_to_px(height, hu)
    end
    d.view_box = view_box === nothing ? (0.0, 0.0, d.width, d.height) : view_box
    d
end

svg_num(x) = isinteger(x) ? string(Int(x)) : string(x)
"The document, with its root element's attributes as they are now."
function svg_bytes(d::SvgDoc)
    tag = "<svg" * join(" $(k)=\"$(xml_escape_attr(v))\"" for (k, v) in d.attrs) * (endswith(d.text[d.tagrange], "/>") ? "/>" : ">")
    Vector{UInt8}(d.text[1:prevind(d.text, first(d.tagrange))] * tag * d.text[nextind(d.text, last(d.tagrange)):end])
end

# The scale and offset from the viewport to the viewBox's user space (cairosvg's, as Willow).
function svg_user_space(d::SvgDoc)
    vb = d.view_box
    parts = split(d.preserve_aspect_ratio)
    align = parts[1]; meet_or_slice = length(parts) > 1 ? parts[2] : nothing
    sx = d.width / vb[3]; sy = d.height / vb[4]
    if align == "none"
        xpos = ypos = "min"
    else
        xpos = lowercase(align[2:4]); ypos = lowercase(align[6:end])
        sx = sy = meet_or_slice == "slice" ? max(sx, sy) : min(sx, sy)
    end
    tx = vb[1] * sx; ty = vb[2] * sy
    xpos == "mid" ? (tx -= (d.width - vb[3] * sx) / 2) : xpos == "max" && (tx -= d.width - vb[3] * sx)
    ypos == "mid" ? (ty -= (d.height - vb[4] * sy) / 2) : ypos == "max" && (ty -= d.height - vb[4] * sy)
    sx, sy, tx, ty
end

function svg_crop!(d::SvgDoc, rect)
    l, t, r, b = rect
    (l >= r || t >= b) && throw(SvgError("Invalid crop dimensions: $(Tuple(rect))"))
    sx, sy, tx, ty = svg_user_space(d)
    ul, ut, ur, ub = (l + tx) / sx, (t + ty) / sy, (r + tx) / sx, (b + ty) / sy
    d.view_box = (ul, ut, ur - ul, ub - ut)
    set_svg_attr!(d, "viewBox", join(svg_num.(d.view_box), " "))
    svg_set_size!(d, r - l, b - t)
end
function svg_set_size!(d::SvgDoc, w, h)
    (w < 1 || h < 1) && throw(SvgError("Invalid resize dimensions: ($w, $h)"))
    d.width = w; d.height = h
    set_svg_attr!(d, "width", svg_num(w)); set_svg_attr!(d, "height", svg_num(h))
    d
end

"`(width, height)` of an SVG (as floats), or `nothing` if it can't be read."
svg_size(bytes) = try (d = SvgDoc(bytes); (d.width, d.height)) catch e; e isa SvgError ? nothing : rethrow() end

function run_svg_filter(f::ImageFilter, image, source::AbstractVector{UInt8})
    d = SvgDoc(source)
    t = get_transform(f, image, (d.width, d.height))
    r = round_rect(get_rect(t))
    svg_crop!(d, Tuple(r))
    svg_set_size!(d, t.size[1], t.size[2])
    env = Dict{String,Any}("original-format" => "svg")
    for op in pixel_operations(f)
        op isa DoNothingOperation && continue
        run_operation(op, d, image, env)
    end
    haskey(env, "output-format") && env["output-format"] != "svg" &&
        throw(InvalidFilterSpecError("format-* operations are not supported for SVG images. To skip this conversion " *
                                     "for SVG images, use 'preserve-svg'."))
    svg_bytes(d), "svg"
end
set_background_color_rgb(d::SvgDoc, c) = d
