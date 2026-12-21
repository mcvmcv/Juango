# Django's backends tests, ported (part, #227): tests/backends/tests.py (LongNameTest, SequenceResetTest,
# FkConstraintsTests, DBConstraintTestCase). Juango's raw SQL takes `?` parameters (no %s escaping: EscapingChecks,
# ParameterHandlingTest), has no DB-API cursors (BackendTestCase's cursor tests, ThreadTests), logs queries under
# DEBUG (connection_queries, tested in db.jl), and tests connection_created in db.jl.
# julia --project=test test/django_backends.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DbkPerson
    first_name = CharField(max_length = 20)
    last_name = CharField(max_length = 20)
    Meta(table = "dbk_person")
end
# Django's long names: the table's, the join table's, the key's and the sequence's names pass PostgreSQL's 63 characters
@model struct DbkVeryLongModelNameZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ
    primary_key_is_quite_long_zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz = AutoField(primary_key = true)      # (#277)
    charfield_is_quite_long_zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz = CharField(max_length = 100, default = "")
    m2m_also_quite_long_zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz = ManyToManyField(DbkPerson; blank = true)
end
@model struct DbkPost
    name = CharField(max_length = 30)
    text = TextField()
    Meta(table = "dbk_post")
end
@model struct DbkReporter
    first_name = CharField(max_length = 30)
    last_name = CharField(max_length = 30)
    Meta(table = "dbk_reporter")
end
@model struct DbkReporterProxy <: DbkReporter
    Meta(proxy = true)
end
@model struct DbkArticle
    headline = CharField(max_length = 100)
    pub_date = DateField()
    reporter = ForeignKey(DbkReporter; on_delete = :CASCADE)
    reporter_proxy = ForeignKey(DbkReporterProxy; on_delete = :SET_NULL, null = true, related_name = "reporter_proxy")
    Meta(table = "dbk_article")
end
@model struct DbkSQLKeywordsModel
    reporter = ForeignKey(DbkReporter; on_delete = :CASCADE)
    Meta(table = "order")
end
@model struct DbkObject
    related_objects = ManyToManyField(:DbkObject; db_constraint = false, symmetrical = false)
    Meta(table = "dbk_object")
end
@model struct DbkObjectReference
    obj = ForeignKey(DbkObject; on_delete = :CASCADE, db_constraint = false)
    Meta(table = "dbk_objectreference")
end
const DBK_MODELS = [DbkPerson, DbkVeryLongModelNameZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ, DbkPost, DbkReporter,
                    DbkReporterProxy, DbkArticle, DbkSQLKeywordsModel, DbkObject, DbkObjectReference]
redirect_stdout(devnull) do
    joins = [T for T in Juango.all_models() if T <: Juango.AutoThrough &&
             any(f -> f.kind === :fk && Juango.related_model(f) in DBK_MODELS, Juango.modelmeta(T).fields)]
    ms = vcat(DBK_MODELS, joins)
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
const DbkVLM = DbkVeryLongModelNameZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ

@testset "django backends: LongNameTest, SequenceResetTest" begin
    port_block() do
        o = create(DbkVLM)                                                              # test_sequence_name_length_limits_create
        @test o.pk isa Integer && create(DbkVLM).pk > o.pk
        p = create(DbkPerson; first_name = "Django", last_name = "Reinhardt")           # test_sequence_name_length_limits_m2m
        add!(o.m2m_also_quite_long_zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz, p)
        @test count(o.m2m_also_quite_long_zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz) == 1
        # test_sequence_name_length_limits_flush: the sequence reset of a long-named table runs
        foreach(Juango.execute, Juango.sequence_reset_sql(; models = [DbkVLM]))
        @test create(DbkVLM).pk > o.pk
        # SequenceResetTest.test_generic_relation: a key given by hand, then the sequences reset: the next is above it
        create(DbkPost; id = 10, name = "1st post", text = "hello world")
        foreach(Juango.execute, Juango.sequence_reset_sql(; models = [DbkPost]))
        @test create(DbkPost; name = "New post", text = "goodbye world").pk > 10
    end
