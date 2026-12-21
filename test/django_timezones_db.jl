# Django's tests/timezones database tests, ported (#323): LegacyDatabaseTests (USE_TZ = false) and NewDatabaseTests
# (USE_TZ = true), with TIME_ZONE = "Africa/Nairobi" (EAT, +03:00) as Django's.
# julia --project=test test/django_timezones_db.jl   (see setup.jl)
#
# Juango's datetimes are Julia's: milliseconds, not microseconds (405060 µs is kept as 405 ms here); an aware one is a
# ZonedDateTime. "supports_timezones" is PostgreSQL's (SQLite and MySQL refuse aware datetimes without USE_TZ, as
# Django's). Cursors are `Juango.execute(sql, params)`. The database's own TIME_ZONE (#324) is a Dict setting's
# ("URL", "TIME_ZONE"); Django's override_database_connection_timezone is `dtz_db_timezone`. Not translated:
# test_cursor_explicit_time_zone (a PostgreSQL session's time zone: Juango's sessions stay in UTC). The lookups in a
# time zone are skipped on MySQL without its time zone tables, as Django's has_zoneinfo_database.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")
using Dates

@model struct DtzEvent
    dt = DateTimeField()
    Meta(table = "timezones_event")
end
@model struct DtzMaybeEvent
    dt = DateTimeField(blank = true, null = true)
    Meta(table = "timezones_maybeevent")
end
@model struct DtzSession
    name::String = CharField(max_length = 20)
    Meta(table = "timezones_session")
end
@model struct DtzSessionEvent
    dt = DateTimeField()
    session = ForeignKey(DtzSession; on_delete = :CASCADE, related_name = :events)
    Meta(table = "timezones_sessionevent")
end
@model struct DtzTimestamp
    created = DateTimeField(auto_now_add = true)
    updated = DateTimeField(auto_now = true)
    Meta(table = "timezones_timestamp")
end
@model struct DtzAllDayEvent
    day = DateField()
    Meta(table = "timezones_alldayevent")
end
redirect_stdout(devnull) do
    ms = [DtzEvent, DtzMaybeEvent, DtzSession, DtzSessionEvent, DtzTimestamp, DtzAllDayEvent]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

const DTZ_UTC = Juango.UTC_TZ
const DTZ_EAT3 = Juango.fixed_timezone(180)        # Africa/Nairobi
const DTZ_ICT7 = Juango.fixed_timezone(420)        # Asia/Bangkok
zdt(tz, args...) = Juango.TimeZones.ZonedDateTime(DateTime(args...), tz)
dtz_only(T) = only(collect(objects(T)))
const DTZ_NAIVE = r"DateTimeField DtzEvent.dt received a naive datetime"
# Django's override_database_connection_timezone: the default database's setting with a TIME_ZONE
dtz_db_timezone(f, tz) = override_settings(f; DATABASE = Dict("URL" => Juango.db_setting_url(Juango.settings.DATABASE), "TIME_ZONE" => tz))

