# --- image operations and filters (Wagtail's wagtail.images.image_operations and models.Filter) ----------------------
#
#     img = get_rendition(image, "fill-300x200|format-webp")      # a filter spec: operations joined by |
#
# Each operation is `name-arg-arg`: original, fill-WxH[-cN], min-WxH, max-WxH, width-N, height-N, scale-P,
# jpegquality-Q, webpquality-Q, avifquality-Q, format-F[-lossless], bgcolor-RGB. Register more with
# `register_image_operation!("name", MyOperation)` (Wagtail's register_image_operations hook).

"A filter spec that names no operation, or one whose arguments are wrong."
struct InvalidFilterSpecError <: Exception
    msg::String
end
Base.showerror(io::IO, e::InvalidFilterSpecError) = print(io, "InvalidFilterSpecError: ", e.msg)

"A filter asked for an output format there's no encoder for."
struct UnknownOutputImageFormatError <: Exception
    msg::String
end
Base.showerror(io::IO, e::UnknownOutputImageFormatError) = print(io, "UnknownOutputImageFormatError: ", e.msg)

# --- transforms -------------------------------------------------------------------------------------------------------

"""
    ImageTransform(size; image_is_svg=false)

The crops and resizes a filter makes, combined into one size, scale and offset, so they can be done in one
operation and points of the original (a focal point) can be mapped onto the result.
"""
struct ImageTransform
    size::Tuple{Real,Real}
    image_is_svg::Bool
    scale::Tuple{Float64,Float64}
    offset::Tuple{Float64,Float64}
end
function ImageTransform(size; image_is_svg::Bool = false)
    check_transform_size(size; allow_floating_point = image_is_svg)
    ImageTransform(Tuple(size), image_is_svg, (1.0, 1.0), (0.0, 0.0))
end

function check_transform_size(size; allow_floating_point::Bool = false)
    (size isa Tuple && length(size) == 2) || throw(ArgumentError("Image size must be a 2-tuple"))
    allow_floating_point || (isinteger(size[1]) && isinteger(size[2])) ||
        throw(ArgumentError("Image size must be a 2-tuple of integers"))
    (size[1] >= 1 && size[2] >= 1) || throw(DomainError(size, "Image width and height must both be 1 or greater"))
end

"The transform's current size."
transform_size(t::ImageTransform) = t.size

"Resize: stretch the transform to the new size."
function resize_transform(t::ImageTransform, size)
    check_transform_size(size; allow_floating_point = t.image_is_svg)
    ImageTransform(Tuple(size), t.image_is_svg, (t.scale[1] * size[1] / t.size[1], t.scale[2] * size[2] / t.size[2]), t.offset)
end

"Crop to the rectangle (in the transform's current coordinates)."
function crop_transform(t::ImageTransform, rect::Rect)
    sz = (rect_width(rect), rect_height(rect))
    t.image_is_svg || (sz = (Int(sz[1]), Int(sz[2])))
    check_transform_size(sz; allow_floating_point = t.image_is_svg)
    ImageTransform(sz, t.image_is_svg, t.scale, (t.offset[1] - rect.left / t.scale[1], t.offset[2] - rect.top / t.scale[2]))
end

"Where a point of the source image ends up in the result."
transform_vector(t::ImageTransform, v) = Vec2((v[1] + t.offset[1]) * t.scale[1], (v[2] + t.offset[2]) * t.scale[2])
"Where a point of the result came from in the source image."
untransform_vector(t::ImageTransform, v) = Vec2(v[1] / t.scale[1] - t.offset[1], v[2] / t.scale[2] - t.offset[2])
"The region of the source image to crop."
get_rect(t::ImageTransform) =
    Rect(-t.offset[1], -t.offset[2], -t.offset[1] + t.size[1] / t.scale[1], -t.offset[2] + t.size[2] / t.scale[2])

# --- operations -------------------------------------------------------------------------------------------------------