end

@testset "django backends: FkConstraintsTests" begin
    port_block() do
        r = create(DbkReporter; first_name = "John", last_name = "Smith")
        # test_integrity_checks_on_creation (a key to no row fails, at the latest when the transaction commits)
        @test_throws Juango.IntegrityError atomic(() -> save!(DbkArticle(; headline = "This is a test", pub_date = Date(2005, 7, 27), reporter_id = 30)))
        @test_throws Juango.IntegrityError atomic(() -> save!(DbkArticle(; headline = "Another", reporter = r, pub_date = Date(2012, 8, 3), reporter_proxy_id = 30)))
        # test_integrity_checks_on_update
        create(DbkArticle; headline = "Test article", pub_date = Date(2010, 9, 4), reporter = r)
        a = get(DbkArticle; headline = "Test article")
        @test_throws Juango.IntegrityError atomic(() -> (a.reporter_id = 30; save!(a)))
        a = get(DbkArticle; headline = "Test article")
        @test_throws Juango.IntegrityError atomic(() -> (a.reporter_proxy_id = 30; save!(a)))
        # test_disable_constraint_checks_context_manager, test_check_constraints
        a = get(DbkArticle; headline = "Test article")
        atomic() do
            a.reporter_id = 30
            constraint_checks_disabled() do
                save!(a)
                e = try check_constraints(; table_names = ["dbk_article"]); nothing catch e; e end
                @test e isa Juango.IntegrityError && occursin("dbk_article", e.msg) && occursin("'30'", e.msg)
                @test check_constraints(; table_names = ["dbk_reporter"]) === nothing    # (another table is fine)
            end
            set_rollback!(true)
        end
        @test get(DbkArticle; id = a.id).reporter_id == r.id
        # test_check_constraints_sql_keywords: a table named "order"
        obj = create(DbkSQLKeywordsModel; reporter = r)
        atomic() do
            obj.reporter_id = 30
            constraint_checks_disabled() do
                save!(obj)
                @test_throws Juango.IntegrityError check_constraints(; table_names = ["order"])
            end
            set_rollback!(true)
        end
    end
end

@testset "django backends: DBConstraintTestCase" begin
    port_block() do
        obj = create(DbkObject)                                                         # test_can_reference_existent
        ref = create(DbkObjectReference; obj = obj)
        @test ref.obj.id == obj.id && get(DbkObjectReference; obj = obj).obj.id == obj.id
        @test !exists(filter(DbkObject; id = 12345))                                    # test_can_reference_non_existent
        ref = create(DbkObjectReference; obj_id = 12345)
        @test get(DbkObjectReference; obj_id = 12345).id == ref.id
        @test_throws Juango.DoesNotExist get(DbkObjectReference; id = ref.id).obj
        @test check_constraints(; table_names = ["dbk_objectreference"]) === nothing     # (no constraint: not checked)
        obj = create(DbkObject)                                                         # test_many_to_many
        add!(obj.related_objects, create(DbkObject))
        @test count(objects(DbkObject)) == 3 && count(obj.related_objects) == 1
        J = Juango.through_model(only(f for f in Juango.modelmeta(DbkObject).m2m if f.name === :related_objects))
        cols = [f.name for f in Juango.modelmeta(J).fields if f.kind === :fk]
        create(J; Symbol(cols[1], :_id) => obj.id, Symbol(cols[2], :_id) => 12345)
        @test count(obj.related_objects) == 1 && count(objects(J)) == 2
    end
end