@testset "django timezones: LegacyDatabaseTests" begin
    override_settings(TIME_ZONE = "Africa/Nairobi", USE_TZ = false) do
        port_block() do                                                                       # test_naive_datetime
            dt = DateTime(2011, 9, 1, 13, 20, 30)
            create(DtzEvent; dt)
            @test dtz_only(DtzEvent).dt == dt
        end
        port_block() do                                                                       # test_naive_datetime_with_microsecond
            dt = DateTime(2011, 9, 1, 13, 20, 30, 405)
            create(DtzEvent; dt)
            @test dtz_only(DtzEvent).dt == dt
        end
        if IS_POSTGRES
            # test_aware_datetime_in_local_timezone (and _with_microsecond), _in_utc, _in_other_timezone: kept as the
            # local time, naive
            for dt in (zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30), zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30, 405), zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30),
                       zdt(DTZ_ICT7, 2011, 9, 1, 17, 20, 30))
                port_block() do
                    create(DtzEvent; dt)
                    e = dtz_only(DtzEvent)
                    @test e.dt isa DateTime && zdt(DTZ_EAT3, e.dt) == dt
                end
            end
        else
            port_block() do                                                                   # test_aware_datetime_unsupported
                e = try create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30)); nothing catch e; e end
                @test e isa ArgumentError && endswith(e.msg, "backend does not support timezone-aware datetimes when USE_TZ is False.")
            end
        end
        port_block() do                                                                       # test_auto_now_and_auto_now_add
            n = now()
            create(DtzTimestamp)
            ts = dtz_only(DtzTimestamp)
            @test n - Second(2) < ts.created && n - Second(2) < ts.updated && n + Second(2) > ts.updated
        end
        port_block() do                                                                       # test_query_filter
            dt1, dt2 = DateTime(2011, 9, 1, 12, 20, 30), DateTime(2011, 9, 1, 14, 20, 30)
            create(DtzEvent; dt = dt1); create(DtzEvent; dt = dt2)
            @test count(filter(objects(DtzEvent); dt__gte = dt1)) == 2 && count(filter(objects(DtzEvent); dt__gt = dt1)) == 1
            @test count(filter(objects(DtzEvent); dt__gte = dt2)) == 1 && count(filter(objects(DtzEvent); dt__gt = dt2)) == 0
        end
        port_block() do                                                                       # test_query_datetime_lookups
            create(DtzEvent; dt = DateTime(2011, 1, 1, 1, 30)); create(DtzEvent; dt = DateTime(2011, 1, 1, 4, 30))
            c(; kw...) = count(filter(objects(DtzEvent); kw...))
            @test c(dt__year = 2011) == 2 && c(dt__month = 1) == 2 && c(dt__day = 1) == 2 && c(dt__week_day = 7) == 2
            @test c(dt__iso_week_day = 6) == 2 && c(dt__hour = 1) == 1 && c(dt__minute = 30) == 2 && c(dt__second = 0) == 2
        end
        port_block() do                                                                       # test_query_aggregation
            for h in ((23, 20, 20), (13, 20, 30), (3, 20, 40)); create(DtzEvent; dt = DateTime(2011, 9, 1, h...)); end
            r = aggregate(objects(DtzEvent); dt__min = Min(:dt), dt__max = Max(:dt))
            @test r[:dt__min] == DateTime(2011, 9, 1, 3, 20, 40) && r[:dt__max] == DateTime(2011, 9, 1, 23, 20, 20)
        end
        port_block() do                                                                       # test_query_annotation
            morning, afternoon = create(DtzSession; name = "morning"), create(DtzSession; name = "afternoon")
            create(DtzSessionEvent; dt = DateTime(2011, 9, 1, 23, 20, 20), session = afternoon)
            create(DtzSessionEvent; dt = DateTime(2011, 9, 1, 13, 20, 30), session = afternoon)
            create(DtzSessionEvent; dt = DateTime(2011, 9, 1, 3, 20, 40), session = morning)
            m, a = DateTime(2011, 9, 1, 3, 20, 40), DateTime(2011, 9, 1, 13, 20, 30)
            q = annotate(objects(DtzSession); dt = Min(:events__dt))
            @test [s.dt for s in order_by(q, :dt)] == [m, a]
            @test [s.dt for s in filter(q; dt__lt = a)] == [m] && [s.dt for s in filter(q; dt__gte = a)] == [a]
        end
        port_block() do                                                                       # test_query_datetimes
            create(DtzEvent; dt = DateTime(2011, 1, 1, 1, 30)); create(DtzEvent; dt = DateTime(2011, 1, 1, 4, 30))
            d(kind) = datetimes(objects(DtzEvent), :dt, kind)
            @test d(:year) == d(:month) == d(:day) == [DateTime(2011, 1, 1)]
            @test d(:hour) == [DateTime(2011, 1, 1, 1), DateTime(2011, 1, 1, 4)]
            @test d(:minute) == d(:second) == [DateTime(2011, 1, 1, 1, 30), DateTime(2011, 1, 1, 4, 30)]
        end
        port_block() do                                                                       # test_raw_sql
            dt = DateTime(2011, 9, 1, 13, 20, 30)
            e = create(DtzEvent; dt)
            @test [x.id for x in raw(DtzEvent, "SELECT * FROM timezones_event WHERE dt = ?", [dt])] == [e.id]
        end
        port_block() do                                                                       # test_cursor_execute_accepts_naive_datetime
            dt = DateTime(2011, 9, 1, 13, 20, 30)
            Juango.execute("INSERT INTO timezones_event (dt) VALUES (?)", Any[dt])
            @test dtz_only(DtzEvent).dt == dt
        end
        port_block() do                                                                       # test_cursor_execute_returns_naive_datetime
            dt = DateTime(2011, 9, 1, 13, 20, 30)
            create(DtzEvent; dt)
            v = Juango.execute("SELECT dt FROM timezones_event WHERE dt = ?", Any[dt])[1][:dt]
            @test Juango.todatetime(v) == dt || v == dt
        end
        port_block() do                                                                       # test_filter_date_field_with_aware_datetime
            create(DtzAllDayEvent; day = Date(2011, 9, 1))
            IS_POSTGRES && @test exists(filter(objects(DtzAllDayEvent); day__gte = zdt(DTZ_UTC, 2011, 9, 1, 22, 30)))
        end
    end
