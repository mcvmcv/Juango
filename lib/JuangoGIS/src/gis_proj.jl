# GIS: coordinate transformations in plain Julia (Django's `geom.transform` and `gdal.CoordTransform`, PROJ's math) -
#
#     transform(Point(-104.609, 38.255; srid = 4326), 2774)          # a new geometry in EPSG:2774
#     transform(g, SpatialReference("+proj=utm +zone=59 +south +datum=WGS84"))
#     ct = CoordTransform(SpatialReference(4326), SpatialReference(3857)); ct(g); transform(g, ct)
#
# The projections are PROJ's formulas: transverse Mercator (Krüger's series, as PROJ's default, and UTM), Mercator
# (ellipsoidal, and Web Mercator's sphere), Lambert conformal conic (1SP and 2SP), Albers equal-area, Lambert azimuthal
# equal-area, polar stereographic (variants A and B), equirectangular and Miller cylindrical. Datums are shifted with
# their TOWGS84 (a Helmert transformation through geocentric coordinates); two without one (or with the same) keep
# their longitudes and latitudes, PROJ's "ballpark" transformation. No grid shifts (NADCON, NTv2).

"An error from a geometry operation (Django's GEOSException): transforming a geometry without an SRID."
struct GEOSException <: Exception
    msg::String
end
Base.showerror(io::IO, e::GEOSException) = print(io, "GEOSException: ", e.msg)

# PROJ's ellipsoids: semi-major axis, inverse flattening (0: a sphere), the name WKT gives it, its EPSG code
const PROJ_ELLIPSOIDS = Dict(
    "WGS84" => (6378137.0, 298.257223563, "WGS 84", "7030"), "GRS80" => (6378137.0, 298.257222101, "GRS 1980", "7019"),
    "WGS72" => (6378135.0, 298.26, "WGS 72", "7043"), "clrk66" => (6378206.4, 294.9786982138982, "Clarke 1866", "7008"),
    "clrk80" => (6378249.145, 293.465, "Clarke 1880 (RGS)", "7012"), "intl" => (6378388.0, 297.0, "International 1924", "7022"),
    "bessel" => (6377397.155, 299.1528128, "Bessel 1841", "7004"), "airy" => (6377563.396, 299.3249646, "Airy 1830", "7001"),
    "mod_airy" => (6377340.189, 299.3249646, "Airy Modified 1849", "7002"), "krass" => (6378245.0, 298.3, "Krassowsky 1940", "7024"),
    "aust_SA" => (6378160.0, 298.25, "Australian National Spheroid", "7003"), "sphere" => (6370997.0, 0.0, "Normal Sphere (r=6370997)", "7052"))
# PROJ's datums: their ellipsoid and TOWGS84 ("": none, as NAD27's grids, which Juango doesn't read)
const PROJ_DATUM_DEFS = Dict("WGS84" => ("WGS84", "0,0,0"), "NAD83" => ("GRS80", "0,0,0"), "NAD27" => ("clrk66", ""),
                             "OSGB36" => ("airy", "446.448,-125.157,542.06,0.15,0.247,0.842,-20.489"),
                             "potsdam" => ("bessel", "598.1,73.7,418.2,0.202,0.045,-2.455,6.7"),
                             "GGRS87" => ("GRS80", "-199.87,74.79,246.62"), "ire65" => ("mod_airy", "482.530,-130.596,564.557,-1.042,-0.214,-0.631,8.15"),
                             "nzgd49" => ("intl", "59.47,-5.04,187.44,0.47,-0.1,1.024,-4.5993"),
                             "hermannskogel" => ("bessel", "577.326,90.129,463.919,5.137,1.474,5.297,2.4232"),
                             "carthage" => ("clrk80", "-263.0,6.0,431.0"))
const PROJ_PRIME_MERIDIANS = Dict("greenwich" => 0.0, "lisbon" => -9.131906111111, "paris" => 2.337229166667, "bogota" => -74.080916666667,
                                  "madrid" => -3.687938888889, "rome" => 12.452333333333, "bern" => 7.439583333333, "jakarta" => 106.807719444444,
                                  "ferro" => -17.666666666667, "brussels" => 4.367975, "stockholm" => 18.058277777778, "athens" => 23.7163375,
                                  "oslo" => 10.722916666667)
const PROJ_UNITS = Dict("m" => 1.0, "km" => 1000.0, "dm" => 0.1, "cm" => 0.01, "mm" => 0.001, "ft" => 0.3048, "us-ft" => 1200 / 3937,
                        "yd" => 0.9144, "us-yd" => 3600 / 3937, "mi" => 1609.344, "us-mi" => 6336000 / 3937, "kmi" => 1852.0,
                        "fath" => 1.8288, "ch" => 20.1168, "link" => 0.201168, "in" => 0.0254)
const PROJ_DONE = "Transverse Mercator (tmerc, utm), Mercator (merc, webmerc), Lambert conformal conic (lcc), Albers (aea), " *
                  "Lambert azimuthal equal-area (laea), polar stereographic (stere), equirectangular (eqc) and Miller (mill)"

"""
A coordinate system as the transformations use it: its ellipsoid, datum shift, prime meridian and units, and its
projection's forward and inverse functions (longitude from the prime meridian and latitude in radians <-> x and y in
the system's units).
"""
struct ProjDef
    name::String
    geographic::Bool
    a::Float64
    es::Float64
    towgs84::NTuple{7,Float64}
    pm::Float64           # the prime meridian, radians east of Greenwich
    unit::Float64         # a geographic system's angular unit, in radians
    fwd::Function
    inv::Function
    swap::Bool            # the authority's axis order: (y, x)
end

