# db: julia --project=test test/db.jl   (JUANGO_TEST_DATABASE picks the database; see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "connection pool" begin
    b = Juango.backend()
    if !Juango.supports_pooling(b)
        # SQLite: one shared connection; concurrent tasks still work, one statement at a time
        @sync for i in 1:5
            @async create(Topic; name = "pool-sqlite-$i")
        end
        @test count(filter(Topic; name__startswith = "pool-sqlite-")) == 5
        @test pool_status().in_use == 0
    else
        old = (settings.DATABASE_POOL_SIZE, settings.DATABASE_POOL_TIMEOUT, settings.CONN_MAX_AGE)
        sleep_sql = IS_POSTGRES ? "SELECT pg_sleep(0.4)" : "SELECT SLEEP(0.4)"
        try
            configure!(DATABASE_POOL_SIZE = 4)
            # queries in different tasks run at the same time
            t0 = time()
            @sync for i in 1:4
                @async Juango.execute(sleep_sql)
            end
            @test time() - t0 < 1.2                                        # one after another would take 1.6 s
            @test pool_status().in_use == 0 && pool_status().idle >= 2

            # a transaction keeps its connection; other tasks don't see it until it commits
            started, go_on = Channel(1), Channel(1)
            tx = @async atomic() do
                create(Topic; name = "pool-tx")
                put!(started, true)
                take!(go_on)
            end
            take!(started)
            seen_during = exists(filter(Topic; name = "pool-tx"))
            @test pool_status().in_use == 1
            put!(go_on, true); wait(tx)
            @test !seen_during && exists(filter(Topic; name = "pool-tx"))
            failing = @async try
                atomic() do
                    create(Topic; name = "pool-rolled-back")
                    error("stop")
                end
            catch
            end
            wait(failing)
            @test !exists(filter(Topic; name = "pool-rolled-back")) && pool_status().in_use == 0

            # exhaustion times out with a clear error
            configure!(DATABASE_POOL_SIZE = 1, DATABASE_POOL_TIMEOUT = 0.3)
            hold, release = Channel(1), Channel(1)
            holder = @async atomic(() -> (put!(hold, true); take!(release)))
            take!(hold)
            t0 = time()
            err = try Juango.execute("SELECT 1"); nothing catch e; e end
            @test err isa PoolTimeout && time() - t0 < 2 && occursin("DATABASE_POOL_SIZE", sprint(showerror, err))
            put!(release, true); wait(holder)
            @test Juango.execute("SELECT 1 AS one")[1][:one] == 1

            # broken connections are noticed and replaced
            configure!(DATABASE_POOL_SIZE = 4, DATABASE_POOL_TIMEOUT = 30)
            @sync for i in 1:2
                @async Juango.execute("SELECT 1")
            end
            if IS_POSTGRES
                other = Juango.pg_connect(TEST_DATABASE)
                Juango.pg_exec(other, "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = current_database() AND pid <> pg_backend_pid()", Any[])
                Juango.pg_close(other)
            else
                p = Juango.mysql_params(TEST_DATABASE)
                other = MySQL.DBInterface.connect(MySQL.Connection, p.host, p.user, p.password; port = p.port, db = p.db)
                ids = [r[1] for r in MySQL.DBInterface.execute(other, "SELECT id FROM information_schema.processlist WHERE db = DATABASE() AND id <> CONNECTION_ID()")]
                foreach(id -> MySQL.DBInterface.execute(other, "KILL CONNECTION $id"), ids)
                MySQL.DBInterface.close!(other)
            end
            sleep(1.2)                                                       # idle long enough to be health-checked
            @test Juango.execute("SELECT 1 AS one")[1][:one] == 1 && count(filter(Topic; name = "pool-tx")) == 1

            # CONN_MAX_AGE = 0 closes connections after use
            configure!(CONN_MAX_AGE = 0)
            Juango.execute("SELECT 1")
            @test pool_status().idle == 0
        finally
            configure!(DATABASE_POOL_SIZE = old[1], DATABASE_POOL_TIMEOUT = old[2], CONN_MAX_AGE = old[3])
        end
    end
end