end

@testset "django timezones: NewDatabaseTests" begin
    override_settings(TIME_ZONE = "Africa/Nairobi", USE_TZ = true) do
        port_block() do                                                                       # test_naive_datetime
            dt = DateTime(2011, 9, 1, 13, 20, 30)
            @test_logs (:warn, DTZ_NAIVE) create(DtzEvent; dt)
            @test dtz_only(DtzEvent).dt == zdt(DTZ_EAT3, dt)                                  # (naive: in local time)
        end
        port_block() do                                                                       # test_datetime_from_date
            @test_logs (:warn, DTZ_NAIVE) create(DtzEvent; dt = Date(2011, 9, 1))
            @test dtz_only(DtzEvent).dt == zdt(DTZ_EAT3, 2011, 9, 1)
        end
        port_block() do                                                                       # test_filter_unbound_datetime_with_naive_date
            @test_logs (:warn, r"DateTimeField \(unbound\) received a naive datetime") match_mode = :any collect(filter(annotate(objects(DtzEvent); unbound_datetime = Now()); unbound_datetime = Date(2011, 9, 1)))
        end
        port_block() do                                                                       # test_naive_datetime_with_microsecond
            dt = DateTime(2011, 9, 1, 13, 20, 30, 405)
            @test_logs (:warn, DTZ_NAIVE) create(DtzEvent; dt)
            @test dtz_only(DtzEvent).dt == zdt(DTZ_EAT3, dt)
        end
        # test_aware_datetime_in_local_timezone (and _with_microsecond), _in_utc, _in_other_timezone
        for dt in (zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30), zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30, 405), zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30),
                   zdt(DTZ_ICT7, 2011, 9, 1, 17, 20, 30))
            port_block() do
                create(DtzEvent; dt)
                @test dtz_only(DtzEvent).dt == dt
            end
        end
        port_block() do                                                                       # test_auto_now_and_auto_now_add
            n = timezone_now()
            create(DtzTimestamp)
            ts = dtz_only(DtzTimestamp)
            @test n - Second(2) < ts.created && n - Second(2) < ts.updated && n + Second(2) > ts.updated
        end
        port_block() do                                                                       # test_query_filter
            dt1, dt2 = zdt(DTZ_EAT3, 2011, 9, 1, 12, 20, 30), zdt(DTZ_EAT3, 2011, 9, 1, 14, 20, 30)
            create(DtzEvent; dt = dt1); create(DtzEvent; dt = dt2)
            @test count(filter(objects(DtzEvent); dt__gte = dt1)) == 2 && count(filter(objects(DtzEvent); dt__gt = dt1)) == 1
            @test count(filter(objects(DtzEvent); dt__gte = dt2)) == 1 && count(filter(objects(DtzEvent); dt__gt = dt2)) == 0
        end
        port_block() do                                                                       # test_query_filter_with_timezones
            paris = Juango.TimeZones.TimeZone("Europe/Paris")
            dt = zdt(paris, 2011, 9, 1, 12, 20, 30)
            create(DtzEvent; dt)
            nxt, prev = dt + Second(3), dt - Second(3)
            c(; kw...) = count(filter(objects(DtzEvent); kw...))
            @test c(dt__exact = dt) == 1 && c(dt__exact = nxt) == 0 && c(dt__in = (prev, nxt)) == 0 && c(dt__in = (prev, dt, nxt)) == 1
            @test c(dt__range = (prev, nxt)) == 1
        end
        port_block() do                                                                       # test_query_filter_with_naive_datetime
            create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 9, 1, 12, 20, 30))
            dt = DateTime(2011, 9, 1, 12, 20, 30)
            @test (@test_logs (:warn, DTZ_NAIVE) count(filter(objects(DtzEvent); dt__exact = dt))) == 1
            @test (@test_logs (:warn, DTZ_NAIVE) count(filter(objects(DtzEvent); dt__lte = dt))) == 1
            @test (@test_logs (:warn, DTZ_NAIVE) count(filter(objects(DtzEvent); dt__gt = dt))) == 0
        end
        # (Django's has_zoneinfo_database: MySQL needs its time zone tables loaded to convert, the test server hasn't them)
        IS_MYSQL || port_block() do                                                           # test_query_datetime_lookups
            create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 1, 1, 1, 30)); create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 1, 1, 4, 30))
            c(; kw...) = count(filter(objects(DtzEvent); kw...))
            @test c(dt__year = 2011) == 2 && c(dt__month = 1) == 2 && c(dt__day = 1) == 2 && c(dt__week_day = 7) == 2
            @test c(dt__iso_week_day = 6) == 2 && c(dt__hour = 1) == 1 && c(dt__minute = 30) == 2 && c(dt__second = 0) == 2
            # test_query_datetime_lookups_in_other_timezone: the same two in UTC fall on different days, months and years
            with_timezone("UTC") do
                @test c(dt__year = 2011) == 1 && c(dt__month = 1) == 1 && c(dt__day = 1) == 1 && c(dt__week_day = 7) == 1
                @test c(dt__iso_week_day = 6) == 1 && c(dt__hour = 22) == 1 && c(dt__minute = 30) == 2 && c(dt__second = 0) == 2
            end
        end
        port_block() do                                                                       # test_query_convert_timezones
            # the database's time zone is the current one: nothing converted
            dtz_db_timezone("Africa/Nairobi") do
                d = zdt(DTZ_EAT3, 2016, 1, 2, 23, 10, 11)
                e = create(DtzEvent; dt = d)
                @test first(filter(objects(DtzEvent); dt__date = Date(d))).id == e.id
            end
            # another one: converted (-4h); MySQL needs its time zone tables for that
            IS_MYSQL || dtz_db_timezone("Asia/Bangkok") do
                e = create(DtzEvent; dt = zdt(DTZ_ICT7, 2016, 1, 2, 3, 10, 11))
                @test first(filter(objects(DtzEvent); dt__date = Date(2016, 1, 1))).id == e.id
            end
        end
        port_block() do                                                                       # test_query_aggregation
            for h in ((23, 20, 20), (13, 20, 30), (3, 20, 40)); create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 9, 1, h...)); end
            r = aggregate(objects(DtzEvent); dt__min = Min(:dt), dt__max = Max(:dt))
            @test r[:dt__min] == zdt(DTZ_EAT3, 2011, 9, 1, 3, 20, 40) && r[:dt__max] == zdt(DTZ_EAT3, 2011, 9, 1, 23, 20, 20)
        end
        port_block() do                                                                       # test_query_annotation
            morning, afternoon = create(DtzSession; name = "morning"), create(DtzSession; name = "afternoon")
            create(DtzSessionEvent; dt = zdt(DTZ_EAT3, 2011, 9, 1, 23, 20, 20), session = afternoon)
            create(DtzSessionEvent; dt = zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30), session = afternoon)
            create(DtzSessionEvent; dt = zdt(DTZ_EAT3, 2011, 9, 1, 3, 20, 40), session = morning)
            m, a = zdt(DTZ_EAT3, 2011, 9, 1, 3, 20, 40), zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30)
            q = annotate(objects(DtzSession); dt = Min(:events__dt))
            @test [s.dt for s in order_by(q, :dt)] == [m, a]
            @test [s.dt for s in filter(q; dt__lt = a)] == [m] && [s.dt for s in filter(q; dt__gte = a)] == [a]
        end
        port_block() do                                                                       # test_query_datetimes
            create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 1, 1, 1, 30)); create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 1, 1, 4, 30))
            d(kind) = datetimes(objects(DtzEvent), :dt, kind)
            @test d(:year) == d(:month) == d(:day) == [zdt(DTZ_EAT3, 2011, 1, 1)]
            @test d(:hour) == [zdt(DTZ_EAT3, 2011, 1, 1, 1), zdt(DTZ_EAT3, 2011, 1, 1, 4)]
            @test d(:minute) == d(:second) == [zdt(DTZ_EAT3, 2011, 1, 1, 1, 30), zdt(DTZ_EAT3, 2011, 1, 1, 4, 30)]
            # test_query_datetimes_in_other_timezone
            with_timezone("UTC") do
                @test d(:year) == [zdt(DTZ_UTC, 2010, 1, 1), zdt(DTZ_UTC, 2011, 1, 1)]
                @test d(:month) == [zdt(DTZ_UTC, 2010, 12, 1), zdt(DTZ_UTC, 2011, 1, 1)]
                @test d(:day) == [zdt(DTZ_UTC, 2010, 12, 31), zdt(DTZ_UTC, 2011, 1, 1)]
                @test d(:hour) == [zdt(DTZ_UTC, 2010, 12, 31, 22), zdt(DTZ_UTC, 2011, 1, 1, 1)]
                @test d(:minute) == d(:second) == [zdt(DTZ_UTC, 2010, 12, 31, 22, 30), zdt(DTZ_UTC, 2011, 1, 1, 1, 30)]
            end
        end
        port_block() do                                                                       # test_raw_sql
            dt = zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30)
            e = create(DtzEvent; dt)
            @test [x.id for x in raw(DtzEvent, "SELECT * FROM timezones_event WHERE dt = ?", [dt])] == [e.id]
        end
        port_block() do                                                                       # test_cursor_execute_accepts_aware_datetime / _naive_datetime
            dt = zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30)
            Juango.execute("INSERT INTO timezones_event (dt) VALUES (?)", Any[IS_POSTGRES ? dt : DateTime(Juango.TimeZones.astimezone(dt, DTZ_UTC))])
            @test dtz_only(DtzEvent).dt == dt
        end
        port_block() do                                                                       # test_cursor_execute_returns_aware_datetime / _naive_datetime
            dt = zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30)
            create(DtzEvent; dt)
            v = Juango.execute("SELECT dt FROM timezones_event WHERE dt = ?", Any[dt])[1][:dt]
            @test Juango.datetime_from_db(v isa AbstractString ? Juango.todatetime(v) : v) == dt
        end
        port_block() do                                                                       # test_filter_date_field_with_aware_datetime
            create(DtzAllDayEvent; day = Date(2011, 9, 1))
            # (2011-09-02T01:30:00+03:00 in EAT: the 2nd)
            @test !exists(filter(objects(DtzAllDayEvent); day__gte = zdt(DTZ_UTC, 2011, 9, 1, 22, 30)))
        end
        port_block() do                                                                       # test_null_datetime
            @test create(DtzMaybeEvent).dt === nothing
        end
        port_block() do                                                                       # test_update_with_timedelta
            initial = Juango.TimeZones.ZonedDateTime(floor(DateTime(timezone_now()), Second), DTZ_UTC)
            e = create(DtzEvent; dt = initial)
            update!(objects(DtzEvent); dt = F(:dt) + Hour(2))
            @test refresh!(e).dt == initial + Hour(2)
        end
    end