proj_num(p, k, default) = haskey(p, k) && !isempty(p[k]) ? parse(Float64, p[k]) : Float64(default)
proj_rad(p, k, default = 0.0) = deg2rad(proj_num(p, k, default))
proj_adjlon(λ) = abs(λ) <= π + 1e-12 ? λ : λ - 2π * floor((λ + π) / 2π)
proj_tsfn(φ, sinφ, e) = tan((π / 2 - φ) / 2) / ((1 - e * sinφ) / (1 + e * sinφ))^(e / 2)
proj_msfn(sinφ, cosφ, es) = cosφ / sqrt(1 - es * sinφ^2)
proj_qsfn(sinφ, e, one_es) = e < 1e-10 ? 2sinφ : (c = e * sinφ; one_es * (sinφ / (1 - c^2) - (0.5 / e) * log((1 - c) / (1 + c))))
"The latitude of PROJ's isometric function `ts` (pj_phi2)."
function proj_phi2(ts, e)
    φ = π / 2 - 2atan(ts)
    for _ in 1:30
        c = e * sin(φ)
        n = π / 2 - 2atan(ts * ((1 - c) / (1 + c))^(e / 2))
        abs(n - φ) < 1e-15 && return n
        φ = n
    end
    φ
end
"The latitude of an authalic `q` (pj_phi1_)."
function proj_phi1(qs, e, one_es)
    φ = asin(clamp(0.5qs, -1.0, 1.0))
    e < 1e-10 && return φ
    for _ in 1:30
        s, c = sincos(φ)
        con = e * s; com = 1 - con^2
        abs(c) < 1e-14 && return φ
        d = 0.5com^2 / c * (qs / one_es - s / com + 0.5 / e * log((1 - con) / (1 + con)))
        φ += d
        abs(d) < 1e-15 && break
    end
    φ
end
proj_outside(name) = throw(GEOSException("A point is outside the $name projection's domain."))

# --- the projections: (a, es, params) -> forward (dλ, φ) -> metres, and inverse, without false origins ----------

function proj_tmerc(a, es, p)
    k0 = proj_num(p, "k", proj_num(p, "k_0", 1.0)); φ0 = proj_rad(p, "lat_0")
    f = 1 - sqrt(1 - es); n = f / (2 - f); e = sqrt(es)
    A = a / (1 + n) * (1 + n^2 / 4 + n^4 / 64 + n^6 / 256)
    α = (n / 2 - 2n^2 / 3 + 5n^3 / 16 + 41n^4 / 180 - 127n^5 / 288 + 7891n^6 / 37800,
         13n^2 / 48 - 3n^3 / 5 + 557n^4 / 1440 + 281n^5 / 630 - 1983433n^6 / 1935360,
         61n^3 / 240 - 103n^4 / 140 + 15061n^5 / 26880 + 167603n^6 / 181440,
         49561n^4 / 161280 - 179n^5 / 168 + 6601661n^6 / 7257600,
         34729n^5 / 80640 - 3418889n^6 / 1995840,
         212378941n^6 / 319334400)
    β = (n / 2 - 2n^2 / 3 + 37n^3 / 96 - n^4 / 360 - 81n^5 / 512 + 96199n^6 / 604800,
         n^2 / 48 + n^3 / 15 - 437n^4 / 1440 + 46n^5 / 105 - 1118711n^6 / 3870720,
         17n^3 / 480 - 37n^4 / 840 - 209n^5 / 4480 + 5569n^6 / 90720,
         4397n^4 / 161280 - 11n^5 / 504 - 830251n^6 / 7257600,
         4583n^5 / 161280 - 108847n^6 / 3991680,
         20648693n^6 / 638668800)
    taup(φ) = (τ = tan(φ); σ = sinh(e * atanh(e * τ / sqrt(1 + τ^2))); τ * sqrt(1 + σ^2) - σ * sqrt(1 + τ^2))
    function fwd0(dλ, φ)
        abs(φ) >= π / 2 - 1e-14 && return (0.0, sign(φ) * A * π / 2)
        tp = taup(φ)
        ξp = atan(tp, cos(dλ)); ηp = asinh(sin(dλ) / hypot(tp, cos(dλ)))
        ξ, η = ξp, ηp
        for j in 1:6
            ξ += α[j] * sin(2j * ξp) * cosh(2j * ηp)
            η += α[j] * cos(2j * ξp) * sinh(2j * ηp)
        end
        (A * η, A * ξ)
    end
    M0 = fwd0(0.0, φ0)[2]
    fwd(dλ, φ) = (r = fwd0(dλ, φ); (k0 * r[1], k0 * (r[2] - M0)))
    function inv(x, y)
        ξ = (y / k0 + M0) / A; η = x / k0 / A
        ξp, ηp = ξ, η
        for j in 1:6
            ξp -= β[j] * sin(2j * ξ) * cosh(2j * η)
            ηp -= β[j] * cos(2j * ξ) * sinh(2j * η)
        end
        s, c = sin(ξp), cos(ξp); sh = sinh(ηp)
        r = hypot(sh, c)
        dλ = atan(sh, c)
        r < 1e-15 && return (dλ, sign(s) * π / 2)
        tp = s / r
        # Karney's Newton iteration for tan(φ) from the conformal latitude's
        τ = tp / (1 - es)
        for _ in 1:10
            σ = sinh(e * atanh(e * τ / sqrt(1 + τ^2)))
            tpi = τ * sqrt(1 + σ^2) - σ * sqrt(1 + τ^2)
            dτ = (tp - tpi) / sqrt(1 + tpi^2) * (1 + (1 - es) * τ^2) / ((1 - es) * sqrt(1 + τ^2))
            τ += dτ
            abs(dτ) < 1e-14 * max(1.0, abs(τ)) && break
        end
        (dλ, atan(τ))
    end
    fwd, inv
end

function proj_merc(a, es, p; sphere = false)
    e = sphere ? 0.0 : sqrt(es)
    k0 = haskey(p, "lat_ts") ? (φ = proj_rad(p, "lat_ts"); proj_msfn(sin(φ), cos(φ), sphere ? 0.0 : es)) : proj_num(p, "k", proj_num(p, "k_0", 1.0))
    function fwd(dλ, φ)
        abs(abs(φ) - π / 2) <= 1e-10 && proj_outside("Mercator")
        (a * k0 * dλ, sphere ? a * k0 * asinh(tan(φ)) : -a * k0 * log(proj_tsfn(φ, sin(φ), e)))
    end
    inv(x, y) = (x / (a * k0), sphere ? atan(sinh(y / (a * k0))) : proj_phi2(exp(-y / (a * k0)), e))
    fwd, inv
end