@testset "database backends" begin
    B = Juango
    @test B.backend() isa (IS_POSTGRES ? B.PostgresBackend : IS_MYSQL ? B.MySQLBackend : B.SQLiteBackend)
    @test B.backend_from_setting("site.db") == B.SQLiteBackend("site.db")
    @test B.backend_from_setting("sqlite:///:memory:") == B.SQLiteBackend(":memory:")
    @test B.backend_from_setting("sqlite:////var/db/x.db") == B.SQLiteBackend("/var/db/x.db")
    @test B.backend_from_setting("postgresql://u@h/db") == B.PostgresBackend("postgresql://u@h/db")
    @test B.backend_from_setting("postgres://u@h/db") isa B.PostgresBackend
    @test B.backend_from_setting("mysql://u@h/db") isa B.MySQLBackend
    @test B.mysql_params("mysql://bob:p%40ss@db.local:3307/app") == (user = "bob", password = "p@ss", host = "db.local", port = 3307, db = "app")
    @test_throws B.ImproperlyConfigured B.backend_from_setting("oracle://u@h/db")
    pg = B.PostgresBackend("postgresql://u@h/db")
    @test B.rewrite_placeholders(pg, "a = ? AND b = '?' AND c IN (?, ?)") == "a = \$1 AND b = '?' AND c IN (\$2, \$3)"
    @test B.insert_sql(pg, "\"t\"", ["\"a\""]) == "INSERT INTO \"t\" (\"a\") VALUES (?) RETURNING \"id\""
    @test B.lookup_sql(pg, Val(:icontains), "c", "50%") == ("c ILIKE ? ESCAPE '\\'", Any["%50\\%%"])
    @test B.column_type(pg, :datetime, nothing) == "TIMESTAMP" && B.column_type(pg, :char, 30) == "VARCHAR(30)"
    @test occursin("DEFERRABLE", B.foreign_key_sql(pg, "post", "author_id", "author"))
    @test length(B.constraint_name(repeat("x", 80), "col", "fk")) == 63
    @test_throws B.ImproperlyConfigured B.backend_from_setting("nosuch://x")
    @test_throws B.ImproperlyConfigured B.backend_from_setting(42)

    nb = NumberedSQLite(":memory:")
    rw(s) = B.rewrite_placeholders(nb, s)
    @test rw("SELECT * FROM t WHERE a = ? AND b IN (?, ?)") == "SELECT * FROM t WHERE a = ?1 AND b IN (?2, ?3)"
    @test rw("SELECT '?', \"q?\", 'it''s ?' FROM t WHERE x = ?") == "SELECT '?', \"q?\", 'it''s ?' FROM t WHERE x = ?1"
    @test rw("SELECT 1 -- what?\nWHERE y = ? /* and? */ AND z = ?") == "SELECT 1 -- what?\nWHERE y = ?1 /* and? */ AND z = ?2"
    @test B.rewrite_placeholders(B.SQLiteBackend(":memory:"), "a = ?") == "a = ?"

    # constraint violations become IntegrityError
    create(Author; name = "Unique Ursula")
    @test_throws IntegrityError create(Author; name = "Unique Ursula")

    # explicit ids don't break later inserts (Postgres needs its sequence moved)
    big = save!(Author(id = 5000, name = "Explicit Id"))
    @test big.id == 5000 && create(Author; name = "After Explicit").id == 5001
    # aggregates come back as plain Julia numbers on every backend
    @test aggregate(filter(Author; id__gte = 5000), :sum, :id) === 10001
    @test aggregate(filter(Author; id__gte = 5000), :avg, :id) == 5000.5
    if IS_POSTGRES
        # Postgres enforces foreign keys (deferred, so atomic blocks can insert in any order)
        @test_throws IntegrityError Juango.execute("INSERT INTO \"project_tag\" (\"label\", \"article_id\") VALUES (?, ?)", ["x", 999999])
        @test_throws IntegrityError atomic(() -> create(Author; name = "Explicit Id"))
        @test exists(filter(Author; name = "After Explicit"))   # connection still usable after a failed transaction
        @test !isempty(Juango.execute("SELECT 1 FROM pg_constraint WHERE contype = 'f' AND conname LIKE 'project_article_author_id_fk%'"))
    end

    # generic SQL defaults (what a new backend inherits)
    g = GenericSQL()
    @test B.column_type(g, :bool, nothing) == "BOOLEAN" && B.column_type(g, :char, 20) == "VARCHAR(20)"
    @test B.limit_offset_sql(g, 10, 0) == " LIMIT 10" && B.limit_offset_sql(g, nothing, 5) == " OFFSET 5"
    @test B.date_part_expr(g, :year, "c", :date) == "CAST(EXTRACT(YEAR FROM c) AS INTEGER)"
    @test B.lookup_sql(g, Val(:startswith), "c", "a_b") == ("c LIKE ? ESCAPE '\\'", Any["a\\_b%"])
    @test B.insert_sql(g, "t", String[]) == "INSERT INTO t DEFAULT VALUES"
    @test B.sql_literal(g, true) == "TRUE" && B.sql_literal(g, "it's") == "'it''s'"
    @test B.limit_offset_sql(B.SQLiteBackend(""), nothing, 5) == " LIMIT -1 OFFSET 5"
    @test B.column_type(B.SQLiteBackend(""), :bool, nothing) == "INTEGER"

    # the ORM end-to-end through numbered placeholders
    old = settings.DATABASE
    try
        configure!(DATABASE = nb)
        @test B.backend() === nb
        migrate(verbose = false)
        a = create(Author; name = "Num", email = "n@x.io")
        for i in 1:5
            create(Article; title = "Post $i", body = i == 3 ? "50% off_now" : "body", author = a,
                   published = isodd(i))
        end
        @test count(filter(Article; author__name = "Num")) == 5
        @test count(filter(Article; published = true)) == 3
        @test count(filter(Article; body__contains = "50% off_")) == 1
        @test count(filter(Article; body__icontains = "OFF_NOW")) == 1
        @test count(filter(Article; body__contains = "x%")) == 0
        @test count(filter(Article; title__startswith = "Post")) == 5
        @test count(filter(Article; title__endswith = "4")) == 1
        @test count(filter(Article; created__year = year(now()))) == 5 && count(filter(Article; created__day = 40)) == 0
        @test count(filter(Article; id__in = Int[])) == 0
        @test count(none(objects(Article))) == 0
        @test [x.title for x in order_by(Article, "id")[2:3]] == ["Post 2", "Post 3"]
        @test aggregate(objects(Article), :max, :views) == 0
        @test update!(filter(Article; published = false); views = 7) == 2
        @test count(filter(Article; views = 7)) == 2
        @test_throws ErrorException atomic() do
            create(Author; name = "Rolled back")
            error("boom")
        end
        @test !exists(filter(Author; name = "Rolled back"))
        @test delete!(a).total >= 1 && count(objects(Article)) == 0
    finally
        configure!(DATABASE = old)
    end
    @test B.backend() isa (IS_POSTGRES ? B.PostgresBackend : IS_MYSQL ? B.MySQLBackend : B.SQLiteBackend)