end

# Juango: a TIME_ZONE without USE_TZ is refused when used, as Django's check_settings when connecting
@testset "django timezones: database TIME_ZONE without USE_TZ" begin
    override_settings(TIME_ZONE = "Africa/Nairobi", USE_TZ = false) do
        dtz_db_timezone("Asia/Bangkok") do
            @test_throws Juango.ImproperlyConfigured("Connection 'default' cannot set TIME_ZONE because USE_TZ is False.") Juango.db_timezone()
        end
    end
    # the settings check: a Dict setting's options
    @test Juango.database_setting_issue(Dict("URL" => ":memory:", "TIME_ZONE" => "Asia/Bangkok")) === nothing
    @test Juango.database_setting_issue(Dict("TIME_ZONE" => "Asia/Bangkok")) == "a Dict setting needs a \"URL\" (a path, a URL or a DatabaseBackend)"
    @test Juango.database_setting_issue(Dict("URL" => ":memory:", "TIME_ZONE" => "Mars/Olympus")) == "TIME_ZONE \"Mars/Olympus\" is not a time zone"
    @test startswith(Juango.database_setting_issue(Dict("URL" => ":memory:", "TZ" => "UTC")), "unknown option \"TZ\"")
    # a test database keeps the setting's TIME_ZONE
    @test Juango.test_database_setting(Dict("URL" => "postgresql://h/db", "TIME_ZONE" => "Asia/Bangkok")) ==
          Dict{Any,Any}("URL" => "postgresql://h/test_db", "TIME_ZONE" => "Asia/Bangkok")