function proj_lcc(a, es, p)
    e = sqrt(es)
    φ1 = proj_rad(p, "lat_1"); φ2 = haskey(p, "lat_2") ? proj_rad(p, "lat_2") : φ1
    φ0 = haskey(p, "lat_0") ? proj_rad(p, "lat_0") : (haskey(p, "lat_2") ? 0.0 : φ1)
    k0 = proj_num(p, "k", proj_num(p, "k_0", 1.0))
    abs(φ1 + φ2) < 1e-10 && throw(SRSException("Lambert conformal conic: the standard parallels can't be opposite"))
    s1, c1 = sincos(φ1)
    m1 = proj_msfn(s1, c1, es); t1 = proj_tsfn(φ1, s1, e)
    n = if abs(φ1 - φ2) >= 1e-10
        s2, c2 = sincos(φ2)
        log(m1 / proj_msfn(s2, c2, es)) / log(t1 / proj_tsfn(φ2, s2, e))
    else
        s1
    end
    c = m1 * t1^(-n) / n
    ρ0 = abs(abs(φ0) - π / 2) < 1e-10 ? 0.0 : c * proj_tsfn(φ0, sin(φ0), e)^n
    R = a * k0
    function fwd(dλ, φ)
        ρ = abs(abs(φ) - π / 2) < 1e-10 ? (φ * n <= 0 ? proj_outside("Lambert conformal conic") : 0.0) : c * proj_tsfn(φ, sin(φ), e)^n
        θ = n * dλ
        (R * ρ * sin(θ), R * (ρ0 - ρ * cos(θ)))
    end
    function inv(x, y)
        x /= R; y = ρ0 - y / R
        ρ = hypot(x, y)
        n < 0 && (ρ = -ρ; x = -x; y = -y)
        ρ == 0 && return (0.0, n > 0 ? π / 2 : -π / 2)
        (atan(x, y) / n, proj_phi2((ρ / c)^(1 / n), e))
    end
    fwd, inv
end

function proj_aea(a, es, p)
    e = sqrt(es); one_es = 1 - es
    φ1 = proj_rad(p, "lat_1"); φ2 = proj_rad(p, "lat_2"); φ0 = proj_rad(p, "lat_0")
    abs(φ1 + φ2) < 1e-10 && throw(SRSException("Albers: the standard parallels can't be opposite"))
    s1, c1 = sincos(φ1)
    m1 = proj_msfn(s1, c1, es); q1 = proj_qsfn(s1, e, one_es)
    n = if abs(φ1 - φ2) >= 1e-10
        s2, c2 = sincos(φ2)
        m2 = proj_msfn(s2, c2, es); q2 = proj_qsfn(s2, e, one_es)
        (m1^2 - m2^2) / (q2 - q1)
    else
        s1
    end
    ec = e < 1e-10 ? 2.0 : 1 - 0.5one_es * log((1 - e) / (1 + e)) / e
    C = m1^2 + n * q1
    ρ0 = sqrt(C - n * proj_qsfn(sin(φ0), e, one_es)) / n
    function fwd(dλ, φ)
        r = C - n * proj_qsfn(sin(φ), e, one_es)
        r < 0 && proj_outside("Albers")
        ρ = sqrt(r) / n; θ = n * dλ
        (a * ρ * sin(θ), a * (ρ0 - ρ * cos(θ)))
    end
    function inv(x, y)
        x /= a; y = ρ0 - y / a
        ρ = hypot(x, y)
        n < 0 && (ρ = -ρ; x = -x; y = -y)
        ρ == 0 && return (0.0, n > 0 ? π / 2 : -π / 2)
        q = (C - (ρ * n)^2) / n
        φ = abs(ec - abs(q)) > 1e-7 ? proj_phi1(q, e, one_es) : (q < 0 ? -π / 2 : π / 2)
        (atan(x, y) / n, φ)
    end
    fwd, inv
end

function proj_laea(a, es, p)
    e = sqrt(es); one_es = 1 - es
    φ0 = proj_rad(p, "lat_0")
    qp = proj_qsfn(1.0, e, one_es)
    Rq = sqrt(qp / 2)
    β(φ) = asin(clamp(proj_qsfn(sin(φ), e, one_es) / qp, -1.0, 1.0))
    if abs(abs(φ0) - π / 2) < 1e-10
        north = φ0 > 0
        function pfwd(dλ, φ)
            q = proj_qsfn(sin(φ), e, one_es)
            ρ = a * sqrt(max(north ? qp - q : qp + q, 0.0))
            (ρ * sin(dλ), north ? -ρ * cos(dλ) : ρ * cos(dλ))
        end
        function pinv(x, y)
            ρ2 = (x^2 + y^2) / a^2
            q = north ? qp - ρ2 : ρ2 - qp
            (north ? atan(x, -y) : atan(x, y), proj_phi1(q, e, one_es))
        end
        return pfwd, pinv
    end
    β0 = β(φ0)
    sβ0, cβ0 = sincos(β0)
    D = proj_msfn(sin(φ0), cos(φ0), es) / (Rq * cβ0)
    function fwd(dλ, φ)
        sβ, cβ = sincos(β(φ))
        d = 1 + sβ0 * sβ + cβ0 * cβ * cos(dλ)
        d <= 1e-12 && proj_outside("Lambert azimuthal equal-area")
        B = Rq * sqrt(2 / d)
        (a * B * D * cβ * sin(dλ), a * (B / D) * (cβ0 * sβ - sβ0 * cβ * cos(dλ)))
    end
    function inv(x, y)
        x /= a; y /= a
        ρ = hypot(x / D, D * y)
        ρ < 1e-15 && return (0.0, φ0)
        C = 2asin(clamp(ρ / (2Rq), -1.0, 1.0))
        sC, cC = sincos(C)
        sβ = cC * sβ0 + D * y * sC * cβ0 / ρ
        dλ = atan(x * sC, D * ρ * cβ0 * cC - D^2 * y * sβ0 * sC)
        (dλ, proj_phi1(qp * clamp(sβ, -1.0, 1.0), e, one_es))
    end
    fwd, inv
end