end

# A router that keeps Topics in the "other" database and migrates only there.
struct TopicsElsewhere end
Juango.db_for_read(::TopicsElsewhere, ::Type{Topic}) = "other"
Juango.db_for_write(::TopicsElsewhere, ::Type{Topic}) = "other"
Juango.allow_migrate(::TopicsElsewhere, db, app; model = nothing) = app == "auth" ? db == "default" : nothing

@testset "multiple databases" begin
    other = joinpath(mktempdir(), "other.sqlite3")
    old = get(settings, :DATABASES, nothing)
    quiet(f) = redirect_stdout(f, devnull)
    try
        configure!(DATABASES = Dict("default" => settings.DATABASE, "other" => other))
        quiet(() -> migrate(verbose = false))       # in-memory SQLite was reopened by the test above
        # (and the tables earlier files in this process made themselves, which every port_block empties: a model of an app
        # that isn't installed now, as JuangoCMS's taggit ones, isn't made by migrate)
        IS_POSTGRES || IS_MYSQL || quiet(() -> (Juango.sync_models!(PORT_MODELS); foreach(f -> f(), AFTER_DB_RESET)))
        quiet(() -> migrate(database = "other", verbose = false))
        @test count(using_db(objects(Author), "other")) == 0
        # (a name no other test file gives an author: on PostgreSQL and MySQL the default database keeps their rows, and
        # forms.jl makes an "Elsewhere", #417)
        a = using_db("other") do
            create(Author; name = "Db Elsewhere")
        end
        @test Juango.instance_db(a) == "other"
        @test !exists(filter(Author; name = "Db Elsewhere")) && exists(using_db(filter(Author; name = "Db Elsewhere"), "other"))
        # objects remember where they came from
        o = first(using_db(filter(Author; name = "Db Elsewhere"), "other"))
        o.email = "e@x.io"; save!(o)
        @test get(using_db(Author, "other"); name = "Db Elsewhere").email == "e@x.io"
        @test refresh!(o).email == "e@x.io" && Juango.instance_db(o) == "other"
        # and their relations follow
        art = using_db(() -> create(Article; title = "far", author = o), "other")
        @test get(using_db(Article, "other"); id = art.id).author.name == "Db Elsewhere"
        @test count(o.articles) == 1 && first(o.articles).title == "far"
        # an explicit database for one save
        save!(Author(; name = "Copied"); db = "other")
        @test exists(using_db(filter(Author; name = "Copied"), "other")) && !exists(filter(Author; name = "Copied"))
        @test update!(using_db(filter(Author; name = "Copied"), "other"); email = "c@x.io") == 1
        @test aggregate(using_db(objects(Author), "other"); n = Count())[:n] == 2
        @test length(raw(Author, "SELECT id, name FROM " * Juango.qname(Juango.modelmeta(Author).table); db = "other")) == 2
        # relating objects of two databases is refused
        mine = create(Author; name = "Local One")
        far = get(using_db(Article, "other"); id = art.id)
        @test_throws ArgumentError (far.author = mine)                        # (at once, as Django's descriptor)
        # transactions are per database
        @test_throws ErrorException atomic(db = "other") do
            create(Author; name = "Rolled"); error("undo")
        end
        @test !exists(using_db(filter(Author; name = "Rolled"), "other"))
        delete!(get(using_db(Author, "other"); name = "Copied"))
        @test !exists(using_db(filter(Author; name = "Copied"), "other"))
        # routers
        configure!(DATABASE_ROUTERS = Any[TopicsElsewhere()])
        t = create(Topic; name = "routed-topic")
        @test Juango.instance_db(t) == "other" && exists(filter(Topic; name = "routed-topic"))
        @test !exists(using_db(filter(Topic; name = "routed-topic"), "default"))
        @test exists(filter(Author; name = "Local One"))                      # other models stay put
        @test using_db(() -> exists(filter(Topic; name = "routed-topic")), "default") == false   # a block wins
        @test !Juango.migrate_allowed("other", "auth") && Juango.migrate_allowed("default", "auth") &&
              Juango.migrate_allowed("other", "project")
        quiet(() -> migrate(database = "other", verbose = false))
        @test_throws Juango.ImproperlyConfigured count(using_db(Author, "nope"))
    finally
        configure!(DATABASES = old, DATABASE_ROUTERS = Any[])
        Juango.close_connection!("other")
    end