end

# ForcedTimeZoneDatabaseTests: a database without time zone support keeps datetimes in its TIME_ZONE (Django's reads and
# writes through a second connection; here the setting changes and the connection stays: the same database)
@testset "django timezones: ForcedTimeZoneDatabaseTests" begin
    IS_POSTGRES || override_settings(TIME_ZONE = "Africa/Nairobi", USE_TZ = true) do
        port_block() do                                                                       # test_read_datetime
            create(DtzEvent; dt = zdt(DTZ_UTC, 2011, 9, 1, 17, 20, 30))
            ev = dtz_db_timezone(() -> dtz_only(DtzEvent), "Asia/Bangkok")
            @test ev.dt == zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30)
        end
        port_block() do                                                                       # test_write_datetime
            dtz_db_timezone(() -> create(DtzEvent; dt = zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30)), "Asia/Bangkok")
            @test dtz_only(DtzEvent).dt == zdt(DTZ_UTC, 2011, 9, 1, 17, 20, 30)
        end
        # Juango: the lookups and truncations of a database in Asia/Bangkok, shown in Africa/Nairobi (MySQL: with its time
        # zone tables, which the test server hasn't)
        IS_MYSQL || port_block() do
            dtz_db_timezone("Asia/Bangkok") do
                create(DtzEvent; dt = zdt(DTZ_EAT3, 2011, 1, 1, 1, 30))
                @test startswith(replace(string(Juango.execute("SELECT dt FROM timezones_event")[1][:dt]), " " => "T"), "2011-01-01T05:30")
                c(; kw...) = count(filter(objects(DtzEvent); kw...))
                @test c(dt__year = 2011) == 1 && c(dt__day = 1) == 1 && c(dt__hour = 1) == 1 && c(dt__date = Date(2011, 1, 1)) == 1
                @test datetimes(objects(DtzEvent), :dt, :hour) == [zdt(DTZ_EAT3, 2011, 1, 1, 1)]
                with_timezone("UTC") do
                    @test c(dt__year = 2010) == 1 && c(dt__hour = 22) == 1
                    @test datetimes(objects(DtzEvent), :dt, :day) == [zdt(DTZ_UTC, 2010, 12, 31)]
                end
                with_timezone("Asia/Bangkok") do                                             # (as stored: nothing converted)
                    @test c(dt__hour = 5) == 1 && datetimes(objects(DtzEvent), :dt, :hour) == [zdt(DTZ_ICT7, 2011, 1, 1, 5)]
                end
            end
        end
    end
