# Django's test_runner tests, ported (#227): the parts Juango's file-based runner has. Django's DiscoverRunner finds
# and orders test cases; `manage.jl test` finds and orders test files (`test_plan(args)`) and makes a throwaway
# database (`setup_test_database`, `test_database_setting`).
# julia --project=test test/django_test_runner.jl   (see setup.jl)
#
# Not translated: test_debug_sql.py, test_parallel.py and DiscoverRunner's --parallel, --tag, --durations, --buffer,
# --pdb (#304: Juango has them, tested in views.jl); the unittest suite machinery (reorder_tests by test class, partition_suite_by_case, MySuite,
# the Shuffler's per-test hashing: Juango shuffles files with a seeded generator); custom test runner classes (TEST_RUNNER).
# A Dict database setting's TEST options (NAME, MIGRATE, TEMPLATE, CHARSET, COLLATION, MIRROR, DEPENDENCIES; #503) are
# tested here with DependencyOrderingTests, SetupDatabasesTests and backends/*/test_creation.py's creation suffixes.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DtrRunPerson
    first_name::String = CharField(max_length = 20)
    Meta(table = "dtr_run_person")
end
redirect_stdout(devnull) do
    Juango.sync_models!([DtrRunPerson]); push!(PORT_MODELS, DtrRunPerson)
end

const DTR_ROOT = mktempdir()
mkpath(joinpath(DTR_ROOT, "tests"))
for f in ("test_b.jl", "test_a.jl", "test_views.jl", "test_models.jl", "helpers.jl", "test_notes.txt")
    write(joinpath(DTR_ROOT, "tests", f), "")
end
dtr_names(args...) = basename.(Juango.test_plan(collect(String, args); root = DTR_ROOT)[1])

@testset "django test_runner: DiscoverRunnerTests (test files)" begin
    # test_dotted_test_module / test_discovery: tests/test*.jl, in order (helpers and other files left out)
    @test dtr_names() == ["test_a.jl", "test_b.jl", "test_models.jl", "test_views.jl"]
    # test/runtests.jl wins when there is one
    mkpath(joinpath(DTR_ROOT, "test")); write(joinpath(DTR_ROOT, "test", "runtests.jl"), "")
    @test dtr_names() == ["runtests.jl"]
    rm(joinpath(DTR_ROOT, "test"); recursive = true)
    # test_name_patterns (-k): files whose path contains a pattern; several patterns: any
    @test dtr_names("-k", "model") == ["test_models.jl"]
    @test dtr_names("-k", "model", "-k", "views") == ["test_models.jl", "test_views.jl"]
    @test isempty(dtr_names("-k", "nothing_matches"))
    # an installed app's tests.jl and tests/test*.jl (Django's discovery, #239), after the project's; by label too
    mkpath(joinpath(DTR_ROOT, "dtrapp", "tests")); write(joinpath(DTR_ROOT, "dtrapp", "tests.jl"), "")
    write(joinpath(DTR_ROOT, "dtrapp", "tests", "test_more.jl"), ""); write(joinpath(DTR_ROOT, "dtrapp", "tests", "util.jl"), "")
    dtrapp = Juango.App("dtrapp"; path = joinpath(DTR_ROOT, "dtrapp"))
    override_settings(INSTALLED_APPS = vcat(Any[a for a in settings.INSTALLED_APPS], ["dtrapp"])) do
        @test dtr_names() == ["test_a.jl", "test_b.jl", "test_models.jl", "test_views.jl", "tests.jl", "test_more.jl"]
        @test dtr_names("dtrapp") == ["tests.jl", "test_more.jl"]
        @test dtr_names("-k", "more") == ["test_more.jl"]
    end
    rm(joinpath(DTR_ROOT, "dtrapp"); recursive = true)
    # the template startapp writes runs as it is: Client comes from Juango.Testing
    let d = mktempdir()
        Juango.startapp("dtrnew"; dir = d)
        @test occursin("using Test, Juango.Testing", read(joinpath(d, "dtrnew", "tests.jl"), String))
    end
    # files given on the command line, in that order
    @test Juango.test_plan(["tests/test_b.jl", "tests/test_a.jl"]; root = DTR_ROOT)[1] == ["tests/test_b.jl", "tests/test_a.jl"]
    # test_reverse
    @test dtr_names("--reverse") == ["test_views.jl", "test_models.jl", "test_b.jl", "test_a.jl"]
    # test_shuffle_with_seed (ShufflerTests): one seed, one order, every time; and the seed is returned
    files, flags, seed = Juango.test_plan(["--shuffle=42"]; root = DTR_ROOT)
    @test seed == 42 && sort(basename.(files)) == dtr_names()
    @test all(_ -> dtr_names("--shuffle=42") == basename.(files), 1:5)
    @test length(unique([Tuple(dtr_names("--shuffle=$s")) for s in 1:20])) > 1          # (seeds do give other orders)
    # test_shuffle_without_seed: a seed is picked, and repeats the order
    files, _, seed = Juango.test_plan(["--shuffle"]; root = DTR_ROOT)
    @test seed isa Int && dtr_names("--shuffle=$seed") == basename.(files)
    # (-k, --reverse and --shuffle together: filtered, then ordered)
    @test sort(dtr_names("-k", "test_", "--reverse", "--shuffle=3")) == dtr_names()
    # the other options are kept for the runner (--failfast, --keepdb)
    _, flags, _ = Juango.test_plan(["--failfast", "--keepdb", "--update-snapshots"]; root = DTR_ROOT)
    @test flags == Dict("failfast" => "true", "keepdb" => "true", "update-snapshots" => "true")