end

"""
Run `f` with juango.taggit installed too. A fresh database migrated in this process makes every model of an app
without migrations, and earlier files' test models (the taggit ports', JuangoCMS's tagged snippets) point at
taggit's tag table, which migrate makes only while juango.taggit is installed.
"""
function db_with_taggit(f)
    old = get(settings, :INSTALLED_APPS, nothing)
    apps = something(old, Juango.default_installed_apps())
    configure!(INSTALLED_APPS = "juango.taggit" in apps ? apps : vcat(apps, ["juango.taggit"]))
    try
        f()
    finally
        configure!(INSTALLED_APPS = old)
    end
end

@testset "inspectdb, dbshell, managed = false, test command, flush" begin
    quiet(f) = redirect_stdout(f, devnull)
    quiet(() -> migrate(verbose = false))
    create(Topic; name = "inspected")
    code = inspectdb(["project_topic", "project_article"])        # (the tables' default names, #240)
    # SQLite stores every string as TEXT, so there the length is unknown
    @test occursin("@model struct ProjectTopic", code) && occursin(IS_POSTGRES || IS_MYSQL ? "name = CharField(max_length = 30)" : "name = TextField()", code)
    @test occursin("Meta(table = \"project_topic\", app_label = \"project\", managed = false)", code)
    @test occursin("author = ForeignKey(:ProjectAuthor; on_delete = :DO_NOTHING)", code)
    @test occursin("rating = FloatField(blank = true, null = true)", code)
    @test_throws ArgumentError inspectdb(["no_such_table"])
    @test occursin("amount = DecimalField(max_digits = 8, decimal_places = 2)", inspectdb(["project_ledger"]))
    shift = inspectdb(["project_shift"])
    (IS_POSTGRES || IS_MYSQL) && @test occursin("starts = TimeField()", shift)
    IS_POSTGRES && @test occursin("length = DurationField(blank = true, null = true)", shift)
    @test "project_topic" in Juango.introspect_tables() && !("juango_migrations" in Juango.introspect_tables())
    # the generated models work against the existing tables
    m = Module(:Inspected)
    Core.eval(m, :(using Juango))
    try
        Base.include_string(m, replace(code, "@model struct ProjectArticle" => "@model struct InspArticle",
                                       "@model struct ProjectTopic" => "@model struct InspTopic",
                                       "ForeignKey(:ProjectAuthor" => "ForeignKey(Juango.get_model(\"project.Author\")"))
        T = getfield(m, :InspTopic)
        @test count(objects(T)) == count(objects(Topic)) && exists(filter(T; name = "inspected"))
        @test isempty(Juango.models_state([T])) && !Juango.is_managed(T)          # migrations ignore it
    finally
        foreach(Juango.unregister_model!, filter(T -> parentmodule(T) === m, Juango.all_models()))
    end
    # managed = false: migrations leave the table alone
    @eval @model struct UnmanagedThing
        label = CharField(max_length = 10)
        Meta(table = "um_thing", managed = false)
    end
    try
        quiet(() -> migrate(verbose = false))
        @test !Juango.table_exists(Juango.backend(), "um_thing") && !haskey(Juango.models_state(), "um_thing")
    finally
        Juango.unregister_model!(UnmanagedThing)
    end
    # dbshell
    @test first(dbshell_cmd().exec) == (IS_POSTGRES ? "psql" : IS_MYSQL ? "mysql" : "sqlite3")
    # test command
    proj = mktempdir()
    mkpath(joinpath(proj, "tests"))
    marker = joinpath(proj, "ran.txt")
    write(joinpath(proj, "tests", "test_one.jl"), "write($(repr(marker)), \"ok\")")
    db_with_taggit(() -> cd(() -> quiet(() -> Juango.cmd_test(String[])), proj))
    @test read(marker, String) == "ok"
    # flush empties every table (and puts the content types back)
    n = flush!()
    @test n > 5 && count(objects(Topic)) == 0 && count(objects(Author)) == 0 && count(objects(ContentType)) > 0
    @test create(Topic; name = "after flush").id >= 1
    # (and puts back what later files in this process expect of their setup: their models' permissions, as a test
    # database's post_migrate made them, and AFTER_DB_RESET's extras)
    quiet(() -> Juango.update_permissions!(PORT_MODELS))
    foreach(f -> f(), AFTER_DB_RESET)