end

@testset "django timezones: SerializationTests" begin
    # each format's text for a datetime, and the value it reads back (JSON keeps milliseconds, as Django's; Juango's
    # XML and YAML do too, Django's microseconds: 405060 µs is .405 here)
    jsonhas(s, dt) = occursin("\"dt\":\"$dt\"", s)
    xmlhas(s, dt) = occursin(">$dt</field>", s)
    yamlhas(s, dt) = occursin("dt: $dt", s)
    back(fmt, s) = only(deserialize(fmt, s)).object.dt
    override_settings(TIME_ZONE = "Africa/Nairobi") do
        # (Juango writes JSON and XML as Django's JSON encoder does; YAML as PyYAML does)
        for (dt, txt) in [
                (DateTime(2011, 9, 1, 13, 20, 30), "2011-09-01T13:20:30"),                                   # test_naive_datetime
                (DateTime(2011, 9, 1, 13, 20, 30, 405), "2011-09-01T13:20:30.405"),                          # test_naive_datetime_with_microsecond
                (zdt(DTZ_ICT7, 2011, 9, 1, 17, 20, 30, 405), "2011-09-01T17:20:30.405+07:00"),               # test_aware_datetime_with_microsecond
                (zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30), "2011-09-01T10:20:30Z"),                              # test_aware_datetime_in_utc
                (zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30), "2011-09-01T13:20:30+03:00"),                        # test_aware_datetime_in_local_timezone
                (zdt(DTZ_ICT7, 2011, 9, 1, 17, 20, 30), "2011-09-01T17:20:30+07:00")]                        # test_aware_datetime_in_other_timezone
            # (YAML as PyYAML writes Django's: a space, microseconds, +00:00 for UTC (#601); Juango keeps milliseconds)
            js = xs = txt
            ys = replace(txt, "T" => " ", "Z" => "+00:00", ".405" => ".405000")
            s = serialize(:json, [DtzEvent(dt = dt)])
            @test jsonhas(s, js) && back(:json, s) == dt
            s = serialize(:xml, [DtzEvent(dt = dt)])
            @test xmlhas(s, xs) && back(:xml, s) == dt
            s = serialize(:yaml, [DtzEvent(dt = dt)])
            @test yamlhas(s, ys) && back(:yaml, s) == dt
        end
    end