function proj_stere(a, es, p)
    e = sqrt(es)
    φ0 = proj_rad(p, "lat_0")
    abs(abs(φ0) - π / 2) < 1e-10 || throw(SRSException("Juango transforms polar stereographic projections only (lat_0 of 90 or -90), not oblique ones"))
    south = φ0 < 0
    φts = haskey(p, "lat_ts") ? abs(proj_rad(p, "lat_ts")) : π / 2
    k0 = proj_num(p, "k", proj_num(p, "k_0", 1.0))
    # ρ = scale * t: variant A (true scale k0 at the pole) or B (true at the standard parallel)
    scale = if abs(φts - π / 2) < 1e-10
        2a * k0 / sqrt((1 + e)^(1 + e) * (1 - e)^(1 - e))
    else
        s, c = sincos(φts)
        a * proj_msfn(s, c, es) / proj_tsfn(φts, s, e)
    end
    function fwd(dλ, φ)
        south && (φ = -φ)
        abs(φ + π / 2) < 1e-10 && proj_outside("polar stereographic")
        ρ = scale * proj_tsfn(φ, sin(φ), e)
        (ρ * sin(dλ), south ? ρ * cos(dλ) : -ρ * cos(dλ))
    end
    function inv(x, y)
        ρ = hypot(x, y)
        φ = proj_phi2(ρ / scale, e)
        south ? (atan(x, y), -φ) : (atan(x, -y), φ)
    end
    fwd, inv
end

function proj_eqc(a, es, p)
    cts = cos(proj_rad(p, "lat_ts")); φ0 = proj_rad(p, "lat_0")
    (dλ, φ) -> (a * cts * dλ, a * (φ - φ0)), (x, y) -> (x / (a * cts), y / a + φ0)
end
proj_mill(a, es, p) = ((dλ, φ) -> (a * dλ, a * 1.25 * log(tan(π / 4 + 0.4φ))), (x, y) -> (x / a, 2.5 * (atan(exp(0.8y / a)) - π / 4)))

# --- PROJ parameters -> ProjDef -------------------------------------------------------------------------------------

"A PROJ string's (or a WKT's, in PROJ's terms) ellipsoid and datum shift: (a, es, towgs84)."
function proj_ellipsoid(p)
    ellps, towgs = "GRS80", ""
    if haskey(p, "datum")
        d = get(PROJ_DATUM_DEFS, p["datum"], nothing)
        d === nothing && throw(SRSException("Unknown datum in PROJ string: $(p["datum"])"))
        ellps, towgs = d
    end
    haskey(p, "ellps") && (ellps = p["ellps"])
    haskey(PROJ_ELLIPSOIDS, ellps) || throw(SRSException("Unknown ellipsoid in PROJ string: $ellps"))
    a, rf = PROJ_ELLIPSOIDS[ellps]
    es = rf == 0 ? 0.0 : (f = 1 / rf; f * (2 - f))
    haskey(p, "a") && (a = proj_num(p, "a", a))
    if haskey(p, "R")
        a = proj_num(p, "R", a); es = 0.0
    elseif haskey(p, "b")
        b = proj_num(p, "b", a); es = 1 - (b / a)^2
    elseif haskey(p, "rf")
        rf = proj_num(p, "rf", 0); es = rf == 0 ? 0.0 : (f = 1 / rf; f * (2 - f))
    elseif haskey(p, "f")
        f = proj_num(p, "f", 0); es = f * (2 - f)
    elseif haskey(p, "es")
        es = proj_num(p, "es", es)
    end
    if haskey(p, "R_A")                    # the sphere of the ellipsoid's area
        e = sqrt(es)
        es > 0 && (a *= sqrt((1 - (1 - es) / (2e) * log((1 - e) / (1 + e))) / 2))
        es = 0.0
    end
    haskey(p, "towgs84") && (towgs = p["towgs84"])
    get(p, "nadgrids", "") == "@null" && (towgs = "")
    t = isempty(towgs) ? Float64[] : [parse(Float64, x) for x in split(towgs, ',')]
    length(t) in (0, 3, 7) || throw(SRSException("towgs84 needs 3 or 7 values: $towgs"))
    a, es, NTuple{7,Float64}(i <= length(t) ? t[i] : 0.0 for i in 1:7)
end

"""
    proj_def(params::Dict; name, swap = false) -> ProjDef

A coordinate system from its PROJ parameters (`"proj" => "tmerc"`, `"lat_0" => "49"`, ...). An SRSException for a
projection Juango doesn't do.
"""
function proj_def(p::AbstractDict; name::AbstractString = get(p, "proj", "?"), swap::Bool = false, angular::Float64 = deg2rad(1.0))
    proj = get(p, "proj", "")
    a, es, towgs = proj_ellipsoid(p)
    pmv = get(p, "pm", "greenwich")
    pm = deg2rad(something(tryparse(Float64, pmv), get(PROJ_PRIME_MERIDIANS, lowercase(pmv), nothing), 0.0))
    if proj in ("longlat", "latlong", "lonlat", "latlon")
        return ProjDef(name, true, a, es, towgs, pm, angular, identity, identity, swap)
    end
    p = Dict{String,String}(p)
    x0, y0 = proj_num(p, "x_0", 0), proj_num(p, "y_0", 0)
    if proj == "utm"
        zone = tryparse(Int, get(p, "zone", ""))
        (zone === nothing || !(1 <= zone <= 60)) && throw(SRSException("UTM needs a zone from 1 to 60: +zone=..."))
        p["lon_0"] = string(6zone - 183); p["k"] = "0.9996"; p["lat_0"] = "0"
        x0 = 500000.0; y0 = haskey(p, "south") ? 10000000.0 : 0.0
    end
    fi = proj in ("tmerc", "utm", "etmerc") ? proj_tmerc(a, es, p) :
         proj == "merc" ? proj_merc(a, es, p) :
         proj == "webmerc" ? proj_merc(a, 0.0, p; sphere = true) :
         proj == "lcc" ? proj_lcc(a, es, p) :
         proj == "aea" ? proj_aea(a, es, p) :
         proj == "laea" ? proj_laea(a, es, p) :
         proj == "stere" ? proj_stere(a, es, p) :
         proj == "eqc" ? proj_eqc(a, 0.0, p) :
         proj == "mill" ? proj_mill(a, 0.0, p) :
         throw(SRSException("Juango can't transform coordinates in the $(isempty(proj) ? "unknown" : proj) projection; it does $PROJ_DONE"))
    fwd0, inv0 = fi
    λ0 = proj_rad(p, "lon_0")
    tm = haskey(p, "to_meter") ? proj_num(p, "to_meter", 1) : get(PROJ_UNITS, get(p, "units", "m"), nothing)
    tm === nothing && throw(SRSException("Unknown units in PROJ string: $(p["units"])"))
    fwd = (λ, φ) -> begin
        (x, y) = fwd0(proj_adjlon(λ - λ0), φ)
        ((x + x0) / tm, (y + y0) / tm)
    end
    inv = (x, y) -> begin
        (dλ, φ) = inv0(x * tm - x0, y * tm - y0)
        (proj_adjlon(dλ + λ0), φ)
    end
    ProjDef(name, false, a, es, towgs, pm, 1.0, fwd, inv, swap)