"An operation in a filter spec. Transform operations change the size (`run_operation(op, transform, image)`); filter
operations change the pixels or the output (`run_operation(op, willow, image, env)`)."
abstract type ImageOperation end
abstract type TransformOperation <: ImageOperation end
abstract type FilterOperation <: ImageOperation end

"The image fields whose values change an operation's result (a focal point), so they're part of a rendition's key."
vary_fields(::ImageOperation) = ()

spec_int(s) = (v = tryparse(Int, strip(s)); v === nothing ? throw(ArgumentError("invalid literal for int(): '$s'")) : v)
spec_float(s) = (v = tryparse(Float64, strip(s)); v === nothing ? throw(ArgumentError("could not convert string to float: '$s'")) : v)
function spec_size(s)
    parts = split(s, "x")
    length(parts) == 2 || throw(ArgumentError("expected WIDTHxHEIGHT, got '$s'"))
    spec_int(parts[1]), spec_int(parts[2])
end

"""
    make_operation(T, method, args...)

Construct operation `T` from a spec's parts (`"fill", "800x600", "c50"`), as Wagtail's `Operation.__init__`:
wrong arguments are an `InvalidFilterSpecError`.
"""
function make_operation(@nospecialize(T), method::AbstractString, args::AbstractString...)
    try
        return construct_operation(T, String(method), String.(args)...)
    catch e
        (e isa MethodError || e isa ArgumentError || e isa DomainError || e isa InexactError) || rethrow()
        throw(InvalidFilterSpecError(e isa MethodError ? "wrong number of arguments for $(method)" : sprint(showerror, e)))
    end
end

struct DoNothingOperation <: FilterOperation
    method::String
end
construct_operation(::Type{DoNothingOperation}, method::String) = DoNothingOperation(method)
run_operation(::DoNothingOperation, willow, image, env) = willow

struct FillOperation <: TransformOperation
    method::String
    width::Int
    height::Int
    crop_closeness::Float64
end
function construct_operation(::Type{FillOperation}, method::String, size::String, extra::String...)
    w, h = spec_size(size)
    closeness = 0
    for part in extra
        startswith(part, "c") || throw(ArgumentError("Unrecognised filter spec part: $part"))
        closeness = spec_int(part[2:end])
    end
    FillOperation(method, w, h, min(closeness / 100, 1))
end
vary_fields(::FillOperation) = (:focal_point_width, :focal_point_height, :focal_point_x, :focal_point_y)

function run_operation(op::FillOperation, transform, image)
    image_width, image_height = transform_size(transform)
    fp = get_focal_point(image)
    crop_aspect_ratio = op.width / op.height
    crop_max_scale = min(image_width, image_height * crop_aspect_ratio)
    crop_max_width = crop_max_scale
    crop_max_height = crop_max_scale / crop_aspect_ratio
    crop_width = crop_max_width
    crop_height = crop_max_height
    if fp !== nothing
        crop_min_scale = max(rect_width(fp), rect_height(fp) * crop_aspect_ratio)
        crop_min_width = crop_min_scale
        crop_min_height = crop_min_scale / crop_aspect_ratio
        if !(crop_min_scale >= crop_max_scale)
            max_crop_closeness = max(1 - (op.width - crop_min_width) / (crop_max_width - crop_min_width),
                                     1 - (op.height - crop_min_height) / (crop_max_height - crop_min_height))
            crop_closeness = min(op.crop_closeness, max_crop_closeness)
            if 1 >= crop_closeness >= 0
                crop_width = crop_max_width + (crop_min_width - crop_max_width) * crop_closeness
                crop_height = crop_max_height + (crop_min_height - crop_max_height) * crop_closeness
            end
        end
    end
    fp_x, fp_y = fp !== nothing ? Tuple(rect_centroid(fp)) : (image_width / 2, image_height / 2)
    fp_u = fp_x / image_width
    fp_v = fp_y / image_height
    crop_x = fp_x - (fp_u - 0.5) * crop_width
    crop_y = fp_y - (fp_v - 0.5) * crop_height
    rect = rect_from_point(crop_x, crop_y, crop_width, crop_height)
    fp === nothing || (rect = move_to_cover(rect, fp))
    rect = move_to_clamp(rect, Rect(0, 0, image_width, image_height))
    transform = crop_transform(transform, round_rect(rect))
    aftercrop_width, _ = transform_size(transform)
    scale = op.width / aftercrop_width
    scale < 1.0 && (transform = resize_transform(transform, (op.width, op.height)))
    transform
