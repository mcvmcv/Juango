# Date and time functions and lookups ------------------------------------------------------------------
#
#     filter(Post; created__year = 2026, created__hour__gte = 9)       # transforms chain
#     filter(Post; created__date = Date(2026, 3, 1), created__week_day = 2)
#     annotate(Post; month = TruncMonth(:created)) |> values(:month) |> annotate(n = Count(:id))
#     annotate(Post; q = ExtractQuarter(:created))
#
# With USE_TZ, datetimes are converted to the current time zone first, as in Django. PostgreSQL
# does it with AT TIME ZONE, MySQL/MariaDB with CONVERT_TZ (which needs the server's time zone
# tables), and SQLite through two functions Juango registers on its connections.

"Date transforms: name => (kinds they apply to, result kind)."
const DATE_TRANSFORMS = Dict(
    "year" => ((:date, :datetime), :int), "quarter" => ((:date, :datetime), :int),
    "month" => ((:date, :datetime), :int), "week" => ((:date, :datetime), :int),
    "week_day" => ((:date, :datetime), :int), "iso_week_day" => ((:date, :datetime), :int),
    "iso_year" => ((:date, :datetime), :int), "day" => ((:date, :datetime), :int),
    "hour" => ((:datetime, :time), :int), "minute" => ((:datetime, :time), :int),
    "second" => ((:datetime, :time), :int), "date" => ((:datetime,), :date), "time" => ((:datetime,), :time))
const TRUNC_KINDS = (:year, :quarter, :month, :week, :day, :hour, :minute, :second, :date, :time)

"An Extract's or Trunc's `tzinfo` while it compiles: the time zone it works in instead of the current one."
const TZINFO_OVERRIDE = Base.ScopedValues.ScopedValue{Union{Nothing,String}}(nothing)
"The time zone datetimes are shown in (nothing without USE_TZ): an Extract's or Trunc's `tzinfo`, else the current one."
local_tz_name() = settings.USE_TZ ? something(TZINFO_OVERRIDE[], Some(string(TimeZones.name(get_current_timezone())))) : nothing
"Run `f` with an Extract's or Trunc's time zone (`nothing`: the current one)."
with_tzinfo(f, tz) = tz === nothing ? f() : Base.ScopedValues.with(f, TZINFO_OVERRIDE => tz)
"""
A `tzinfo` as the name Juango's SQL uses: a zone's name (`"Australia/Melbourne"`, `"UTC"`), or a fixed offset as
`"+05:00"` / `"-04:43"`. Takes a `TimeZone` or a name.
"""
function tzinfo_name(tz)
    tz === nothing && return nothing
    tz isa AbstractString && return String(tz)
    if tz isa TimeZones.FixedTimeZone
        s = Dates.value(tz.offset.std + tz.offset.dst)          # (seconds east of UTC)
        s == 0 && return "UTC"
        m = div(abs(s), 60)
        return (s < 0 ? "-" : "+") * lpad(div(m, 60), 2, '0') * ":" * lpad(rem(m, 60), 2, '0')
    end
    tz isa TimeZones.TimeZone && return string(TimeZones.name(tz))
    throw(ArgumentError("tzinfo must be a TimeZone or a time zone's name, not $(repr(tz))"))
end
"A time zone by the name `tzinfo_name` gives (a fixed offset's too)."
date_tz(name) = occursin(r"^[+-]\d\d:\d\d$", name) ? TimeZones.FixedTimeZone("UTC" * name) : tz_named(name)
"PostgreSQL's AT TIME ZONE operand for a zone name or offset (an offset as an INTERVAL: a bare '+05:00' is POSIX's, west)."
pg_tz_sql(tz) = occursin(r"^[+-]\d\d:\d\d$", tz) ? "INTERVAL '$tz'" : "'$tz'"
"The time zone datetimes are stored in (SQLite and MySQL: the database's TIME_ZONE, else UTC)."
stored_tz_name() = (z = db_timezone(); z === nothing ? "UTC" : string(TimeZones.name(z)))
mysql_tz(name) = name == "UTC" ? "+00:00" : name