end

dtz_form(data; kw...) = Form([:dt => DateTimeField(; kw...)]; data)
@testset "django timezones: LegacyFormsTests, NewFormsTests" begin
    paris = Juango.TimeZones.TimeZone("Europe/Paris")
    override_settings(TIME_ZONE = "Africa/Nairobi", USE_TZ = false) do
        f = dtz_form(Dict("dt" => "2011-09-01 13:20:30"))                                    # test_form
        @test is_valid(f) && f.cleaned_data[:dt] == DateTime(2011, 9, 1, 13, 20, 30)
        with_timezone(paris) do                                                               # test_form_with_non_existent_time, _ambiguous_time
            f = dtz_form(Dict("dt" => "2011-03-27 02:30:00"))
            @test is_valid(f) && f.cleaned_data[:dt] == DateTime(2011, 3, 27, 2, 30)
            f = dtz_form(Dict("dt" => "2011-10-30 02:30:00"))
            @test is_valid(f) && f.cleaned_data[:dt] == DateTime(2011, 10, 30, 2, 30)
        end
        f = Form([:dt => SplitDateTimeField()]; data = Dict("dt_0" => "2011-09-01", "dt_1" => "13:20:30"))   # test_split_form
        @test is_valid(f) && f.cleaned_data[:dt] == DateTime(2011, 9, 1, 13, 20, 30)
        port_block() do                                                                       # test_model_form
            save!(ModelForm(DtzEvent; data = Dict("dt" => "2011-09-01 13:20:30"), fields = "__all__"))
            @test dtz_only(DtzEvent).dt == DateTime(2011, 9, 1, 13, 20, 30)
        end
    end
    override_settings(DATETIME_FORMAT = "c", TIME_ZONE = "Africa/Nairobi", USE_TZ = true) do
        f = dtz_form(Dict("dt" => "2011-09-01 13:20:30"))                                    # test_form
        @test is_valid(f) && f.cleaned_data[:dt] == zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30)
        f = dtz_form(Dict("dt" => "2011-09-01 17:20:30"))                                    # test_form_with_other_timezone
        with_timezone(DTZ_ICT7) do
            @test is_valid(f) && f.cleaned_data[:dt] == zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30)
        end
        with_timezone(paris) do                                                               # test_form_with_non_existent_time, _ambiguous_time
            for s in ("2011-03-27 02:30:00", "2011-10-30 02:30:00")
                f = dtz_form(Dict("dt" => s))
                @test !is_valid(f) && f.errors[:dt] == ["$s couldn’t be interpreted in time zone Europe/Paris; it may be ambiguous or it may not exist."]
            end
        end
        f = Form([:dt => SplitDateTimeField()]; data = Dict("dt_0" => "2011-09-01", "dt_1" => "13:20:30"))   # test_split_form
        @test is_valid(f) && f.cleaned_data[:dt] == zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30)
        lf = Form([:dt => DateTimeField(localize = true)]; initial = Dict(:dt => zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30)))   # test_localized_form
        with_timezone(DTZ_ICT7) do
            @test occursin("value=\"2011-09-01T17:20\"", string(Juango.as_p(lf)))      # (an HTML5 datetime-local input: Juango's widget)
        end
        port_block() do                                                                       # test_model_form
            save!(ModelForm(DtzEvent; data = Dict("dt" => "2011-09-01 13:20:30"), fields = "__all__"))
            @test dtz_only(DtzEvent).dt == zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30)
        end
        mf = ModelForm(DtzEvent; instance = DtzEvent(dt = zdt(DTZ_EAT3, 2011, 9, 1, 13, 20, 30)), fields = "__all__", localized_fields = "__all__")   # test_localized_model_form
        with_timezone(DTZ_ICT7) do
            @test occursin("value=\"2011-09-01T17:20\"", string(Juango.as_p(mf)))
        end
    end
