# GIS: PROJ (PROJ_jll's C API): spatial references' definitions and coordinate transformations ----------------------
#
#     transform(Point(-104.609, 38.255; srid = 4326), 2774)          # a new geometry in EPSG:2774
#     transform(g, SpatialReference("+proj=utm +zone=59 +south +datum=WGS84"))
#     ct = CoordTransform(SpatialReference(4326), SpatialReference(3857)); ct(g); transform(g, ct)
#
# PROJ does what GDAL asks of it for Django: EPSG codes from PROJ's database (proj.db, shipped in PROJ_jll), a CRS from
# WKT (OGC's or ESRI's) or a PROJ string, its WKT1 (GDAL's flavour, or ESRI's) and PROJ string, the EPSG code that
# matches it (proj_identify), and the transformation between two of them that PROJ judges best (datum shifts from
# its database; grids it doesn't have, with network access off, are left for a ballpark transformation).
#
# PROJ_jll directly rather than Proj.jl: the C calls Juango needs are few, and Proj.jl's CoordinateTransformations
# and GeoFormatTypes would only sit between them and Juango's geometry values.

using PROJ_jll: PROJ_jll, libproj

const PJ_CATEGORY_CRS = Cint(3)
const PJ_TYPE_CRS, PJ_TYPE_BOUND_CRS = Cint(8), Cint(19)
const PJ_WKT1_GDAL, PJ_WKT1_ESRI = Cint(4), Cint(5)
const PJ_PROJ_4 = Cint(1)
const PJ_FWD = Cint(1)

# One PROJ context for the process, used under a lock, as GEOS's (gis_geos.jl); made on first use.
const PROJ_LOCK = ReentrantLock()
const PROJ_CTX = Ref{Ptr{Cvoid}}(C_NULL)
const PROJ_TO_FREE = Ptr{Cvoid}[]                  # (transformations their finalizers gave up)
const PROJ_TO_FREE_LOCK = Threads.SpinLock()
# (and the transformations cached while JuangoGIS precompiled: their pointers are from that process)
proj_reset!() = (PROJ_CTX[] = C_NULL; empty!(PROJ_TO_FREE); empty!(CT_CACHE); nothing)

"The PROJ context (with PROJ_LOCK held), made on first use: PROJ_jll's proj.db, no network, no messages on stderr."
function proj_ctx()
    c = PROJ_CTX[]
    if c == C_NULL
        c = ccall((:proj_context_create, libproj), Ptr{Cvoid}, ())
        ccall((:proj_log_level, libproj), Cint, (Ptr{Cvoid}, Cint), c, 0)
        ccall((:proj_context_set_enable_network, libproj), Cint, (Ptr{Cvoid}, Cint), c, 0)
        paths = [joinpath(PROJ_jll.artifact_dir, "share", "proj")]
        ccall((:proj_context_set_search_paths, libproj), Cvoid, (Ptr{Cvoid}, Cint, Ptr{Cstring}), c, 1, paths)
        PROJ_CTX[] = c
    elseif !isempty(PROJ_TO_FREE)
        lock(PROJ_TO_FREE_LOCK)
        try
            foreach(p -> ccall((:proj_destroy, libproj), Ptr{Cvoid}, (Ptr{Cvoid},), p), PROJ_TO_FREE)
            empty!(PROJ_TO_FREE)
        finally
            unlock(PROJ_TO_FREE_LOCK)
        end
    end
    c
end
"`f(ctx)` with the PROJ context, under its lock."
function with_proj(f)
    lock(PROJ_LOCK)
    try
        f(proj_ctx())
    finally
        unlock(PROJ_LOCK)
    end
end
proj_free(p::Ptr{Cvoid}) = p == C_NULL || ccall((:proj_destroy, libproj), Ptr{Cvoid}, (Ptr{Cvoid},), p)
"PROJ's message for its last error on the context."
function proj_message(ctx)
    e = ccall((:proj_context_errno, libproj), Cint, (Ptr{Cvoid},), ctx)
    e == 0 && return "unknown error"
    m = ccall((:proj_context_errno_string, libproj), Ptr{UInt8}, (Ptr{Cvoid}, Cint), ctx, e)
    m == C_NULL ? "error $e" : unsafe_string(m)
end