"`(sql, kind)` for a built-in date transform of `col`, or nothing when it doesn't apply."
function date_transform(col, kind, name)
    t = get(DATE_TRANSFORMS, name, nothing)
    (t === nothing || !(kind in t[1])) && return nothing
    date_part_expr(backend(), Symbol(name), col, kind), t[2]
end

# --- SQL per backend ----------------------------------------------------------------------------------

"A datetime column as local time (PostgreSQL: AT TIME ZONE)."
# (the cast makes a naive UTC timestamp aware first; the session's time zone is UTC)
local_sql(::DatabaseBackend, col, kind) = (tz = local_tz_name(); kind === :datetime && tz !== nothing ?
    "(CAST($col AS TIMESTAMP WITH TIME ZONE) AT TIME ZONE $(pg_tz_sql(tz)))" : col)

"A part of a date, datetime or time expression, in local time (an integer, or a date or time)."
function date_part_expr(b::DatabaseBackend, part::Symbol, col, kind)
    x = local_sql(b, col, kind)
    part === :date && return "CAST($x AS DATE)"
    part === :time && return "CAST($x AS TIME)"
    part === :second && return "CAST(FLOOR(EXTRACT(SECOND FROM $x)) AS INTEGER)"
    part === :week_day && return "(CAST(EXTRACT(DOW FROM $x) AS INTEGER) + 1)"           # 1 = Sunday, as Django
    pg = Dict(:iso_week_day => "ISODOW", :iso_year => "ISOYEAR")
    "CAST(EXTRACT($(get(pg, part, uppercase(string(part)))) FROM $x) AS INTEGER)"
end

"A date or datetime truncated to `kind`; datetimes come back in UTC (aware) with USE_TZ."
function trunc_expr(b::DatabaseBackend, kind::Symbol, col, ink)
    x = local_sql(b, col, ink)
    kind === :date && return "CAST($x AS DATE)"
    kind === :time && return "CAST($x AS TIME)"
    t = "DATE_TRUNC('$kind', $x)"
    ink === :date && return "CAST($t AS DATE)"
    tz = local_tz_name()
    tz === nothing ? t : "($t AT TIME ZONE $(pg_tz_sql(tz)))"
end
"A time truncated to `:hour`, `:minute` or `:second`."
time_trunc_expr(::DatabaseBackend, kind::Symbol, col) = "CAST(DATE_TRUNC('$kind', CAST($col AS INTERVAL)) AS TIME)"
time_trunc_expr(::MySQLBackend, kind::Symbol, col) =
    "CAST(DATE_FORMAT($col, '" * Dict(:hour => "%H:00:00", :minute => "%H:%i:00", :second => "%H:%i:%s")[kind] * "') AS TIME)"
time_trunc_expr(::SQLiteBackend, kind::Symbol, col) = "juango_trunc('$kind', $col, '', 'time')"

"""
SQL for `Trunc(x, kind; output_field)`: a datetime truncated in local time to a datetime (`out` nothing or
:datetime), to its date or to its time; a date to a date, a time to a time.
"""
function trunc_sql(b::DatabaseBackend, kind::Symbol, col, ink, out)
    ink === :time && return kind === :time ? col : time_trunc_expr(b, kind, col)
    (out === nothing || out === ink || kind in (:date, :time)) && return trunc_expr(b, kind, col, ink)
    if out === :date                    # a datetime's local date, truncated
        d = date_part_expr(b, :date, col, ink)
        return kind in (:year, :quarter, :month, :week) ? trunc_expr(b, kind, d, :date) : d
    end
    t = date_part_expr(b, :time, col, ink)     # out === :time: its local time, truncated
    kind in (:hour, :minute, :second) || throw(ArgumentError("Cannot truncate a datetime to a time by '$kind'"))
    time_trunc_expr(b, kind, t)
end

function local_sql(::MySQLBackend, col, kind)
    kind === :datetime || return col
    tz = local_tz_name()
    tz === nothing && return col
    src = stored_tz_name()
    tz == src ? col : "CONVERT_TZ($col, '$(mysql_tz(src))', '$(mysql_tz(tz))')"
end
function date_part_expr(b::MySQLBackend, part::Symbol, col, kind)
    x = local_sql(b, col, kind)
    part === :week && return "WEEK($x, 3)"                       # ISO weeks
    part === :week_day && return "DAYOFWEEK($x)"
    part === :iso_week_day && return "(WEEKDAY($x) + 1)"
    part === :iso_year && return "(YEARWEEK($x, 3) DIV 100)"
    "$(uppercase(string(part)))($x)"