end

@testset "a throwaway test database (#113)" begin
    tds = Juango.test_database_setting
    @test tds("db.sqlite3") == ":memory:" && tds(":memory:") == ":memory:" && tds("sqlite:///x.db") == ":memory:"
    @test tds("postgresql://u:p@h:5432/lab") == "postgresql://u:p@h:5432/test_lab"
    @test tds("postgresql:///lab?host=/run/pg") == "postgresql:///test_lab?host=/run/pg"
    @test tds("mysql://u@h/lab") == "mysql://u@h/test_lab" && tds("postgresql://h") == "postgresql://h/test_juango"
    @test Juango.admin_database_setting("postgresql://u@h:1/test_lab?sslmode=disable") == "postgresql://u@h:1/postgres?sslmode=disable"
    @test Juango.admin_database_setting("mysql://u@h/test_lab") == "mysql://u@h/"
    if IS_POSTGRES || IS_MYSQL
        # a whole cycle: create and migrate the test database, then drop it; the suite's own database is untouched
        # (TEST_DATABASE names it: on the shared servers Juango's databases are juango_test_*, never test_<name>)
        before = settings.DATABASE
        testurl = Juango.url_with_database_name(before, "juango_test_$(getpid())_113")
        n = count(objects(Author))
        db = override_settings(TEST_DATABASE = testurl) do
            db_with_taggit(() -> redirect_stdout(() -> setup_test_database(), devnull))
        end
        try
            @test settings.DATABASE == testurl && count(objects(Author)) == 0     # an empty, migrated database
            create(Author; name = "only in the test database")
        finally
            redirect_stdout(() -> teardown_test_database(db), devnull)
        end
        @test settings.DATABASE == before && count(objects(Author)) == n
        b = Juango.backend_from_setting(testurl)
        @test_throws Exception Juango.close_connection(b, Juango.open_connection(b))           # dropped
    end