end

struct MinMaxOperation <: TransformOperation
    method::String
    width::Int
    height::Int
end
construct_operation(::Type{MinMaxOperation}, method::String, size::String) = MinMaxOperation(method, spec_size(size)...)
function run_operation(op::MinMaxOperation, transform, image)
    image_width, image_height = transform_size(transform)
    horz_scale = op.width / image_width
    vert_scale = op.height / image_height
    if op.method == "min"
        (image_width <= op.width || image_height <= op.height) && return transform
        if horz_scale > vert_scale
            width = op.width; height = trunc(Int, image_height * horz_scale)
        else
            width = trunc(Int, image_width * vert_scale); height = op.height
        end
    elseif op.method == "max"
        (image_width <= op.width && image_height <= op.height) && return transform
        if horz_scale < vert_scale
            width = op.width; height = trunc(Int, image_height * horz_scale)
        else
            width = trunc(Int, image_width * vert_scale); height = op.height
        end
    else
        return transform
    end
    resize_transform(transform, (max(width, 1), max(height, 1)))
end

struct WidthHeightOperation <: TransformOperation
    method::String
    size::Int
end
construct_operation(::Type{WidthHeightOperation}, method::String, size::String) = WidthHeightOperation(method, spec_int(size))
function run_operation(op::WidthHeightOperation, transform, image)
    image_width, image_height = transform_size(transform)
    if op.method == "width"
        image_width <= op.size && return transform
        scale = op.size / image_width
        width = op.size; height = trunc(Int, image_height * scale)
    elseif op.method == "height"
        image_height <= op.size && return transform
        scale = op.size / image_height
        width = trunc(Int, image_width * scale); height = op.size
    else
        return transform
    end
    resize_transform(transform, (max(width, 1), max(height, 1)))
end

struct ScaleOperation <: TransformOperation
    method::String
    percent::Float64
end
construct_operation(::Type{ScaleOperation}, method::String, percent::String) = ScaleOperation(method, spec_float(percent))
function run_operation(op::ScaleOperation, transform, image)
    image_width, image_height = transform_size(transform)
    scale = op.percent / 100
    resize_transform(transform, (max(trunc(Int, image_width * scale), 1), max(trunc(Int, image_height * scale), 1)))
end

for (T, key, label) in ((:JPEGQualityOperation, "jpeg-quality", "JPEG"), (:WebPQualityOperation, "webp-quality", "WebP"),
                        (:AvifQualityOperation, "avif-quality", "AVIF"))
    @eval begin
        struct $T <: FilterOperation
            method::String
            quality::Int
        end
        function construct_operation(::Type{$T}, method::String, quality::String)
            q = spec_int(quality)
            q > 100 && throw(ArgumentError($(label * " quality must not be higher than 100")))
            $T(method, q)
        end
        run_operation(op::$T, willow, image, env) = (env[$key] = op.quality; nothing)
    end
end

const SUPPORTED_OUTPUT_FORMATS = ["jpeg", "png", "gif", "webp", "avif", "ico", "heic"]

struct FormatOperation <: FilterOperation
    method::String
    format::String
    options::Vector{String}
end
function construct_operation(::Type{FormatOperation}, method::String, format::String, options::String...)
    format in SUPPORTED_OUTPUT_FORMATS ||
        throw(ArgumentError("Format must be one of: $(join(SUPPORTED_OUTPUT_FORMATS, ", ")). Got: $format"))
    FormatOperation(method, format, collect(options))
end
run_operation(op::FormatOperation, willow, image, env) = (env["output-format"] = op.format; env["output-format-options"] = op.options; nothing)