end
function trunc_expr(b::MySQLBackend, kind::Symbol, col, ink)
    x = local_sql(b, col, ink)
    kind === :date && return "DATE($x)"
    kind === :time && return "TIME($x)"
    t = kind === :quarter ? "CAST(MAKEDATE(YEAR($x), 1) + INTERVAL (QUARTER($x) - 1) QUARTER AS DATETIME)" :
        kind === :week ? "CAST(DATE_SUB(DATE($x), INTERVAL WEEKDAY($x) DAY) AS DATETIME)" :
        "CAST(DATE_FORMAT($x, '" * Dict(:year => "%Y-01-01 00:00:00", :month => "%Y-%m-01 00:00:00", :day => "%Y-%m-%d 00:00:00",
                                        :hour => "%Y-%m-%d %H:00:00", :minute => "%Y-%m-%d %H:%i:00",
                                        :second => "%Y-%m-%d %H:%i:%s")[kind] * "') AS DATETIME)"
    ink === :date && return "DATE($t)"
    tz = local_tz_name()
    ink === :datetime && tz !== nothing || return t
    src = stored_tz_name()
    tz == src ? t : "CONVERT_TZ($t, '$(mysql_tz(tz))', '$(mysql_tz(src))')"
end

# the time zone a stored datetime is shown in: "" (as stored), a name (stored in UTC), or "stored>shown"
function tzarg(kind)
    kind === :datetime || return ""
    tz = local_tz_name()
    tz === nothing && return ""
    src = stored_tz_name()
    src == "UTC" ? tz : src == tz ? "" : src * ">" * tz
end
date_part_expr(b::SQLiteBackend, part::Symbol, col, kind) = "juango_datepart('$part', $col, '$(tzarg(kind))')"
trunc_expr(b::SQLiteBackend, kind::Symbol, col, ink) = "juango_trunc('$kind', $col, '$(tzarg(ink))', '$ink')"

# --- SQLite: the functions behind juango_datepart / juango_trunc --------------------------------------

"A date, datetime or time value as SQLite returns it."
function sqlite_temporal(v)
    v isa Union{DateTime,Date,Dates.Time} && return v
    s = string(v)
    occursin(r"^\d{4}-\d{2}-\d{2}$", s) && return Date(s)
    occursin(r"^\d{1,2}:\d{2}", s) && return tryparse_time(s)
    something(todatetime(s), Some(nothing))
end
# (tz: see tzarg; "stored>shown" when the database keeps datetimes in its own TIME_ZONE)
tz_pair(tz) = (i = findfirst('>', tz); i === nothing ? ("UTC", tz) : (tz[1:prevind(tz, i)], tz[nextind(tz, i):end]))
function tz_local(dt::DateTime, tz)
    isempty(tz) && return dt
    src, dst = tz_pair(tz)
    DateTime(TimeZones.astimezone(tz_wall(dt, src), date_tz(dst)))
end
function tz_utc(dt::DateTime, tz)
    isempty(tz) && return dt
    src, dst = tz_pair(tz)
    DateTime(TimeZones.astimezone(tz_wall(dt, dst), date_tz(src)))
end
# a wall-clock time in zone `name` (an ambiguous one: the first; a nonexistent one: an hour later)
function tz_wall(dt::DateTime, name)
    name == "UTC" && return TimeZones.ZonedDateTime(dt, TimeZones.tz"UTC")
    try
        TimeZones.ZonedDateTime(dt, date_tz(name))
    catch e
        e isa TimeZones.AmbiguousTimeError ? TimeZones.ZonedDateTime(dt, date_tz(name), 1) :
        e isa TimeZones.NonExistentTimeError ? TimeZones.ZonedDateTime(dt + Dates.Hour(1), date_tz(name)) : rethrow()
    end
end
sqlite_datetime_text(dt::DateTime) = Dates.format(dt, "yyyy-mm-ddTHH:MM:SS.sss")