# --- tests/backends/sqlite/tests.py: OPTIONS (timeout, transaction_mode, init_command; #484) -------------------
# SQLite's own connection to a file: another connection's lock is waited for (5 s by default, as Python's sqlite3),
# so a second process (manage.jl, db_worker) doesn't fail with "database is locked" at once.
IS_POSTGRES || IS_MYSQL || @testset "django backends sqlite: OPTIONS" begin
    f = tempname() * ".sqlite3"
    opts_db(g, path, opts) = override_settings(g; DATABASES = Dict("default" => Juango.settings.DATABASE, "dbkopts" => Dict("URL" => path, "OPTIONS" => opts)))
    pragma(name) = only(values(only(Juango.with_db(() -> Juango.execute("PRAGMA $name"), "dbkopts"))))
    try
        # the default timeout: 5 s
        opts_db(f, Dict()) do
            @test pragma("busy_timeout") == 5000
        end
        @test Juango.SQLiteBackend(f).timeout == 5.0
        override_settings(DATABASES = Dict("default" => Juango.settings.DATABASE, "dbkopts" => f)) do
            @test pragma("busy_timeout") == 5000
        end
        # test_init_command
        opts_db(f, Dict("init_command" => "PRAGMA synchronous=3; PRAGMA cache_size=2000;", "timeout" => 0.3)) do
            @test pragma("synchronous") == 3
            @test pragma("cache_size") == 2000
            @test pragma("busy_timeout") == 300
            # a lock another connection holds is waited for, timeout seconds, before "database is locked"
            Juango.with_db(() -> Juango.execute("CREATE TABLE IF NOT EXISTS dbk_locked (x INTEGER)"), "dbkopts")
            other = Juango.SQLite.DB(f)
            try
                Juango.SQLite.execute(other, "BEGIN IMMEDIATE")
                t0 = time()
                e = try
                    Juango.with_db(() -> Juango.execute("INSERT INTO dbk_locked (x) VALUES (1)"), "dbkopts"); nothing
                catch err
                    err
                end
                @test e !== nothing && occursin("locked", sprint(showerror, e))
                @test time() - t0 >= 0.25
                Juango.SQLite.execute(other, "ROLLBACK")
            finally
                Juango.SQLite.close(other)
            end
            Juango.with_db(() -> Juango.execute("INSERT INTO dbk_locked (x) VALUES (1)"), "dbkopts")
            @test Juango.with_db(() -> Juango.execute("SELECT COUNT(*) AS n FROM dbk_locked")[1][:n], "dbkopts") == 1
        end
        # test_default_transaction_mode
        log_begin() = override_settings(DEBUG = true) do
            Juango.with_db("dbkopts") do
                Juango.reset_queries!()
                atomic(() -> nothing)
                [q.sql for q in Juango.connection_queries()]
            end
        end
        opts_db(f, Dict()) do
            @test log_begin() == ["BEGIN", "COMMIT"]
        end
        # test_valid_transaction_modes
        for mode in ("deferred", "immediate", "exclusive")
            opts_db(f, Dict("transaction_mode" => mode)) do
                @test log_begin() == ["BEGIN $(uppercase(mode))", "COMMIT"]
                # (BEGIN IMMEDIATE isn't a query either, as BEGIN: count_queries gives Django's numbers)
                @test Juango.with_db(() -> last(count_queries(() -> atomic(() -> Juango.execute("SELECT 1")))), "dbkopts") == 1
            end
        end
        # test_invalid_transaction_mode
        opts_db(f, Dict("transaction_mode" => "invalid")) do
            e = try
                Juango.with_db(() -> Juango.execute("SELECT 1"), "dbkopts"); nothing
            catch err
                err
            end
            @test e isa Juango.ImproperlyConfigured &&
                  e.msg == "settings.DATABASES['dbkopts']['OPTIONS']['transaction_mode'] is improperly configured to 'invalid'. " *
                           "Use one of 'DEFERRED', 'EXCLUSIVE', 'IMMEDIATE', or None."
        end
        # an unknown option is refused, and the settings check says so; other backends take none
        @test_throws Juango.ImproperlyConfigured Juango.backend_from_setting(Dict("URL" => f, "OPTIONS" => Dict("nosuch" => 1)))
        @test occursin("unknown option 'nosuch'", Juango.database_setting_issue(Dict("URL" => f, "OPTIONS" => Dict("nosuch" => 1))))
        @test Juango.database_setting_issue(Dict("URL" => f, "OPTIONS" => Dict("timeout" => 20))) === nothing
        @test_throws Juango.ImproperlyConfigured Juango.backend_from_setting(Dict("URL" => "postgresql://u@h/db", "OPTIONS" => Dict("timeout" => 1)))
    finally
        foreach(p -> rm(p; force = true), (f, f * "-wal", f * "-shm"))
    end