end

# WKT projection names (GDAL's and ESRI's, as wktkey gives them) -> PROJ's
const WKT_PROJ_NAMES = Dict("TRANSVERSE_MERCATOR" => "tmerc", "GAUSS_KRUGER" => "tmerc", "MERCATOR_1SP" => "merc", "MERCATOR" => "merc",
                            "MERCATOR_2SP" => "merc", "MERCATOR_AUXILIARY_SPHERE" => "webmerc", "POPULAR_VISUALISATION_PSEUDO_MERCATOR" => "webmerc",
                            "LAMBERT_CONFORMAL_CONIC_1SP" => "lcc", "LAMBERT_CONFORMAL_CONIC_2SP" => "lcc", "LAMBERT_CONFORMAL_CONIC" => "lcc",
                            "ALBERS_CONIC_EQUAL_AREA" => "aea", "ALBERS" => "aea", "LAMBERT_AZIMUTHAL_EQUAL_AREA" => "laea",
                            "POLAR_STEREOGRAPHIC" => "stere", "STEREOGRAPHIC_NORTH_POLE" => "stere", "STEREOGRAPHIC_SOUTH_POLE" => "stere",
                            "EQUIRECTANGULAR" => "eqc", "PLATE_CARREE" => "eqc", "EQUIDISTANT_CYLINDRICAL" => "eqc", "MILLER_CYLINDRICAL" => "mill")
const WKT_PROJ_PARAMS = Dict("LATITUDE_OF_ORIGIN" => "lat_0", "LATITUDE_OF_CENTER" => "lat_0", "CENTRAL_MERIDIAN" => "lon_0",
                             "LONGITUDE_OF_CENTER" => "lon_0", "LONGITUDE_OF_ORIGIN" => "lon_0", "STANDARD_PARALLEL_1" => "lat_1",
                             "STANDARD_PARALLEL_2" => "lat_2", "SCALE_FACTOR" => "k", "FALSE_EASTING" => "x_0", "FALSE_NORTHING" => "y_0")

"A spatial reference's PROJ parameters, from its EXTENSION[\"PROJ4\", ...] or its WKT."
function srs_proj_params(r::SpatialReference)
    root = r.root
    ext = srs_node(root, "EXTENSION")
    ext !== nothing && length(ext.args) >= 2 && uppercase(string(ext.args[1])) == "PROJ4" && ext.args[2] isa AbstractString &&
        return proj4_params(ext.args[2])
    r.is_local && throw(SRSException("Juango can't transform coordinates in a local coordinate system ($(something(r.name, "unnamed")))"))
    g = r.geographic ? root : srs_node(root, "GEOGCS")
    g === nothing && throw(SRSException("Juango can't transform coordinates in a $(root.keyword) coordinate system"))
    p = Dict{String,String}()
    sph = srs_node(g, "SPHEROID")
    sph === nothing && (sph = srs_node(g, "ELLIPSOID"))
    if sph === nothing || length(sph.args) < 3
        p["ellps"] = "WGS84"
    else
        p["a"] = string(srs_num(sph.args[2]))
        rf = srs_num(sph.args[3])
        rf == 0 ? (p["R"] = p["a"]) : (p["rf"] = string(rf))
    end
    tw = srs_node(g, "TOWGS84")
    tw === nothing || (p["towgs84"] = join((srs_text(x) for x in tw.args), ","))
    ang = r.angular_units
    pmn = srs_node(g, "PRIMEM")
    pmn !== nothing && length(pmn.args) >= 2 && (v = srs_num(pmn.args[2])) !== nothing && v != 0 && (p["pm"] = string(v * ang / deg2rad(1.0)))
    if r.geographic
        p["proj"] = "longlat"
        return p
    end
    pn = srs_node(root, "PROJECTION")
    wname = pn === nothing || isempty(pn.args) ? "" : string(pn.args[1])
    proj = get(WKT_PROJ_NAMES, wktkey(wname), nothing)
    proj === nothing && throw(SRSException("Juango can't transform coordinates in the $(isempty(wname) ? "unknown" : wname) projection; it does $PROJ_DONE"))
    p["proj"] = proj
    lin = r.linear_units
    for prm in srs_kids(root, "PARAMETER")
        length(prm.args) >= 2 || continue
        k = get(WKT_PROJ_PARAMS, wktkey(string(prm.args[1])), nothing)
        (k === nothing || (v = srs_num(prm.args[2])) === nothing) && continue
        p[k] = string(k in ("x_0", "y_0") ? v * lin : k == "k" ? v : v * ang / deg2rad(1.0))
    end
    key = wktkey(wname)
    if proj in ("merc", "eqc") && haskey(p, "lat_1")
        p["lat_ts"] = pop!(p, "lat_1")
    elseif proj == "stere"
        lat = key == "STEREOGRAPHIC_SOUTH_POLE" ? -90.0 : key == "STEREOGRAPHIC_NORTH_POLE" ? 90.0 : nothing
        v = parse(Float64, get(p, "lat_1", get(p, "lat_0", "90")))
        delete!(p, "lat_1")
        if lat === nothing
            p["lat_0"] = string(v < 0 ? -90.0 : 90.0)
            abs(v) == 90 || (p["lat_ts"] = string(v))
        else
            p["lat_0"] = string(lat); p["lat_ts"] = string(v)
        end
    elseif key == "LAMBERT_CONFORMAL_CONIC_1SP"
        p["lat_1"] = get(p, "lat_0", "0")
    end
    p["to_meter"] = string(lin)
    p
end

