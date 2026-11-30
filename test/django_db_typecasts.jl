# Django's db_typecasts tests, ported (#313): tests/db_typecasts reads the strings a database hands back
# (typecast_date, typecast_time, typecast_timestamp). Juango's counterparts are the ORM's from_db (the text
# SQLite stores, or another program such as Django wrote) and the PostgreSQL driver's own parsers (libpq.jl),
# which Django leaves to psycopg; their edge cases are tested here too (infinity, BC dates, offsets with
# seconds, numeric NaN and infinities, arrays with NULLs), then read back from a live database.
# julia --project=test test/django_db_typecasts.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DtcEvent
    day = DateField(null = true)
    at = DateTimeField(null = true)
    Meta(table = "dtc_event")
end
redirect_stdout(devnull) do
    Juango.sync_models!([DtcEvent]); push!(PORT_MODELS, DtcEvent)
end

naive(x) = x isa Juango.TimeZones.ZonedDateTime ? DateTime(Juango.TimeZones.astimezone(x, Juango.TimeZones.tz"UTC")) : x

@testset "django db_typecasts: DBTypeCasts (from_db)" begin
    J = Juango
    # typecast_date
    for (s, d) in (("2005-08-11", Date(2005, 8, 11)), ("1990-01-01", Date(1990, 1, 1)))
        @test J.from_db(DateField(), s) == d
    end
    @test J.from_db(DateField(), nothing) === nothing
    # typecast_time (Julia's Time keeps nanoseconds: Django's microseconds exactly, digits past them dropped)
    for (s, t) in (("0:00:00", Time(0)), ("0:30:00", Time(0, 30)), ("8:50:00", Time(8, 50)), ("08:50:00", Time(8, 50)),
                   ("12:00:00", Time(12)), ("23:59:00", Time(23, 59)), ("00:00:12", Time(0, 0, 12)),
                   ("00:00:12.5", Time(0, 0, 12, 500)), ("7:22:13.312", Time(7, 22, 13, 312)),
                   ("12:45:30.126631", Time(12, 45, 30, 126, 631)), ("12:45:30.126630", Time(12, 45, 30, 126, 630)),
                   ("12:45:30.123456789", Time(12, 45, 30, 123, 456)))
        @test J.from_db(TimeField(), s) == t
    end
    @test J.from_db(TimeField(), nothing) === nothing
    # typecast_timestamp (Julia's DateTime keeps milliseconds). Django drops an offset, the session's time zone
    # being the database's; Juango reads it, so the value is the same instant.
    for (s, d) in (("2005-08-11 0:00:00", DateTime(2005, 8, 11)), ("2005-08-11 0:30:00", DateTime(2005, 8, 11, 0, 30)),
                   ("2005-08-11 8:50:30", DateTime(2005, 8, 11, 8, 50, 30)), ("2005-08-11 8:50:30.123", DateTime(2005, 8, 11, 8, 50, 30, 123)),
                   ("2005-08-11 8:50:30.9", DateTime(2005, 8, 11, 8, 50, 30, 900)),
                   ("2010-10-12 15:29:22.063202", DateTime(2010, 10, 12, 15, 29, 22, 63)),      # ticket 14453
                   ("2010-10-12 15:29:22.0632021", DateTime(2010, 10, 12, 15, 29, 22, 63)),
                   ("2010-10-12 15:29:22.0632029", DateTime(2010, 10, 12, 15, 29, 22, 63)),
                   ("2010-10-12T15:29:22", DateTime(2010, 10, 12, 15, 29, 22)), ("2010-10-12", DateTime(2010, 10, 12)),
                   ("2005-08-11 8:50:30.312-05", DateTime(2005, 8, 11, 13, 50, 30, 312)),          # (in UTC)
                   ("2005-08-11 8:50:30.312+02", DateTime(2005, 8, 11, 6, 50, 30, 312)),
                   ("2010-10-12 15:29:22.063202-03", DateTime(2010, 10, 12, 18, 29, 22, 63)),
                   ("2010-10-12 15:29:22+05:30", DateTime(2010, 10, 12, 9, 59, 22)), ("2010-10-12 15:29:22Z", DateTime(2010, 10, 12, 15, 29, 22)))
        @test naive(J.from_db(DateTimeField(), s)) == d
    end
    @test J.parse_db_datetime("not a date") === nothing && J.parse_db_datetime("2010-13-45 00:00:00") === nothing
    # durations: Django's text forms, ISO 8601, and microseconds
    @test J.from_db(DurationField(), "1 day, 2:00:00") == Day(1) + Hour(2)
    @test J.from_db(DurationField(), "-1 day, 23:59:59") == -Second(1)
    @test J.from_db(DurationField(), "P1DT2H") == Day(1) + Hour(2)
    @test J.from_db(DurationField(), 1) == Microsecond(1)
end

