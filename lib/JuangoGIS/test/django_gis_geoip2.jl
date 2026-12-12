# Django's gis_tests/test_geoip2.py (GeoLite2Test, GeoIP2Test, DBIPLiteTest, ErrorTest), ported (#308). The databases in
# gis_data/geoip2 are Django's (MaxMind's test databases, MIT; DB-IP's, CC BY 4.0: see their README.md).
# julia --project=test lib/JuangoGIS/test/django_gis_geoip2.jl   (no database needed)
#
# Juango reads MaxMind DB files in plain Julia: `country(g, ip)` is Django's `g.country(ip)`, and so on. A query of the
# wrong type is an ArgumentError (Python's TypeError); host names are resolved by `JuangoGIS.GEOIP_RESOLVER[]`, swapped here
# as Django mocks socket.gethostbyname. Not translated: test_del (the file is read into memory, no handle stays open).
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")
using Sockets: IPv4, IPv6, @ip_str     # (only these: Sockets.send would make Juango.send ambiguous for the files after this one)

const GEOIP_DATA = joinpath(@__DIR__, "gis_data", "geoip2")

const GEOIP_EXPECTED_CITY = Dict{String,Any}(
    "accuracy_radius" => 100, "city" => "Boxford", "continent_code" => "EU", "continent_name" => "Europe", "country_code" => "GB",
    "country_name" => "United Kingdom", "is_in_european_union" => false, "latitude" => 51.75, "longitude" => -1.25, "metro_code" => nothing,
    "postal_code" => "OX1", "region_code" => "ENG", "region_name" => "England", "time_zone" => "Europe/London", "dma_code" => nothing, "region" => "ENG")
const GEOIP_EXPECTED_COUNTRY = Dict{String,Any}("continent_code" => "EU", "continent_name" => "Europe", "country_code" => "GB",
                                                 "country_name" => "United Kingdom", "is_in_european_union" => false)

function geoip_class_tests(label, city_db, country_db, expected_city)
    @testset "django gis_tests test_geoip2: $label" begin
        override_settings(GEOIP_PATH = GEOIP_DATA, GEOIP_CITY = city_db, GEOIP_COUNTRY = country_db) do
            old = JuangoGIS.GEOIP_RESOLVER[]
            JuangoGIS.GEOIP_RESOLVER[] = host -> "2.125.160.216"             # (mock.patch("socket.gethostbyname"))
            try
                queries = ("sky.uk", "2.125.160.216", "::ffff:027d:a0d8", ip"2.125.160.216", ip"::ffff:027d:a0d8")
                # test_init
                for g in (GeoIP2(), GeoIP2(GEOIP_DATA; cache = 0), GeoIP2(joinpath(GEOIP_DATA, city_db); country = ""),
                          GeoIP2(joinpath(GEOIP_DATA, country_db); city = ""))
                    @test g isa GeoIP2 && isfile(g.path)
                end
                # (#402) a pointer to a pointer (a cycle), a size past the end, an offset past the end: GeoIP2Exception
                @test_throws GeoIP2Exception JuangoGIS.mmdb_decode(UInt8[0x20, 0x00], 1, 1)
                @test_throws GeoIP2Exception JuangoGIS.mmdb_decode(UInt8[0xff, 0xff, 0xff, 0xff], 1, 1)
                @test_throws GeoIP2Exception JuangoGIS.mmdb_decode(UInt8[0x27, 0xff], 1, 1)
                for bad in (23, "foo", 15.23)
                    @test_throws GeoIP2Exception GeoIP2(; cache = bad)
                    @test_throws (bad isa AbstractString ? GeoIP2Exception : ArgumentError) GeoIP2(bad; cache = 0)
                end
                # test_no_database_file
                e = try GeoIP2(joinpath(@__DIR__, "gis_data", "invalid")) catch e; e end
                @test e isa GeoIP2Exception && e.msg == "Path must be a valid database or directory containing databases."
                # test_bad_query
                g = GeoIP2(; city = "<invalid>")
                for f in (city, geos, lat_lon, lon_lat)
                    e = try f(g, "example.com") catch e; e end
                    @test e isa GeoIP2Exception && startswith(e.msg, "Invalid GeoIP city data file: ")
                end
                for f in (city, geos, lat_lon, lon_lat, country, country_code, country_name), v in (123, 123.45, UInt8[], (), [], Dict(), Set(), GeoIP2)
                    e = try f(g, v) catch e; e end
                    @test e isa ArgumentError && startswith(e.msg, "GeoIP query must be a string or instance of IPv4Address or IPv6Address, not type")
                end
                # test_country
                @test g.is_city === false && g.is_country === true
                for q in queries
                    @test country(g, q) == GEOIP_EXPECTED_COUNTRY && country_code(g, q) == "GB" && country_name(g, q) == "United Kingdom"
                end
                # test_country_using_city_database, test_city
                g = GeoIP2(; country = "<invalid>")
                @test g.is_city === true && g.is_country === false
                for q in queries
                    @test isequal(city(g, q), expected_city)
                    p = geos(g, q)
                    @test p isa Point && p.srid == 4326 && coords(p) == (expected_city["longitude"], expected_city["latitude"])
                    @test lat_lon(g, q) == (expected_city["latitude"], expected_city["longitude"]) && lon_lat(g, q) == (expected_city["longitude"], expected_city["latitude"])
                    @test country(g, q) == GEOIP_EXPECTED_COUNTRY && country_code(g, q) == "GB" && country_name(g, q) == "United Kingdom"
                end
                # test_not_found
                for (gg, f) in ((GeoIP2(; city = "<invalid>"), country), (GeoIP2(; country = "<invalid>"), city)), q in ("127.0.0.1", "::1")
                    e = try f(gg, q) catch e; e end
                    @test e isa AddressNotFoundError && e.msg == "The address $q is not in the database."
                end
                # test_repr
                g = GeoIP2()
                m = geoip_metadata(g)
                @test repr(g) == "<GeoIP2 [v$(m["binary_format_major_version"]).$(m["binary_format_minor_version"])] _path='$(g.path)'>"
            finally
                JuangoGIS.GEOIP_RESOLVER[] = old
            end
        end
    end