"The ProjDef of a spatial reference (an SRSException when Juango can't transform in it)."
function proj_def(r::SpatialReference)
    p = srs_proj_params(r)
    axes = srs_kids(r.root, "AXIS")
    swap = r.axis_order == :authority &&
           (isempty(axes) ? (r.geographic && r.srid !== nothing) : (length(axes[1].args) >= 2 && axes[1].args[2] isa SRSWord && uppercase(axes[1].args[2].text) in ("NORTH", "SOUTH")))
    proj_def(p; name = something(r.name, "unknown"), swap = swap, angular = r.geographic ? r.angular_units : deg2rad(1.0))
end

# --- applying a transformation ----------------------------------------------------------------------------------------

function proj_geocentric(λ, φ, h, a, es)
    s, c = sincos(φ)
    N = a / sqrt(1 - es * s^2)
    ((N + h) * c * cos(λ), (N + h) * c * sin(λ), (N * (1 - es) + h) * s)
end
function proj_geodetic(X, Y, Z, a, es)
    p = hypot(X, Y)
    λ = atan(Y, X)
    p < 1e-9 && return (λ, Z >= 0 ? π / 2 : -π / 2, abs(Z) - a * sqrt(1 - es))
    φ = atan(Z, p * (1 - es)); h = 0.0
    for _ in 1:20
        s = sin(φ)
        N = a / sqrt(1 - es * s^2)
        h = p / cos(φ) - N
        n = atan(Z, p * (1 - es * N / (N + h)))
        abs(n - φ) < 1e-15 && (φ = n; break)
        φ = n
    end
    s = sin(φ); N = a / sqrt(1 - es * s^2)
    (λ, φ, p / cos(φ) - N)
end
"A Helmert transformation to WGS 84 (PROJ's towgs84, position vector), or back from it (`back = true`)."
function proj_helmert(X, Y, Z, t::NTuple{7,Float64}, back::Bool)
    sec = π / (180 * 3600)
    rx, ry, rz = t[4] * sec, t[5] * sec, t[6] * sec
    m = 1 + t[7] * 1e-6
    if !back
        (t[1] + m * (X - rz * Y + ry * Z), t[2] + m * (rz * X + Y - rx * Z), t[3] + m * (-ry * X + rx * Y + Z))
    else
        x, y, z = (X - t[1]) / m, (Y - t[2]) / m, (Z - t[3]) / m
        (x + rz * y - ry * z, -rz * x + y + rx * z, ry * x - rx * y + z)
    end
end

"A point (x, y, z or nothing) from one ProjDef to another."
function proj_point(src::ProjDef, dst::ProjDef, x::Float64, y::Float64, z)
    src.swap && ((x, y) = (y, x))
    if src.geographic
        λ, φ = x * src.unit, y * src.unit
    else
        λ, φ = src.inv(x, y)
    end
    (isfinite(λ) && isfinite(φ) && abs(φ) <= π / 2 + 1e-9) || throw(GEOSException("A point is outside the $(src.name) coordinate system's domain."))
    λ += src.pm
    if src.towgs84 != dst.towgs84
        X, Y, Z = proj_geocentric(λ, φ, z === nothing ? 0.0 : z, src.a, src.es)
        X, Y, Z = proj_helmert(proj_helmert(X, Y, Z, src.towgs84, false)..., dst.towgs84, true)
        λ, φ, h = proj_geodetic(X, Y, Z, dst.a, dst.es)
        z === nothing || (z = h)
    end
    λ = proj_adjlon(λ - dst.pm)
    if dst.geographic
        x, y = λ / dst.unit, φ / dst.unit
    else
        x, y = dst.fwd(λ, φ)
    end
    dst.swap && ((x, y) = (y, x))
    (x, y, z)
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

