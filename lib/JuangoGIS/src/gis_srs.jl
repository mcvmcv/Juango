# GIS: SpatialReference, a coordinate reference system from WKT, EPSG or PROJ (Django's gdal.SpatialReference), in plain Julia -
#
#     srs = SpatialReference("WGS84")          # or 4326, "EPSG:4326", WKT, "+proj=longlat +datum=WGS84 +no_defs"
#     srs.name; srs.srid; srs.projected; srs.linear_name; srs["DATUM"]; srs["AUTHORITY", 1]; auth_code(srs, "SPHEROID")
#     srs.wkt; srs.pretty_wkt; srs.proj; to_esri(srs)
#
# GDAL reads EPSG codes from PROJ's database; Juango knows WGS 84, WGS 72, NAD27 and NAD83 itself and asks PostGIS's
# spatial_ref_sys for the rest. As Django's, it won't read a dictionary file, a file or a URL named as a reference.

"An error reading a spatial reference (Django's SRSException)."
struct SRSException <: Exception
    msg::String
end
Base.showerror(io::IO, e::SRSException) = print(io, "SRSException: ", e.msg)

"A number in WKT, kept as written."
struct SRSNum
    text::String
end
"A WKT node: its keyword and its values (quoted strings, numbers as written, bare words and nodes)."
struct SRSTree
    keyword::String
    args::Vector{Any}
end
"A bare word in WKT (an axis direction: NORTH, EAST)."
struct SRSWord
    text::String
end

function srs_parse_tree(s::AbstractString)
    toks = [m.match for m in eachmatch(r"\"(?:[^\"]|\"\")*\"|[A-Za-z_][A-Za-z0-9_]*|[-+]?[0-9.]+(?:[eE][-+]?[0-9]+)?|[\[\](),]|\S", s)]
    isempty(toks) && throw(SRSException("empty spatial reference"))
    i = Ref(1)
    peek() = i[] <= length(toks) ? toks[i[]] : ""
    next() = (t = peek(); i[] += 1; t)
    function node()
        kw = next()
        occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", kw) || throw(SRSException("Corrupt data near '$kw'"))
        peek() in ("[", "(") || return SRSWord(kw)
        next()
        args = Any[]
        while true
            t = peek()
            t == "" && throw(SRSException("Corrupt data: unclosed $kw["))
            if startswith(t, "\"")
                next(); push!(args, replace(chop(t; head = 1, tail = 1), "\"\"" => "\""))
            elseif occursin(r"^[-+0-9.]", t)
                next(); push!(args, SRSNum(t))
            else
                push!(args, node())
            end
            t = next()
            t in ("]", ")") && break
            t == "," || throw(SRSException("Corrupt data near '$t'"))
        end
        SRSTree(kw, args)
    end
    root = node()
    root isa SRSTree || throw(SRSException("Corrupt data: '$s'"))
    i[] <= length(toks) && throw(SRSException("Corrupt data after $(root.keyword)[...]"))
    uppercase(root.keyword) in ("GEOGCS", "PROJCS", "LOCAL_CS", "GEOCCS", "VERT_CS", "COMPD_CS", "GEOGCRS", "PROJCRS", "GEODCRS", "ENGCRS") ||
        throw(SRSException("Unsupported spatial reference type: $(root.keyword)"))
    root
end
srs_text(a::AbstractString) = "\"" * replace(a, "\"" => "\"\"") * "\""
srs_text(a::SRSNum) = a.text
srs_text(a::SRSWord) = a.text
srs_text(n::SRSTree) = n.keyword * "[" * join((srs_text(a) for a in n.args), ",") * "]"
srs_pretty(n::SRSTree, ind = 0) = " "^ind * n.keyword * "[" *
    join((a isa SRSTree ? "\n" * srs_pretty(a, ind + 4) : srs_text(a) for a in n.args), ",") * "]"
srs_kids(n::SRSTree, kw) = SRSTree[a for a in n.args if a isa SRSTree && uppercase(a.keyword) == uppercase(kw)]
"The node named `kw`: the root itself, else as GDAL's GetNode finds one below (a node's own children before theirs)."
srs_node(n::SRSTree, kw) = uppercase(n.keyword) == uppercase(kw) ? n : srs_node_below(n, kw)
function srs_node_below(n::SRSTree, kw)
    for a in n.args
        a isa SRSTree && uppercase(a.keyword) == uppercase(kw) && return a
    end
    for a in n.args
        a isa SRSTree || continue
        r = srs_node_below(a, kw)
        r === nothing || return r
    end
    nothing