end

@testset "transactions and connections: durable, set_rollback!, savepoints, execute_wrapper, signals (#147)" begin
    TME = Juango.TransactionManagementError
    n(name) = count(filter(Topic; name = name))
    # durable
    atomic(() -> create(Topic; name = "t147 durable"); durable = true)
    @test n("t147 durable") == 1
    @test_throws TME atomic(() -> atomic(() -> nothing; durable = true))
    rollback_after() do                                               # a test's transaction doesn't count
        atomic(() -> create(Topic; name = "t147 in test"); durable = true)
        @test n("t147 in test") == 1
        @test_throws TME atomic(() -> atomic(() -> nothing; durable = true))
    end
    @test n("t147 in test") == 0
    # set_rollback!
    ran = Ref(false)
    r = atomic() do
        create(Topic; name = "t147 marked")
        on_commit(() -> (ran[] = true))
        @test !get_rollback()
        set_rollback!(true)
        @test get_rollback()
        :returned
    end
    @test r === :returned && n("t147 marked") == 0 && !ran[]          # rolled back, no exception, no callback
    # (#337) PostgreSQL: a statement's error caught inside the block leaves the transaction failed; COMMIT would roll it
    # back, so the block is an error and its callbacks don't run (Juango.backend() isa PostgresBackend only)
    if Juango.backend() isa Juango.PostgresBackend
        ran337 = Ref(false)
        @test_throws "The transaction was rolled back" atomic() do
            create(Topic; name = "t337")
            on_commit(() -> (ran337[] = true))
            try Juango.execute("SELECT 1/0") catch end
        end
        @test !ran337[] && n("t337") == 0
        # (#343) COPY ... FROM STDIN / TO STDOUT is refused, not an endless loop; the connection still works
        @test_throws "isn't supported" Juango.execute("COPY (SELECT 1) TO STDOUT")
        Juango.execute("CREATE TEMP TABLE IF NOT EXISTS t343 (x int)")
        @test_throws "isn't supported" Juango.execute("COPY t343 FROM STDIN")
        @test Juango.execute("SELECT 1 AS one")[1][:one] == 1
    end
    atomic() do
        create(Topic; name = "t147 outer")
        atomic() do
            create(Topic; name = "t147 inner")
            set_rollback!(true)
        end
        set_rollback!(true); set_rollback!(false)                     # unmarked again
    end
    @test n("t147 outer") == 1 && n("t147 inner") == 0
    @test_throws TME set_rollback!(true)
    @test get_autocommit() && atomic(() -> !get_autocommit())
    # savepoints
    calls = String[]
    atomic() do
        create(Topic; name = "t147 kept")
        sid = savepoint()
        create(Topic; name = "t147 undone")
        on_commit(() -> push!(calls, "undone"))
        savepoint_rollback(sid)
        sid2 = savepoint()
        create(Topic; name = "t147 kept2")
        on_commit(() -> push!(calls, "kept2"))
        savepoint_commit(sid2)
    end
    @test n("t147 kept") == 1 && n("t147 undone") == 0 && n("t147 kept2") == 1 && calls == ["kept2"]
    @test_throws TME savepoint()
    # execute_wrapper
    seen = String[]
    logger(execute, sql, params, ctx) = (push!(seen, sql); @test ctx[:alias] == "default"; execute(sql, params))
    rows = execute_wrapper(logger) do
        collect(filter(Topic; name = "t147 kept"))
    end
    @test length(rows) == 1 && length(seen) == 1 && occursin("SELECT", seen[1])
    blocker(execute, sql, params, ctx) = error("no queries here")
    @test_throws ErrorException execute_wrapper(() -> count(Topic), blocker)
    order = String[]
    outer(ex, s, p, c) = (push!(order, "outer"); ex(s, p))
    inner(ex, s, p, c) = (push!(order, "inner"); ex(s, p))
    execute_wrapper(() -> execute_wrapper(() -> count(Topic), inner), outer)
    @test order == ["outer", "inner"]
    @test count(Topic) > 0                                            # wrappers are gone afterwards
    # signals
    got = Any[]
    receiver(got_request_exception; dispatch_uid = "t147gre") do sender, args
        push!(got, args.exception isa ErrorException)
    end
    receiver(post_init; sender = Topic, dispatch_uid = "t147pi") do sender, args
        push!(got, args.instance.name)
    end
    receiver(setting_changed; dispatch_uid = "t147sc") do sender, args
        args.setting === :T147_SETTING && push!(got, (args.value, args.enter))
    end
    try
        Topic(; name = "t147 init")
        first(filter(Topic; name = "t147 kept"))
        override_settings(() -> nothing; T147_SETTING = 1)
        @test got == ["t147 init", "t147 kept", (1, true), (nothing, false)]
        @test_logs (:error,) match_mode = :any get(Client(), "/boom/")
        @test got[end] === true                                       # got_request_exception
        if IS_POSTGRES || IS_MYSQL                                    # (closing SQLite's in-memory database would lose it)
            opened = Any[]
            receiver(connection_created; dispatch_uid = "t147cc") do sender, args
                push!(opened, Juango.execute("SELECT 1 AS one")[1][:one])  # runs on the new connection
            end
            Juango.close_connection!()
            count(Topic)
            @test opened == [1]
            disconnect!(connection_created; dispatch_uid = "t147cc")
        end
    finally
        disconnect!(got_request_exception; dispatch_uid = "t147gre"); disconnect!(setting_changed; dispatch_uid = "t147sc")
        disconnect!(post_init; sender = Topic, dispatch_uid = "t147pi")
    end