function sqlite_datepart(part::AbstractString, v, tz::AbstractString)
    (v === missing || v === nothing) && return missing
    t = sqlite_temporal(v)
    t === nothing && return missing
    t isa DateTime && (t = tz_local(t, tz))
    part == "date" && return string(Date(t))
    part == "time" && return time_string(Dates.Time(t))
    part == "hour" && return Dates.hour(t)
    part == "minute" && return Dates.minute(t)
    part == "second" && return Dates.second(t)
    d = Date(t)
    part == "year" && return Dates.year(d)
    part == "quarter" && return Dates.quarterofyear(d)
    part == "month" && return Dates.month(d)
    part == "day" && return Dates.day(d)
    part == "week" && return Dates.week(d)
    part == "week_day" && return mod(Dates.dayofweek(d), 7) + 1
    part == "iso_week_day" && return Dates.dayofweek(d)
    part == "iso_year" && return Dates.year(d + Dates.Day(4 - Dates.dayofweek(d)))
    missing
end

function sqlite_trunc(kind::AbstractString, v, tz::AbstractString, ink::AbstractString)
    (v === missing || v === nothing) && return missing
    t = sqlite_temporal(v)
    t === nothing && return missing
    t isa DateTime && (t = tz_local(t, tz))
    kind == "date" && return string(Date(t))
    kind == "time" && return time_string(Dates.Time(t))
    if t isa Dates.Time                  # (a time truncated to its hour, minute or second)
        return time_string(Dates.Time(Dates.hour(t), kind == "hour" ? 0 : Dates.minute(t), kind == "second" ? Dates.second(t) : 0))
    end
    d = DateTime(t isa Date ? DateTime(t) : t)
    r = kind == "year" ? DateTime(Dates.year(d), 1, 1) : kind == "quarter" ? DateTime(Dates.firstdayofquarter(Date(d))) :
        kind == "month" ? DateTime(Dates.year(d), Dates.month(d), 1) : kind == "week" ? DateTime(Dates.firstdayofweek(Date(d))) :
        kind == "day" ? DateTime(Date(d)) : floor(d, kind == "hour" ? Dates.Hour : kind == "minute" ? Dates.Minute : Dates.Second)
    ink == "date" && return string(Date(r))
    sqlite_datetime_text(tz_utc(r, tz))
end

"Register Juango's date functions on a new SQLite connection."
function register_sqlite_functions!(db)
    SQLite.register(db, sqlite_datepart; nargs = 3, name = "juango_datepart")
    SQLite.register(db, sqlite_trunc; nargs = 4, name = "juango_trunc")
    db
end

# --- expressions: Extract* and Trunc* -----------------------------------------------------------------

"""
    Extract(expr, part; tzinfo = nothing)

A part of a date, datetime or time as an integer: `:year`, `:quarter`, `:month`, `:week` (ISO),
`:week_day` (1 = Sunday), `:iso_week_day` (1 = Monday), `:iso_year`, `:day`, `:hour`, `:minute`,
`:second`. Also `ExtractYear(:created)` and the like. A datetime's part is taken in the current time zone, or
with `tzinfo` (a `TimeZone`, or a zone's name) in that one (with USE_TZ; Django's `tzinfo`).
"""
function Extract(x, part; tzinfo = nothing)
    p = Symbol(part)
    haskey(DATE_TRANSFORMS, string(p)) && DATE_TRANSFORMS[string(p)][2] === :int ||
        throw(ArgumentError("Extract: unknown part :$p"))
    tzinfo === nothing ? Func(:extract, Any[ref(x), p]) : Func(:extract, Any[ref(x), p, tzinfo_name(tzinfo)])
end
ExtractYear(x; kw...) = Extract(x, :year; kw...)
ExtractQuarter(x; kw...) = Extract(x, :quarter; kw...)
ExtractMonth(x; kw...) = Extract(x, :month; kw...)
ExtractWeek(x; kw...) = Extract(x, :week; kw...)
ExtractWeekDay(x; kw...) = Extract(x, :week_day; kw...)
ExtractIsoWeekDay(x; kw...) = Extract(x, :iso_week_day; kw...)
ExtractIsoYear(x; kw...) = Extract(x, :iso_year; kw...)
ExtractDay(x; kw...) = Extract(x, :day; kw...)
ExtractHour(x; kw...) = Extract(x, :hour; kw...)
ExtractMinute(x; kw...) = Extract(x, :minute; kw...)
ExtractSecond(x; kw...) = Extract(x, :second; kw...)
"An Extract's or Trunc's `tzinfo` (a name), or nothing."
func_tzinfo(e) = length(e.args) >= 3 ? e.args[3] : nothing
"A Trunc's `output_field` kind (:date, :time, :datetime), or nothing."
trunc_out(e) = length(e.args) >= 4 ? e.args[4] : nothing