end

@testset "django test_runner: test databases (SetupDatabasesTests, SQLiteInMemoryTestDbs, AutoIncrementResetTest)" begin
    # the test database's name: the real one's, prefixed with test_ (Django's TEST NAME default), the rest of the URL kept
    @test Juango.test_database_setting("postgresql://u:p@db:5432/shop?sslmode=require") == "postgresql://u:p@db:5432/test_shop?sslmode=require"
    @test Juango.test_database_setting("mysql://u@db/shop") == "mysql://u@db/test_shop"
    @test Juango.test_database_setting("postgresql://u@db") == "postgresql://u@db/test_juango"
    @test Juango.test_database_name("postgresql://u@db/test_shop") == "test_shop"
    # SQLiteInMemoryTestDbs: a SQLite database's tests run in memory
    @test Juango.test_database_setting("sqlite:///srv/app/db.sqlite3") == ":memory:"
    @test Juango.test_database_setting("db.sqlite3") == ":memory:"
    @test_throws Juango.ImproperlyConfigured Juango.test_database_setting(42)
    # a test database that is one of the real ones is refused: it would be dropped
    if occursin("://", string(settings.DATABASE))
        e = try
            override_settings(TEST_DATABASE = settings.DATABASE) do
                Juango.setup_test_database()
            end
            nothing
        catch err
            err
        end
        @test e isa Juango.ImproperlyConfigured && occursin("it would be dropped", sprint(showerror, e))
    end
    # AutoIncrementResetTest (reset_sequences = True): after a flush, ids start from 1 again
    port_block() do
        create(DtrRunPerson; first_name = "Jack"); create(DtrRunPerson; first_name = "Jill")
        serialized_rollback() do
            flush!()
            @test create(DtrRunPerson; first_name = "Jack").id == 1
            @test create(DtrRunPerson; first_name = "Jill").id == 2
        end
        @test sort([p.first_name for p in objects(DtrRunPerson)]) == ["Jack", "Jill"]
    end
end