end

# --- tests/backends/postgresql/tests.py and tests/backends/mysql/tests.py: OPTIONS (#489) ------------------------
# A Dict setting's OPTIONS for PostgreSQL (isolation_level, assume_role, pool, libpq's parameters) and MySQL/MariaDB
# (isolation_level, init_command, charset, ssl, unix_socket, ...), and a database's own CONN_MAX_AGE and CONN_HEALTH_CHECKS.
@testset "django backends: PostgreSQL and MySQL OPTIONS, per-database CONN_MAX_AGE (#489)" begin
    bfs = Juango.backend_from_setting
    issue = Juango.database_setting_issue
    errmsg(f) = try f(); nothing catch e; e isa Juango.ImproperlyConfigured ? e.msg : rethrow() end
    pgd(opts) = Dict("URL" => "postgresql://u@h/db", "OPTIONS" => opts)
    myd(opts) = Dict("URL" => "mysql://u:p@h:3307/db", "OPTIONS" => opts)
    # PostgreSQL: libpq's parameters pass through; isolation_level and assume_role are Django's
    b = bfs(pgd(Dict("sslmode" => "require", "connect_timeout" => 5, "isolation_level" => "SERIALIZABLE", "assume_role" => "app")))
    @test b isa Juango.PostgresBackend && b.url == "postgresql://u@h/db"
    @test Dict(b.params) == Dict("sslmode" => "require", "connect_timeout" => "5")
    @test b.isolation_level == "serializable" && b.assume_role == "app"
    @test bfs(pgd(Dict("isolation_level" => "repeatable_read"))).isolation_level == "repeatable read"
    @test bfs("postgresql://u@h/db").isolation_level === nothing           # (the server's default: read committed)
    @test bfs(pgd(Dict("server_side_binding" => true, "pool" => Dict("max_size" => 4, "timeout" => 2)))).params == Pair{String,String}[]
    # test_connect_invalid_isolation_level
    @test errmsg(() -> bfs(pgd(Dict("isolation_level" => -1)))) ==
          "Invalid transaction isolation level -1 specified.\nUse one of 'read committed', 'read uncommitted', 'repeatable read', 'serializable', or nothing."
    @test occursin("unknown option 'nosuch' for PostgreSQL", errmsg(() -> bfs(pgd(Dict("nosuch" => 1)))))
    @test occursin("sslmode", errmsg(() -> bfs(pgd(Dict("nosuch" => 1)))))           # (it lists libpq's parameters)
    @test occursin("unknown option 'min_size'", errmsg(() -> bfs(pgd(Dict("pool" => Dict("min_size" => 1))))))
    @test occursin("must be a number > 0", errmsg(() -> bfs(pgd(Dict("pool" => Dict("max_size" => 0))))))
    @test issue(pgd(Dict("sslmode" => "require"))) === nothing
    @test occursin("unknown option 'nosuch'", issue(pgd(Dict("nosuch" => 1))))
    # MySQL: read committed by default (Django's), the setting's own, or the server's (nothing)
    @test bfs("mysql://u@h/db").isolation_level == "read committed"
    @test bfs(myd(Dict("isolation_level" => "REPEATABLE READ"))).isolation_level == "repeatable read"   # test_uppercase_isolation_level
    @test bfs(myd(Dict("isolation_level" => nothing))).isolation_level === nothing
    # test_isolation_level_validation
    @test errmsg(() -> bfs(myd(Dict("isolation_level" => "xxx")))) ==
          "Invalid transaction isolation level 'xxx' specified.\nUse one of 'read committed', 'read uncommitted', 'repeatable read', 'serializable', or None."
    @test occursin("unknown option 'nosuch' for MySQL", errmsg(() -> bfs(myd(Dict("nosuch" => 1)))))
    @test occursin("unknown option 'crl'", errmsg(() -> bfs(myd(Dict("ssl" => Dict("crl" => "x"))))))
    @test occursin("isn't a character set name", errmsg(() -> bfs(myd(Dict("charset" => "utf8; DROP")))))
    # the driver's options: the URL query's, then OPTIONS'
    mb = bfs(Dict("URL" => "mysql://u@h/db?ssl_ca=ca.pem&charset=utf8mb4",
                  "OPTIONS" => Dict("ssl" => Dict("cert" => "c.pem", "key" => "k.pem"), "unix_socket" => "/run/my.sock",
                                    "init_command" => "SET default_storage_engine=INNODB", "connect_timeout" => 3)))
    o = Juango.mysql_options(mb)
    @test o["ssl"] == Dict("ca" => "ca.pem", "cert" => "c.pem", "key" => "k.pem") && o["unix_socket"] == "/run/my.sock"
    @test o["charset"] == "utf8mb4" && o["init_command"] == "SET default_storage_engine=INNODB" && o["connect_timeout"] == 3
    # dbshell uses them too (Django's dbshell tests: test_options_charset, test_can_connect_using_sockets, test_ssl_certificate_is_added)
    @test Juango.dbshell_args(mb)[1] == ["mysql", "--user=u", "--socket=/run/my.sock", "--default-character-set=utf8mb4",
                                         "--ssl-ca=ca.pem", "--ssl-cert=c.pem", "--ssl-key=k.pem", "db"]
    @test Juango.dbshell_args(bfs(myd(Dict("read_default_file" => "/etc/my.cnf"))))[1][1:2] == ["mysql", "--defaults-file=/etc/my.cnf"]
    @test Juango.dbshell_args(bfs(pgd(Dict("sslmode" => "verify-ca", "sslrootcert" => "root.crt", "passfile" => "~/.pgpass")))) ==
          (["psql", "-U", "u", "-h", "h", "db"], Dict("PGSSLMODE" => "verify-ca", "PGSSLROOTCERT" => "root.crt", "PGPASSFILE" => "~/.pgpass"))
    # a database's own CONN_MAX_AGE and CONN_HEALTH_CHECKS (Django's per-database settings), checked
    @test issue(Dict("URL" => ":memory:", "CONN_MAX_AGE" => 0, "CONN_HEALTH_CHECKS" => false)) === nothing
    @test occursin("CONN_MAX_AGE must be", issue(Dict("URL" => ":memory:", "CONN_MAX_AGE" => -1)))
    @test occursin("CONN_HEALTH_CHECKS must be", issue(Dict("URL" => ":memory:", "CONN_HEALTH_CHECKS" => "yes")))
    override_settings(DATABASES = Dict("default" => Juango.settings.DATABASE, "dbkage" => Dict("URL" => ":memory:", "CONN_MAX_AGE" => nothing),
                                       "dbkglobal" => Dict("URL" => ":memory:"))) do
        @test Juango.alias_setting(Juango.db_state("dbkage"), :CONN_MAX_AGE) === nothing     # (kept for ever: not the global 600)
        @test Juango.alias_setting(Juango.db_state("dbkglobal"), :CONN_MAX_AGE) == Juango.settings.CONN_MAX_AGE
        @test Juango.alias_setting(Juango.db_state("dbkglobal"), :CONN_HEALTH_CHECKS) == Juango.settings.CONN_HEALTH_CHECKS
    end
    if IS_POSTGRES || IS_MYSQL
        url = Juango.db_setting_url(Juango.settings.DATABASE)
        opts_db(g, opts; kw...) = override_settings(g; DATABASES = Dict("default" => Juango.settings.DATABASE,
                                                                        "dbkopts" => Dict("URL" => url, "OPTIONS" => opts, kw...)))
        q1(sql) = only(values(only(Juango.with_db(() -> Juango.execute(sql), "dbkopts"))))
        # per-database pooling: the pool's size, and CONN_MAX_AGE = 0 closing each connection after use
        opts_db(Dict("pool" => Dict("max_size" => 3)); CONN_MAX_AGE = 0) do
            q1("SELECT 1 AS x")
            @test Juango.with_db(Juango.pool_status, "dbkopts") == (size = 3, in_use = 0, idle = 0)
        end
        opts_db(Dict("pool" => Dict("max_size" => 3))) do
            q1("SELECT 1 AS x")
            @test Juango.with_db(Juango.pool_status, "dbkopts") == (size = 3, in_use = 0, idle = 1)
        end
    end
    if IS_POSTGRES
        # test_connect_isolation_level
        @test only(values(only(Juango.execute("SHOW transaction_isolation")))) == "read committed"
        opts_db(Dict("isolation_level" => "serializable")) do
            @test q1("SHOW transaction_isolation") == "serializable"
        end
        opts_db(Dict("isolation_level" => "repeatable read", "options" => "-c statement_timeout=1234", "application_name" => "juango_dbk",
                     "client_encoding" => "LATIN2")) do
            @test q1("SHOW transaction_isolation") == "repeatable read"
            @test q1("SHOW statement_timeout") == "1234ms"                  # (added to Juango's own session settings)
            @test q1("SHOW application_name") == "juango_dbk"
            @test q1("SHOW client_encoding") == "UTF8"                      # test_client_encoding_utf8_enforce
            @test q1("SHOW DateStyle") == "ISO, YMD"
        end
        # test_connect_role
        opts_db(Dict("assume_role" => "django_nonexistent_role")) do
            @test_throws "role \"django_nonexistent_role\" does not exist" q1("SELECT 1 AS x")
        end
        opts_db(Dict("assume_role" => only(values(only(Juango.execute("SELECT current_user AS u")))))) do
            @test q1("SELECT 1 AS x") == 1
        end
    end
    if IS_MYSQL
        level() = replace(String(Juango.with_db(() -> Juango.execute("SHOW VARIABLES WHERE variable_name IN ('transaction_isolation', 'tx_isolation')"),
                                                "dbkopts")[1][:Value]), "-" => " ")
        # test_default_isolation_level: read committed
        opts_db(Dict()) do
            @test level() == "READ COMMITTED"
        end
        # test_setting_isolation_level, test_uppercase_isolation_level
        for l in ("repeatable read", "SERIALIZABLE")
            opts_db(Dict("isolation_level" => l)) do
                @test level() == uppercase(l)
            end
        end
        # init_command runs on each new connection, after Juango's own session settings
        opts_db(Dict("init_command" => "SET @dbk_init = 42", "charset" => "utf8mb4")) do
            @test q1("SELECT @dbk_init AS x") == 42
            @test q1("SELECT @@SESSION.sql_mode LIKE '%ANSI_QUOTES%' AS x") == 1
        end
    end