@testset "PostgreSQL's text values (libpq.jl)" begin
    J = Juango
    UTC = Juango.TimeZones.tz"UTC"
    # dates: infinities, BC (44 BC is year -43: ISO 8601 has a year 0), years past 9999
    @test J.parse_pg_date("2025-01-02") == Date(2025, 1, 2)
    @test J.parse_pg_date("infinity") == typemax(Date) && J.parse_pg_date("-infinity") == typemin(Date)
    @test J.parse_pg_date("0044-03-15 BC") == Date(-43, 3, 15) && J.parse_pg_date("0001-01-01 BC") == Date(0, 1, 1)
    @test J.parse_pg_date("10000-01-01") == Date(10000, 1, 1)
    # timestamps: fractions kept to milliseconds (truncated), BC, infinities
    @test J.parse_pg_timestamp("2025-01-02 03:04:05") == DateTime(2025, 1, 2, 3, 4, 5)
    @test J.parse_pg_timestamp("2025-01-02 03:04:05.5") == DateTime(2025, 1, 2, 3, 4, 5, 500)
    @test J.parse_pg_timestamp("2025-01-02 03:04:05.999999") == DateTime(2025, 1, 2, 3, 4, 5, 999)
    @test J.parse_pg_timestamp("0044-03-15 12:00:00 BC") == DateTime(-43, 3, 15, 12)
    @test J.parse_pg_timestamp("infinity") == typemax(DateTime)
    # timestamptz: offsets in hours, minutes and seconds (LMT zones), BC after the offset
    @test J.parse_pg_timestamptz("2025-01-02 03:04:05+00") == J.TimeZones.ZonedDateTime(2025, 1, 2, 3, 4, 5, UTC)
    @test J.parse_pg_timestamptz("2025-01-02 03:04:05.123-03") == J.TimeZones.ZonedDateTime(2025, 1, 2, 6, 4, 5, 123, UTC)
    @test J.parse_pg_timestamptz("2025-01-02 03:04:05+05:30") == J.TimeZones.ZonedDateTime(2025, 1, 1, 21, 34, 5, UTC)
    @test J.parse_pg_timestamptz("1900-01-01 00:00:00+00:19:32") == J.TimeZones.ZonedDateTime(1899, 12, 31, 23, 40, 28, UTC)
    @test J.parse_pg_timestamptz("0044-03-15 12:00:00+00 BC") == J.TimeZones.ZonedDateTime(-43, 3, 15, 12, UTC)
    # numeric: whole numbers as integers (big ones as BigInt), the rest as exact decimals, NaN and infinities as floats
    @test J.parse_pg_numeric("-12") === -12 && J.parse_pg_numeric("12345678901234567890123") == big"12345678901234567890123"
    @test J.parse_pg_numeric("3.14") == J.Decimal("3.14") && string(J.parse_pg_numeric("1.50")) == "1.50"
    @test isnan(J.parse_pg_numeric("NaN")) && J.parse_pg_numeric("Infinity") == Inf && J.parse_pg_numeric("-Infinity") == -Inf
    # one-dimensional number arrays, NULLs as nothing; anything else stays text (for ArrayField to read)
    int(s) = J.parse_pg_number_array(s, x -> parse(Int, x))
    @test int("{}") == Any[] && int("{1,2,3}") == Any[1, 2, 3] && int("{1,NULL,3}") == Any[1, nothing, 3]
    @test int("{{1,2},{3,4}}") == "{{1,2},{3,4}}" && int("[0:1]={1,2}") == "[0:1]={1,2}"
    fl = J.parse_pg_number_array("{1.5,NaN,Infinity,-Infinity}", x -> parse(Float64, x))
    @test fl[1] == 1.5 && isnan(fl[2]) && fl[3:4] == [Inf, -Inf]
    # what's sent: a date before year 1 with its era, as PostgreSQL writes it
    @test J.pg_param(Date(-43, 3, 15)) == "0044-03-15 BC" && J.pg_param(Date(2025, 1, 2)) == "2025-01-02"
    @test J.pg_param(DateTime(-43, 3, 15, 12)) == "0044-03-15T12:00:00 BC"
end

@testset "values read back from the database" begin
    port_block() do
        if Juango.backend() isa Juango.PostgresBackend
            row(sql) = Juango.execute(sql)[1]
            @test row("SELECT '0044-03-15 BC'::date AS d")[:d] == Date(-43, 3, 15)
            @test row("SELECT 'infinity'::date AS d")[:d] == typemax(Date)
            @test row("SELECT '2010-10-12 15:29:22.063202'::timestamp AS t")[:t] == DateTime(2010, 10, 12, 15, 29, 22, 63)
            @test row("SELECT 'NaN'::numeric AS n")[:n] |> isnan
            @test row("SELECT ARRAY[1, NULL, 3]::int[] AS a")[:a] == Any[1, nothing, 3]
            if parse(Int, row("SHOW server_version_num")[:server_version_num]) >= 140000
                @test row("SELECT 'Infinity'::numeric AS n")[:n] == Inf
            end
            # a BC date saved and read back through the ORM
            e = create(DtcEvent; day = Date(-43, 3, 15), at = DateTime(-43, 3, 15, 12))
            back = get(DtcEvent; id = e.id)
            @test back.day == Date(-43, 3, 15) && naive(back.at) == DateTime(-43, 3, 15, 12)
            @test exists(filter(DtcEvent; day__lt = Date(1, 1, 1)))
        elseif Juango.backend() isa Juango.SQLiteBackend
            # rows another program wrote, Django's way (a space, microseconds): read as datetimes
            Juango.execute("INSERT INTO dtc_event (day, at) VALUES ('2005-08-11', '2010-10-12 15:29:22.063202')")
            e = first(filter(DtcEvent; day = Date(2005, 8, 11)))
            @test e.day == Date(2005, 8, 11) && naive(e.at) == DateTime(2010, 10, 12, 15, 29, 22, 63)
        end
    end
end