"""
A PROJ CRS object for a definition (\"EPSG:4326\", WKT, a PROJ string), to be freed with `proj_free`; an SRSException
when PROJ can't read it as a coordinate reference system.
"""
function proj_crs(ctx, def::AbstractString)
    p = if (m = match(r"^EPSG:(\d+)$", def)) !== nothing
        ccall((:proj_create_from_database, libproj), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Cstring, Cint, Cint, Ptr{Cvoid}),
              ctx, "EPSG", m[1], PJ_CATEGORY_CRS, 0, C_NULL)
    else
        ccall((:proj_create, libproj), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), ctx, def)
    end
    p == C_NULL && throw(SRSException("PROJ can't read this spatial reference ($(proj_message(ctx))): $(first(def, 200))"))
    if ccall((:proj_is_crs, libproj), Cint, (Ptr{Cvoid},), p) == 0
        proj_free(p)
        throw(SRSException("Not a coordinate reference system: $(first(def, 200))"))
    end
    p
end
"A PROJ string with `+type=crs` (as GDAL's importFromProj4 adds), so that PROJ reads it as a CRS."
proj_crs_string(s::AbstractString) = occursin(r"\+type=crs\b", s) ? String(s) : string(strip(s), " +type=crs")
"The WKT of a CRS: GDAL's WKT1 (`PJ_WKT1_GDAL`) or ESRI's (`PJ_WKT1_ESRI`); `multiline` as GDAL's pretty WKT. Nothing when it has none."
function proj_wkt_of(ctx, p, kind::Cint; multiline::Bool = false)
    opts = ["MULTILINE=" * (multiline ? "YES" : "NO")]
    ptrs = Ptr{UInt8}[pointer(o) for o in opts]; push!(ptrs, C_NULL)
    s = GC.@preserve opts ccall((:proj_as_wkt, libproj), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}, Cint, Ptr{Ptr{UInt8}}), ctx, p, kind, ptrs)
    s == C_NULL ? nothing : unsafe_string(s)
end
"A CRS's PROJ string (GDAL's exportToProj4: PROJ.4 style, without `+type=crs`), \"\" when it has none (a local system)."
function proj_string_of(ctx, p)
    s = ccall((:proj_as_proj_string, libproj), Ptr{UInt8}, (Ptr{Cvoid}, Ptr{Cvoid}, Cint, Ptr{Cvoid}), ctx, p, PJ_PROJ_4, C_NULL)
    s == C_NULL ? "" : String(strip(replace(unsafe_string(s), r"\s*\+type=crs\b" => "")))
end

"The WKT1 (GDAL's) of a definition PROJ reads: an EPSG code from its database, a PROJ string, ESRI's WKT."
proj_definition_wkt(def::AbstractString; kind::Cint = PJ_WKT1_GDAL) = with_proj() do ctx
    p = proj_crs(ctx, def)
    try
        w = proj_wkt_of(ctx, p, kind)
        w === nothing && throw(SRSException("PROJ can't write this spatial reference as WKT1: $(first(def, 200))"))
        w
    finally
        proj_free(p)
    end
end
"A definition's PROJ string (\"\" when PROJ can't read it or it has none)."
proj_definition_string(def::AbstractString) = with_proj() do ctx
    p = try proj_crs(ctx, def) catch e; e isa SRSException ? C_NULL : rethrow() end
    p == C_NULL && return ""
    try proj_string_of(ctx, p) finally proj_free(p) end
end
"""
The EPSG code PROJ matches a definition to (proj_identify, as GDAL's FindMatches): its own code, else the best match of
at least `confidence` (in %), nothing when none (or PROJ can't read it).
"""
proj_identify_epsg(def::AbstractString; confidence::Integer = 70) = with_proj() do ctx
    p = try proj_crs(ctx, def) catch e; e isa SRSException ? C_NULL : rethrow() end
    p == C_NULL && return nothing
    try
        auth = ccall((:proj_get_id_auth_name, libproj), Ptr{UInt8}, (Ptr{Cvoid}, Cint), p, 0)
        if auth != C_NULL && unsafe_string(auth) == "EPSG"
            return parse(Int, unsafe_string(ccall((:proj_get_id_code, libproj), Ptr{UInt8}, (Ptr{Cvoid}, Cint), p, 0)))
        end
        # (a WKT with TOWGS84 is a BoundCRS: its base CRS is the one to identify)
        if ccall((:proj_get_type, libproj), Cint, (Ptr{Cvoid},), p) == PJ_TYPE_BOUND_CRS
            b = ccall((:proj_get_source_crs, libproj), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p)
            b == C_NULL || (proj_free(p); p = b)
        end
        conf = Ref{Ptr{Cint}}(C_NULL)
        l = ccall((:proj_identify, libproj), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cstring, Ptr{Cvoid}, Ref{Ptr{Cint}}), ctx, p, "EPSG", C_NULL, conf)
        l == C_NULL && return nothing
        try
            n = ccall((:proj_list_get_count, libproj), Cint, (Ptr{Cvoid},), l)
            (n == 0 || unsafe_load(conf[], 1) < confidence) && return nothing
            o = ccall((:proj_list_get, libproj), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Cint), ctx, l, 0)
            try
                c = ccall((:proj_get_id_code, libproj), Ptr{UInt8}, (Ptr{Cvoid}, Cint), o, 0)
                c == C_NULL ? nothing : tryparse(Int, unsafe_string(c))
            finally
                proj_free(o)
            end
        finally
            conf[] == C_NULL || ccall((:proj_int_list_destroy, libproj), Cvoid, (Ptr{Cint},), conf[])
            ccall((:proj_list_destroy, libproj), Cvoid, (Ptr{Cvoid},), l)
        end
    finally
        proj_free(p)
    end