end
"GDAL's GetAttrValue: the node at a path (`PROJCS|GEOGCS|SPHEROID`: each part found below the last), its child `i` as text."
function srs_attr(root::SRSTree, path::AbstractString, i::Int)
    n = root
    for (k, part) in enumerate(split(path, '|'))
        n = k == 1 ? srs_node(n, part) : (c = srs_node_below(n, part); c)
        n === nothing && return nothing
    end
    0 <= i < length(n.args) || return nothing
    a = n.args[i+1]
    a isa SRSTree ? a.keyword : a isa AbstractString ? a : srs_text(a)
end
srs_num(a) = a isa SRSNum ? parse(Float64, a.text) : nothing

"""
    SpatialReference(input)

A coordinate reference system (Django's `gdal.SpatialReference`), from WKT (OGC or ESRI's, `ESRI::` prefixed), an EPSG
code (`4326`, `"4326"`, `"EPSG:4326"`), a well-known name (`"WGS84"`, `"WGS72"`, `"NAD27"`, `"NAD83"`), a PROJ string
for longitude/latitude systems, or a `SpatialRefSys`. Its fields: `wkt`, `pretty_wkt`, `proj`, `name`, `srid`,
`projected`, `geographic`, `is_local` (Django's `local`), `angular_name`, `angular_units`, `linear_name`, `linear_units`,
`semi_major`, `semi_minor`, `inverse_flattening` and `ellipsoid` (the three; nothing without a spheroid), `units`
(`(linear_units, linear_name)` for a projected or local system, the angular ones for a geographic one), `axis_order` (`:traditional`, x the longitude or easting, by default; or `:authority`, the order the authority gives:
latitude first for EPSG's geographic systems; set with `SpatialReference(4326; axis_order = :authority)`); `srs["DATUM"]`,
`srs["SPHEROID", 1]`, `srs["PRIMEM|AUTHORITY"]` (GDAL's attr_value); `auth_name(srs, target)` and `auth_code(srs, target)`.
"""
struct SpatialReference
    root::SRSTree
    wkt::String
    pretty_wkt::String
    proj::String
    name::Union{Nothing,String}
    srid::Union{Nothing,Int}
    projected::Bool
    geographic::Bool
    is_local::Bool
    angular_name::String
    angular_units::Float64
    linear_name::String
    linear_units::Float64
    semi_major::Union{Nothing,Float64}
    semi_minor::Union{Nothing,Float64}
    inverse_flattening::Union{Nothing,Float64}
    ellipsoid::Union{Nothing,NTuple{3,Float64}}
    units::Tuple{Float64,String}
    axis_order::Symbol
end
const WELL_KNOWN_SRS_WKT = Dict(
    4326 => """GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563,AUTHORITY["EPSG","7030"]],TOWGS84[0,0,0,0,0,0,0],AUTHORITY["EPSG","6326"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.01745329251994328,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4326"]]""",
    4322 => """GEOGCS["WGS 72",DATUM["WGS_1972",SPHEROID["WGS 72",6378135,298.26,AUTHORITY["EPSG","7043"]],AUTHORITY["EPSG","6322"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.01745329251994328,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4322"]]""",
    4267 => """GEOGCS["NAD27",DATUM["North_American_Datum_1927",SPHEROID["Clarke 1866",6378206.4,294.9786982138982,AUTHORITY["EPSG","7008"]],AUTHORITY["EPSG","6267"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.01745329251994328,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4267"]]""",
    4269 => """GEOGCS["NAD83",DATUM["North_American_Datum_1983",SPHEROID["GRS 1980",6378137,298.257222101,AUTHORITY["EPSG","7019"]],AUTHORITY["EPSG","6269"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.01745329251994328,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4269"]]""")
const WELL_KNOWN_SRS_NAMES = Dict("WGS84" => 4326, "WGS72" => 4322, "NAD27" => 4267, "NAD83" => 4269, "CRS84" => 4326)
const PROJ_DATUMS = Dict("WGS_1984" => "WGS84", "North_American_Datum_1983" => "NAD83", "North_American_Datum_1927" => "NAD27")

"The WKT of an EPSG code: Juango's own (`juango_epsg_codes()`), else PostGIS's spatial_ref_sys."
function epsg_wkt(code::Integer)
    (w = builtin_epsg_wkt(code)) === nothing || return w
    if backend() isa PostgresBackend
        rows = try
            collect(execute("SELECT srtext FROM spatial_ref_sys WHERE auth_name = 'EPSG' AND auth_srid = ?", Any[Int(code)]))
        catch
            Dict{Symbol,Any}[]
        end
        isempty(rows) || rows[1][:srtext] === nothing || return String(rows[1][:srtext])
    end
    throw(SRSException("Unknown EPSG code: $code (Juango knows WGS 84, NAD83, UTM, Web Mercator and other common systems: juango_epsg_codes(); PostGIS's spatial_ref_sys the rest)"))