end

# --- tests/schema/tests.py: PostgreSQL's _like indexes (#496) ------------------------------------------------------
# A varchar or text column with db_index or unique gets a second index with the varchar_pattern_ops/text_pattern_ops
# operator class (Django's `_create_like_index_sql`), so LIKE can use an index outside the C locale; other databases
# get none.
@testset "django schema: PostgreSQL _like indexes (#496)" begin
    b = Juango.backend()
    pg = b isa Juango.PostgresBackend
    col(name, kind = :string; kw...) = Juango.Column(name, kind; max_length = kind === :string ? 100 : nothing, kw...)
    tbl(name, cols...; kw...) = Juango.Table(name, "dbl", name, collect(Juango.Column, cols); kw...)
    cname(t, c, s) = Juango.constraint_name(t, c, s)
    # the column's indexes in the database (Django's get_constraints_for_column, without the primary key)
    idxs(t, c) = sort([n for (n, x) in Juango.introspect_constraints(t) if x.columns == [c] && !x.primary_key && x.foreign_key === nothing])
    opclass(n) = [String(r[:opcname]) for r in Juango.execute("SELECT opcname FROM pg_opclass oc JOIN pg_index i ON oc.oid = ANY(i.indclass) " *
                                                               "JOIN pg_class c ON c.oid = i.indexrelid WHERE c.relname = ?", [n])]
    run!(stmts) = foreach(Juango.execute, stmts)
    create!(t) = (s = Juango.create_table_sql(b, t); run!(s[1]); run!(s[2]))
    alter!(t0, t1, c) = (d = String[]; run!(Juango.alter_column_sql(b, t0, t1, c, d)); run!(d))
    drop!(t) = Juango.execute("DROP TABLE IF EXISTS $(Juango.quote_name(b, t))")
    # the SQL: on PostgreSQL only, and not for arrays, citext, or other types
    sql(c) = join(Juango.index_sql(b, "dbl_t", c), "\n")
    @test occursin("_like", sql(col("a"; index = true))) == pg
    @test occursin("_like", sql(col("a", :text; unique = true))) == pg
    pg && @test occursin("(\"a\" varchar_pattern_ops)", sql(col("a"; index = true)))
    pg && @test occursin("(\"a\" text_pattern_ops)", sql(col("a", :text; index = true)))
    @test !occursin("_like", sql(col("a")))                                               # (no index, no _like index)
    @test !occursin("_like", sql(col("a", :int; index = true)))
    @test !occursin("_like", sql(Juango.Column("a", :array; of = :string, max_length = 10, index = true)))
    @test !occursin("_like", sql(Juango.Column("a", :citext; index = true)))
    pg && try
        # test_alter_field_add_index_to_charfield, test_alter_field_add_unique_to_charfield
        a0 = tbl("dbl_author", col("name"))
        create!(a0)
        @test idxs("dbl_author", "name") == []
        a1 = tbl("dbl_author", col("name"; index = true))
        alter!(a0, a1, "name")
        @test idxs("dbl_author", "name") == [cname("dbl_author", "name", "idx"), cname("dbl_author", "name", "like")]
        @test opclass(cname("dbl_author", "name", "like")) == ["varchar_pattern_ops"]
        alter!(a1, a0, "name")
        @test idxs("dbl_author", "name") == []
        a2 = tbl("dbl_author", col("name"; unique = true))
        alter!(a0, a2, "name")
        @test idxs("dbl_author", "name") == [cname("dbl_author", "name", "like"), cname("dbl_author", "name", "uniq")]
        alter!(a2, a0, "name")
        @test idxs("dbl_author", "name") == []
        # test_alter_field_add_index_to_textfield
        n0 = tbl("dbl_note", col("info", :text))
        create!(n0)
        n1 = tbl("dbl_note", col("info", :text; index = true))
        alter!(n0, n1, "info")
        @test idxs("dbl_note", "info") == [cname("dbl_note", "info", "idx"), cname("dbl_note", "info", "like")]
        @test opclass(cname("dbl_note", "info", "like")) == ["text_pattern_ops"]
        alter!(n1, n0, "info")
        @test idxs("dbl_note", "info") == []
        # test_alter_field_add_unique_to_charfield_with_db_index, test_alter_field_swap_unique_and_db_index_with_charfield,
        # test_alter_field_remove_unique_and_db_index_from_charfield (an indexed column made with the table)
        b0 = tbl("dbl_book", col("title"; index = true))
        create!(b0)
        @test idxs("dbl_book", "title") == [cname("dbl_book", "title", "idx"), cname("dbl_book", "title", "like")]
        b1 = tbl("dbl_book", col("title"; index = true, unique = true))
        alter!(b0, b1, "title")
        @test idxs("dbl_book", "title") == [cname("dbl_book", "title", "like"), cname("dbl_book", "title", "uniq")]
        alter!(b1, b0, "title")
        @test idxs("dbl_book", "title") == [cname("dbl_book", "title", "idx"), cname("dbl_book", "title", "like")]
        alter!(b0, tbl("dbl_book", col("title")), "title")
        @test idxs("dbl_book", "title") == []
        # test_indexed_charfield_to_textfield: the _like index follows the type
        s0 = tbl("dbl_simple", col("field1"; max_length = 10, index = true))
        create!(s0)
        s1 = tbl("dbl_simple", col("field1", :text; index = true))
        alter!(s0, s1, "field1")
        @test idxs("dbl_simple", "field1") == [cname("dbl_simple", "field1", "idx"), cname("dbl_simple", "field1", "like")]
        @test opclass(cname("dbl_simple", "field1", "like")) == ["text_pattern_ops"]
        alter!(s1, s0, "field1")
        @test opclass(cname("dbl_simple", "field1", "like")) == ["varchar_pattern_ops"]
        # (and goes when the column stops being text, comes back when it is again)
        s2 = tbl("dbl_simple", col("field1", :int; index = true))
        alter!(s0, tbl("dbl_simple", col("field1", :string; max_length = 10, index = true)), "field1")
        Juango.execute("DELETE FROM dbl_simple")
        alter!(s0, s2, "field1")
        @test idxs("dbl_simple", "field1") == [cname("dbl_simple", "field1", "idx")]
        alter!(s2, s0, "field1")
        @test idxs("dbl_simple", "field1") == [cname("dbl_simple", "field1", "idx"), cname("dbl_simple", "field1", "like")]
        # renaming the column, then the table: the _like index follows under its new name
        s3 = tbl("dbl_simple", col("field2"; max_length = 10, index = true))
        run!(Juango.rename_column_sql(b, s0, s3, "field1", "field2"))
        @test idxs("dbl_simple", "field2") == [cname("dbl_simple", "field2", "idx"), cname("dbl_simple", "field2", "like")]
        s4 = tbl("dbl_simple2", col("field2"; max_length = 10, index = true))
        run!(Juango.rename_table_sql(b, s3, s4))
        @test idxs("dbl_simple2", "field2") == [cname("dbl_simple2", "field2", "idx"), cname("dbl_simple2", "field2", "like")]
        @test !any(startswith("dbl_simple_field"), keys(Juango.introspect_constraints("dbl_simple2")))   # (the primary key keeps its name, as Django's)
        # a varchar primary key of the model's own, as Django's (unique)
        k0 = tbl("dbl_keyed", col("code"; max_length = 20); pk = :composite, pk_columns = ["code"])
        create!(k0)
        @test idxs("dbl_keyed", "code") == [cname("dbl_keyed", "code", "like")]
        # LIKE (startswith) can use it: with the planner kept off sequential scans, the _like index is chosen
        Juango.atomic() do
            Juango.execute("INSERT INTO dbl_simple2 (field2) SELECT 'b' || g FROM generate_series(1, 200) g")
            Juango.execute("SET LOCAL enable_seqscan = off")
            plan = join((only(values(r)) for r in Juango.execute("EXPLAIN SELECT * FROM dbl_simple2 WHERE field2 LIKE 'b1%'")), "\n")
            @test occursin(cname("dbl_simple2", "field2", "like"), plan) || occursin(cname("dbl_simple2", "field2", "idx"), plan) &&
                  only(values(only(Juango.execute("SELECT datcollate AS c FROM pg_database WHERE datname = current_database()")))) in ("C", "POSIX")
            Juango.set_rollback!(true)
        end
    finally
        foreach(drop!, ("dbl_author", "dbl_note", "dbl_book", "dbl_simple", "dbl_simple2", "dbl_keyed"))
    end
end