"""
    parse_color_string("fff") -> (255, 255, 255)

A CSS 3- or 6-digit hex colour, without the `#`.
"""
function parse_color_string(s::AbstractString)
    hex(x) = (v = tryparse(Int, x; base = 16); v === nothing ? throw(ArgumentError("invalid hex colour '$s'")) : v)
    length(s) == 3 && return (hex(s[1:1]) * 17, hex(s[2:2]) * 17, hex(s[3:3]) * 17)
    length(s) == 6 && return (hex(s[1:2]), hex(s[3:4]), hex(s[5:6]))
    throw(ArgumentError("Color string must be either 3 or 6 hexadecimal digits long"))
end

struct BackgroundColorOperation <: FilterOperation
    method::String
    color::NTuple{3,Int}
end
construct_operation(::Type{BackgroundColorOperation}, method::String, color::String) =
    BackgroundColorOperation(method, parse_color_string(color))
run_operation(op::BackgroundColorOperation, willow, image, env) = set_background_color_rgb(willow, op.color)

const IMAGE_OPERATIONS = Dict{String,Any}(
    "original" => DoNothingOperation, "fill" => FillOperation, "min" => MinMaxOperation, "max" => MinMaxOperation,
    "width" => WidthHeightOperation, "height" => WidthHeightOperation, "scale" => ScaleOperation,
    "jpegquality" => JPEGQualityOperation, "webpquality" => WebPQualityOperation, "avifquality" => AvifQualityOperation,
    "format" => FormatOperation, "bgcolor" => BackgroundColorOperation)

"""
    register_image_operation!(name, T)

Add an operation to filter specs (Wagtail's `register_image_operations` hook): `T <: TransformOperation` or
`FilterOperation`, with `construct_operation(::Type{T}, method, args...)` and `run_operation`.
"""
register_image_operation!(name::AbstractString, @nospecialize(T)) = (IMAGE_OPERATIONS[String(name)] = T; nothing)

# --- filters ----------------------------------------------------------------------------------------------------------

"""
    ImageFilter(spec)

One or more operations, `"fill-200x200|format-webp"`, applied to an image to make a rendition (Wagtail's `Filter`).
Two filters with the same spec are equal.
"""
struct ImageFilter
    spec::String
    ops::Base.RefValue{Any}
end
ImageFilter(spec::AbstractString) = ImageFilter(String(spec), Ref{Any}(nothing))
ImageFilter(f::ImageFilter) = f
ImageFilter(; spec) = ImageFilter(spec)
Base.:(==)(a::ImageFilter, b::ImageFilter) = a.spec == b.spec
Base.hash(f::ImageFilter, h::UInt) = hash(f.spec, hash(:ImageFilter, h))
Base.show(io::IO, f::ImageFilter) = print(io, "ImageFilter(", repr(f.spec), ")")

const SPEC_PATTERN = r"^[A-Za-z0-9_\-\.]+$"
const PIPE_SPEC_PATTERN = r"^[A-Za-z0-9_\-\.\|]+$"
const EXPANDING_SPEC_PATTERN = r"^[A-Za-z0-9_\-\.{},]+$"
const PIPE_EXPANDING_SPEC_PATTERN = r"^[A-Za-z0-9_\-\.{},\|]+$"

"""
    expand_spec(spec) -> Vector{String}

Brace expansions to specs: `"width-{100,200}"` is `["width-100", "width-200"]`. Takes a list, or a string split on
`|` (or spaces).
"""
function expand_spec(spec)
    segs = spec isa AbstractString ? split(spec, occursin('|', spec) ? "|" : " ") : collect(spec)
    expanded = Vector{Vector{String}}()
    for seg in segs
        if occursin('{', seg) && occursin('}', seg)
            prefix, rest = split(seg, "{"; limit = 2)
            opts, suffix = split(rest, "}"; limit = 2)
            push!(expanded, [prefix * o * suffix for o in split(opts, ",")])
        else
            push!(expanded, [String(seg)])
        end
    end
    out = String[""]
    for (i, choices) in enumerate(expanded)
        out = [i == 1 ? c : o * "|" * c for o in out for c in choices]
    end
    out