`g` in another coordinate system (Django's `geom.transform(ct, clone=True)`, GEOS's and OGR's): `target` is an SRID,
a `SpatialReference`, its input (WKT, `"EPSG:2774"`, a PROJ string) or a `CoordTransform`. Juango's geometries are
values, so it returns a new one and leaves `g` as it was. The same SRID returns `g`; without an SRID (0 or negative)
it's a `GEOSException`, unless a CoordTransform says where from. Zs go along (and change with a datum shift), Ms
are kept. The result's SRID is the target's EPSG code, 0 when it has none. Computed in Julia, with PROJ's formulas:
$PROJ_DONE; other projections are an SRSException.
"""
function transform(g::Geometry, ct::CoordTransform)
    srid = ct.target.srid === nothing ? 0 : ct.target.srid
    src, dst = ct.src_def, ct.dst_def
    geom_map_coords(g, srid, (x, y, z) -> proj_point(src, dst, x, y, z))
end
function transform(g::Geometry, target)
    target isa Integer && target == g.srid && return g
    g.srid <= 0 && throw(GEOSException("Calling transform() with no SRID set is not supported."))
    transform(g, CoordTransform(SpatialReference(g.srid), target isa SpatialReference ? target : SpatialReference(target)))
end
"A CoordTransform applied to a geometry: `ct(g)` is `transform(g, ct)`."
(ct::CoordTransform)(g::Geometry) = transform(g, ct)
Base.show(io::IO, ct::CoordTransform) = print(io, "Transform from \"", something(ct.source.name, "unknown"), "\" to \"", something(ct.target.name, "unknown"), "\"")
Base.print(io::IO, ct::CoordTransform) = show(io, ct)

# --- Juango's own EPSG codes, beyond WGS 84, WGS 72, NAD27 and NAD83 --------------------------------------------------

const EPSG_DEGREE = """PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]]"""
geogcs_wkt(name, datum, ellps, datum_code, code; towgs = "") = (e = PROJ_ELLIPSOIDS[ellps];
    """GEOGCS["$name",DATUM["$datum",SPHEROID["$(e[3])",$(fmtnum(e[1])),$(fmtnum(e[2])),AUTHORITY["EPSG","$(e[4])"]]$(isempty(towgs) ? "" : ",TOWGS84[$towgs]"),AUTHORITY["EPSG","$datum_code"]],$EPSG_DEGREE,AUTHORITY["EPSG","$code"]]""")
const EPSG_GEOGRAPHIC = Dict(
    4152 => geogcs_wkt("NAD83(HARN)", "NAD83_High_Accuracy_Reference_Network", "GRS80", 6152, 4152),
    4167 => geogcs_wkt("NZGD2000", "New_Zealand_Geodetic_Datum_2000", "GRS80", 6167, 4167),
    4258 => geogcs_wkt("ETRS89", "European_Terrestrial_Reference_System_1989", "GRS80", 6258, 4258),
    4277 => geogcs_wkt("OSGB 1936", "OSGB_1936", "airy", 6277, 4277; towgs = "446.448,-125.157,542.06,0.15,0.247,0.842,-20.489"),
    4283 => geogcs_wkt("GDA94", "Geocentric_Datum_of_Australia_1994", "GRS80", 6283, 4283))
"Juango's own projected EPSG codes: (name, geographic system, PROJ parameters)."
function epsg_projected(code::Integer)
    utm(z, s) = "+proj=utm +zone=$z$(s ? " +south" : "")"
    if 32601 <= code <= 32660 || 32701 <= code <= 32760
        z, s = code % 100, code > 32700
        return ("WGS 84 / UTM zone $z$(s ? "S" : "N")", 4326, utm(z, s))
    end
    26901 <= code <= 26923 && return ("NAD83 / UTM zone $(code - 26900)N", 4269, utm(code - 26900, false))
    25828 <= code <= 25838 && return ("ETRS89 / UTM zone $(code - 25800)N", 4258, utm(code - 25800, false))
    get(EPSG_PROJECTED, code, nothing)
end
const EPSG_PROJECTED = Dict(
    3857 => ("WGS 84 / Pseudo-Mercator", 4326, "+proj=merc +a=6378137 +b=6378137 +lat_ts=0 +lon_0=0 +x_0=0 +y_0=0 +k=1 +units=m +nadgrids=@null +wktext +no_defs"),
    3395 => ("WGS 84 / World Mercator", 4326, "+proj=merc +lon_0=0 +k=1 +x_0=0 +y_0=0"),
    4087 => ("WGS 84 / World Equidistant Cylindrical", 4326, "+proj=eqc +lat_ts=0 +lat_0=0 +lon_0=0 +x_0=0 +y_0=0"),
    3031 => ("WGS 84 / Antarctic Polar Stereographic", 4326, "+proj=stere +lat_0=-90 +lat_ts=-71 +lon_0=0 +x_0=0 +y_0=0"),
    3413 => ("WGS 84 / NSIDC Sea Ice Polar Stereographic North", 4326, "+proj=stere +lat_0=90 +lat_ts=70 +lon_0=-45 +x_0=0 +y_0=0"),
    2193 => ("NZGD2000 / New Zealand Transverse Mercator 2000", 4167, "+proj=tmerc +lat_0=0 +lon_0=173 +k=0.9996 +x_0=1600000 +y_0=10000000"),
    27700 => ("OSGB 1936 / British National Grid", 4277, "+proj=tmerc +lat_0=49 +lon_0=-2 +k=0.9996012717 +x_0=400000 +y_0=-100000"),
    3035 => ("ETRS89-extended / LAEA Europe", 4258, "+proj=laea +lat_0=52 +lon_0=10 +x_0=4321000 +y_0=3210000"),
    3577 => ("GDA94 / Australian Albers", 4283, "+proj=aea +lat_1=-18 +lat_2=-36 +lat_0=0 +lon_0=132 +x_0=0 +y_0=0"),
    32140 => ("NAD83 / Texas South Central", 4269, "+proj=lcc +lat_1=30.2833333333333 +lat_2=28.3833333333333 +lat_0=27.8333333333333 +lon_0=-99 +x_0=600000 +y_0=4000000"),
    2278 => ("NAD83 / Texas South Central (ftUS)", 4269, "+proj=lcc +lat_1=30.2833333333333 +lat_2=28.3833333333333 +lat_0=27.8333333333333 +lon_0=-99 +x_0=600000 +y_0=3999999.9998984 +units=us-ft"),
    2276 => ("NAD83 / Texas North Central (ftUS)", 4269, "+proj=lcc +lat_1=33.9666666666667 +lat_2=32.1333333333333 +lat_0=31.6666666666667 +lon_0=-98.5 +x_0=600000 +y_0=2000000 +units=us-ft"),
    2774 => ("NAD83(HARN) / Colorado South", 4152, "+proj=lcc +lat_1=38.4333333333333 +lat_2=37.2333333333333 +lat_0=36.6666666666667 +lon_0=-105.5 +x_0=914401.8289 +y_0=304800.6096"))
"The EPSG codes Juango knows itself (beyond PostGIS's spatial_ref_sys), with their names."
juango_epsg_codes() = sort!(vcat(collect(keys(WELL_KNOWN_SRS_WKT)), collect(keys(EPSG_GEOGRAPHIC)), collect(keys(EPSG_PROJECTED)),
                                 32601:32660, 32701:32760, 26901:26923, 25828:25838))

"The WKT of one of Juango's own EPSG codes, or nothing."
function builtin_epsg_wkt(code::Integer)
    haskey(WELL_KNOWN_SRS_WKT, code) && return WELL_KNOWN_SRS_WKT[code]
    haskey(EPSG_GEOGRAPHIC, code) && return EPSG_GEOGRAPHIC[code]
    d = epsg_projected(code)
    d === nothing && return nothing
    name, geog, proj = d
    projcs_wkt(name, builtin_epsg_wkt(geog), proj4_params(proj); authority = code, extension = geog == 4326 && code == 3857 ? proj : nothing)
end

"A PROJCS for PROJ parameters (Juango's own codes, PROJ strings)."
function projcs_wkt(name, geogcs, p::AbstractDict; authority = nothing, extension = nothing)
    p = Dict{String,String}(p)
    proj = get(p, "proj", "")
    if proj == "utm"
        z = parse(Int, p["zone"])
        p = merge(p, Dict("proj" => "tmerc", "lat_0" => "0", "lon_0" => string(6z - 183), "k" => "0.9996", "x_0" => "500000",
                          "y_0" => haskey(p, "south") ? "10000000" : "0"))
        proj = "tmerc"
    end
    tm = haskey(p, "to_meter") ? parse(Float64, p["to_meter"]) : get(PROJ_UNITS, get(p, "units", "m"), 1.0)
    num(k, d = 0.0) = fmtnum(proj_num(p, k, d))
    lin(k) = fmtnum(proj_num(p, k, 0.0) / tm)
    prm(n, v) = "PARAMETER[\"$n\",$v]"
    pname, params = if proj in ("tmerc", "etmerc")
        "Transverse_Mercator", [prm("latitude_of_origin", num("lat_0")), prm("central_meridian", num("lon_0")), prm("scale_factor", num("k", proj_num(p, "k_0", 1.0)))]
    elseif proj == "merc" || proj == "webmerc"
        haskey(p, "lat_ts") && proj_num(p, "lat_ts", 0) != 0 ? ("Mercator_2SP", [prm("standard_parallel_1", num("lat_ts")), prm("central_meridian", num("lon_0"))]) :
            ("Mercator_1SP", [prm("central_meridian", num("lon_0")), prm("scale_factor", num("k", proj_num(p, "k_0", 1.0)))])
    elseif proj == "lcc"
        haskey(p, "lat_2") ?
            ("Lambert_Conformal_Conic_2SP", [prm("standard_parallel_1", num("lat_1")), prm("standard_parallel_2", num("lat_2")),
                                             prm("latitude_of_origin", num("lat_0")), prm("central_meridian", num("lon_0"))]) :
            ("Lambert_Conformal_Conic_1SP", [prm("latitude_of_origin", num("lat_1")), prm("central_meridian", num("lon_0")), prm("scale_factor", num("k", proj_num(p, "k_0", 1.0)))])
    elseif proj == "aea"
        "Albers_Conic_Equal_Area", [prm("standard_parallel_1", num("lat_1")), prm("standard_parallel_2", num("lat_2")),
                                    prm("latitude_of_center", num("lat_0")), prm("longitude_of_center", num("lon_0"))]
    elseif proj == "laea"
        "Lambert_Azimuthal_Equal_Area", [prm("latitude_of_center", num("lat_0")), prm("longitude_of_center", num("lon_0"))]
    elseif proj == "stere"
        "Polar_Stereographic", [prm("latitude_of_origin", haskey(p, "lat_ts") ? num("lat_ts") : num("lat_0")), prm("central_meridian", num("lon_0")),
                                prm("scale_factor", num("k", proj_num(p, "k_0", 1.0)))]
    elseif proj == "eqc"
        "Equirectangular", [prm("latitude_of_origin", num("lat_0")), prm("central_meridian", num("lon_0")), prm("standard_parallel_1", num("lat_ts"))]
    elseif proj == "mill"
        "Miller_Cylindrical", [prm("longitude_of_center", num("lon_0"))]
    else
        throw(SRSException("Juango reads PROJ strings for these projections only: $PROJ_DONE; not $(isempty(proj) ? "this one" : proj)"))
    end
    push!(params, prm("false_easting", lin("x_0")), prm("false_northing", lin("y_0")))
    unit = tm == 1 ? """UNIT["metre",1,AUTHORITY["EPSG","9001"]]""" : tm ≈ 1200 / 3937 ? """UNIT["US survey foot",0.304800609601219,AUTHORITY["EPSG","9003"]]""" :
           tm == 0.3048 ? """UNIT["foot",0.3048,AUTHORITY["EPSG","9002"]]""" : tm == 1000 ? """UNIT["kilometre",1000,AUTHORITY["EPSG","9036"]]""" :
           """UNIT["unknown",$(fmtnum(tm))]"""
    ext = extension === nothing ? "" : ",EXTENSION[\"PROJ4\"," * srs_text(extension) * "]"
    auth = authority === nothing ? "" : ",AUTHORITY[\"EPSG\",\"$authority\"]"
    """PROJCS["$name",$geogcs,PROJECTION["$pname"],$(join(params, ",")),$unit,AXIS["Easting",EAST],AXIS["Northing",NORTH]$ext$auth]"""
end

"A PROJ string as WKT: longitude/latitude systems as before, projected ones as a PROJCS (with the string itself as its EXTENSION when WKT can't say all of it: spheres, +R_A, +nadgrids)."
function proj_string_wkt(s::AbstractString)
    p = proj4_params(s)
    proj = get(p, "proj", "")
    proj in ("longlat", "latlong", "lonlat", "latlon") && return proj_wkt(s)
    isempty(proj) && throw(SRSException("A PROJ string needs +proj=...: $s"))
    a, es, towgs = proj_ellipsoid(p)            # (checks the ellipsoid and datum)
    d = get(p, "datum", nothing)
    code = d === nothing ? nothing : get(Dict("WGS84" => 4326, "NAD83" => 4269, "NAD27" => 4267), d, nothing)
    geog = if code !== nothing && !any(k -> haskey(p, k), ("a", "b", "R", "rf", "f", "ellps", "towgs84"))
        WELL_KNOWN_SRS_WKT[code]
    else
        ename = haskey(p, "ellps") && haskey(PROJ_ELLIPSOIDS, p["ellps"]) && !any(k -> haskey(p, k), ("a", "b", "R", "rf", "f")) ? PROJ_ELLIPSOIDS[p["ellps"]][3] : "unknown"
        rf = es == 0 ? 0.0 : 1 / (1 - sqrt(1 - es))
        tw = any(!iszero, towgs) || haskey(p, "towgs84") ? ",TOWGS84[" * join((fmtnum(x) for x in towgs), ",") * "]" : ""
        """GEOGCS["unknown",DATUM["unknown",SPHEROID["$ename",$(fmtnum(a)),$(fmtnum(rf))]$tw],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]]"""
    end
    lossy = any(k -> haskey(p, k), ("R", "R_A", "nadgrids", "pm", "axis")) || proj == "webmerc" ||
            (haskey(p, "b") && haskey(p, "a") && p["a"] == p["b"]) || (proj == "lcc" && haskey(p, "lat_2") && proj_num(p, "k", proj_num(p, "k_0", 1.0)) != 1) ||
            (proj == "lcc" && !haskey(p, "lat_2") && haskey(p, "lat_0") && proj_num(p, "lat_0", 0) != proj_num(p, "lat_1", 0)) ||
            (proj == "stere" && haskey(p, "lat_ts") && haskey(p, "k"))
    projcs_wkt("unknown", geog, p; extension = lossy ? String(strip(s)) : nothing)
end