end

geoip_class_tests("GeoLite2Test", "GeoLite2-City-Test.mmdb", "GeoLite2-Country-Test.mmdb", GEOIP_EXPECTED_CITY)
geoip_class_tests("GeoIP2Test", "GeoIP2-City-Test.mmdb", "GeoIP2-Country-Test.mmdb", GEOIP_EXPECTED_CITY)
geoip_class_tests("DBIPLiteTest", "dbip-city-lite-test.mmdb", "dbip-country-lite-test.mmdb",
                  merge(GEOIP_EXPECTED_CITY, Dict{String,Any}("accuracy_radius" => nothing, "city" => "London (Shadwell)", "latitude" => 51.5181,
                        "longitude" => -0.0714189, "postal_code" => nothing, "region_code" => nothing, "time_zone" => nothing, "region" => nothing)))

@testset "django gis_tests test_geoip2: ErrorTest" begin
    override_settings(GEOIP_PATH = nothing) do
        e = try GeoIP2() catch e; e end
        @test e isa GeoIP2Exception && e.msg == "GeoIP path must be provided via parameter or the GEOIP_PATH setting."
    end
    override_settings(GEOIP_PATH = joinpath(GEOIP_DATA, "GeoLite2-ASN-Test.mmdb")) do
        e = try GeoIP2() catch e; e end
        @test e isa GeoIP2Exception && e.msg == "Unable to handle database edition: GeoLite2-ASN"
    end
    # (Juango's own) the ASN database read directly, an IPv6 address, a file that isn't a MaxMind DB
    db = JuangoGIS.MMDB(joinpath(GEOIP_DATA, "GeoLite2-ASN-Test.mmdb"))
    @test db.metadata["database_type"] == "GeoLite2-ASN" && db.metadata["ip_version"] == 6
    g = GeoIP2(joinpath(GEOIP_DATA, "GeoLite2-City-Test.mmdb"))
    @test country_code(g, "2001:218::1") isa Union{Nothing,String}
    mktempdir() do dir
        write(joinpath(dir, "x.mmdb"), "not a database")
        @test_throws GeoIP2Exception GeoIP2(joinpath(dir, "x.mmdb"))
    end
end