end

@testset "django timezones: AdminTests" begin
    override_settings(DATETIME_FORMAT = "c", TIME_ZONE = "Africa/Nairobi", USE_TZ = true) do
        Admin.register!(DtzEvent; list_display = [:dt])
        Admin.register!(DtzTimestamp; readonly_fields = [:created, :updated])
        try
            with_language(nothing) do                                                         # (translation.override(None): the settings' DATETIME_FORMAT)
              port_block() do
                u = create_superuser("dtz_super"; password = "secret", last_login = zdt(DTZ_UTC, 2007, 5, 30, 13, 20, 10),
                                     date_joined = zdt(DTZ_UTC, 2007, 5, 30, 13, 20, 10))
                c = Client(); force_login!(c, get(User; id = u.id))
                body(path) = String(get(c, path).body)
                e = create(DtzEvent; dt = zdt(DTZ_UTC, 2011, 9, 1, 10, 20, 30))
                # test_changelist, test_changelist_in_other_timezone: the time in the current time zone, as DATETIME_FORMAT "c"
                @test occursin("2011-09-01T13:20:30+03:00", body("/admin/project/dtzevent/"))
                with_timezone(DTZ_ICT7) do
                    @test occursin("2011-09-01T17:20:30+07:00", body("/admin/project/dtzevent/"))
                end
                # test_change_editable, test_change_editable_in_other_timezone (Juango's input: an HTML5 datetime-local)
                @test occursin("2011-09-01T13:20", body("/admin/project/dtzevent/$(e.id)/change/"))
                with_timezone(DTZ_ICT7) do
                    @test occursin("2011-09-01T17:20", body("/admin/project/dtzevent/$(e.id)/change/"))
                end
                # test_change_readonly, test_change_readonly_in_other_timezone
                t = create(DtzTimestamp)
                local_(tz) = Dates.format(DateTime(Juango.TimeZones.astimezone(t.created, tz)), "yyyy-mm-ddTHH:MM:SS")
                @test occursin(local_(DTZ_EAT3), body("/admin/project/dtztimestamp/$(t.id)/change/"))
                with_timezone(DTZ_ICT7) do
                    @test occursin(local_(DTZ_ICT7), body("/admin/project/dtztimestamp/$(t.id)/change/"))
                end
              end
            end
        finally
            Admin.unregister!(DtzEvent); Admin.unregister!(DtzTimestamp)
        end
    end
end