"""
    Trunc(expr, kind; output_field = nothing, tzinfo = nothing)

A date, datetime or time truncated to `:year`, `:quarter`, `:month`, `:week` (starting Monday), `:day`,
`:hour`, `:minute` or `:second` in the current time zone (with `tzinfo`, a `TimeZone` or a zone's name: in that
one); `:date` and `:time` give the date or the time of a datetime. Also `TruncMonth(:created)` and the like.
`output_field` (`DateField()`, `TimeField()`, `DateTimeField()`, or `:date`...) is the kind of value it gives: a
datetime truncated to a `DateField` is its (local) date. As Django's, a date can't be truncated to a datetime or
by hour, and a time by day or longer.
"""
function Trunc(x, kind; output_field = nothing, tzinfo = nothing)
    k = Symbol(kind)
    k in TRUNC_KINDS || throw(ArgumentError("Trunc: kind must be one of $(join(TRUNC_KINDS, ", "))"))
    out = output_field === nothing ? nothing : output_field isa Symbol ? output_field : output_field isa Field ? output_field.kind : :invalid
    out === nothing || out in (:date, :time, :datetime) ||
        throw(ArgumentError("output_field must be either DateField, TimeField, or DateTimeField"))
    tzinfo === nothing && out === nothing && return Func(:trunc, Any[ref(x), k])
    Func(:trunc, Any[ref(x), k, tzinfo_name(tzinfo), out])
end
TruncYear(x; kw...) = Trunc(x, :year; kw...)
TruncQuarter(x; kw...) = Trunc(x, :quarter; kw...)
TruncMonth(x; kw...) = Trunc(x, :month; kw...)
TruncWeek(x; kw...) = Trunc(x, :week; kw...)
TruncDay(x; kw...) = Trunc(x, :day; kw...)
TruncDate(x; kw...) = Trunc(x, :date; kw...)
TruncTime(x; kw...) = Trunc(x, :time; kw...)
TruncHour(x; kw...) = Trunc(x, :hour; kw...)
TruncMinute(x; kw...) = Trunc(x, :minute; kw...)
TruncSecond(x; kw...) = Trunc(x, :second; kw...)

"The kind of value a `Trunc` gives for an input of kind `ink`."
trunc_output(kind, ink) = kind === :date ? :date : kind === :time ? :time : ink in (:date, :time) ? ink : :datetime
"The kind of value a Trunc expression `e` gives for an input of kind `ink` (its output_field's, if given)."
trunc_output_of(e, ink) = something(trunc_out(e), trunc_output(e.args[2], ink))
const KIND_CLASS = Dict(:date => "DateField", :time => "TimeField", :datetime => "DateTimeField")
"Refuse a Trunc that can't be done, with Django's messages: a date to a datetime, a time by day, `tzinfo` off a datetime."
function check_trunc(c, e, ink, f)
    name = f isa Field ? string(f.name) : ""
    f isa Field && !(f.kind in (:date, :time, :datetime)) && throw(ArgumentError("'$name' isn't a DateField, TimeField, or DateTimeField."))
    func_tzinfo(e) === nothing || ink === :datetime || throw(ArgumentError("tzinfo can only be used with DateTimeField."))
    out, kind = trunc_out(e), e.args[2]
    to = out !== nothing && out !== ink ? KIND_CLASS[out] : "DateTimeField"
    ink === :date && (out === :datetime || kind in (:hour, :minute, :second, :time)) &&
        throw(ArgumentError("Cannot truncate DateField '$name' to $to"))
    ink === :time && (out === :datetime || kind in (:year, :quarter, :month, :week, :day, :date)) &&
        throw(ArgumentError("Cannot truncate TimeField '$name' to $to"))
    nothing
end