end

@testset "advisory_lock (#178)" begin
    order = String[]
    hold, release = Channel(1), Channel(1)
    t1 = @async advisory_lock("plates", 2026) do
        push!(order, "a in"); put!(hold, true); take!(release); push!(order, "a out")
    end
    take!(hold)
    t2 = @async advisory_lock(() -> push!(order, "b"), "plates", 2026)
    if Juango.supports_pooling(Juango.backend())          # (SQLite has one connection: transactions take turns anyway)
        t3 = @async advisory_lock(() -> push!(order, "other"), "other", 1)
        wait(t3)
    end
    sleep(0.3)
    @test !("b" in order)                                  # b waits for a; another key doesn't
    put!(release, true); wait(t1); wait(t2)
    @test filter(!=("other"), order) == ["a in", "a out", "b"]
    # a timeout gives up with an error (with a pool: on SQLite's one connection a second
    # transaction waits for the connection itself, before it gets to the lock)
    if Juango.supports_pooling(Juango.backend())
        hold2, release2 = Channel(1), Channel(1)
        t4 = @async advisory_lock("plates", 2027) do
            put!(hold2, true); take!(release2)
        end
        take!(hold2)
        err = try advisory_lock(() -> nothing, "plates", 2027; timeout = 0.3); nothing catch e; e end
        @test err isa Juango.DatabaseError && occursin("timed out", err.msg)
        put!(release2, true); wait(t4)
    end
    @test advisory_lock(() -> 42, "plates", 2027) == 42
    @test Juango.advisory_name("plates:2026") == "juango:plates:2026" && length(Juango.advisory_name(repeat("x", 100))) <= 64
    @test Juango.advisory_key("plates:2026") == Juango.advisory_key("plates:2026") != Juango.advisory_key("plates:2027")
end

@testset "another task doesn't share an open atomic block (#335)" begin
    # (SQLite's one connection: the block is the task's holding the lock; pooled backends: each task its own)
    ran = Ref(false)
    seen = Ref{Any}(nothing)
    atomic() do
        t = @async begin
            on_commit(() -> (ran[] = true))                       # outside any transaction of its own: runs at once
            seen[] = (Juango.in_atomic(), get_autocommit(),
                      try set_rollback!(true); :marked catch e; e isa TransactionManagementError ? :refused : e end)
        end
        wait(t)
        @test Juango.in_atomic()
        set_rollback!(true)                                       # (this block rolls back: its hooks are dropped)
    end
    @test ran[]                                                   # (it joined the block's hooks and was dropped)
    @test seen[] == (false, true, :refused)
end