end
"A longitude/latitude PROJ string as WKT (+proj=longlat with +datum or +ellps)."
function proj_wkt(s::AbstractString)
    p = proj4_params(s)
    get(p, "proj", "") in ("longlat", "latlong", "lonlat", "latlon") ||
        throw(SRSException("Juango reads PROJ strings for longitude/latitude systems only: $s"))
    d = get(p, "datum", nothing)
    d !== nothing && (code = get(Dict("WGS84" => 4326, "NAD83" => 4269, "NAD27" => 4267), uppercase(d), nothing)) !== nothing && return epsg_wkt(code)
    e = uppercase(get(p, "ellps", d === nothing ? "WGS84" : d))
    sph = Dict("WGS84" => ("WGS 84", "6378137", "298.257223563"), "GRS80" => ("GRS 1980", "6378137", "298.257222101"),
               "WGS72" => ("WGS 72", "6378135", "298.26"), "CLRK66" => ("Clarke 1866", "6378206.4", "294.9786982138982"),
               "INTL" => ("International 1924", "6378388", "297"), "BESSEL" => ("Bessel 1841", "6377397.155", "299.1528128"))
    haskey(sph, e) || throw(SRSException("Unknown ellipsoid in PROJ string: $e"))
    n, a, f = sph[e]
    towgs = haskey(p, "towgs84") ? ",TOWGS84[$(p["towgs84"])]" : ""
    """GEOGCS["unknown",DATUM["unknown",SPHEROID["$n",$a,$f]$towgs],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]]"""
end
"A spatial reference's PROJ string: +proj=longlat with its datum or ellipsoid for a geographic one; projected ones as Juango can (else \"\")."
function srs_proj(root::SRSTree)
    ext = srs_node(root, "EXTENSION")
    ext !== nothing && length(ext.args) >= 2 && uppercase(string(ext.args[1])) == "PROJ4" && ext.args[2] isa AbstractString && return String(ext.args[2])
    k = uppercase(root.keyword)
    datum = srs_attr(root, "DATUM", 0)
    if k in ("GEOGCS", "GEOGCRS", "GEODCRS")
        d = datum === nothing ? nothing : get(PROJ_DATUMS, datum, nothing)
        d !== nothing && return "+proj=longlat +datum=$d +no_defs"
        sph = srs_node(root, "SPHEROID")
        sph === nothing && return "+proj=longlat +no_defs"
        a, f = srs_num(sph.args[2]), srs_num(sph.args[3])
        tw = srs_node(root, "TOWGS84")
        return "+proj=longlat +a=$(fmtnum(a)) +rf=$(fmtnum(f))" * (tw === nothing ? "" : " +towgs84=" * join((srs_text(x) for x in tw.args), ",")) * " +no_defs"
    end
    k == "PROJCS" || return ""
    p = wkt_proj_params(srs_text(root))
    p === nothing && return ""
    d = datum === nothing ? nothing : get(PROJ_DATUMS, datum, nothing)
    parts = ["+proj=$(p["proj"])"]
    for key in ("lat_0", "lat_1", "lat_2", "lon_0", "k", "x_0", "y_0")
        haskey(p, key) && push!(parts, "+$key=$(fmtnum(Float64(p[key])))")
    end
    d !== nothing ? push!(parts, "+datum=$d") : get(p, "ellps", nothing) !== nothing && push!(parts, "+ellps=$(p["ellps"])")
    u = srs_kids(root, "UNIT")
    lu = isempty(u) ? 1.0 : srs_num(u[end].args[2])
    push!(parts, lu == 1 ? "+units=m" : lu ≈ 0.3048006096012192 ? "+units=us-ft" : lu ≈ 0.3048 ? "+units=ft" : "+to_meter=$(fmtnum(lu))")
    join(vcat(parts, "+no_defs"), " ")
end