end
"The EPSG codes of the coordinate reference systems in PROJ's database (the ones `SpatialReference(code)` reads)."
juango_epsg_codes() = with_proj() do ctx
    l = ccall((:proj_get_codes_from_database, libproj), Ptr{Ptr{UInt8}}, (Ptr{Cvoid}, Cstring, Cint, Cint), ctx, "EPSG", PJ_TYPE_CRS, 0)
    l == C_NULL && return Int[]
    codes = Int[]
    i = 1
    while (s = unsafe_load(l, i)) != C_NULL
        c = tryparse(Int, unsafe_string(s))
        c === nothing || push!(codes, c)
        i += 1
    end
    ccall((:proj_string_list_destroy, libproj), Cvoid, (Ptr{Ptr{UInt8}},), l)
    sort!(codes)
end

# --- transformations ----------------------------------------------------------------------------------------------

"""
    CoordTransform(source, target)

A transformation between two spatial references (Django's `gdal.CoordTransform`): `transform(g, ct)` or `ct(g)` gives a
geometry in `target`, by the operation PROJ picks between them. Either may be a SpatialReference or its input (an EPSG
code, WKT, a PROJ string); two PROJ can't transform between (a local system) are an SRSException here.
"""
mutable struct CoordTransform
    source::SpatialReference
    target::SpatialReference
    op::Ptr{Cvoid}
    function CoordTransform(a, b)
        s = SpatialReference(a); t = SpatialReference(b)
        op = with_proj() do ctx
            crs(r) = (p = proj_crs(ctx, r.definition);
                      r.axis_order === :authority ? p : (q = ccall((:proj_normalize_for_visualization, libproj), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), ctx, p); proj_free(p);
                                                         q == C_NULL && throw(SRSException("PROJ can't use this spatial reference: $(proj_message(ctx))")); q))
            src = crs(s)
            dst = try crs(t) catch; proj_free(src); rethrow() end
            o = ccall((:proj_create_crs_to_crs_from_pj, libproj), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                      ctx, src, dst, C_NULL, C_NULL)
            proj_free(src); proj_free(dst)
            o == C_NULL && throw(SRSException("PROJ can't transform from \"$(something(s.name, "unknown"))\" to \"$(something(t.name, "unknown"))\": $(proj_message(ctx))"))
            o
        end
        ct = new(s, t, op)
        finalizer(ct) do x
            PROJ_CTX[] == C_NULL && return
            lock(PROJ_TO_FREE_LOCK); push!(PROJ_TO_FREE, x.op); unlock(PROJ_TO_FREE_LOCK)
        end
    end
end

"A geometry with each point mapped by `f(x, y, z) -> (x, y, z)` (z: nothing in 2D), in `srid`; Ms are kept."
function geom_map_coords(g::Point, srid::Int, f)
    isempty(g) && return Point(g.x, g.y, g.z, g.m, srid)
    x, y, z = f(g.x, g.y, g.z)
    Point(x, y, z, g.m, srid)
end
function geom_map_coords(g::G, srid::Int, f) where {G<:Union{LineString,CircularString}}
    cs, zs = similar(g.coords), g.z === nothing ? nothing : similar(g.z)
    for i in eachindex(g.coords)
        x, y, z = f(g.coords[i][1], g.coords[i][2], g.z === nothing ? nothing : g.z[i])
        cs[i] = (x, y)
        zs === nothing || (zs[i] = z)
    end
    G(cs, zs, g.m, srid)