# --- TEST options (#503) ------------------------------------------------------------------------------------------
@testset "django test_runner: DependencyOrderingTests (TEST DEPENDENCIES)" begin
    sigs(o) = [first(x) for x in o]
    raw = ["s1" => ("s1_db", ["alpha"]), "s2" => ("s2_db", ["bravo"]), "s3" => ("s3_db", ["charlie"])]
    # test_simple_dependencies
    o = sigs(Juango.dependency_ordered(raw, Dict("alpha" => ["charlie"], "bravo" => ["charlie"])))
    @test Set(o) == Set(["s1", "s2", "s3"]) && findfirst(==("s3"), o) < findfirst(==("s1"), o) && findfirst(==("s3"), o) < findfirst(==("s2"), o)
    # test_chained_dependencies
    o = sigs(Juango.dependency_ordered(raw, Dict("alpha" => ["bravo"], "bravo" => ["charlie"])))
    @test o == ["s3", "s2", "s1"]
    # test_multiple_dependencies
    raw4 = vcat(raw, ["s4" => ("s4_db", ["delta"])])
    o = sigs(Juango.dependency_ordered(raw4, Dict("alpha" => ["bravo", "delta"], "bravo" => ["charlie"], "delta" => ["charlie"])))
    pos(x) = findfirst(==(x), o)
    @test length(o) == 4 && pos("s2") < pos("s1") && pos("s4") < pos("s1") && pos("s3") < pos("s2") && pos("s3") < pos("s4")
    # test_circular_dependencies
    @test_throws Juango.ImproperlyConfigured Juango.dependency_ordered(raw[1:2], Dict("bravo" => ["alpha"], "alpha" => ["bravo"]))
    # test_own_alias_dependency (whichever order the aliases are in)
    @test_throws Juango.ImproperlyConfigured Juango.dependency_ordered(["s1" => ("s1_db", ["alpha", "bravo"])], Dict("alpha" => ["bravo"]))
    @test_throws Juango.ImproperlyConfigured Juango.dependency_ordered(["s1" => ("s1_db", ["bravo", "alpha"])], Dict("alpha" => ["bravo"]))
end

@testset "django backends test_creation: TEST NAME, CHARSET, TEMPLATE, COLLATION (#503)" begin
    sfx = Juango.test_db_creation_suffix
    pgb, myb = Juango.PostgresBackend("postgresql://h/db"), Juango.MySQLBackend("mysql://h/db")
    # postgresql/test_creation.py: test_sql_table_creation_suffix_*
    @test sfx(pgb, Dict{String,Any}("CHARSET" => nothing, "TEMPLATE" => nothing)) == ""
    @test sfx(pgb, Dict{String,Any}("CHARSET" => "UTF8")) == "WITH ENCODING 'UTF8'"
    @test sfx(pgb, Dict{String,Any}("TEMPLATE" => "template0")) == "WITH TEMPLATE \"template0\""
    @test sfx(pgb, Dict{String,Any}("CHARSET" => "UTF8", "TEMPLATE" => "template0")) == "WITH ENCODING 'UTF8' TEMPLATE \"template0\""
    @test_throws "PostgreSQL does not support collation setting at database creation time." sfx(pgb, Dict{String,Any}("COLLATION" => "test"))
    # mysql: CHARACTER SET (utf8mb4 by default) and COLLATE
    @test sfx(myb, Dict{String,Any}()) == "CHARACTER SET utf8mb4"
    @test sfx(myb, Dict{String,Any}("CHARSET" => "latin1", "COLLATION" => "latin1_swedish_ci")) == "CHARACTER SET latin1 COLLATE latin1_swedish_ci"
    @test_throws Juango.ImproperlyConfigured sfx(myb, Dict{String,Any}("COLLATION" => "x; DROP DATABASE y"))
    @test sfx(Juango.SQLiteBackend(":memory:"), Dict{String,Any}("CHARSET" => "UTF8")) == ""
    # TEST NAME: the test database on the same server, the rest of the URL kept; for SQLite, a file
    tds = Juango.test_database_setting
    @test tds(Dict("URL" => "postgresql://u@h:5432/shop?sslmode=require", "TEST" => Dict("NAME" => "shop_tests"))) ==
          Dict("URL" => "postgresql://u@h:5432/shop_tests?sslmode=require", "TEST" => Dict("NAME" => "shop_tests"))
    @test tds(Dict("URL" => "mysql://u@h/shop", "TEST" => Dict("NAME" => "t_shop")))["URL"] == "mysql://u@h/t_shop"
    @test tds(Dict("URL" => "db.sqlite3", "TEST" => Dict("NAME" => "/tmp/test.sqlite3")))["URL"] == "/tmp/test.sqlite3"
    @test tds(Dict("URL" => "db.sqlite3", "TEST" => Dict("MIGRATE" => false)))["URL"] == ":memory:"
    # the settings check knows the TEST options
    issue = Juango.database_setting_issue
    @test issue(Dict("URL" => ":memory:", "TEST" => Dict("NAME" => "x.db", "MIGRATE" => false, "MIRROR" => "default", "DEPENDENCIES" => []))) === nothing
    @test occursin("unknown TEST option \"SERIALISE\"", issue(Dict("URL" => ":memory:", "TEST" => Dict("SERIALISE" => false))))
    @test occursin("TEST MIGRATE must be", issue(Dict("URL" => ":memory:", "TEST" => Dict("MIGRATE" => "no"))))
    @test occursin("TEST must be a Dict", issue(Dict("URL" => ":memory:", "TEST" => "x")))
