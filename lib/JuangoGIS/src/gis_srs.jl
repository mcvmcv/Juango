# GIS: SpatialReference, a coordinate reference system from WKT, EPSG or PROJ (Django's gdal.SpatialReference) ---------
#
#     srs = SpatialReference("WGS84")          # or 4326, "EPSG:4326", WKT, "+proj=longlat +datum=WGS84 +no_defs"
#     srs.name; srs.srid; srs.projected; srs.linear_name; srs["DATUM"]; srs["AUTHORITY", 1]; auth_code(srs, "SPHEROID")
#     srs.wkt; srs.pretty_wkt; srs.proj; to_esri(srs)
#
# As GDAL's, through PROJ (gis_proj.jl): EPSG codes from PROJ's database, PROJ strings and ESRI's WKT read by PROJ, the
# WKT1 and PROJ strings PROJ writes. WKT given is kept as given (GDAL keeps its node tree), and `srs["DATUM"]` reads
# that tree as GDAL's GetAttrValue. As Django's, it won't read a dictionary file, a file or a URL named as a reference.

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
(PROJ reads it), or a `SpatialRefSys`; EPSG codes come from PROJ's database. Its fields: `wkt`, `pretty_wkt`, `proj`, `name`, `srid`,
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
    definition::String         # (what PROJ is given: "EPSG:4326", the WKT, a PROJ string)
end
const WELL_KNOWN_SRS_NAMES = Dict("WGS84" => 4326, "WGS72" => 4322, "NAD27" => 4267, "NAD83" => 4269, "CRS84" => 4326)

function SpatialReference(root::SRSTree; axis_order::Symbol = :traditional, definition::AbstractString = srs_text(root))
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
    SpatialReference(root, w, srs_pretty(root), proj_definition_string(definition), name, srid, proj, geog, loc, ang[1], ang[2], lin[1], lin[2],
                     a, b, invf, ell, units, axis_order, String(definition))
end
function SpatialReference(input::AbstractString; axis_order::Symbol = :traditional)
    s = strip(input)
    occursin(r"^(esri::)?dict:"i, s) && throw(DataSourceError("Spatial references from dictionaries are not supported."))
    esri = occursin(r"^esri::"i, s)
    esri && (s = strip(s[7:end]))
    occursin(r"^[a-z][a-z0-9+.-]*://"i, s) && throw(DataSourceError("Spatial references from URLs aren't read (GDAL's ALLOW_NETWORK_ACCESS=NO): $s"))
    !occursin('[', s) && ((try isfile(s) catch; false end) || occursin(r"\.(prj|wkt|txt)$"i, s)) && throw(DataSourceError("Spatial references from files aren't read (GDAL's ALLOW_FILE_ACCESS=NO): $s"))
    haskey(WELL_KNOWN_SRS_NAMES, uppercase(s)) && return SpatialReference(WELL_KNOWN_SRS_NAMES[uppercase(s)]; axis_order)
    (m = match(r"^(?:EPSG:)?(\d+)$"i, s)) !== nothing && return SpatialReference(parse(Int, m[1]); axis_order)
    if startswith(s, "+")
        def = proj_crs_string(s)
        return SpatialReference(srs_parse_tree(proj_definition_wkt(def)); axis_order, definition = def)
    end
    r = SpatialReference(srs_parse_tree(s); axis_order, definition = s)
    # (ESRI's names, D_ datums, for PROJ to read; WKT that's OGC's after the prefix is kept as it is, as GDAL's)
    esri && occursin(r"DATUM\[\"D_"i, s) ? from_esri(r) : r
end
"An EPSG code's reference, from PROJ's database (an SRSException for a code it doesn't have)."
function SpatialReference(code::Integer; axis_order::Symbol = :traditional)
    def = "EPSG:$code"
    w = try
        proj_definition_wkt(def)
    catch e
        e isa SRSException ? throw(SRSException("Unknown EPSG code: $code")) : rethrow()
    end
    SpatialReference(srs_parse_tree(w); axis_order, definition = def)
end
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

The reference with its EPSG code found and added as its AUTHORITY (Django's `identify_epsg`; PROJ's proj_identify, as
GDAL's FindMatches), or as it was when none is found. A new reference: Juango's don't change.
"""
function identify_epsg(r::SpatialReference)
    r.srid === nothing || return r
    code = proj_identify_epsg(r.definition)
    code === nothing && return r
    args = Any[a for a in r.root.args if !(a isa SRSTree && uppercase(a.keyword) == "AUTHORITY")]
    push!(args, SRSTree("AUTHORITY", Any["EPSG", string(code)]))
    SpatialReference(SRSTree(r.root.keyword, args); axis_order = r.axis_order)
end
"A copy (Django's `clone`); SpatialReference values don't change, so it's the same one."
clone(r::SpatialReference) = r
"Raise an SRSException unless the reference is a coordinate system Juango can read (Django's `validate`)."
validate(r::SpatialReference) = (r.geographic || r.projected || r.is_local || throw(SRSException("Unsupported spatial reference: $(r.root.keyword)")); nothing)

"""
    to_esri(srs); from_esri(srs)

The reference in ESRI's flavour of WKT and back (Django's `to_esri`, `from_esri`), as PROJ writes and reads it: datums
named `D_North_American_1983` rather than `North_American_Datum_1983`, without AUTHORITY nodes.
"""
function to_esri(r::SpatialReference)
    w = proj_definition_wkt(r.definition; kind = PJ_WKT1_ESRI)
    SpatialReference(srs_parse_tree(w); axis_order = r.axis_order, definition = w)
end
function from_esri(r::SpatialReference)
    w = proj_definition_wkt(r.definition)
    SpatialReference(srs_parse_tree(w); axis_order = r.axis_order, definition = w)
end