end
function geom_map_coords(g::Polygon, srid::Int, f)
    rings = Vector{Coord}[]; zs = g.z === nothing ? nothing : Vector{Float64}[]
    for (j, r) in enumerate(g.rings)
        l = geom_map_coords(LineString(r, g.z === nothing ? nothing : g.z[j], nothing, srid), srid, f)
        push!(rings, l.coords)
        zs === nothing || push!(zs, l.z)
    end
    Polygon(rings, zs, g.m, srid)
end
geom_map_coords(g::G, srid::Int, f) where {G<:GeomParts} = G(eltype(g.geoms)[geom_map_coords(x, srid, f) for x in g.geoms], srid)

"""
    transform(g, target) -> Geometry

`g` in another coordinate system (Django's `geom.transform(ct, clone=True)`, GEOS's and OGR's), by PROJ: `target` is
an SRID, a `SpatialReference`, its input (WKT, `"EPSG:2774"`, a PROJ string) or a `CoordTransform`. Juango's
geometries are values, so it returns a new one and leaves `g` as it was. The same SRID returns `g`; without an SRID
(0 or negative) it's a `GEOSException`, unless a CoordTransform says where from. Zs go along (and change with a datum
shift), Ms are kept. The result's SRID is the target's EPSG code, 0 when it has none. A point PROJ can't transform
(outside a projection's domain) is a GEOSException.
"""
function transform(g::Geometry, ct::CoordTransform)
    srid = ct.target.srid === nothing ? 0 : ct.target.srid
    xs, ys, zs = Float64[], Float64[], Float64[]
    geom_map_coords(g, srid, (x, y, z) -> (push!(xs, x); push!(ys, y); push!(zs, z === nothing ? 0.0 : z); (x, y, z)))
    isempty(xs) && return with_srid(g, srid)
    n = length(xs)
    lock(PROJ_LOCK)
    try
        proj_ctx()
        GC.@preserve xs ys zs ccall((:proj_trans_generic, libproj), Csize_t,
            (Ptr{Cvoid}, Cint, Ptr{Float64}, Csize_t, Csize_t, Ptr{Float64}, Csize_t, Csize_t, Ptr{Float64}, Csize_t, Csize_t, Ptr{Float64}, Csize_t, Csize_t),
            ct.op, PJ_FWD, xs, sizeof(Float64), n, ys, sizeof(Float64), n, zs, sizeof(Float64), n, C_NULL, 0, 0)
    finally
        unlock(PROJ_LOCK)
    end
    all(i -> isfinite(xs[i]) && isfinite(ys[i]), 1:n) ||
        throw(GEOSException("A point couldn't be transformed from \"$(something(ct.source.name, "unknown"))\" to \"$(something(ct.target.name, "unknown"))\" (outside the coordinate system's domain)."))
    i = 0
    geom_map_coords(g, srid, (x, y, z) -> (i += 1; (xs[i], ys[i], z === nothing ? nothing : zs[i])))
end
# the transformations transform(g, target) made, by (source, target): PROJ takes a while to pick one
const CT_CACHE = Dict{Tuple{String,Symbol,String,Symbol},CoordTransform}()
const CT_CACHE_LOCK = ReentrantLock()
function transform(g::Geometry, target)
    target isa Integer && target == g.srid && return g
    g.srid <= 0 && throw(GEOSException("Calling transform() with no SRID set is not supported."))
    t = target isa SpatialReference ? target : SpatialReference(target)
    key = ("EPSG:$(g.srid)", :traditional, t.definition, t.axis_order)
    ct = lock(CT_CACHE_LOCK) do
        get(CT_CACHE, key, nothing)
    end
    if ct === nothing
        ct = CoordTransform(SpatialReference(g.srid), t)
        lock(CT_CACHE_LOCK) do
            length(CT_CACHE) >= 256 && empty!(CT_CACHE)
            CT_CACHE[key] = ct
        end
    end
    transform(g, ct)
end
"A CoordTransform applied to a geometry: `ct(g)` is `transform(g, ct)`."
(ct::CoordTransform)(g::Geometry) = transform(g, ct)
Base.show(io::IO, ct::CoordTransform) = print(io, "Transform from \"", something(ct.source.name, "unknown"), "\" to \"", something(ct.target.name, "unknown"), "\"")
Base.print(io::IO, ct::CoordTransform) = show(io, ct)
