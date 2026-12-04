# Time zones -----------------------------------------------------------------------------------------------
#
#     configure!(USE_TZ = true, TIME_ZONE = "Europe/Berlin")
#
# With USE_TZ, DateTimeField values are aware `ZonedDateTime`s, stored in UTC (TIMESTAMP WITH
# TIME ZONE on PostgreSQL, UTC text/DATETIME elsewhere) and shown in the *current* time zone:
# the one activated for the request (`activate_timezone!`, `TimezoneMiddleware`), else TIME_ZONE.
# Naive DateTimes given to the ORM are taken to be in the current time zone.
#
#     {% timezone "Asia/Tokyo" %}{{ event.start }}{% endtimezone %}   {% load tz %}{{ event.start|utc }}
#     manage.jl convert_naive_datetimes        # existing naive data -> UTC, when switching USE_TZ on

const UTC_TZ = TimeZones.tz"UTC"

"A time zone by its IANA name, any of them (TimeZones.jl refuses the legacy links, Europe/Copenhagen, by default; Django takes them)."
tz_named(name) = TimeZones.TimeZone(String(string(name)), TimeZones.Class(:ALL))
"The time zone named by TIME_ZONE."
default_timezone() = tz_named(settings.TIME_ZONE)
"The current time zone: activated for this task, else TIME_ZONE."
function get_current_timezone()
    tz = get(task_local_storage(), :juango_timezone, nothing)
    tz === nothing ? default_timezone() : tz
end
"Make a time zone (or its name) current for this task, e.g. for a user's preference."
activate_timezone!(tz) = (task_local_storage(:juango_timezone, tz isa TimeZones.TimeZone ? tz : tz_named(tz)); nothing)
"Back to TIME_ZONE."
deactivate_timezone!() = (delete!(task_local_storage(), :juango_timezone); nothing)
"Run `f()` with a time zone current (`nothing`: TIME_ZONE's, as Django's `override(None)`)."
function with_timezone(f, tz)
    old = get(task_local_storage(), :juango_timezone, nothing)
    tz === nothing ? deactivate_timezone!() : activate_timezone!(tz)
    try
        f()
    finally
        old === nothing ? deactivate_timezone!() : task_local_storage(:juango_timezone, old)
    end
end

"""
    timezone_now() -> ZonedDateTime (USE_TZ) or DateTime

The current time: aware and in UTC with USE_TZ, naive local time otherwise. `auto_now`
fields use it.
"""
timezone_now() = settings.USE_TZ ? TimeZones.now(UTC_TZ) : now()

"""
Attach the current (or given) time zone to a naive DateTime. Across a DST change, as Python's zoneinfo
(fold = 0): a time that happens twice (clocks going back) is its first occurrence, and a time that
doesn't happen (clocks going forward) is read with the offset from before the change.
"""
function make_aware(dt::DateTime, tz = get_current_timezone())
    tz isa TimeZones.TimeZone || (tz = tz_named(tz))
    try
        TimeZones.ZonedDateTime(dt, tz; from_utc = false)
    catch e
        e isa TimeZones.AmbiguousTimeError && return TimeZones.ZonedDateTime(dt, tz, 1)
        e isa TimeZones.NonExistentTimeError || rethrow()
        before = TimeZones.ZonedDateTime(dt - Dates.Hour(6), tz; from_utc = false)     # (a time well before the gap: its offset)
        offset = DateTime(before) - DateTime(TimeZones.astimezone(before, UTC_TZ))
        TimeZones.ZonedDateTime(dt - offset, tz; from_utc = true)
    end
end
make_aware(z::TimeZones.ZonedDateTime, tz = nothing) = z
"Local wall-clock time of an aware datetime in the current (or given) time zone, as a naive DateTime."
make_naive(z::TimeZones.ZonedDateTime, tz = get_current_timezone()) = DateTime(TimeZones.astimezone(z, tz))
"An aware datetime in the current (or given) time zone."
localtime(z::TimeZones.ZonedDateTime, tz = get_current_timezone()) = TimeZones.astimezone(z, tz)
localtime(x, tz = nothing) = x
"`localtime()`: now, in the current time zone (aware with USE_TZ, naive local time otherwise)."
localtime() = localtime(timezone_now())
"""
    localdate(x = timezone_now(), tz = get_current_timezone()) -> Date

Today (or `x`'s day) in the current time zone: the user's date, not UTC's. A lab numbering plates by
year shouldn't still be on last year's numbers on New Year's morning in UTC+13.
"""
localdate(x::TimeZones.ZonedDateTime = timezone_now(), tz = get_current_timezone()) = Date(TimeZones.astimezone(x, tz))
localdate(x::DateTime, tz = nothing) = Date(x)
localdate(x::Date, tz = nothing) = x
is_aware(x) = x isa TimeZones.ZonedDateTime