function SpatialReference(root::SRSTree; axis_order::Symbol = :traditional)
    axis_order in (:traditional, :authority) ||
        throw(ArgumentError("SpatialReference.axis_order must be :traditional or :authority (Django's AxisOrder), not $(repr(axis_order))"))
    k = uppercase(root.keyword)
    geog = k in ("GEOGCS", "GEOGCRS", "GEODCRS")
    proj = k in ("PROJCS", "PROJCRS")
    loc = k in ("LOCAL_CS", "ENGCRS")
    name = isempty(root.args) || !(root.args[1] isa AbstractString) ? nothing : String(root.args[1])
    auth = srs_kids(root, "AUTHORITY")
    srid = !isempty(auth) && length(auth[1].args) >= 2 && uppercase(string(auth[1].args[1])) == "EPSG" ? tryparse(Int, string(auth[1].args[2])) : nothing
    # angular units: the geographic system's (degrees by default); linear: the projected or local system's (1, "unknown" else)
    g = geog ? root : srs_node(root, "GEOGCS")
    gu = g === nothing ? SRSTree[] : srs_kids(g, "UNIT")
    ang = isempty(gu) ? ("degree", 0.0174532925199433) : (String(gu[end].args[1]), srs_num(gu[end].args[2]))
    lu = proj || loc ? srs_kids(root, "UNIT") : SRSTree[]
    lin = isempty(lu) ? ("unknown", 1.0) : (String(lu[end].args[1]), srs_num(lu[end].args[2]))
    w = srs_text(root)
    sph = srs_node(root, "SPHEROID")
    sph === nothing && (sph = srs_node(root, "ELLIPSOID"))
    a, invf = sph === nothing || length(sph.args) < 3 ? (nothing, nothing) : (srs_num(sph.args[2]), srs_num(sph.args[3]))
    b = a === nothing || invf === nothing ? nothing : invf == 0 ? a : a * (1 - 1 / invf)
    ell = a === nothing || b === nothing ? nothing : (a, b, invf)
    units = proj || loc ? (lin[2], lin[1]) : (ang[2], ang[1])
    SpatialReference(root, w, srs_pretty(root), srs_proj(root), name, srid, proj, geog, loc, ang[1], ang[2], lin[1], lin[2],
                     a, b, invf, ell, units, axis_order)
end
function SpatialReference(input::AbstractString; axis_order::Symbol = :traditional)
    s = strip(input)
    occursin(r"^(esri::)?dict:"i, s) && throw(DataSourceError("Spatial references from dictionaries are not supported."))
    esri = occursin(r"^esri::"i, s)
    esri && (s = strip(s[7:end]))
    occursin(r"^[a-z][a-z0-9+.-]*://"i, s) && throw(DataSourceError("Spatial references from URLs aren't read (GDAL's ALLOW_NETWORK_ACCESS=NO): $s"))
    !occursin('[', s) && ((try isfile(s) catch; false end) || occursin(r"\.(prj|wkt|txt)$"i, s)) && throw(DataSourceError("Spatial references from files aren't read (GDAL's ALLOW_FILE_ACCESS=NO): $s"))
    haskey(WELL_KNOWN_SRS_NAMES, uppercase(s)) && return SpatialReference(epsg_wkt(WELL_KNOWN_SRS_NAMES[uppercase(s)]); axis_order)
    (m = match(r"^(?:EPSG:)?(\d+)$"i, s)) !== nothing && return SpatialReference(epsg_wkt(parse(Int, m[1])); axis_order)
    startswith(s, "+") && return SpatialReference(proj_string_wkt(s); axis_order)
    r = SpatialReference(srs_parse_tree(s); axis_order)
    esri ? from_esri(r) : r
end
SpatialReference(code::Integer; axis_order::Symbol = :traditional) = SpatialReference(epsg_wkt(code); axis_order)
SpatialReference(r::SpatialReference) = r
SpatialReference(r::SpatialRefSys; axis_order::Symbol = :traditional) = SpatialReference(r.wkt; axis_order)
SpatialReference(x; axis_order = nothing) = throw(ArgumentError("Invalid SRS type \"$(typeof(x))\""))
Base.show(io::IO, r::SpatialReference) = print(io, r.pretty_wkt)
Base.print(io::IO, r::SpatialReference) = print(io, r.pretty_wkt)
Base.:(==)(a::SpatialReference, b::SpatialReference) = a.wkt == b.wkt
Base.hash(r::SpatialReference, h::UInt) = hash(r.wkt, h)
"GDAL's attr_value: `srs[\"DATUM\"]`, `srs[\"SPHEROID\", 1]`, `srs[\"PROJCS|GEOGCS|SPHEROID\"]` (the node's child as text, or nothing)."
Base.getindex(r::SpatialReference, path::AbstractString, i::Integer = 0) = srs_attr(r.root, path, Int(i))
Base.getindex(r::SpatialReference, t::Tuple{AbstractString,Integer}) = r[t[1], t[2]]
Base.getindex(r::SpatialReference, x...) = throw(ArgumentError("Attribute name must be a string, and its index an integer: $(x)"))
"""
    auth_name(srs, target = nothing); auth_code(srs, target = nothing)

The authority of the root (or of the node named `target`: \"GEOGCS\", \"SPHEROID\", ...): its name (\"EPSG\") and code, or nothing.
"""
function auth_name(r::SpatialReference, target = nothing)
    n = target === nothing ? r.root : srs_node(r.root, target)
    n === nothing && return nothing
    a = srs_kids(n, "AUTHORITY")
    isempty(a) ? nothing : string(a[1].args[1])
