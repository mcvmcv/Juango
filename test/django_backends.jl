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