# --- the ORM: store UTC, return aware values ---------------------------------------------------------------------

"A datetime as stored: naive UTC (aware values converted; naive ones taken as current-time-zone local)."
function to_utc_naive(v)
    if v isa TimeZones.ZonedDateTime
        settings.USE_TZ && return DateTime(TimeZones.astimezone(v, stored_timezone()))
        # without USE_TZ: the local time (TIME_ZONE's) where the database has time zones to convert with (PostgreSQL);
        # SQLite and MySQL refuse it, as Django's
        b = backend()
        b isa PostgresBackend || throw(ArgumentError("$(vendor(b)) backend does not support timezone-aware datetimes when USE_TZ is False."))
        return DateTime(TimeZones.astimezone(v, default_timezone()))
    end
    v isa DateTime && settings.USE_TZ && return DateTime(TimeZones.astimezone(make_aware(v), stored_timezone()))
    v isa AbstractString && (z = parse_aware_datetime(v)) !== nothing &&
        return DateTime(TimeZones.astimezone(z, settings.USE_TZ ? stored_timezone() : UTC_TZ))
    v
end
"""
    parse_aware_datetime(s) -> ZonedDateTime or nothing

An ISO 8601 date-time with a UTC offset (`2026-11-14T18:21:17.605Z`, `...+13:00`, `+1300` or
`+13`), as a UTC `ZonedDateTime`; `nothing` when `s` isn't one. A space may separate the date and
the time, the seconds are optional, and digits beyond milliseconds are dropped.
"""
function parse_aware_datetime(s::AbstractString)
    m = match(r"^(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2}(?::\d{2})?)(?:\.(\d+))?(Z|[+-]\d{2}(?::?\d{2})?)$"i, strip(s))
    m === nothing && return nothing
    t = m[2]
    d = tryparse(DateTime, m[1] * "T" * t, ncodeunits(t) == 5 ? dateformat"yyyy-mm-ddTHH:MM" : dateformat"yyyy-mm-ddTHH:MM:SS")
    d === nothing && return nothing
    m[3] === nothing || (d += Millisecond(parse(Int, rpad(first(m[3], 3), 3, '0'))))
    off = uppercase(m[4])
    if off != "Z"
        digits = replace(off[2:end], ":" => "")
        mins = parse(Int, digits[1:2]) * 60 + (ncodeunits(digits) >= 4 ? parse(Int, digits[3:4]) : 0)
        d -= Minute(off[1] == '-' ? -mins : mins)
    end
    TimeZones.ZonedDateTime(d, UTC_TZ)
end
parse_aware_datetime(_) = nothing

"A datetime read from the database (USE_TZ: aware, in UTC; a naive one was stored in the database's TIME_ZONE, else UTC)."
function datetime_from_db(v)
    settings.USE_TZ || return v isa TimeZones.ZonedDateTime ? DateTime(TimeZones.astimezone(v, default_timezone())) : v
    v isa TimeZones.ZonedDateTime && return TimeZones.astimezone(v, UTC_TZ)
    v isa DateTime || return v
    tz = db_timezone()
    tz === nothing ? TimeZones.ZonedDateTime(v, UTC_TZ) : TimeZones.astimezone(make_aware(v, tz), UTC_TZ)
end
adapt_param(::DatabaseBackend, z::TimeZones.ZonedDateTime) = DateTime(TimeZones.astimezone(z, stored_timezone()))
adapt_param(b::SQLiteBackend, z::TimeZones.ZonedDateTime) = adapt_param(b, DateTime(TimeZones.astimezone(z, stored_timezone())))

# --- templates ---------------------------------------------------------------------------------------------------