end
function auth_code(r::SpatialReference, target = nothing)
    n = target === nothing ? r.root : srs_node(r.root, target)
    n === nothing && return nothing
    a = srs_kids(n, "AUTHORITY")
    isempty(a) || length(a[1].args) < 2 ? nothing : string(a[1].args[2])
end
"""
    identify_epsg(srs) -> SpatialReference

The reference with its EPSG code found and added as its AUTHORITY (GDAL's AutoIdentifyEPSG, Django's `identify_epsg`;
see `identify_srid`), or as it was when none is found. A new reference: Juango's don't change.
"""
function identify_epsg(r::SpatialReference)
    r.srid === nothing || return r
    code = identify_srid(r.wkt)
    code === nothing && return r
    args = Any[a for a in r.root.args if !(a isa SRSTree && uppercase(a.keyword) == "AUTHORITY")]
    push!(args, SRSTree("AUTHORITY", Any["EPSG", string(code)]))
    SpatialReference(SRSTree(r.root.keyword, args); axis_order = r.axis_order)
end
"A copy (Django's `clone`); SpatialReference values don't change, so it's the same one."
clone(r::SpatialReference) = r
"Raise an SRSException unless the reference is a coordinate system Juango can read (Django's `validate`)."
validate(r::SpatialReference) = (r.geographic || r.projected || r.is_local || throw(SRSException("Unsupported spatial reference: $(r.root.keyword)")); nothing)

# ESRI's names for datums ("D_" and no "Datum_"), and the AUTHORITY nodes ESRI's WKT leaves out
srs_rename(n::SRSTree, f) = SRSTree(n.keyword, f(n.keyword, Any[a isa SRSTree ? srs_rename(a, f) : a for a in n.args]))
"""
    to_esri(srs); from_esri(srs)

The reference in ESRI's flavour of WKT and back (Django's `to_esri`, `from_esri`): datums named `D_North_American_1983`
rather than `North_American_Datum_1983`, without AUTHORITY nodes.
"""
function to_esri(r::SpatialReference)
    f(kw, args) = begin
        args = Any[a for a in args if !(a isa SRSTree && uppercase(a.keyword) == "AUTHORITY")]
        if uppercase(kw) == "DATUM" && !isempty(args) && args[1] isa AbstractString && !startswith(args[1], "D_")
            args[1] = "D_" * replace(args[1], "_Datum_" => "_", "Datum_" => "")
        end
        args
    end
    SpatialReference(srs_rename(r.root, f); axis_order = r.axis_order)
end
const ESRI_DATUM_NAMES = Dict("D_North_American_1983" => "North_American_Datum_1983", "D_North_American_1927" => "North_American_Datum_1927",
                              "D_WGS_1984" => "WGS_1984", "D_WGS_1972" => "WGS_1972")
function from_esri(r::SpatialReference)
    f(kw, args) = begin
        if uppercase(kw) == "DATUM" && !isempty(args) && args[1] isa AbstractString && startswith(args[1], "D_")
            args = copy(args); args[1] = get(ESRI_DATUM_NAMES, args[1], args[1][3:end])
        end
        args
    end
    SpatialReference(srs_rename(r.root, f); axis_order = r.axis_order)
end

"""
    CoordTransform(source, target)

A transformation between two spatial references (Django's `gdal.CoordTransform`): `transform(g, ct)` or `ct(g)` gives a
geometry in `target`, computed in Julia (see `transform`). Either may be a SpatialReference or its input (an EPSG
code, WKT, a PROJ string); one in a projection Juango doesn't do is an SRSException here.
"""
struct CoordTransform
    source::SpatialReference
    target::SpatialReference
    src_def::Any          # (ProjDefs: gis_proj.jl)
    dst_def::Any
    CoordTransform(a, b) = (s = SpatialReference(a); t = SpatialReference(b); new(s, t, proj_def(s), proj_def(t)))
end