end

@testset "django test_runner: TEST MIRROR, MIGRATE and NAME in setup_test_database (#503)" begin
    errof(f) = try f(); nothing catch e; e end
    setup_with(dbs) = override_settings(DATABASES = dbs) do
        redirect_stdout(Juango.setup_test_database, devnull)
    end
    real = Juango.settings.DATABASE
    # refused before anything is made: a mirror of nothing or of a mirror, a circular dependency, a TEST NAME that is a
    # real database or the server's own
    e = errof(() -> setup_with(Dict("default" => real, "dtrr" => Dict("URL" => real, "TEST" => Dict("MIRROR" => "nosuch")))))
    @test e isa Juango.ImproperlyConfigured && occursin("must be another alias", e.msg)
    e = errof(() -> setup_with(Dict("default" => real, "dtrr" => Dict("URL" => real, "TEST" => Dict("MIRROR" => "dtrr2")),
                                    "dtrr2" => Dict("URL" => real, "TEST" => Dict("MIRROR" => "default")))))
    @test e isa Juango.ImproperlyConfigured && occursin("itself a mirror", e.msg)
    for name in ("postgres", "template1", "mysql")
        e = errof(() -> setup_with(Dict("default" => real, "dtrpg" => Dict("URL" => "postgresql://nobody@127.0.0.1:1/x", "TEST" => Dict("NAME" => name)))))
        @test e isa Juango.ImproperlyConfigured && occursin("one of the server's own databases", e.msg)
    end
    e = errof(() -> setup_with(Dict("default" => real, "dtrpg" => Dict("URL" => "postgresql://nobody@127.0.0.1:1/x", "TEST" => Dict("NAME" => "shop")),
                                    "dtrshop" => "postgresql://nobody@127.0.0.1:1/shop")))
    @test e isa Juango.ImproperlyConfigured && occursin("it would be dropped", e.msg)
    realfile = tempname() * ".sqlite3"
    e = errof(() -> setup_with(Dict("default" => real, "dtrf" => Dict("URL" => realfile, "TEST" => Dict("NAME" => realfile)))))
    @test e isa Juango.ImproperlyConfigured && occursin("it would be deleted", e.msg)
    @test !isfile(realfile)
    e = errof(() -> setup_with(Dict("default" => real, "dtra" => Dict("URL" => ":memory:", "TEST" => Dict("DEPENDENCIES" => ["dtrb"])),
                                    "dtrb" => Dict("URL" => ":memory:", "TEST" => Dict("DEPENDENCIES" => ["dtra"])))))
    @test e isa Juango.ImproperlyConfigured && occursin("Circular dependency", e.msg)
    @test isempty(Juango.TEST_MIRRORS) && Juango.settings.DATABASE == real
    # a whole cycle: the default database's test copy (on PostgreSQL and MySQL a juango_test_<pid>_dtr database, made from
    # the models: MIGRATE = false), a replica mirroring it, and on SQLite a TEST NAME file; then all dropped again
    n = count(objects(DtrRunPerson))
    dtrname = "juango_test_$(getpid())_dtr"
    srv = IS_POSTGRES || IS_MYSQL
    deftest = srv ? Dict("NAME" => dtrname, "MIGRATE" => false,
                         (IS_POSTGRES ? ("TEMPLATE" => "template0", "CHARSET" => "UTF8") : ("CHARSET" => "utf8mb4", "COLLATION" => "utf8mb4_bin"))...) :
                    Dict("MIGRATE" => false)
    dbs = Dict{String,Any}("default" => Dict("URL" => real, "TEST" => deftest),
                           "dtrreplica" => Dict("URL" => real, "TEST" => Dict("MIRROR" => "default")))
    testfile = tempname() * "_juango_test.sqlite3"
    srv || (dbs["dtrfile"] = Dict("URL" => realfile, "TEST" => Dict("NAME" => testfile, "MIGRATE" => false)))
    # (with juango.taggit and juango.sites installed: earlier files' test models in this process point at their tables)
    apps = something(get(Juango.settings, :INSTALLED_APPS, nothing), Juango.default_installed_apps())
    # (on PostgreSQL the new database gets btree_gist first, as a project's BtreeGistExtension migration would: earlier
    # files' exclusion-constraint test models in this process need it)
    IS_POSTGRES && connect!(pre_migrate, (s; kw...) -> Juango.execute("CREATE EXTENSION IF NOT EXISTS btree_gist"); dispatch_uid = :dtr_gist)
    try
    override_settings(DATABASES = dbs, INSTALLED_APPS = union(apps, ["juango.taggit", "juango.sites"])) do
        t = redirect_stdout(Juango.setup_test_database, devnull)
        try
            @test Juango.TEST_MIRRORS == Dict("dtrreplica" => "default")
            @test Juango.db_state("dtrreplica") === Juango.db_state("default")
            if srv
                @test Juango.test_database_name(Juango.db_setting_url(Juango.settings.DATABASE)) == dtrname
                @test count(objects(DtrRunPerson)) == 0                          # a new database, its tables made from the models
                if IS_POSTGRES
                    @test only(values(only(Juango.execute("SELECT pg_encoding_to_char(encoding) AS e FROM pg_database WHERE datname = current_database()")))) == "UTF8"
                else
                    @test only(values(only(Juango.execute("SELECT DEFAULT_COLLATION_NAME AS c FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = DATABASE()")))) == "utf8mb4_bin"
                end
                create(DtrRunPerson; first_name = "Mirrored")
                @test using_db(() -> count(filter(DtrRunPerson; first_name = "Mirrored")), "dtrreplica") == 1     # the replica sees the primary's rows
            else
                @test isfile(testfile) && !isfile(realfile)
                @test using_db(() -> count(objects(DtrRunPerson)), "dtrfile") == 0
                # the replica shares the primary's connection: it sees even an uncommitted row
                atomic() do
                    create(DtrRunPerson; first_name = "Mirrored")
                    @test using_db(() -> count(filter(DtrRunPerson; first_name = "Mirrored")), "dtrreplica") == 1
                    set_rollback!(true)
                end
            end
        finally
            redirect_stdout(() -> Juango.teardown_test_database(t), devnull)
        end
        @test isempty(Juango.TEST_MIRRORS) && Juango.db_state("dtrreplica") !== Juango.db_state("default")
        @test Juango.settings.DATABASES == dbs
    end
    finally
        IS_POSTGRES && disconnect!(pre_migrate; dispatch_uid = :dtr_gist)
    end
    @test Juango.settings.DATABASE == real && count(objects(DtrRunPerson)) == n            # the suite's own database, untouched
    @test !isfile(testfile) && !isfile(realfile)
    if srv
        b = Juango.backend_from_setting(Juango.url_with_database_name(Juango.db_setting_url(real), dtrname))
        @test_throws Exception Juango.close_connection(b, Juango.open_connection(b))       # dropped
    end
end