todatetime(z::TimeZones.ZonedDateTime) = local_wall_clock(z)
# an aware datetime's parts are those of the time templates show it in (the current time zone, or
# the wall clock under {% localtime off %}), so a URL built from them names the day the page shows
tattr(z::TimeZones.ZonedDateTime, v::Val) = tattr(local_wall_clock(z), v)
local_wall_clock(z) = get(task_local_storage(), :juango_localtime_off, false) ? DateTime(z) : make_naive(z)
display_string(z::TimeZones.ZonedDateTime) = format_date(z, get_format().datetime)
json_scalar(z::TimeZones.ZonedDateTime) = string(TimeZones.astimezone(z, UTC_TZ))

"`{% timezone \"Europe/Paris\" %}...{% endtimezone %}` (or a variable; `None` for TIME_ZONE)."
struct TimezoneNode <: Node
    tz::Any
    nodes::Vector{Node}
end
child_nodelists(n::TimezoneNode) = (n.nodes,)
function tag_timezone(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) == 2 || throw(TemplateSyntaxError("'timezone' takes one argument (timezone)"))
    TimezoneNode(parse_filter_expr(bits[2]), first(parse_nodes(p, ["endtimezone"])))
end
function render!(io::IO, n::TimezoneNode, ctx::Context)
    tz = eval_fe(n.tz, ctx)
    tz === nothing && return write(io, with_timezone(() -> render_nodes(n.nodes, ctx), default_timezone()))
    write(io, with_timezone(() -> render_nodes(n.nodes, ctx), tz))
end

"`{% localtime off %}...{% endlocaltime %}`: show aware datetimes in their own zone (UTC from the database)."
struct LocaltimeNode <: Node
    on::Bool
    nodes::Vector{Node}
end
child_nodelists(n::LocaltimeNode) = (n.nodes,)
function tag_localtime(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) <= 2 || throw(TemplateSyntaxError("'localtime' statement takes one argument"))
    length(bits) == 2 && !(bits[2] in ("on", "off")) && throw(TemplateSyntaxError("'localtime' argument should be 'on' or 'off'"))
    LocaltimeNode(length(bits) < 2 || bits[2] == "on", first(parse_nodes(p, ["endlocaltime"])))
end
function render!(io::IO, n::LocaltimeNode, ctx::Context)
    old = get(task_local_storage(), :juango_localtime_off, false)
    task_local_storage(:juango_localtime_off, !n.on)
    try
        render_nodes(io, n.nodes, ctx)
    finally
        task_local_storage(:juango_localtime_off, old)
    end
end

register_tag!("timezone", tag_timezone)
register_tag!("localtime", tag_localtime)
"An aware datetime pinned to a zone by the `utc`/`timezone`/`localtime` filters (not converted again)."
struct PinnedTime
    z::TimeZones.ZonedDateTime
end
todatetime(p::PinnedTime) = DateTime(p.z)
display_string(p::PinnedTime) = format_date(p, get_format().datetime)
"""
The tz filters, as Django's: a naive datetime is taken to be in TIME_ZONE, and anything that isn't a
datetime, or a time zone that doesn't exist, gives "" (filters never raise).
"""
function pin(v, tz)
    v isa PinnedTime && (v = v.z)
    v isa TimeZones.ZonedDateTime || v isa DateTime || return ""
    z = try
        tz = tz isa TimeZones.TimeZone ? tz : tz_named(tz)
        v isa DateTime ? make_aware(v, default_timezone()) : v
    catch e
        e isa InterruptException && rethrow()
        return ""
    end
    PinnedTime(TimeZones.astimezone(z, tz))
end
"`{% load tz %}`: the localtime, utc and timezone filters and get_current_timezone (timezone and localtime are always available)."
const TZ_LIBRARY = TagLibrary("tz")
filter!(TZ_LIBRARY, "localtime", (v, _) -> pin(v, get_current_timezone()))
filter!(TZ_LIBRARY, "utc", (v, _) -> pin(v, UTC_TZ))
filter!(TZ_LIBRARY, "timezone", (v, a) -> pin(v, a))

"`{% get_current_timezone as var %}`: the current time zone's name."
struct GetCurrentTimezoneNode <: Node
    var::String
end
render!(io::IO, n::GetCurrentTimezoneNode, ctx::Context) = (ctx[n.var] = string(get_current_timezone()); 0)
function tag_get_current_timezone(p::Parser, t::Token)
    bits = split_contents(t.contents)
    (length(bits) == 3 && bits[2] == "as") ||
        throw(TemplateSyntaxError("'get_current_timezone' requires 'as variable' (got $(repr(bits)))"))
    GetCurrentTimezoneNode(bits[3])