end

"The filter's operations, parsed from its spec (an unknown name or bad arguments: `InvalidFilterSpecError`)."
function filter_operations(f::ImageFilter)
    f.ops[] === nothing || return f.ops[]::Vector{ImageOperation}
    ops = ImageOperation[]
    for op_spec in split(f.spec, "|")
        parts = split(op_spec, "-")
        T = get(IMAGE_OPERATIONS, parts[1], nothing)
        T === nothing && throw(InvalidFilterSpecError("Unrecognised operation: $(parts[1])"))
        push!(ops, make_operation(T, parts...))
    end
    f.ops[] = ops
    ops
end
transform_operations(f::ImageFilter) = ImageOperation[o for o in filter_operations(f) if o isa TransformOperation]
pixel_operations(f::ImageFilter) = ImageOperation[o for o in filter_operations(f) if o isa FilterOperation]

"The filter's transform operations applied to an image of `size` (the image's own by default)."
function get_transform(f::ImageFilter, image, size = nothing)
    size === nothing && (size = (image.width, image.height))
    t = ImageTransform(Tuple(size); image_is_svg = is_svg(image))
    for op in transform_operations(f)
        t = run_operation(op, t, image)
    end
    t
end

"""
    get_cache_key(filter, image) -> String

The part of a rendition's key that depends on the image's fields (its focal point, for `fill`): 8 hex digits, or
`""` when no operation varies with the image.
"""
function get_cache_key(f::ImageFilter, image)
    parts = String[]
    for op in filter_operations(f), field in vary_fields(op)
        v = getproperty(image, field)
        push!(parts, v === nothing ? "None" : string(v))
    end
    isempty(parts) && return ""
    bytes2hex(Juango.SHA.sha1(join(parts, "-")))[1:8]
end

const DEFAULT_FORMAT_CONVERSIONS = Dict("bmp" => "png", "heic" => "jpeg")