end
tag!(TZ_LIBRARY, "get_current_timezone", tag_get_current_timezone)

"Context processor (Django's `context_processors.tz`): `TIME_ZONE`, the current time zone's name."
cp_tz(req) = Dict("TIME_ZONE" => string(get_current_timezone()))

"""
Activates the time zone stored in the session under `\"juango_timezone\"` (set it from a
user's preference); otherwise TIME_ZONE applies.
"""
function TimezoneMiddleware(get_response)
    function (req::Request)
        name = req.session isa Session ? get(req.session, "juango_timezone", nothing) : nothing
        name === nothing && return get_response(req)
        tz = try
            tz_named(name)
        catch
            return get_response(req)
        end
        with_timezone(() -> get_response(req), tz)
    end
end

# --- moving existing naive data to UTC ------------------------------------------------------------------------------

"""
    convert_naive_datetimes(; from_tz=TIME_ZONE)

When switching USE_TZ on for an existing database: reinterpret every stored DateTimeField
value as wall-clock time in `from_tz` and rewrite it as UTC (on PostgreSQL the columns also
become TIMESTAMP WITH TIME ZONE). Run it once, after backing up.
"""
function convert_naive_datetimes(; from_tz = settings.TIME_ZONE, verbose = true)
    tz = tz_named(from_tz)
    b = backend()
    n = 0
    atomic() do
        for T in all_models()
            model_in_use(T) || continue
            m = modelmeta(T)
            m.proxy && continue
            for f in m.fields
                f.kind === :datetime || continue
                t, c = quote_name(b, m.table), quote_name(b, column(f))
                if b isa PostgresBackend
                    execute("ALTER TABLE $t ALTER COLUMN $c TYPE TIMESTAMP WITH TIME ZONE USING $c AT TIME ZONE '$(replace(string(tz), "'" => "''"))'")
                    n += 1
                    continue
                end
                # each row by its primary key: id, or a composite or natural key's columns
                keys = is_composite(T) ? String[column(k) for k in pk_fields(T)] : ["id"]
                sel = join(["$(quote_name(b, k)) AS k$i" for (i, k) in enumerate(keys)], ", ")
                cond = join(["$(quote_name(b, k)) = ?" for k in keys], " AND ")
                for r in execute("SELECT $sel, $c AS v FROM $t WHERE $c IS NOT NULL")
                    v = r[:v] isa DateTime ? r[:v] : something(todatetime(string(r[:v])), nothing)
                    v === nothing && continue
                    utc = DateTime(TimeZones.astimezone(TimeZones.ZonedDateTime(v, tz; from_utc = false), UTC_TZ))
                    execute("UPDATE $t SET $c = ? WHERE $cond", Any[utc; Any[r[Symbol("k$i")] for i in eachindex(keys)]])
                end
                n += 1
                verbose && println("  converted $(m.table).$(column(f))")
            end
        end
    end
    n
end

"""
Django's warning for a naive datetime given to a DateTimeField while USE_TZ is on (it's taken to be in the current
time zone): once for each field.
"""
function warn_naive_datetime(f, v)
    name = f === nothing || f.model === nothing ? "(unbound)" : string(nameof(f.model), ".", f.name)
    @warn "DateTimeField $name received a naive datetime ($v) while time zone support is active." _id = Symbol("naive_", name) maxlog = 1
end

"""
A naive datetime typed into a form, in the current time zone (Django's `from_current_timezone`): the aware datetime, or
nothing and Django's message when the time doesn't exist there or happens twice (a daylight saving change).
"""
function form_make_aware(dt::DateTime)
    tz = get_current_timezone()
    try
        return TimeZones.ZonedDateTime(dt, tz; from_utc = false), nothing
    catch e
        (e isa TimeZones.AmbiguousTimeError || e isa TimeZones.NonExistentTimeError) || rethrow()
        msg = replace(gettext("%(datetime)s couldn’t be interpreted in time zone %(current_timezone)s; it may be ambiguous or it may not exist."),
                      "%(datetime)s" => Dates.format(dt, millisecond(dt) == 0 ? "yyyy-mm-dd HH:MM:SS" : "yyyy-mm-dd HH:MM:SS.sss"),
                      "%(current_timezone)s" => string(TimeZones.name(tz)))
        return nothing, msg
    end
end