"""
    run_filter(filter, image, source_bytes) -> (bytes, format)

Make the rendition: orient, crop and resize the image as the transform says, apply the filter operations, and encode
in the output format (`format-…`, else the original's, with bmp → png, heic → jpeg and unanimated GIF → png, and
`WAGTAILIMAGES_FORMAT_CONVERSIONS`).
"""
function run_filter(f::ImageFilter, image, source::AbstractVector{UInt8})
    original_format = String(Imaging.image_format(source))
    original_format == "svg" && return run_svg_filter(f, image, source)
    willow = Imaging.open_image(source)
    willow = Imaging.auto_orient(willow)
    t = get_transform(f, image, Imaging.get_size(willow))
    r = round_rect(get_rect(t))
    willow = Imaging.crop(willow, (Int(r.left), Int(r.top), Int(r.right), Int(r.bottom)))
    willow = Imaging.resize(willow, (Int(t.size[1]), Int(t.size[2])))
    env = Dict{String,Any}("original-format" => original_format)
    for op in pixel_operations(f)
        w2 = run_operation(op, willow, image, env)
        w2 === nothing || (willow = w2)
    end
    output_format = if haskey(env, "output-format")
        env["output-format"]
    else
        conv = copy(DEFAULT_FORMAT_CONVERSIONS)
        Imaging.has_animation(willow) || (conv["gif"] = "png")
        for (k, v) in pairs(something(get(Juango.settings, :WAGTAILIMAGES_FORMAT_CONVERSIONS, nothing), Dict()))
            conv[string(k)] = string(v)
        end
        get(conv, original_format, original_format)
    end
    if output_format == "jpeg"
        quality = get(env, "jpeg-quality", something(get(Juango.settings, :WAGTAILIMAGES_JPEG_QUALITY, nothing), 76))
        Imaging.has_alpha(willow) && (willow = Imaging.set_background_color_rgb(willow, (255, 255, 255)))
        return Imaging.save_as_jpeg(willow; quality = quality, progressive = true, optimize = true), "jpeg"
    elseif output_format == "png"
        return Imaging.save_as_png(willow; optimize = true), "png"
    elseif output_format == "gif"
        # an animation stays animated: every frame cropped, resized and filtered as the first (Wagtail's Wand)
        anim = animation_frames(f, willow, image, source, original_format, r, t, env)
        anim === nothing || return Imaging.save_as_gif_animated(anim[1], [round(Int, d / 10) for d in anim[2]]; loop = anim[3]), "gif"
        return Imaging.save_as_gif(willow), "gif"
    elseif output_format == "webp"
        # lossy with webpquality (or WAGTAILIMAGES_WEBP_QUALITY), unless format-webp-lossless (Wagtail's); an animated
        # GIF or WebP stays animated (#440), with the method and key frames of Wagtail's (Willow's Wand plugin, so
        # ImageMagick's WebP writer: libwebp's method 4; not Pillow's save_all, method 0: #471)
        lossless = "lossless" in get(env, "output-format-options", String[])
        quality = get(env, "webp-quality", something(get(Juango.settings, :WAGTAILIMAGES_WEBP_QUALITY, nothing), 80))
        anim = animation_frames(f, willow, image, source, original_format, r, t, env)
        anim === nothing || return Imaging.save_as_webp_animated(anim[1], anim[2]; loop = anim[3], lossless, quality, method = 4), "webp"
        return Imaging.save_as_webp(willow; lossless, quality), "webp"
    elseif output_format == "avif"
        # lossy with avifquality (or WAGTAILIMAGES_AVIF_QUALITY, 61 as Wagtail's), unless format-avif-lossless; an
        # animation (an AVIF image sequence, GIF or WebP) stays animated, as an image sequence of key frames
        lossless = "lossless" in get(env, "output-format-options", String[])
        quality = get(env, "avif-quality", something(get(Juango.settings, :WAGTAILIMAGES_AVIF_QUALITY, nothing), 61))
        anim = animation_frames(f, willow, image, source, original_format, r, t, env)
        anim === nothing || return Imaging.save_as_avif_animated(anim[1], anim[2]; loop = anim[3], lossless, quality), "avif"
        return Imaging.save_as_avif(willow; lossless, quality), "avif"
    elseif output_format == "ico"
        # (Pillow's ICO writer, as Wagtail's: the image at each standard icon size up to its own, each a PNG)
        return Imaging.save_as_ico(willow), "ico"
    elseif output_format == "heic"
        throw(Imaging.UnsupportedImageFormat(output_format))
    end
    throw(UnknownOutputImageFormatError("Unknown output image format '$output_format'"))
end
set_background_color_rgb(w::Imaging.Raster, c) = Imaging.set_background_color_rgb(w, c)

"""
An animated GIF's, WebP's or AVIF's (image sequence's) frames for a rendition, each cropped, resized and filtered as the first (`willow`, already
done), with their durations in milliseconds and the loop count; `nothing` for a still image.
"""
function animation_frames(f::ImageFilter, willow, image, source::AbstractVector{UInt8}, original_format::AbstractString, r, t, env)
    Imaging.has_animation(willow) || return nothing
    if original_format == "gif"
        frames, delays, loop = Imaging.decode_gif_frames(Vector{UInt8}(source))
        durations = 10 .* delays
    elseif original_format == "webp"
        frames, durations, loop = Imaging.decode_webp_frames(Vector{UInt8}(source))
    elseif original_format == "avif"
        frames, durations, loop = Imaging.decode_avif_frames(Vector{UInt8}(source))
    else
        return nothing
    end
    out = Imaging.Raster[willow]
    for fr in frames[2:end]
        w2 = Imaging.auto_orient(fr)
        w2 = Imaging.crop(w2, (Int(r.left), Int(r.top), Int(r.right), Int(r.bottom)))
        w2 = Imaging.resize(w2, (Int(t.size[1]), Int(t.size[2])))
        env2 = copy(env)
        for op in pixel_operations(f)
            w3 = run_operation(op, w2, image, env2)
            w3 === nothing || (w2 = w3)
        end
        push!(out, w2)
    end
    out, durations, loop
end
