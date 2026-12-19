# migrations: julia --project=test test/migrations.jl   (JUANGO_TEST_DATABASE picks the database; see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "migrations: inheritance and indexes" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("miginh" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    hastable(t) = Juango.table_exists(Juango.backend(), t)
    try
        @eval @abstract_model struct MiBase
            label = CharField(max_length = 20, default = "")
        end
        @eval @model struct MiShop <: MiBase
            name = CharField(max_length = 20)
            Meta(table = "mi_shop", app_label = "miginh", indexes = [Index(:name, :label; name = "mi_shop_name_label")])
        end
        @eval @model struct MiCafe <: MiShop
            seats = IntegerField(default = 0)
            Meta(table = "mi_cafe", app_label = "miginh")
        end
        @eval @model struct MiProxy <: MiShop
            Meta(proxy = true, app_label = "miginh")
        end
        p1 = only(quiet(() -> makemigrations(app = "miginh", questioner = _ -> false)))
        src = read(p1, String)
        @test occursin("CreateModel(\"mi_cafe\"", src) && occursin("parent = \"mi_shop\"", src)
        @test occursin("Index([\"name\", \"label\"]; name = \"mi_shop_name_label\")", src)
        @test !occursin("MiProxy", src)
        @test findfirst("\"mi_shop\";", src)[1] < findfirst("\"mi_cafe\";", src)[1]
        quiet(() -> migrate())
        c = create(MiCafe; name = "Fidel's", label = "cafe", seats = 20)
        @test get(MiShop; id = c.id).name == "Fidel's" && get(MiCafe; name = "Fidel's").seats == 20
        @test count(objects(MiProxy)) == 1

        Juango.unregister_model!(MiCafe); Juango.unregister_model!(MiProxy); Juango.unregister_model!(MiShop)
        @eval @model struct MiShop2 <: MiBase
            name = CharField(max_length = 20)
            Meta(table = "mi_shop", name = "MiShop", app_label = "miginh", indexes = [Index(:name; name = "mi_shop_name", unique = true)])
        end
        @eval @model struct MiCafe2 <: MiShop2
            seats = IntegerField(default = 0)
            Meta(table = "mi_cafe", name = "MiCafe", app_label = "miginh")
        end
        p2 = only(quiet(() -> makemigrations(app = "miginh", questioner = _ -> false)))
        src = read(p2, String)
        @test occursin("RemoveIndex(\"mi_shop\", \"mi_shop_name_label\")", src)
        @test occursin("AddIndex(\"mi_shop\", Index([\"name\"]; name = \"mi_shop_name\", unique = true))", src)
        quiet(() -> migrate())
        @test_throws IntegrityError create(MiShop2; name = "Fidel's")
        quiet(() -> migrate(app = "miginh", target = "0001"))
        create(MiShop2; name = "Fidel's")                          # unique index gone again
        quiet(() -> migrate(app = "miginh", target = "zero"))
        @test !hastable("mi_cafe") && !hastable("mi_shop")
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "miginh", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations: partial and expression indexes" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migidx" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    mysql = Juango.backend() isa Juango.MySQLBackend
    try
        @eval @model struct MiAcct
            email = CharField(max_length = 50)
            handle = CharField(max_length = 50, default = "")
            active = BooleanField(default = true)
            Meta(table = "mi_acct", app_label = "migidx", indexes = [
                Index(Lower(:email); name = "mi_acct_email_ci", unique = true),
                Index(:handle; name = "mi_acct_handle_active", unique = true, condition = Q(active = true)),
                Index(:handle; name = "mi_acct_handle_inc", include = [:active]),
            ])
        end
        p1 = only(quiet(() -> makemigrations(app = "migidx", questioner = _ -> false)))
        src = read(p1, String)
        @test occursin("expressions = [(\"LOWER\", \"email\")]", src)
        @test occursin("condition = Q(:AND, Any[:active => true], false)", src)
        @test occursin("include = [\"active\"]", src)
        quiet(() -> migrate())
        @test isempty(quiet(() -> makemigrations(app = "migidx", questioner = _ -> false)))   # the migration matches the model
        create(MiAcct; email = "Ann@x.io", handle = "ann")
        create(MiAcct; email = "bob@x.io", handle = "ann", active = false)          # outside the partial index
        if mysql
            create(MiAcct; email = "ANN@x.io", handle = "x")                         # MySQL/MariaDB skip these indexes
        else
            @test_throws IntegrityError create(MiAcct; email = "ANN@x.io", handle = "x")
            @test_throws IntegrityError create(MiAcct; email = "cy@x.io", handle = "ann")
        end
        ix = Index(Lower(:email); name = "n")
        @test ix.expressions == [("LOWER", "email")] && isempty(ix.columns)
        @test_throws ArgumentError Index(Lower(:email))                              # needs a name
        @test Index(:a, Lower(:b); name = "n").expressions == [("", "a"), ("LOWER", "b")]     # (a name among expressions is an F(), as Django's)
        pg = Juango.PostgresBackend
        sqls = Juango.index_spec_sql(Juango.backend(), "t", Index(["a"]; name = "i", opclasses = ["varchar_pattern_ops"], include = ["b"], condition = Q(:AND, Any[:c => 1], false)))
        sql = mysql ? "" : only(sqls)
        if mysql
            @test isempty(sqls)                                                      # no partial indexes
        elseif Juango.backend() isa pg
            @test occursin("varchar_pattern_ops", sql) && occursin("INCLUDE", sql) && occursin("WHERE", sql)
        elseif !mysql
            @test !occursin("varchar_pattern_ops", sql) && !occursin("INCLUDE", sql) && occursin("WHERE \"c\" = 1", sql)
        end
        quiet(() -> migrate(app = "migidx", target = "zero"))
        @test !Juango.table_exists(Juango.backend(), "mi_acct")
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migidx", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations: database comments" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migcom" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    b = Juango.backend()
    col_comment() = b isa Juango.PostgresBackend ?
        only(Juango.execute("SELECT col_description('mi_note'::regclass, (SELECT attnum FROM pg_attribute WHERE attrelid = 'mi_note'::regclass AND attname = 'body')) AS c"))[:c] :
        b isa Juango.MySQLBackend ?
        only(Juango.execute("SELECT COLUMN_COMMENT AS c FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'mi_note' AND COLUMN_NAME = 'body'"))[:c] : nothing
    tab_comment() = b isa Juango.PostgresBackend ? only(Juango.execute("SELECT obj_description('mi_note'::regclass, 'pg_class') AS c"))[:c] :
        b isa Juango.MySQLBackend ?
        only(Juango.execute("SELECT TABLE_COMMENT AS c FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'mi_note'"))[:c] : nothing
    try
        @eval @model struct MiNote
            body = TextField(db_comment = "The note's text")
            Meta(table = "mi_note", app_label = "migcom", db_table_comment = "Notes, one per row")
        end
        src = read(only(quiet(() -> makemigrations(app = "migcom", questioner = _ -> false))), String)
        @test occursin("comment = \"The note's text\"", src) && occursin("comment = \"Notes, one per row\"", src)
        quiet(() -> migrate())
        if !(b isa Juango.SQLiteBackend)
            @test col_comment() == "The note's text" && tab_comment() == "Notes, one per row"
        end
        Juango.unregister_model!(MiNote)
        @eval @model struct MiNote2
            body = TextField(db_comment = "Changed")
            Meta(table = "mi_note", name = "MiNote", app_label = "migcom")
        end
        src = read(only(quiet(() -> makemigrations(app = "migcom", questioner = _ -> false))), String)
        @test occursin("AlterField(\"mi_note\"", src) && occursin("AlterModelTableComment(\"mi_note\", nothing)", src)
        quiet(() -> migrate())
        if !(b isa Juango.SQLiteBackend)
            @test col_comment() == "Changed" && something(tab_comment(), "") == ""
        end
        @test isempty(quiet(() -> makemigrations(app = "migcom", questioner = _ -> false)))
        quiet(() -> migrate(app = "migcom", target = "0001"))
        b isa Juango.SQLiteBackend || @test tab_comment() == "Notes, one per row"
        quiet(() -> migrate(app = "migcom", target = "zero"))
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migcom", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations" begin
    M = Juango.Migrations
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migtest" => dir))
    function capture(f)
        path, io = mktemp()
        r = redirect_stdout(f, io)
        close(io)
        r, read(path, String)
    end
    quiet(f) = first(capture(f))
    no = _ -> false
    b() = Juango.backend()
    cols(t) = Set(Juango.table_columns(b(), t))
    hastable(t) = Juango.table_exists(b(), t)
    writemig(name, code) = write(joinpath(dir, name * ".jl"), "using Juango.Migrations\n" * code)
    try
        # --- 0001: initial ---------------------------------------------------------------
        @eval @model struct MigAuthor
            name = CharField(max_length = 50)
            Meta(table = "mig_author", app_label = "migtest")
        end
        @eval @model struct MigPostV1
            title = CharField(max_length = 100)
            body = TextField(blank = true)
            obsolete = IntegerField(default = 0)
            author = ForeignKey(:MigAuthor, on_delete = :CASCADE)
            Meta(table = "mig_post", app_label = "migtest")
        end
        paths = quiet(() -> makemigrations(app = "migtest", questioner = no))
        @test length(paths) == 1 && basename(paths[1]) == "0001_initial.jl"
        src = read(paths[1], String)
        @test occursin("initial = true", src) && occursin("dependencies = []", src)
        @test findfirst("CreateModel(\"mig_author\"", src)[1] < findfirst("CreateModel(\"mig_post\"", src)[1]
        @test occursin("Column(\"author_id\", :fk; index = true, references = \"mig_author\")", src)
        @test quiet(() -> makemigrations(app = "migtest", questioner = no)) == String[]
        @test occursin("CREATE TABLE $(Juango.qname("mig_post"))", sqlmigrate("migtest", "0001"))
        @test occursin("DROP TABLE", sqlmigrate("migtest", "0001"; backwards = true))

        # runserver's warning (#236): the new migration isn't applied yet
        um = M.unapplied_migrations_message()
        @test um !== nothing && occursin("unapplied migration(s)", um) && occursin("migtest", um) && occursin("manage.jl migrate", um)
        _, out = capture(() -> migrate())
        @test occursin("Applying migtest.0001_initial... OK", out)
        @test M.unapplied_migrations_message() === nothing
        @test cols("mig_post") == Set(["id", "title", "body", "obsolete", "author_id"])
        rows = M.showmigrations(io = devnull)
        @test ("migtest", "0001_initial", true) in rows && ("auth", "0001_initial", true) in rows
        a = create(MigAuthor; name = "Ann")
        create(MigPostV1; title = "Hello", body = "b", author = a)

        # --- 0002: rename, add, alter, remove, create -------------------------------------
        Juango.unregister_model!(MigPostV1)
        @eval @model struct MigPostV2
            headline = CharField(max_length = 100)
            body = CharField(max_length = 500, null = true, blank = true)
            status = CharField(max_length = 1, default = "d")
            author = ForeignKey(:MigAuthor, on_delete = :CASCADE)
            Meta(table = "mig_post", app_label = "migtest")
        end
        @eval @model struct MigTag
            label = CharField(max_length = 20, unique = true)
            post = ForeignKey(:MigPostV2, null = true, on_delete = :SET_NULL)
            Meta(table = "mig_tag", app_label = "migtest")
        end
        _, out = capture(() -> migrate())
        @test occursin("have changes that are not yet reflected in a migration", out)

        ops = M.detect_changes(M.build_graph(), "migtest"; questioner = no)   # no rename: add + remove
        @test any(op -> op isa M.AddField && op.column.name == "headline", ops)
        @test any(op -> op isa M.RemoveField && op.name == "title", ops)

        asked = String[]
        paths = quiet(() -> makemigrations(app = "migtest", questioner = q -> (push!(asked, q); true)))
        @test startswith(basename(paths[1]), "0002_")
        @test any(q -> occursin("mig_post.title renamed to mig_post.headline", q), asked)
        src = read(paths[1], String)
        @test occursin("(\"migtest\", \"0001_initial\")", src) && !occursin("initial = true", src)
        @test occursin("RenameField(\"mig_post\", \"title\", \"headline\")", src)
        @test occursin("AddField(\"mig_post\", Column(\"status\", :string; default = \"d\", max_length = 1))", src)
        @test occursin("AlterField(\"mig_post\", Column(\"body\", :string; null = true, max_length = 500))", src)
        @test occursin("RemoveField(\"mig_post\", \"obsolete\")", src)
        @test occursin("CreateModel(\"mig_tag\"", src)

        quiet(() -> migrate())
        @test cols("mig_post") == Set(["id", "headline", "body", "status", "author_id"])
        r = only(Juango.execute("SELECT \"headline\", \"body\", \"status\" FROM \"mig_post\""))
        @test r[:headline] == "Hello" && r[:body] == "b" && r[:status] == "d"
        create(MigTag; label = "x", post = get(MigPostV2; headline = "Hello"))
        @test_throws IntegrityError create(MigTag; label = "x")
        @test get(MigPostV2; headline = "Hello").author.name == "Ann"

        # #165: the migration linter
        let M = Juango.Migrations, C = Juango.Column
            st = Juango.SchemaState("lt" => Juango.Table("lt", "lint", "Lt", [C("id", :int), C("note", :string; null = true, max_length = 20), C("n", :int)]))
            mig(ops...; kw...) = (m = M.Migration(; operations = collect(ops), kw...); m.app = "lint"; m.name = "0002_x"; m)
            ids(m; b = Juango.backend()) = [w.id for w in M.lint_migration(m, st; backend = b)]
            @test ids(mig(M.AddField("lt", C("req", :string; max_length = 5)))) == ["migrations.W001"]
            @test isempty(ids(mig(M.AddField("lt", C("opt", :string; null = true, max_length = 5)))))
            @test isempty(ids(mig(M.AddField("lt", C("dflt", :int; db_default = 0)))))
            @test ids(mig(M.AddField("lt", C("dflt", :int; default = 0)))) == ["migrations.W001"]   # (#455: no DEFAULT is left in the database)
            @test ids(mig(M.RemoveField("lt", "note"))) == ["migrations.W002"] && ids(mig(M.DeleteModel("lt"))) == ["migrations.W002"]
            @test ids(mig(M.RenameField("lt", "note", "memo"))) == ["migrations.W003"]
            @test "migrations.W004" in ids(mig(M.AlterField("lt", C("n", :string; max_length = 9))))
            @test "migrations.W006" in ids(mig(M.AlterField("lt", C("note", :string; max_length = 20))))
            pgb = Juango.PostgresBackend("postgresql://x@localhost/y")
            @test ids(mig(M.AddIndex("lt", Juango.Index("n"; name = "lt_n"))); b = pgb) == ["migrations.W005"]
            @test isempty(ids(mig(M.AddIndexConcurrently("lt", Juango.Index("n"; name = "lt_n"))); b = pgb))
            @test "migrations.W005" in ids(mig(M.AlterField("lt", C("n", :int; index = true))); b = pgb)
            # a table made in the same migration, an initial migration, and allow-unsafe are fine
            @test isempty(ids(mig(M.CreateModel("nt"; model = "Nt", columns = [C("id", :int)]), M.AddField("nt", C("x", :int)))))
            @test isempty(ids(mig(M.RemoveField("lt", "note"); initial = true)))
            f = tempname() * ".jl"; write(f, "# juango: allow-unsafe\n")
            m = mig(M.RemoveField("lt", "note")); m.path = f
            @test isempty(M.lint_migration(m, st))
            w = only(M.lint_migration(mig(M.RenameField("lt", "note", "memo")), st))
            @test occursin("lt.note", w.msg) && occursin("db_column", w.hint) && occursin("Migration safety", w.hint)
        end

        # #170: after a data write, PostgreSQL gets SET CONSTRAINTS ALL IMMEDIATE before the next ALTER TABLE
        acts = Juango.Migrations.settle_deferred_triggers(Any["ALTER TABLE a ADD x int", "UPDATE a SET x = 1", "ALTER TABLE a ALTER x SET NOT NULL",
                                                             "ALTER TABLE a ADD y int", () -> nothing, "alter table b drop z"])
        @test acts[1:2] == ["ALTER TABLE a ADD x int", "UPDATE a SET x = 1"] &&
              acts[3:5] == ["SET CONSTRAINTS ALL IMMEDIATE", "ALTER TABLE a ALTER x SET NOT NULL", "SET CONSTRAINTS ALL DEFERRED"] &&
              acts[6] == "ALTER TABLE a ADD y int" && acts[8:10] == ["SET CONSTRAINTS ALL IMMEDIATE", "alter table b drop z", "SET CONSTRAINTS ALL DEFERRED"]
        if IS_POSTGRES          # what goes wrong without it, and that it fixes it
            Juango.execute("CREATE TABLE pw_parent (id int PRIMARY KEY)", Any[])
            Juango.execute("CREATE TABLE pw_child (id int, parent_id int REFERENCES pw_parent (id) DEFERRABLE INITIALLY DEFERRED, note text)", Any[])
            try
                @test_throws Juango.DatabaseError atomic() do
                    Juango.execute("INSERT INTO pw_parent VALUES (1)", Any[]); Juango.execute("INSERT INTO pw_child VALUES (1, 1, NULL)", Any[])
                    Juango.execute("ALTER TABLE pw_child ALTER COLUMN note SET DEFAULT 'x'", Any[])
                end
                atomic() do
                    Juango.execute("INSERT INTO pw_parent VALUES (2)", Any[])
                    for a in Juango.Migrations.settle_deferred_triggers(Any["INSERT INTO pw_child VALUES (2, 2, NULL)", "ALTER TABLE pw_child ALTER COLUMN note SET DEFAULT 'x'"])
                        Juango.execute(a, Any[])
                    end
                end
                @test Juango.execute("SELECT count(*) AS n FROM pw_child", Any[])[1][:n] == 1
            finally
                Juango.execute("DROP TABLE pw_child", Any[]); Juango.execute("DROP TABLE pw_parent", Any[])
            end
        end

        # --- backwards and forwards ---------------------------------------------------------
        create(MigPostV2; headline = "No body", body = nothing, author = a)   # NULL, then body becomes NOT NULL again
        _, out = capture(() -> migrate(app = "migtest", target = "0001"))
        @test occursin("Unapplying migtest.0002", out)
        @test cols("mig_post") == Set(["id", "title", "body", "obsolete", "author_id"]) && !hastable("mig_tag")
        rs = Juango.execute("SELECT \"title\", \"body\", \"obsolete\" FROM \"mig_post\" ORDER BY \"id\"")
        @test [r[:title] for r in rs] == ["Hello", "No body"] && [r[:body] for r in rs] == ["b", ""]
        @test all(r -> r[:obsolete] == 0, rs)
        quiet(() -> migrate())
        @test "headline" in cols("mig_post") && hastable("mig_tag")
        create(MigTag; label = "x", post = get(MigPostV2; headline = "Hello"))   # the table was recreated empty

        # --- renaming a table ---------------------------------------------------------------
        Juango.unregister_model!(MigTag)
        @eval @model struct MigLabel
            label = CharField(max_length = 20, unique = true)
            post = ForeignKey(:MigPostV2, null = true, on_delete = :SET_NULL)
            Meta(table = "mig_label", app_label = "migtest")
        end
        paths = quiet(() -> makemigrations(app = "migtest", questioner = _ -> true, name = "label"))
        @test basename(paths[1]) == "0003_label.jl"
        @test occursin("RenameModel(\"mig_tag\", \"mig_label\"; model = \"MigLabel\")", read(paths[1], String))
        quiet(() -> migrate())
        @test hastable("mig_label") && !hastable("mig_tag") && get(MigLabel; label = "x").post.headline == "Hello"

        # --- hand-written data migration ----------------------------------------------------
        global MIG_FLAG = 0
        writemig("0004_data", """
        Migration(
            dependencies = [("migtest", "0003_label")],
            operations = [
                RunSQL("INSERT INTO \\"mig_author\\" (\\"name\\") VALUES ('From SQL')",
                       "DELETE FROM \\"mig_author\\" WHERE \\"name\\" = 'From SQL'"),
                RunJulia(() -> (Main.MIG_FLAG += 1), () -> (Main.MIG_FLAG -= 10)),
            ],
        )
        """)
        quiet(() -> migrate())
        @test exists(filter(MigAuthor; name = "From SQL")) && MIG_FLAG == 1
        quiet(() -> migrate(app = "migtest", target = "0003"))
        @test !exists(filter(MigAuthor; name = "From SQL")) && MIG_FLAG == -9
        quiet(() -> migrate())

        # irreversible: the failed unapply rolls back and stays recorded
        writemig("0005_oneway", """
        Migration(dependencies = [("migtest", "0004_data")],
                  operations = [RunSQL("UPDATE \\"mig_author\\" SET \\"name\\" = \\"name\\"")])
        """)
        quiet(() -> migrate())
        @test_throws M.IrreversibleError quiet(() -> migrate(app = "migtest", target = "0004"))
        @test ("migtest", "0005_oneway") in M.applied_migrations()
        quiet(() -> migrate(app = "migtest", target = "0004", fake = true))
        @test !(("migtest", "0005_oneway") in M.applied_migrations())
        quiet(() -> migrate(fake = true))

        # --- conflicts and merging ----------------------------------------------------------
        writemig("0006_a", "Migration(dependencies = [(\"migtest\", \"0005_oneway\")])")
        writemig("0006_b", "Migration(dependencies = [(\"migtest\", \"0005_oneway\")])")
        @test_throws M.MigrationError quiet(() -> migrate())
        @test_throws M.MigrationError quiet(() -> makemigrations(app = "migtest", questioner = no))
        paths = quiet(() -> makemigrations(app = "migtest", merge = true))
        @test basename(paths[1]) == "0007_merge_0006_0006.jl"
        quiet(() -> migrate())
        @test ("migtest", "0007_merge_0006_0006") in M.applied_migrations()

        # empty migration template
        paths = quiet(() -> makemigrations(app = "migtest", empty = true, name = "custom"))
        @test basename(paths[1]) == "0008_custom.jl" && occursin("# RunSQL(", read(paths[1], String))
        @test M.load_migration(paths[1], "migtest").dependencies == [("migtest", "0007_merge_0006_0006")]
        quiet(() -> migrate())

        # check / dry run write nothing
        @eval @model struct MigExtra
            n = IntegerField(default = 1)
            Meta(table = "mig_extra", app_label = "migtest")
        end
        n_files = length(readdir(dir))
        @test length(quiet(() -> makemigrations(app = "migtest", check = true, questioner = no))) == 1
        @test length(readdir(dir)) == n_files
        Juango.unregister_model!(MigExtra)

        # --- all the way down ---------------------------------------------------------------
        @test_throws M.IrreversibleError quiet(() -> migrate(app = "migtest", target = "zero"))
        quiet(() -> migrate(app = "migtest", target = "0004", fake = true))   # step over the one-way migration
        quiet(() -> migrate(app = "migtest", target = "zero"))
        @test !hastable("mig_post") && !hastable("mig_author") && !hastable("mig_label")
        @test !any(k -> k[1] == "migtest", M.applied_migrations())

        # --- existing tables: the initial migration is faked ---------------------------------
        fakedir = mktempdir()
        configure!(MIGRATION_MODULES = Dict("migtest" => dir, "migfake" => fakedir))
        @eval @model struct MigOld
            note = CharField(max_length = 10)
            Meta(table = "mig_old", app_label = "migfake")
        end
        quiet(() -> Juango.sync_models!([MigOld]))
        quiet(() -> makemigrations(app = "migfake", questioner = no))
        _, out = capture(() -> migrate())
        @test occursin("Applying migfake.0001_initial... FAKED (tables already exist)", out)
        quiet(() -> migrate(app = "migfake", target = "zero"))
        @test !hastable("mig_old")
        Juango.unregister_model!(MigOld)
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app in ("migtest", "migfake"), Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations: many-to-many and unique_together" begin
    M = Juango.Migrations
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migm2m" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    hastable(t) = Juango.table_exists(Juango.backend(), t)
    try
        @eval @model struct MmLabel
            name = CharField(max_length = 20)
            Meta(table = "mm_label", app_label = "migm2m")
        end
        @eval @model struct MmItem
            code = CharField(max_length = 10)
            batch = IntegerField(default = 0)
            labels = ManyToManyField(:MmLabel; blank = true)
            Meta(table = "mm_item", app_label = "migm2m")
        end
        p1 = only(quiet(() -> makemigrations(app = "migm2m", questioner = _ -> false)))
        src = read(p1, String)
        @test occursin("CreateModel(\"mm_item_labels\"", src)
        @test occursin("unique_together = [[\"mmitem_id\", \"mmlabel_id\"]]", src)
        quiet(() -> migrate())
        @test hastable("mm_item_labels")
        it, lb = create(MmItem; code = "a"), create(MmLabel; name = "x")
        add!(it.labels, lb)
        @test_throws IntegrityError Juango.execute("INSERT INTO \"mm_item_labels\" (\"mmitem_id\", \"mmlabel_id\") VALUES (?, ?)", [it.id, lb.id])

        # add a unique_together to a model: AlterUniqueTogether
        Juango.unregister_model!(MmItem)
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).table == "mm_item_labels", Juango.all_models()))
        @eval @model struct MmItem2
            code = CharField(max_length = 10)
            batch = IntegerField(default = 0)
            labels = ManyToManyField(:MmLabel; blank = true)
            Meta(table = "mm_item", name = "MmItem", app_label = "migm2m", unique_together = [(:code, :batch)])
        end
        p2 = only(quiet(() -> makemigrations(app = "migm2m", questioner = _ -> false)))
        @test occursin("AlterUniqueTogether(\"mm_item\", [[\"code\", \"batch\"]])", read(p2, String))
        quiet(() -> migrate())
        create(MmItem2; code = "b", batch = 1)
        @test_throws IntegrityError create(MmItem2; code = "b", batch = 1)
        @test count(get(MmItem2; code = "a").labels) == 1
        quiet(() -> migrate(app = "migm2m", target = "0001"))
        create(MmItem2; code = "c", batch = 1)
        create(MmItem2; code = "c", batch = 1)          # constraint gone again
        quiet(() -> migrate(app = "migm2m", target = "zero"))
        @test !hastable("mm_item_labels") && !hastable("mm_item")
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migm2m", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

# (inheritance migration tests are defined before "database backends")

@testset "apps" begin
    quiet(f) = redirect_stdout(f, devnull)
    IC = Juango.ImproperlyConfigured
    tmp = mktempdir()
    root = quiet(() -> startapp("shop"; dir = tmp))
    @test isfile(joinpath(root, "Shop.jl")) && isfile(joinpath(root, "templates", "shop", "index.html")) &&
          isdir(joinpath(root, "migrations")) && isdir(joinpath(root, "static", "shop"))
    @test_throws CommandError quiet(() -> startapp("Bad-Name"; dir = tmp))
    write(joinpath(root, "models.jl"), "@model struct Product\n    name = CharField(max_length = 50)\nend\n")
    write(joinpath(root, "static", "shop", "app.css"), "body{}")
    mkpath(joinpath(root, "locale", "de", "LC_MESSAGES"))
    write(joinpath(root, "locale", "de", "LC_MESSAGES", "juango.po"), "msgid \"Shop hello\"\nmsgstr \"Hallo Laden\"\n")
    include(joinpath(root, "Shop.jl"))
    Shop = Main.Shop
    Product = Shop.Product
    calls = Ref(0)
    Shop.APP.ready = () -> (calls[] += 1)
    old_apps, old_urls = settings.INSTALLED_APPS, settings.ROOT_URLCONF
    try
        configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), [Shop.APP]),
                   ROOT_URLCONF = vcat(old_urls, [path("shop/", include_urls(Shop.APP))]))
        configure!(DEBUG = true)
        @test calls[] == 1                                              # ready runs once
        @test is_installed("shop") && is_installed(Shop) && get_app("shop") === Shop.APP && !is_installed("nope")
        @test is_installed("juango.admin") && get_app("auth") === Juango.AUTH_APP

        # models belong to the app that defines them
        @test model_label(Product) == "shop.Product" && get_model("shop.product") === Product && app_models("shop") == [Product]
        @test model_label(User) == "auth.User" && get_model("auth.user") === User && model_label(Juango.SessionRecord) == "sessions.SessionRecord"
        @test_throws IC get_model("shop.Nope")
        @test Juango.Migrations.migration_dir("shop") == joinpath(root, "migrations") && "shop" in Juango.Migrations.known_apps()
        p = only(quiet(() -> makemigrations(; app = "shop")))
        @test p == joinpath(root, "migrations", "0001_initial.jl") && occursin("CreateModel", read(p, String))
        @test isempty(quiet(() -> Juango.execute_from_command_line(["makemigrations", "shop"])))     # nothing new
        quiet(() -> Juango.sync_models!([Product]))
        @test get_for_model(Product).app_label == "shop"

        # templates, URLs, static files and translations from the app's folder
        c = Client()
        r = get(c, "/shop/")
        @test r.status == 200 && occursin("<h1>Shop</h1>", text(r)) && reverse_url("shop:index") == "/shop/"
        r = get(c, "/static/shop/app.css")
        @test r.status == 200 && text(r) == "body{}"
        @test joinpath(root, "static") in static_dirs()
        @test with_language(() -> gettext("Shop hello"), "de") == "Hallo Laden"
        sroot = mktempdir()
        configure!(STATIC_ROOT = sroot)
        @test collectstatic() >= 1 && read(joinpath(sroot, "shop", "app.css"), String) == "body{}"
        configure!(APP_DIRS = false)
        @test !(joinpath(root, "templates") in Juango.template_dirs()) && !(joinpath(root, "static") in static_dirs())
        configure!(APP_DIRS = true)

        # management commands from apps
        Shop.APP.commands["shophello"] = ("Say hi", args -> "hi " * join(args, " "))
        @test Juango.execute_from_command_line(["shophello", "there"]) == "hi there"
        helptext = mktemp() do path, io
            redirect_stdout(() -> Juango.execute_from_command_line(["help"]), io); flush(io); read(path, String)
        end
        @test occursin("shophello", helptext)
        # (check shop: nothing about this app's models, whatever other test files' models in this process have, #411)
        checkout = IOBuffer()
        call_command("check", "shop", "--tag", "models"; stdout = checkout)
        @test String(take!(checkout)) == "System check identified no issues (0 silenced).\n"

        # leaving built-in apps out
        configure!(INSTALLED_APPS = ["juango.auth", "juango.contenttypes", Shop])
        @test_throws IC Admin.urls()
        cmds = Juango.all_commands()
        @test !haskey(cmds, "clearsessions") && haskey(cmds, "createsuperuser") && haskey(cmds, "shophello")
        @test any(i -> occursin("SessionMiddleware", i), Juango.app_issues())
        configure!(INSTALLED_APPS = ["juango.admin", "juango.contenttypes", "juango.sessions", "juango.messages"])
        @test any(i -> occursin("requires 'auth'", i), Juango.app_issues())
        @test_throws IC Juango.auth_urls()
        @test !haskey(Juango.all_commands(), "createsuperuser")
        @test_throws IC configure!(INSTALLED_APPS = ["nope"])
        @test_throws IC configure!(INSTALLED_APPS = [Shop.APP, "shop"])
        @test_throws IC App("not valid")
    finally
        configure!(INSTALLED_APPS = old_apps, ROOT_URLCONF = old_urls, STATIC_ROOT = "", APP_DIRS = true)
        table = Juango.modelmeta(Product).table
        Juango.unregister_model!(Product)
        Juango.execute("DROP TABLE IF EXISTS " * Juango.qname(table))
    end
    @test !is_installed("shop") && haskey(Juango.all_commands(), "clearsessions")
end

@testset "startproject" begin
    dir = mktempdir()
    root = redirect_stdout(devnull) do
        startproject("mysite"; dir = dir, develop = false)
    end
    @test isfile(joinpath(root, "manage.jl")) && isfile(joinpath(root, "templates", "home.html"))
    @test occursin("@eval using Revise", read(joinpath(root, "manage.jl"), String))                    # (#142)
    st = read(joinpath(root, "settings.jl"), String)
    @test occursin("using Juango.Environ", st) && occursin("env_db(", st) && occursin(".env", read(joinpath(root, ".gitignore"), String))
    # the committed key is a development one, used only with DEBUG on (#267)
    @test occursin(r"debug \? env\(\"SECRET_KEY\"; default = \"juango-insecure-.{50}\"\) : env\(\"SECRET_KEY\"\)", st)
    @test occursin("Juango.project_include(joinpath(BASE_DIR, \"views.jl\"))", read(joinpath(root, "project.jl"), String))
end

@testset "db_collation (#146)" begin
    b = Juango.backend()
    name = IS_POSTGRES ? "C" : IS_MYSQL ? "utf8mb4_bin" : "NOCASE"
    c = Juango.Column("code", :string; max_length = 20, collation = name)
    sql = Juango.column_sql(b, c)
    @test occursin(IS_POSTGRES ? "COLLATE \"C\"" : "COLLATE $name", sql)
    @test occursin("collation = \"$name\"", Juango.Migrations.column_code(c))
    @test Juango.column_state(Juango.Field(:char; max_length = 20, db_collation = name) |> f -> (f.name = :code; f)).collation == name
    @test_throws ArgumentError Juango.Column("x", :string; collation = "bad name; DROP")
    # the column really has it: create a table, compare
    t = Juango.qname("coll146")
    Juango.execute("CREATE TABLE $t (" * Juango.column_sql(b, Juango.Column("id", :int)) * ", " * sql * ")")
    try
        Juango.execute("INSERT INTO $t (" * Juango.qname("id") * ", " * Juango.qname("code") * ") VALUES (1, 'abc')")
        n = Juango.execute("SELECT COUNT(*) AS n FROM $t WHERE " * Juango.qname("code") * " = 'ABC'")[1][:n]
        @test n == (IS_POSTGRES || IS_MYSQL ? 0 : 1)              # NOCASE on SQLite; C and utf8mb4_bin are case-sensitive
    finally
        Juango.execute("DROP TABLE $t")
    end
end

# runserver's reloading (#142), with stand-ins for Revise.jl
module FakeRevise142
const revision_queue = Set{Any}()
const revised = Ref(0)
revise() = (revised[] += 1; empty!(revision_queue); nothing)
end
module BrokenRevise142
const revision_queue = Set{Any}([1])
revise() = error("invalid redefinition of constant Main.Post")
end

@testset "runserver reloads changed code with Revise (#142)" begin
    R = FakeRevise142
    hooked = Ref(0)
    hook = () -> (hooked[] += 1)
    old_reload = Juango.RELOAD[]
    try
        Juango.on_reload!(hook)
        Juango.RELOAD[] = true
        @test !Juango.reload_if_changed(R) && R.revised[] == 0            # nothing changed: nothing done
        push!(R.revision_queue, "views.jl")
        @test Juango.reload_if_changed(R) && R.revised[] == 1 && hooked[] == 1
        @test !Juango.reload_if_changed(R)
        @test_logs (:warn, r"Restart the server") Juango.reload_if_changed(BrokenRevise142)
        Juango.RELOAD[] = false
        push!(R.revision_queue, "x")
        @test !Juango.reload_if_changed(R) && R.revised[] == 1           # off: not even looked at
        dir = mktempdir()
        f = joinpath(dir, "p142.jl"); write(f, "const P142 = 42")
        Juango.project_include(f)                                        # without Revise, a plain include
        @test Main.P142 == 42
    finally
        Juango.RELOAD[] = old_reload
        filter!(h -> h !== hook, Juango.RELOAD_HOOKS)
    end
end

@testset "constraints: CheckConstraint and UniqueConstraint" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migcons" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    partial = Juango.supports_partial_indexes(Juango.backend())
    functional = Juango.supports_expression_indexes(Juango.backend())
    try
        @eval @model struct CnBooking
            room = CharField(max_length = 10)
            start = DateField()
            stop = DateField()
            cancelled = BooleanField(default = false)
            code = CharField(max_length = 10, default = "")
            Meta(table = "cn_booking", app_label = "migcons", constraints = [
                CheckConstraint(condition = Q(stop__gte = F(:start)), name = "cn_stop_after_start"),
                CheckConstraint(condition = Q(room__ne = "") & !Q(room__startswith = "x"), name = "cn_room",
                                violation_error_message = "Bad room."),
                UniqueConstraint(fields = [:room, :start], condition = Q(cancelled = false), name = "cn_one_per_day"),
                UniqueConstraint(Lower(:code); name = "cn_code_ci", condition = Q(code__ne = "")),
            ])
        end
        p1 = only(quiet(() -> makemigrations(app = "migcons", questioner = _ -> false)))
        src = read(p1, String)
        @test occursin("ConstraintSpec(:check, \"cn_stop_after_start\"; condition = Q(:AND, Any[:stop__gte => F(\"start\")], false))", src)
        @test occursin("ConstraintSpec(:unique, \"cn_one_per_day\"; columns = [\"room\", \"start\"], condition = Q(:AND, Any[:cancelled => false], false))", src)
        @test occursin("expressions = [(\"LOWER\", \"code\")]", src)
        @test quiet(() -> makemigrations(app = "migcons", questioner = _ -> false)) == String[]   # no changes
        quiet(() -> migrate())

        d(x) = Date(2024, 5, x)
        b1 = create(CnBooking; room = "A", start = d(1), stop = d(3), code = "Ab1")
        # the database enforces them
        @test_throws IntegrityError create(CnBooking; room = "B", start = d(5), stop = d(4))
        @test_throws IntegrityError create(CnBooking; room = "", start = d(5), stop = d(6))
        @test_throws IntegrityError create(CnBooking; room = "x1", start = d(5), stop = d(6))
        create(CnBooking; room = "A", start = d(1), stop = d(2), cancelled = true)        # cancelled ones don't count
        create(CnBooking; room = "C", start = d(1), stop = d(2))
        partial && @test_throws IntegrityError create(CnBooking; room = "A", start = d(1), stop = d(2))
        functional && @test_throws IntegrityError create(CnBooking; room = "D", start = d(1), stop = d(2), code = "AB1")

        # full_clean reports them before saving
        allerrs(o) = get(model_errors(o), :__all__, String[])
        @test isempty(allerrs(CnBooking(; room = "E", start = d(1), stop = d(1))))
        @test allerrs(CnBooking(; room = "E", start = d(2), stop = d(1))) == ["Constraint “cn_stop_after_start” is violated."]
        @test allerrs(CnBooking(; room = "x2", start = d(1), stop = d(1))) == ["Bad room."]
        @test allerrs(CnBooking(; room = "A", start = d(1), stop = d(9))) == ["Constraint “cn_one_per_day” is violated."]
        @test isempty(allerrs(CnBooking(; room = "A", start = d(1), stop = d(9), cancelled = true)))
        @test isempty(allerrs(b1))                                                   # itself doesn't clash
        @test allerrs(CnBooking(; room = "F", start = d(1), stop = d(2), code = "aB1")) == ["Constraint “cn_code_ci” is violated."]
        @test isempty(allerrs(CnBooking(; room = "F", start = d(1), stop = d(2))))   # code "" is outside the condition
        @test !haskey(model_errors(CnBooking(; room = "E", start = d(2), stop = d(1)); exclude = [:stop]), :__all__)

        # model forms too
        mf = ModelForm(CnBooking; data = Dict("room" => "A", "start" => "2024-05-01", "stop" => "2024-05-04", "code" => "q1"))
        @test !is_valid(mf) && Juango.non_field_errors(mf) == ["Constraint “cn_one_per_day” is violated."]
        mf = ModelForm(CnBooking; data = Dict("room" => "G", "start" => "2024-05-03", "stop" => "2024-05-01", "code" => "q2"))
        @test !is_valid(mf) && Juango.non_field_errors(mf) == ["Constraint “cn_stop_after_start” is violated."]
        mf = ModelForm(CnBooking; data = Dict("room" => "A", "start" => "2024-05-01", "stop" => "2024-05-05", "code" => "zz"),
                       instance = b1)
        @test is_valid(mf)

        # changing the constraints makes a migration that drops and adds them
        Juango.unregister_model!(CnBooking)
        @eval @model struct CnBooking2
            room = CharField(max_length = 10)
            start = DateField()
            stop = DateField()
            cancelled = BooleanField(default = false)
            code = CharField(max_length = 10, default = "")
            Meta(table = "cn_booking", name = "CnBooking", app_label = "migcons", constraints = [
                CheckConstraint(condition = Q(stop__gt = F(:start)) | Q(cancelled = true), name = "cn_stop_after_start"),
                UniqueConstraint(fields = [:room, :start], condition = Q(cancelled = false), name = "cn_one_per_day"),
            ])
        end
        # rows that break the stricter check would stop the migration; cancel them first
        update!(filter(CnBooking2; stop = d(1)); cancelled = true)
        update!(filter(base_objects(CnBooking2); start = d(1), stop = d(2), cancelled = false); stop = d(3))
        p2 = only(quiet(() -> makemigrations(app = "migcons", questioner = _ -> false)))
        src = read(p2, String)
        @test occursin("RemoveConstraint(\"cn_booking\", \"cn_stop_after_start\")", src) && occursin("RemoveConstraint(\"cn_booking\", \"cn_room\")", src)
        @test occursin("AddConstraint(\"cn_booking\", ConstraintSpec(:check, \"cn_stop_after_start\"; condition = Q(:OR, Any[Q(:AND, Any[:stop__gt => F(\"start\")], false), Q(:AND, Any[:cancelled => true], false)], false)))", src)
        quiet(() -> migrate())
        @test count(objects(CnBooking2)) == 3
        @test_throws IntegrityError create(CnBooking2; room = "H", start = d(5), stop = d(5))
        create(CnBooking2; room = "H", start = d(5), stop = d(5), cancelled = true)
        create(CnBooking2; room = "", start = d(6), stop = d(7))                 # cn_room is gone
        functional && create(CnBooking2; room = "I", start = d(6), stop = d(7), code = "AB1")
        # and back
        Juango.execute("DELETE FROM " * Juango.qname("cn_booking") * " WHERE " * Juango.qname("room") * " IN ('', 'H', 'I')")
        quiet(() -> migrate(app = "migcons", target = "0001"))
        @test_throws IntegrityError create(CnBooking2; room = "", start = d(6), stop = d(7))
        quiet(() -> migrate(app = "migcons", target = "zero"))
        @test !Juango.table_exists(Juango.backend(), "cn_booking")

        # bad definitions
        @test_throws ArgumentError UniqueConstraint(name = "none")
        @test_throws ArgumentError UniqueConstraint(42; name = "len")         # (any expression, #232; not a number)
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migcons", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "db_default and GeneratedField" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("miggen" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    persist = IS_POSTGRES          # PostgreSQL only has stored generated columns; elsewhere try virtual ones
    try
        @eval @model struct GfItem
            price = FloatField()
            qty = IntegerField(default = 1)
            label = CharField(max_length = 20, db_default = "none")
            stamp = DateTimeField(db_default = Now())
            total = GeneratedField(expression = F(:price) * F(:qty), output_field = FloatField())
            shout = GeneratedField(expression = Upper(:label), output_field = CharField(max_length = 20), db_persist = $persist)
            Meta(table = "gf_item", app_label = "miggen")
        end
        p1 = only(quiet(() -> makemigrations(app = "miggen", questioner = _ -> false)))
        src = read(p1, String)
        @test occursin("Column(\"total\", :float; null = true, generated = (CombinedExpression(\"*\", F(\"price\"), F(\"qty\")), true))", src)
        @test occursin("db_default = \"none\"", src) && occursin("db_default = Juango.SQLDefault(\"CURRENT_TIMESTAMP\")", src)
        @test occursin("Column(\"qty\", :int; default = 1)", src)        # (a default stays the code's: no db_default, #455)
        @test quiet(() -> makemigrations(app = "miggen", questioner = _ -> false)) == String[]
        quiet(() -> migrate())

        o = GfItem(; price = 2.5, qty = 4)
        @test o.label === DB_DEFAULT && o.total === nothing
        @test !haskey(model_errors(o), :label)
        save!(o)
        @test o.total == 10.0 && o.label == "none" && o.shout == "NONE" && o.stamp !== nothing
        o.qty = 2; o.label = "big"; save!(o)
        @test o.total == 5.0 && o.shout == "BIG"
        update!(filter(GfItem; id = o.id); qty = 3)
        @test refresh!(o).total == 7.5
        @test get(GfItem; id = o.id).total == 7.5
        @test !(:total in [f.name for f in ModelForm(GfItem).fields]) && :label in [f.name for f in ModelForm(GfItem).fields]
        o2 = create(GfItem; price = 1.0, label = "given")
        @test o2.label == "given" && o2.total == 1.0
        if !occursin("SQLite", Juango.vendor(Juango.backend()))
            items = bulk_create([GfItem(; price = 3.0), GfItem(; price = 4.0, label = "set")])
            @test sort(values_list(filter(GfItem; price__gte = 3), :label; flat = true)) == ["none", "set"]
        end
        @test_throws ArgumentError bulk_update([o], [:total])

        # changing the expression changes the column
        Juango.unregister_model!(GfItem)
        @eval @model struct GfItem2
            price = FloatField()
            qty = IntegerField(default = 1)
            label = CharField(max_length = 20, db_default = "none")
            stamp = DateTimeField(db_default = Now())
            total = GeneratedField(expression = F(:price) * F(:qty) + 1, output_field = FloatField())
            shout = GeneratedField(expression = Upper(:label), output_field = CharField(max_length = 20), db_persist = $persist)
            added = DateTimeField(db_default = Now())          # (#340: a non-constant default added to a table with rows)
            Meta(table = "gf_item", name = "GfItem", app_label = "miggen")
        end
        p2 = only(quiet(() -> makemigrations(app = "miggen", questioner = _ -> false)))
        @test occursin("AlterField(\"gf_item\", Column(\"total\"", read(p2, String))
        quiet(() -> migrate())
        @test get(GfItem2; id = o.id).total == 8.5 && get(GfItem2; id = o.id).added !== nothing
        quiet(() -> migrate(app = "miggen", target = "0001"))
        @test get(GfItem2; id = o.id).total == 7.5
        quiet(() -> migrate(app = "miggen", target = "zero"))
        @test !Juango.table_exists(Juango.backend(), "gf_item")
        @test_throws ArgumentError Juango.column_state(Juango.Field(:int; db_default = Lower(:x)))
        # (#344) PostgreSQL: a positive integer's CHECK is found by its column after a rename, and dropped
        if IS_POSTGRES
            Juango.execute("CREATE TABLE t344 (qty integer CHECK (qty >= 0))")
            Juango.execute("ALTER TABLE t344 RENAME COLUMN qty TO amount")
            Juango.execute(Juango.drop_positive_check_sql(Juango.backend(), "t344", "amount", "\"t344_amount_check\""))
            Juango.execute("INSERT INTO t344 (amount) VALUES (-1)")
            @test Juango.execute("SELECT count(*) AS n FROM t344")[1][:n] == 1
            Juango.execute("DROP TABLE t344")
        end
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "miggen", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "#460: sync_models! drops the temporary default; remove_stale_defaults" begin
    quiet(f) = redirect_stdout(f, devnull)
    b = Juango.backend()
    drop(t) = Juango.table_exists(b, t) && Juango.execute("DROP TABLE $(Juango.quote_name(b, t))")
    try
        # an app without migrations: a column added to a table with rows fills them through a temporary default,
        # which goes again (as a migration's AddField; SQLite keeps it, #469)
        @eval @model struct Q460Synced
            name = CharField(max_length = 20)
            Meta(table = "q460_synced", app_label = "q460sync")
        end
        quiet(() -> Juango.sync_models!([Q460Synced]))
        Juango.execute("INSERT INTO q460_synced (name) VALUES ('a')")
        Juango.unregister_model!(Q460Synced)
        @eval @model struct Q460Synced2
            name = CharField(max_length = 20)
            qty = IntegerField(default = 3)
            Meta(table = "q460_synced", name = "Q460Synced", app_label = "q460sync")
        end
        # (on SQLite a column the model no longer has, and a trigger, which a remade table would lose, stay)
        sqlite = b isa Juango.SQLiteBackend
        sqlite && Juango.execute("ALTER TABLE q460_synced ADD COLUMN legacy TEXT DEFAULT 'old'")
        sqlite && Juango.execute("CREATE TRIGGER q460_synced_trg AFTER INSERT ON q460_synced BEGIN UPDATE q460_synced SET legacy = 'trg' WHERE id = NEW.id; END")
        quiet(() -> Juango.sync_models!([Q460Synced2]))
        @test only(Juango.execute("SELECT qty FROM q460_synced"))[:qty] == 3
        sqlite || @test !haskey(Juango.introspect_column_defaults("q460_synced"), "qty")
        # (a column with no default and not blank: the type's zero value, as sync_models! always gave)
        Juango.unregister_model!(Q460Synced2)
        @eval @model struct Q460Synced3
            name = CharField(max_length = 20)
            qty = IntegerField(default = 3)
            rank = IntegerField()
            Meta(table = "q460_synced", name = "Q460Synced", app_label = "q460sync")
        end
        quiet(() -> Juango.sync_models!([Q460Synced3]))
        @test only(Juango.execute("SELECT rank FROM q460_synced"))[:rank] == 0
        sqlite || @test !haskey(Juango.introspect_column_defaults("q460_synced"), "rank")
        if sqlite
            @test Juango.introspect_column_defaults("q460_synced")["legacy"] == "'old'"
            Juango.execute("INSERT INTO q460_synced (name, qty, rank) VALUES ('b', 1, 1)")
            @test only(Juango.execute("SELECT legacy FROM q460_synced WHERE name = 'b'"))[:legacy] == "trg"
            @test [r[:integrity_check] for r in Juango.execute("PRAGMA integrity_check")] == ["ok"]
        end
        # remove_stale_defaults: a DEFAULT older Juango wrote for a field's default goes; a db_default stays
        drop("q460_synced")
        @eval @model struct Q460Stale
            name = CharField(max_length = 20, db_default = "anon")
            qty = IntegerField(default = 5)
            Meta(table = "q460_stale", app_label = "q460sync")
        end
        t = Juango.table_state(Q460Stale)
        old = copy(t); old.columns = [c.name == "qty" ? Juango.with_column(c; default = nothing, db_default = 5) : c for c in t.columns]
        foreach(Juango.execute, first(Juango.create_table_sql(b, old)))
        Juango.execute("INSERT INTO q460_stale (qty) VALUES (1)")
        @test haskey(Juango.introspect_column_defaults("q460_stale"), "qty")
        # (#469: SQLite makes the table again from its stored definition: a column its model doesn't know, an index and
        # a trigger made by hand, and the AUTOINCREMENT counter stay)
        if sqlite
            Juango.execute("ALTER TABLE q460_stale ADD COLUMN legacy TEXT DEFAULT 'it''s, (old)' CHECK (legacy <> 'bad')")
            Juango.execute("CREATE INDEX q460_stale_legacy ON q460_stale (legacy)")
            Juango.execute("CREATE TRIGGER q460_stale_trg AFTER INSERT ON q460_stale BEGIN UPDATE q460_stale SET legacy = 'trg' WHERE id = NEW.id; END")
            Juango.execute("INSERT INTO q460_stale (qty) VALUES (2)")
            Juango.execute("DELETE FROM q460_stale WHERE qty = 2")
        end
        stmts = Juango.remove_stale_defaults(; models = [Q460Stale], dry_run = true, verbose = false)
        @test !isempty(stmts) && haskey(Juango.introspect_column_defaults("q460_stale"), "qty")
        @test Juango.remove_stale_defaults(; models = [Q460Stale], verbose = false) == stmts
        d = Juango.introspect_column_defaults("q460_stale")
        @test !haskey(d, "qty") && haskey(d, "name")
        @test only(Juango.execute("SELECT name, qty FROM q460_stale"))[:qty] == 1
        if sqlite
            @test d["legacy"] == "'it''s, (old)'"
            @test only(Juango.execute("SELECT legacy FROM q460_stale"))[:legacy] == "it's, (old)"
            Juango.execute("INSERT INTO q460_stale (qty) VALUES (3)")
            r = only(Juango.execute("SELECT id, legacy FROM q460_stale WHERE qty = 3"))
            @test r[:legacy] == "trg" && r[:id] == 3                # (the trigger; id 2 isn't used again)
            @test "q460_stale_legacy" in [string(x[:name]) for x in Juango.execute("PRAGMA index_list(q460_stale)")]
            @test_throws Exception Juango.execute("UPDATE q460_stale SET legacy = 'bad'")
            @test [x[:integrity_check] for x in Juango.execute("PRAGMA integrity_check")] == ["ok"]
            Juango.execute("DELETE FROM q460_stale WHERE qty = 3")
        end
        @test isempty(Juango.remove_stale_defaults(; models = [Q460Stale], verbose = false))
        # (the stored definition's parts, and a DEFAULT taken out of a column's: any literal, a keyword, an expression)
        @test Juango.sqlite_table_parts("CREATE TABLE \"t\" (\"a\" INT DEFAULT (1 + 2), \"b,c\" TEXT DEFAULT 'x,)', CHECK (a > 0)) WITHOUT ROWID") ==
              (["\"a\" INT DEFAULT (1 + 2)", "\"b,c\" TEXT DEFAULT 'x,)'", "CHECK (a > 0)"], " WITHOUT ROWID")
        @test Juango.sqlite_table_parts("CREATE TABLE t (a INT -- note\n)") === nothing
        @test Juango.sqlite_item_column("\"we\"\"ird\" TEXT") == "we\"ird" && Juango.sqlite_item_column("[x] INT") == "x"
        @test Juango.sqlite_item_column("legacy TEXT") == "legacy" && Juango.sqlite_item_column("CONSTRAINT c CHECK (x)") === nothing
        strip_d = Juango.sqlite_strip_default
        @test strip_d("\"a\" INTEGER NOT NULL DEFAULT 5 CHECK (\"a\" >= 0)") == "\"a\" INTEGER NOT NULL CHECK (\"a\" >= 0)"
        @test strip_d("\"a\" REAL DEFAULT -1.5e-3") == "\"a\" REAL" && strip_d("\"a\" TEXT default 'it''s DEFAULT' NOT NULL") == "\"a\" TEXT NOT NULL"
        @test strip_d("\"a\" BLOB DEFAULT X'00ff'") == "\"a\" BLOB" && strip_d("\"a\" TEXT DEFAULT CURRENT_TIMESTAMP") == "\"a\" TEXT"
        @test strip_d("\"a\" TEXT DEFAULT (lower('A')) NOT NULL") == "\"a\" TEXT NOT NULL"
        @test strip_d("\"default_x\" TEXT NOT NULL") === nothing && strip_d("defaulted TEXT") === nothing
        # the command (a dry run: what it would do, over every model's table)
        @test Juango.call_command("remove_stale_defaults", "--dry-run"; stdout = IOBuffer()) === nothing
        # --database (#465): another database's tables, not the current one's
        f = tempname() * ".sqlite3"
        try
            override_settings(DATABASES = Dict("default" => Juango.settings.DATABASE, "q465" => f)) do
                make_old() = Juango.with_db(() -> foreach(Juango.execute, first(Juango.create_table_sql(Juango.backend(), old))), "q465")
                make_old()
                Juango.can_alter_table(b) && Juango.execute("ALTER TABLE q460_stale ALTER COLUMN qty SET DEFAULT 5")
                stmts = Juango.remove_stale_defaults(; models = [Q460Stale], database = "q465", verbose = false)
                @test !isempty(stmts)
                @test Juango.with_db(() -> !haskey(Juango.introspect_column_defaults("q460_stale"), "qty"), "q465")
                @test haskey(Juango.introspect_column_defaults("q460_stale"), "qty") == Juango.can_alter_table(b)
                Juango.with_db(() -> Juango.execute("DROP TABLE q460_stale"), "q465")
                make_old()
                out = IOBuffer()
                Juango.call_command("remove_stale_defaults", "--dry-run", "--database", "q465"; stdout = out)
                @test occursin("q460_stale", String(take!(out)))
                @test Juango.with_db(() -> haskey(Juango.introspect_column_defaults("q460_stale"), "qty"), "q465")     # (a dry run)
                @test_throws Exception Juango.call_command("remove_stale_defaults", "--database", "nosuchdb"; stdout = IOBuffer())
            end
        finally
            rm(f; force = true)
        end
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "q460sync", Juango.all_models()))
        drop("q460_synced"); drop("q460_stale")
    end
end

@testset "#465: MySQL 8 writes a JSON, TEXT or BLOB column's DEFAULT as an expression, MariaDB as a literal" begin
    # (the SQL only: the servers' versions as their connections would say, no connection)
    my8, maria, my57 = (Juango.MySQLBackend("mysql://q465-$n/x") for n in ("mysql8", "mariadb", "mysql57"))
    Juango.MYSQL_VERSION[my8.url] = "8.0.36"
    Juango.MYSQL_VERSION[maria.url] = "11.8.2-MariaDB-ubu2404"
    Juango.MYSQL_VERSION[my57.url] = "5.7.44-log"
    try
        @test Juango.mysql_version_tuple(my8) == (8, 0, 36) && Juango.mysql_version_tuple(maria) == (11, 8, 2)
        j = Juango.Column("info", :json; db_default = Dict("a" => 1))
        @test endswith(Juango.column_sql(my8, j), "`info` JSON NOT NULL DEFAULT ('{\"a\":1}')")
        @test endswith(Juango.column_sql(maria, j), "`info` JSON NOT NULL DEFAULT '{\"a\":1}'")
        @test endswith(Juango.column_sql(my57, j), "DEFAULT '{\"a\":1}'")
        # (a blank text column being added: "" for the rows, a LONGTEXT; a VARCHAR's literal is fine on both)
        bio = Juango.Column("bio", :string; blank = true)
        @test Juango.column_sql(my8, bio; adding = true) == "`bio` LONGTEXT NOT NULL DEFAULT ('')"
        @test Juango.column_sql(maria, bio; adding = true) == "`bio` LONGTEXT NOT NULL DEFAULT ''"
        @test Juango.column_sql(my8, bio) == "`bio` LONGTEXT NOT NULL"
        nm = Juango.Column("name", :string; max_length = 20, db_default = "x")
        @test Juango.column_sql(my8, nm) == Juango.column_sql(maria, nm) == "`name` VARCHAR(20) NOT NULL DEFAULT 'x'"
        @test Juango.column_sql(my8, Juango.Column("n", :int; db_default = 3)) == "`n` INT NOT NULL DEFAULT 3"
        # (arrays and ranges are JSON there; bytes are a LONGBLOB's)
        @test endswith(Juango.column_sql(my8, Juango.Column("tags", :array; of = :int, db_default = Any[1, 2])), "DEFAULT ('[1,2]')")
        @test Juango.column_sql(my8, Juango.Column("raw", :binary; blank = true); adding = true) == "`raw` LONGBLOB NOT NULL DEFAULT (X'')"
        @test Juango.column_sql(maria, Juango.Column("raw", :binary; blank = true); adding = true) == "`raw` LONGBLOB NOT NULL DEFAULT X''"
    finally
        foreach(b -> delete!(Juango.MYSQL_VERSION, b.url), (my8, maria, my57))
    end
end

@testset "#469: the default apps' migrations make their models' state; the state-only ones run no SQL" begin
    # (the other built-in apps' test files check theirs: django_axes, django_flatpages, django_sites, django_guardian,
    # django_otp, django_socialaccount, django_taggit, services (tasks); installing them here would leave their models
    # in the admin for the files after this one)
    for a in ("admin", "auth", "contenttypes", "sessions")
        @test isempty(Juango.makemigrations(app = a, dry_run = true, verbose = false))
    end
    for (a, m) in [("admin", "0002"), ("auth", "0002"), ("sessions", "0002")]
        @test Juango.sqlmigrate(a, m) == "" && Juango.sqlmigrate(a, m; backwards = true) == ""
    end
end

@testset "#469: MySQL's skip_default: no DEFAULT for \"\" in TEXT/BLOB, nor for TEXT/BLOB/JSON before MySQL 8.0.13 / MariaDB 10.2.1" begin
    my8, maria, my57, maria101 = (Juango.MySQLBackend("mysql://q469-$n/x") for n in ("mysql8", "mariadb", "mysql57", "mariadb101"))
    Juango.MYSQL_VERSION[my8.url] = "8.0.13"
    Juango.MYSQL_VERSION[maria.url] = "10.2.1-MariaDB"
    Juango.MYSQL_VERSION[my57.url] = "5.7.44-log"
    Juango.MYSQL_VERSION[maria101.url] = "10.1.48-MariaDB-0+deb9u2"
    try
        @test Juango.supports_limited_data_type_defaults(my8) && Juango.supports_limited_data_type_defaults(maria)
        @test !Juango.supports_limited_data_type_defaults(my57) && !Juango.supports_limited_data_type_defaults(maria101)
        add(b, c, fill = Juango.backfill_value(c)) = Juango.added_column_sql(b, "t", c, fill)
        # (a JSON column with a default: a temporary DEFAULT where the server takes one, else an UPDATE writes the rows)
        j = Juango.Column("info", :json; default = Dict("a" => 1))
        @test add(my8, j) == ["ALTER TABLE `t` ADD COLUMN `info` JSON NOT NULL DEFAULT ('{\"a\":1}')", "ALTER TABLE `t` ALTER COLUMN `info` DROP DEFAULT"]
        @test add(maria, j) == ["ALTER TABLE `t` ADD COLUMN `info` JSON NOT NULL DEFAULT '{\"a\":1}'", "ALTER TABLE `t` ALTER COLUMN `info` DROP DEFAULT"]
        for b in (my57, maria101)
            @test add(b, j) == ["ALTER TABLE `t` ADD COLUMN `info` JSON NOT NULL", "UPDATE `t` SET `info` = '{\"a\":1}'"]
        end
        txt = Juango.Column("note", :string; default = "hi")
        @test add(my57, txt) == ["ALTER TABLE `t` ADD COLUMN `note` LONGTEXT NOT NULL", "UPDATE `t` SET `note` = 'hi'"]
        @test add(my8, txt)[1] == "ALTER TABLE `t` ADD COLUMN `note` LONGTEXT NOT NULL DEFAULT ('hi')"
        # ("" in a TEXT or BLOB column: never a DEFAULT, on any version; MySQL fills a NOT NULL column's rows with "" itself)
        for b in (my8, maria, my57)
            @test add(b, Juango.Column("bio", :string; blank = true)) == ["ALTER TABLE `t` ADD COLUMN `bio` LONGTEXT NOT NULL"]
            @test add(b, Juango.Column("raw", :binary; blank = true)) == ["ALTER TABLE `t` ADD COLUMN `raw` LONGBLOB NOT NULL"]
            @test add(b, Juango.Column("note", :string; null = true, default = "")) ==
                  ["ALTER TABLE `t` ADD COLUMN `note` LONGTEXT", "UPDATE `t` SET `note` = ''"]
        end
        # (a VARCHAR, a number: a literal DEFAULT everywhere; a db_default is never skipped)
        for b in (my8, maria, my57, maria101)
            @test add(b, Juango.Column("code", :string; max_length = 10, blank = true)) ==
                  ["ALTER TABLE `t` ADD COLUMN `code` VARCHAR(10) NOT NULL DEFAULT ''", "ALTER TABLE `t` ALTER COLUMN `code` DROP DEFAULT"]
            @test add(b, Juango.Column("n", :int; default = 3)) == ["ALTER TABLE `t` ADD COLUMN `n` INT NOT NULL DEFAULT 3", "ALTER TABLE `t` ALTER COLUMN `n` DROP DEFAULT"]
        end
        @test add(my57, Juango.Column("info", :json; db_default = Dict("a" => 1))) == ["ALTER TABLE `t` ADD COLUMN `info` JSON NOT NULL DEFAULT '{\"a\":1}'"]
        # (other databases take every default)
        @test add(Juango.PostgresBackend("postgresql://q469/x"), Juango.Column("bio", :string; blank = true)) ==
              ["ALTER TABLE \"t\" ADD COLUMN \"bio\" TEXT NOT NULL DEFAULT ''", "ALTER TABLE \"t\" ALTER COLUMN \"bio\" DROP DEFAULT"]
    finally
        foreach(b -> delete!(Juango.MYSQL_VERSION, b.url), (my8, maria, my57, maria101))
    end
end

@testset "decimal columns in migrations" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migdec" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    try
        @eval @model struct DecItem
            price = DecimalField(max_digits = 6, decimal_places = 2, default = dec"1.50")
            Meta(table = "dec_item", app_label = "migdec")
        end
        p1 = only(quiet(() -> makemigrations(app = "migdec", questioner = _ -> false)))
        @test occursin("Column(\"price\", :decimal; default = dec\"1.50\", max_digits = 6, decimal_places = 2)", read(p1, String))
        quiet(() -> migrate())
        o = create(DecItem; price = dec"1234.56")
        @test refresh!(o).price == dec"1234.56"
        @test refresh!(create(DecItem)).price == dec"1.50"

        # more digits after the point: an AlterField, and existing values keep theirs
        Juango.unregister_model!(DecItem)
        @eval @model struct DecItem2
            price = DecimalField(max_digits = 9, decimal_places = 4, default = dec"1.50")
            Meta(table = "dec_item", name = "DecItem", app_label = "migdec")
        end
        p2 = only(quiet(() -> makemigrations(app = "migdec", questioner = _ -> false)))
        @test occursin("AlterField(\"dec_item\", Column(\"price\", :decimal; default = dec\"1.50\", max_digits = 9, decimal_places = 4))", read(p2, String))
        quiet(() -> migrate())
        @test string(get(DecItem2; id = o.id).price) == "1234.5600"
        create(DecItem2; price = dec"12345.6789")
        @test get(DecItem2; price = dec"12345.6789").price == dec"12345.6789"
        delete!(filter(DecItem2; price__gt = 9999))           # doesn't fit the narrower column going back
        quiet(() -> migrate(app = "migdec", target = "zero"))
        @test !Juango.table_exists(Juango.backend(), "dec_item")
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migdec", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "automatic key sizes: DEFAULT_AUTO_FIELD, Meta(pk = ...)" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migauto" => dir), DEFAULT_AUTO_FIELD = :AutoField)
    quiet(f) = redirect_stdout(f, devnull)
    coltype(t, c) = (IS_POSTGRES || IS_MYSQL) ? only(filter(x -> x.name == c, Juango.introspect_columns(t))).type : "integer"
    try
        @eval @model struct AutoOwner
            name = CharField(max_length = 20)
            Meta(table = "auto_owner", app_label = "migauto")
        end
        @eval @model struct AutoPet
            owner = ForeignKey(:AutoOwner, on_delete = :CASCADE)
            Meta(table = "auto_pet", app_label = "migauto", pk = SmallAutoField())
        end
        @test Juango.pk_kind(AutoOwner) === :intauto && Juango.pk_kind(AutoPet) === :smallauto && Juango.pk_kind(Author) === :intauto
        @test Juango.pk_kind(Juango.User) === :auto                                    # Juango's own apps keep 64-bit keys
        p1 = only(quiet(() -> makemigrations(app = "migauto", questioner = _ -> false)))
        src = read(p1, String)
        @test occursin("CreateModel(\"auto_owner\"", src) && occursin("pk = :intauto", src) && occursin("pk = :smallauto", src)
        @test occursin("Column(\"owner_id\", :fk; index = true, references = \"auto_owner\", of = :int)", src)
        quiet(() -> migrate())
        if IS_POSTGRES || IS_MYSQL
            @test startswith(coltype("auto_owner", "id"), "int") && startswith(coltype("auto_pet", "owner_id"), "int") &&
                  startswith(coltype("auto_pet", "id"), "smallint")
        end
        o = create(AutoOwner; name = "Ann")
        pet = create(AutoPet; owner = o)
        @test pet.owner.name == "Ann" && pet.id isa Integer

        # switching DEFAULT_AUTO_FIELD: the keys and the foreign keys pointing at them change size
        configure!(DEFAULT_AUTO_FIELD = :BigAutoField)
        Juango.invalidate_relations!()
        p2 = only(quiet(() -> makemigrations(app = "migauto", questioner = _ -> false)))
        src2 = read(p2, String)
        @test occursin("AlterPrimaryKey(\"auto_owner\", :auto)", src2) && !occursin("auto_pet\", :auto", src2)
        @test findfirst("AlterPrimaryKey", src2)[1] < something(findfirst("AlterField", src2), [typemax(Int)])[1]
        quiet(() -> migrate())
        (IS_POSTGRES || IS_MYSQL) && @test startswith(coltype("auto_owner", "id"), "bigint") && startswith(coltype("auto_pet", "owner_id"), "bigint")
        @test get(AutoPet; id = pet.id).owner.name == "Ann"
        @test quiet(() -> makemigrations(app = "migauto", questioner = _ -> false)) == String[]
        quiet(() -> migrate(app = "migauto", target = "0001"))
        (IS_POSTGRES || IS_MYSQL) && @test startswith(coltype("auto_owner", "id"), "int") && startswith(coltype("auto_pet", "owner_id"), "int")
        quiet(() -> migrate(app = "migauto", target = "zero"))
        @test_throws Juango.ImproperlyConfigured Juango.auto_pk_kind(:HugeAutoField)
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migauto", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}(), DEFAULT_AUTO_FIELD = :BigAutoField)
    end
end

@testset "migration tools: optimizemigration, --update, SeparateDatabaseAndState, --prune, fake_initial" begin
    M = Juango.Migrations
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migtools" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    no = _ -> false
    cols(t) = Set(Juango.table_columns(Juango.backend(), t))
    try
        @eval @model struct ToolV1
            name = CharField(max_length = 20)
            Meta(table = "mt_tool", name = "Tool", app_label = "migtools")
        end
        quiet(() -> makemigrations(app = "migtools", questioner = no))
        quiet(() -> migrate())

        # a hand-written migration with operations that cancel out or merge
        write(joinpath(dir, "0002_messy.jl"), """
            using Juango.Migrations
            Migration(dependencies = [("migtools", "0001_initial")], operations = [
                AddField("mt_tool", Column("size", :int; null = true)),
                AlterField("mt_tool", Column("size", :int; default = 1)),
                AddField("mt_tool", Column("tmp", :string; null = true, max_length = 5)),
                RemoveField("mt_tool", "tmp"),
                AlterField("mt_tool", Column("name", :string; max_length = 30)),
                AlterField("mt_tool", Column("name", :string; max_length = 40)),
            ])
            """)
        @test quiet(() -> M.optimizemigration("migtools", "0002"; check = true)) && occursin("tmp", read(joinpath(dir, "0002_messy.jl"), String))
        @test quiet(() -> M.optimizemigration("migtools", "0002"))
        src = read(joinpath(dir, "0002_messy.jl"), String)
        @test occursin("AddField(\"mt_tool\", Column(\"size\", :int; default = 1))", src) && !occursin("tmp", src) &&
              count("AlterField", src) == 1 && occursin("max_length = 40", src)
        @test !quiet(() -> M.optimizemigration("migtools", "0002"))
        @test M.optimize_operations(M.Operation[M.CreateModel("t1"; columns = [M.Column("a", :int)]), M.AddField("t1", M.Column("b", :int; null = true)),
                                                 M.DeleteModel("t1")], Juango.SchemaState(), "migtools") == M.Operation[]

        # makemigrations(update = true) folds new changes into the unapplied latest migration
        Juango.unregister_model!(ToolV1)
        @eval @model struct ToolV2
            name = CharField(max_length = 40)
            size = IntegerField(default = 1)
            weight = IntegerField(default = 0)
            Meta(table = "mt_tool", name = "Tool", app_label = "migtools")
        end
        p = only(quiet(() -> makemigrations(app = "migtools", update = true, questioner = no)))
        @test basename(p) == "0002_messy.jl" && length(readdir(dir)) == 2 && occursin("weight", read(p, String))
        quiet(() -> migrate())
        @test "weight" in cols("mt_tool") && "size" in cols("mt_tool")
        @test_throws M.MigrationError quiet(() -> makemigrations(app = "migtools", update = true, questioner = no))   # applied now

        # SeparateDatabaseAndState: the database and the state each get their own operations
        write(joinpath(dir, "0003_separate.jl"), """
            using Juango.Migrations
            Migration(dependencies = [("migtools", "0002_messy")], operations = [
                SeparateDatabaseAndState(
                    database_operations = [RunSQL("CREATE TABLE mt_legacy (id INTEGER PRIMARY KEY, code VARCHAR(10))", "DROP TABLE mt_legacy")],
                    state_operations = [CreateModel("mt_legacy"; model = "Legacy", columns = [Column("code", :string; max_length = 10)])]),
            ])
            """)
        @eval @model struct Legacy
            code = CharField(max_length = 10)
            Meta(table = "mt_legacy", app_label = "migtools")
        end
        quiet(() -> migrate())
        @test Juango.table_exists(Juango.backend(), "mt_legacy")
        @test isempty(M.detect_changes(M.build_graph(), "migtools"; questioner = no))      # the state knows the table
        quiet(() -> migrate(app = "migtools", target = "0002"))
        @test !Juango.table_exists(Juango.backend(), "mt_legacy")
        quiet(() -> migrate())

        # --prune forgets applied migrations whose files are gone
        M.record_applied!(("migtools", "0099_gone"))
        @test ("migtools", "0099_gone") in M.applied_migrations()
        @test_throws M.MigrationError quiet(() -> migrate(prune = true))
        quiet(() -> migrate(app = "migtools", prune = true))
        @test !(("migtools", "0099_gone") in M.applied_migrations()) && ("migtools", "0003_separate") in M.applied_migrations()

        # fake_initial = false: an initial migration whose tables exist isn't skipped
        quiet(() -> migrate(app = "migtools", target = "zero"))
        Juango.execute("CREATE TABLE " * Juango.qname("mt_tool") * " (" * Juango.qname("id") * " INTEGER PRIMARY KEY, " *
                       Juango.qname("name") * " VARCHAR(20))")
        @test_throws Exception quiet(() -> migrate(app = "migtools", target = "0001", fake_initial = false))
        quiet(() -> migrate(app = "migtools", target = "0001"))                         # the default fakes it
        @test ("migtools", "0001_initial") in M.applied_migrations()
        quiet(() -> migrate(app = "migtools", target = "zero"))
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migtools", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "composite primary keys" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migcomp" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    try
        @eval @model struct CpLine
            order = IntegerField()
            product = CharField(max_length = 10)
            qty = IntegerField(default = 1)
            author = ForeignKey(Author, on_delete = :CASCADE, null = true, blank = true)
            Meta(table = "cp_line", app_label = "migcomp", pk = CompositePrimaryKey(:order, :product))
        end
        p1 = only(quiet(() -> makemigrations(app = "migcomp", questioner = _ -> false)))
        src = read(p1, String)
        @test occursin("pk = :composite, pk_columns = [\"order\", \"product\"]", src)
        quiet(() -> migrate())
        @test !("id" in Juango.table_columns(Juango.backend(), "cp_line"))

        au = create(Author; name = "Composite Author")
        a = create(CpLine; order = 1, product = "apple", qty = 3, author = au)
        @test a.pk == (1, "apple") && a.id == (1, "apple")
        create(CpLine; order = 1, product = "pear", qty = 2)
        create(CpLine; order = 2, product = "apple", qty = 7)
        @test_throws IntegrityError create(CpLine; order = 1, product = "apple")
        @test get(CpLine; pk = (1, "apple")).qty == 3 && get(CpLine; pk = (2, "apple")).qty == 7
        @test_throws DoesNotExist get(CpLine; pk = (9, "x"))
        @test count(filter(CpLine; pk__in = [(1, "pear"), (2, "apple"), (5, "none")])) == 2
        @test count(filter(CpLine; pk__in = Tuple[])) == 0
        @test count(exclude(objects(CpLine), Q(pk = (1, "apple")))) == 2
        @test first(objects(CpLine)).pk == (1, "apple") && last(objects(CpLine)).pk == (2, "apple")
        @test [o.product for o in order_by(objects(CpLine), "-pk")] == ["apple", "pear", "apple"]
        @test get(CpLine; pk = (1, "apple")).author.name == "Composite Author"
        @test count(objects(CpLine)) == 3 && aggregate(objects(CpLine); t = Sum(:qty))[:t] == 12
        # save updates the row; a changed key saves a new row
        a.qty = 5; save!(a)
        @test get(CpLine; pk = (1, "apple")).qty == 5 && count(objects(CpLine)) == 3
        a.product = "plum"; save!(a)
        @test a.pk == (1, "plum") && count(objects(CpLine)) == 4 && exists(filter(CpLine; pk = (1, "apple")))
        @test refresh!(a).qty == 5
        # bulk operations
        @test update!(filter(CpLine; order = 1); qty = 9) == 3
        @test values_list(order_by(filter(CpLine; order = 1), "product"), :qty; flat = true) == [9, 9, 9]
        made = bulk_create([CpLine(; order = 3, product = "fig"), CpLine(; order = 3, product = "kiwi")])
        @test [o.pk for o in made] == [(3, "fig"), (3, "kiwi")]
        # delete
        delete!(get(CpLine; pk = (1, "plum")))
        @test !exists(filter(CpLine; pk = (1, "plum")))
        @test delete!(filter(CpLine; order = 3)).total == 2 && count(objects(CpLine)) == 3
        # deleting the author cascades to its lines
        delete!(au)
        @test !exists(filter(CpLine; pk = (1, "apple")))
        # ForeignObject: a relation through (order, product) to the composite key
        @eval @model struct CpShip
            order = IntegerField()
            product = CharField(max_length = 10)
            note = CharField(max_length = 20, blank = true)
            line = ForeignObject(CpLine; from_fields = (:order, :product), related_name = :ships)
            Meta(table = "cp_ship", app_label = "migcomp")
        end
        quiet(() -> makemigrations(app = "migcomp", questioner = _ -> false))
        quiet(() -> migrate())
        @test Set(Juango.table_columns(Juango.backend(), "cp_ship")) == Set(["id", "order", "product", "note"])
        l1 = create(CpLine; order = 7, product = "fig", qty = 4)
        l2 = create(CpLine; order = 7, product = "lime", qty = 1)
        s1 = create(CpShip; line = l1, note = "first")
        s2 = create(CpShip; order = 7, product = "fig", note = "second")
        s3 = create(CpShip; order = 8, product = "none", note = "dangling")
        @test s1.order == 7 && s1.product == "fig" && get(CpShip; id = s2.id).line.qty == 4 && s3.line === nothing
        s2.line = l2; save!(s2)
        @test get(CpShip; id = s2.id).product == "lime"
        @test [x.note for x in l1.ships] == ["first"] && count(l2.ships) == 1
        @test [x.note for x in order_by(filter(CpShip; line__qty__gt = 2), "id")] == ["first"]
        @test count(filter(CpShip; line__isnull = true)) == 0 && count(filter(CpShip; line__isnull = false)) == 3
        @test [x.note for x in filter(CpShip; line = l2)] == ["second"]
        @test sort([x.note for x in exclude(objects(CpShip), Q(line__qty__gt = 2))]) == ["dangling", "second"]
        @test [x.product for x in filter(CpLine; ships__note = "second")] == ["lime"]
        @test count(filter(CpLine; order = 7, ships__isnull = true)) == 0
        @test Set(x.product for x in exclude(filter(CpLine; order = 7), Q(ships__note = "first"))) == Set(["lime"])
        delete!(l1)                                              # on_delete = :CASCADE
        @test !exists(filter(CpShip; id = s1.id)) && exists(filter(CpShip; id = s2.id))

        # the admin: the key in URLs ("7,lime"), read-only on the change form
        Admin.register!(CpLine)
        try
            c = Client()
            force_login!(c, root_user())
            r = get(c, "/admin/migcomp/cpline/")
            @test r.status == 200 && occursin("/admin/migcomp/cpline/7_2Clime/change/", text(r))     # (quoted as Django's admin does)
            r = get(c, "/admin/migcomp/cpline/7,lime/change/")
            @test r.status == 200 && !occursin("name=\"order\"", text(r)) && occursin("name=\"qty\"", text(r))
            r = post(c, "/admin/migcomp/cpline/7,lime/change/", Dict("qty" => "11"))
            @test r.status == 302 && get(CpLine; pk = (7, "lime")).qty == 11
            # (a missing object: back to the index with a message, as Django's)
            @test get(c, "/admin/migcomp/cpline/7,nope/change/").status == 302 && get(c, "/admin/migcomp/cpline/x/change/").status == 302
            @test get(c, "/admin/migcomp/cpline/7,lime/history/").status == 200
            r = post(c, "/admin/migcomp/cpline/add/", Dict("order" => "9", "product" => "a,b/c", "qty" => "2"))
            @test r.status == 302 && exists(filter(CpLine; pk = (9, "a,b/c")))
            @test Juango.pk_string(get(CpLine; pk = (9, "a,b/c"))) == "9,a_2Cb_2Fc"
            @test Juango.parse_pk(CpLine, "9,a_2Cb_2Fc") == (9, "a,b/c")
            @test get(c, "/admin/migcomp/cpline/" * Admin.admin_quote("9,a_2Cb_2Fc") * "/change/").status == 200
            r = post(c, "/admin/migcomp/cpline/", Dict("action" => "delete_selected", "_selected_action" => "9,a_2Cb_2Fc", "post" => "yes"))
            @test !exists(filter(CpLine; pk = (9, "a,b/c")))
            r = post(c, "/admin/migcomp/cpline/7,lime/delete/", Dict("post" => "yes"))
            @test r.status == 302 && !exists(filter(CpLine; pk = (7, "lime"))) && !exists(filter(CpShip; id = s2.id))
        finally
            Admin.unregister!(CpLine)
        end
        Juango.unregister_model!(CpShip)

        # what isn't supported says so
        @test_throws Juango.LookupError collect(filter(CpLine; pk__contains = (1, "a")))     # (gt and the like compare tuples, as Django's)
        @eval @model struct CpNote
            line = ForeignKey(CpLine, on_delete = :CASCADE)
            Meta(table = "cp_note", app_label = "migcomp")
        end
        @test_throws ArgumentError quiet(() -> makemigrations(app = "migcomp", questioner = _ -> false))
        Juango.unregister_model!(CpNote)
        quiet(() -> migrate(app = "migcomp", target = "zero"))
        @test !Juango.table_exists(Juango.backend(), "cp_line")
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migcomp", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "squashmigrations and historical models" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migsq" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    M = Juango.Migrations
    mm() = basename(only(quiet(() -> makemigrations(app = "migsq", questioner = _ -> false))))
    unreg() = foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migsq", Juango.all_models()))
    applied() = sort([k[2] for k in M.applied_migrations() if k[1] == "migsq"])
    try
        @eval @model struct SqA
            name = CharField(max_length = 20)
            Meta(table = "sq_a", app_label = "migsq")
        end
        f1 = mm()
        unreg()
        @eval @model struct SqA2
            name = CharField(max_length = 20)
            rank = IntegerField(default = 0)
            Meta(table = "sq_a", name = "SqA", app_label = "migsq")
        end
        @eval @model struct SqB
            label = CharField(max_length = 10)
            a = ForeignKey(SqA2, on_delete = :CASCADE)
            Meta(table = "sq_b", app_label = "migsq")
        end
        f2 = mm()
        unreg()
        @eval @model struct SqA3
            name = CharField(max_length = 20)
            rank = IntegerField(default = 0)
            Meta(table = "sq_a", name = "SqA", app_label = "migsq")
        end
        @eval @model struct SqB3
            label = CharField(max_length = 40)
            a = ForeignKey(SqA3, on_delete = :CASCADE)
            Meta(table = "sq_b", name = "SqB", app_label = "migsq")
        end
        f3 = mm()
        n1, n3 = f1[1:end-3], f3[1:end-3]
        # (an elidable data fix in the second: squashmigrations leaves it out instead of refusing, #258)
        p2 = joinpath(dir, f2); s2 = read(p2, String)
        @test occursin("operations = [", s2)
        write(p2, replace(s2, "operations = [" => "operations = [\n        RunSQL(\"SELECT 1\", \"\"; elidable = true),"; count = 1))
        quiet(() -> migrate(app = "migsq", target = n1))

        # squash 0001..0003: both tables were created in the range, so it is two CreateModels
        p = quiet(() -> squashmigrations("migsq", n3))
        src = read(p, String)
        @test basename(p) == "0001_squashed_$n3.jl"
        @test occursin("replaces = [(\"migsq\", \"$n1\"), (\"migsq\", \"$(f2[1:end-3])\"), (\"migsq\", \"$n3\")]", src)
        @test count("CreateModel(", src) == 2 && !occursin("AddField", src) && !occursin("AlterField", src)
        @test !occursin("RunSQL", src)
        @test occursin("Column(\"label\", :string; max_length = 40)", src) && occursin("initial = true", src)
        sq = basename(p)[1:end-3]

        # this database applied only the first original: it carries on with the originals
        @test !haskey(M.build_graph(["migsq"]).nodes, ("migsq", sq))
        quiet(() -> migrate())
        @test applied() == sort([n1, f2[1:end-3], n3])
        quiet(() -> migrate())                                  # now all originals ran: the squashed one counts as applied
        @test sq in applied()
        @test haskey(M.build_graph(["migsq"]).nodes, ("migsq", sq)) && !haskey(M.build_graph(["migsq"]).nodes, ("migsq", n1))
        # a fresh database uses the squashed migration only
        quiet(() -> migrate(app = "migsq", target = "zero"))
        @test isempty(applied()) && !Juango.table_exists(Juango.backend(), "sq_a")
        quiet(() -> migrate())
        @test applied() == sort([sq, n1, f2[1:end-3], n3])
        @test Set(Juango.table_columns(Juango.backend(), "sq_b")) == Set(["id", "label", "a_id"])
        @test_throws M.MigrationError squashmigrations("migsq", n1)

        # a data migration that uses historical models; it depends on an original, which is remapped
        create(SqA3; name = "four"); create(SqA3; name = "sixsix")
        write(joinpath(dir, "0004_fill.jl"), """
            using Juango.Migrations
            Migration(dependencies = [("migsq", "$n3")], operations = [
                RunJulia(apps -> begin
                             A = get_model(apps, "migsq", "SqA")
                             for r in objects(A)
                                 r.rank = length(r.name)
                                 save!(r)
                             end
                             create(A; name = "hist")
                             @assert count(A) == 3 && count(A; rank__gt = 4) == 1
                             @assert get(A; name = "four").rank == 4 && length(filter(A; name__in = ["four", "nope"])) == 1
                         end,
                         apps -> update!(get_model(apps, "migsq", "SqA"), (; rank__gt = 0); rank = 0)),
            ])
            """)
        @test M.build_graph(["migsq"]).nodes[("migsq", "0004_fill")].dependencies == [("migsq", sq)]
        quiet(() -> migrate())
        @test sort([(a.name, a.rank) for a in objects(SqA3)]) == [("four", 4), ("hist", 0), ("sixsix", 6)]
        quiet(() -> migrate(app = "migsq", target = sq))
        @test all(a -> a.rank == 0, objects(SqA3))
        bad = Juango.HistoricalApps(M.replay(M.build_graph(["migsq"]), keys(M.build_graph(["migsq"]).nodes)))
        @test_throws ArgumentError get_model(bad, "migsq", "SqA") |> objects |> first |> (r -> r.nope)
        @test_throws Juango.LookupError get_model(bad, "migsq", "Nope")
        quiet(() -> migrate(app = "migsq", target = "zero"))
    finally
        unreg()
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations: foreign keys to the user model are swappable" begin
    dir = mktempdir()
    configure!(MIGRATION_MODULES = Dict("migusr" => dir))
    quiet(f) = redirect_stdout(f, devnull)
    try
        @eval @model struct UsNote
            owner = ForeignKey(USER_MODEL, on_delete = :CASCADE)
            text = CharField(max_length = 20)
            Meta(table = "us_note", app_label = "migusr")
        end
        src = read(only(quiet(() -> makemigrations(app = "migusr", questioner = _ -> false))), String)
        @test occursin("references = \"__user_model__\"", src) && occursin("(\"__user_model__\", \"__first__\")", src)
        g = Juango.Migrations.build_graph(["auth", "contenttypes", "migusr"])
        n = only([m for m in values(g.nodes) if m.app == "migusr"])
        @test ("auth", "0001_initial") in n.dependencies
        quiet(() -> migrate())
        note = create(UsNote; owner = root_user(), text = "hi")
        @test get(UsNote; id = note.id).owner.username == "root"
        quiet(() -> migrate(app = "migusr", target = "zero"))
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "migusr", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@model struct SwapMember <: AbstractUser
    Meta(table = "swap_member", app_label = "project")
end

@testset "migrations: a swapped user model's tables aren't created" begin
    sqls(; kw...) = join(filter(x -> x isa AbstractString, Juango.Migrations.migration_actions(
        Juango.Migrations.build_graph(["auth", "contenttypes"]), ("auth", "0001_initial"); kw...)), "\n")
    @test occursin("auth_user", sqls()) && occursin("auth_user_groups", sqls())
    try
        configure!(AUTH_USER_MODEL = SwapMember)
        @test Juango.Migrations.swapped_tables() == Set(["auth_user", "auth_user_groups", "auth_user_user_permissions"])
        for s in (sqls(), sqls(backwards = true))
            @test occursin("auth_group", s) && !occursin("auth_user", s)
        end
        g = Juango.Migrations.build_graph(["auth", "contenttypes"])
        @test haskey(Juango.Migrations.replay(g, keys(g.nodes)), "auth_user")      # still in the migration state
        @test isempty(Juango.Migrations.detect_changes(g, "auth"; questioner = _ -> false))   # no spurious changes (#110)
    finally
        configure!(AUTH_USER_MODEL = User)
    end
end

@testset "swappable_models: no content type or permissions for a swapped model (Django's test_generated_data)" begin
    cts(app, model) = filter(Juango.ContentType; app_label = app, model = model)
    try
        configure!(AUTH_USER_MODEL = SwapMember)
        joins = [T for T in Juango.all_models() if T <: Juango.AutoThrough &&
                 any(f -> f.kind === :fk && Juango.related_model(f) === SwapMember, Juango.modelmeta(T).fields)]
        Juango.sync_models!(vcat([SwapMember], joins); verbose = false)        # (and its groups/permissions join tables)
        uperms = filter(Juango.Permission; content_type__app_label = "auth", content_type__model = "user")
        # (users and groups other files left holding these, e.g. django_admin_views' view_user, let go of them first)
        delete!(filter(through(User, :user_permissions); permission__in = uperms))
        delete!(filter(through(Group, :permissions); permission__in = uperms))
        delete!(uperms)
        delete!(cts("auth", "user")); Juango.clear_contenttype_cache!()
        Juango.update_contenttypes!(); Juango.update_permissions!()
        @test !exists(cts("auth", "user")) && exists(cts("project", "swapmember"))
        @test exists(filter(Juango.Permission; codename = "add_swapmember")) &&
              !exists(filter(Juango.Permission; content_type__app_label = "auth", content_type__model = "user"))
    finally
        configure!(AUTH_USER_MODEL = User)
        Juango.clear_contenttype_cache!(); Juango.update_contenttypes!(); Juango.update_permissions!()
    end
    @test exists(cts("auth", "user"))
end

@testset "swap_user_model: switching AUTH_USER_MODEL with users in the database (#167)" begin
    f = tempname() * ".sqlite3"
    override_settings(DATABASES = Dict("swaptest" => f)) do
        Juango.with_db("swaptest") do
            migrate(sync = true, verbose = false)
            redirect_stdout(() -> Juango.sync_models!([SwapMember, through(SwapMember, :groups), through(SwapMember, :user_permissions)]), devnull)   # step 1
            u = create_user("swapper"; password = "pw-swap-12345", email = "s@x.io")
            g = create(Group; name = "swappers")
            add!(get(User; id = u.id).groups, g)
            create(Juango.LogEntry; user = get(User; id = u.id), action_flag = 1, object_repr = "x", change_message = "")
            override_settings(AUTH_USER_MODEL = SwapMember) do              # the check: switched without moving the users
                @test occursin("swap_user_model project.SwapMember", only(Juango.user_model_swap_issues()))
            end
            plan = swap_user_model(SwapMember; dry_run = true, log = (xs...) -> nothing)
            @test any(s -> startswith(s, "INSERT INTO \"swap_member\""), plan) && count(objects(SwapMember)) == 0      # (dry run: nothing done)
            @test_throws ArgumentError swap_user_model(User; log = (xs...) -> nothing)                # already AUTH_USER_MODEL
            swap_user_model(SwapMember; log = (xs...) -> nothing)
            m = get(SwapMember; username = "swapper")
            @test m.id == u.id && m.email == "s@x.io" && check_password(m, "pw-swap-12345")
            override_settings(AUTH_USER_MODEL = SwapMember) do
                @test [x.name for x in get(SwapMember; id = m.id).groups] == ["swappers"]
                @test isempty(Juango.user_model_swap_issues())
                e = create(Juango.LogEntry; user = m, action_flag = 1, object_repr = "y", change_message = "")   # the foreign key follows
                @test get(Juango.LogEntry; id = e.id).user.username == "swapper"
                @test create(SwapMember; username = "after").id > u.id                              # the sequence moved on
            end
            @test_throws ArgumentError swap_user_model(SwapMember; log = (xs...) -> nothing)          # the new table has rows now
        end
    end
    rm(f; force = true)
end

@testset "historical models: relations" begin
    g = Juango.Migrations.build_graph()
    apps = Juango.HistoricalApps(Juango.Migrations.replay(g, keys(g.nodes)))
    U, G, P = get_model(apps, "auth", "User"), get_model(apps, "auth", "Group"), get_model(apps, "auth", "Permission")
    u = create_user("histuser"; password = "hist-pw-123")
    create(Group; name = "hist-group")
    hu, hg = get(U; username = "histuser"), get(G; name = "hist-group")
    add!(hu.groups, hg); add!(hu.groups, hg.id)                  # many-to-many, added once
    @test [x.name for x in hu.groups] == ["hist-group"] && count(hu.groups) == 1
    @test [x.username for x in hg.user_set] == ["histuser"]       # its reverse
    @test [x.name for x in get(User; id = u.id).groups] == ["hist-group"]
    remove!(hu.groups, hg)
    @test count(hu.groups) == 0
    add!(hg.user_set, hu); clear!(hg.user_set)
    @test isempty(collect(hu.groups))
    p = first(objects(P))
    ct = p.content_type                                           # forward foreign key
    @test ct.id == p.content_type_id && ct.model isa String
    @test p.id in [x.id for x in ct.permission_set] && count(ct.permission_set) == count(P; content_type_id = ct.id)
    @test length(filter(ct.permission_set; codename = p.codename)) == 1
    p.content_type = ct
    @test p.content_type_id == ct.id
    @test_throws ArgumentError hu.nope_set
    @test_throws ArgumentError hu.nope
end

@testset "pre_migrate and post_migrate signals" begin
    seen = Tuple{Symbol,String,Any}[]
    pre = (s; app_label, database, plan, apps, verbosity, kw...) -> push!(seen, (:pre, app_label, (database, apps, verbosity)))
    post = (s; app_label, database, plan, apps, kw...) -> push!(seen, (:post, app_label, (database, apps)))
    connect!(pre_migrate, pre; dispatch_uid = :test_pre)
    connect!(post_migrate, post; sender = "auth", dispatch_uid = :test_post)
    try
        redirect_stdout(() -> migrate(), devnull)
        pres = [x[2] for x in seen if x[1] === :pre]
        @test pres[1:3] == ["contenttypes", "auth", "sites"] && "project" in pres
        @test [x[2] for x in seen if x[1] === :post] == ["auth"]                 # sender filter
        @test all(x -> x[3][1] == "default" && x[3][2] isa Juango.HistoricalApps, seen)
        @test findlast(x -> x[1] === :pre, seen) < findfirst(x -> x[1] === :post, seen)
        # the built-in receiver still creates permissions for new models
        @test exists(filter(Juango.Permission; codename = "add_article"))
        # Django's migrate_signals: the verbosity goes with the signal; migrate --check sends none
        @test all(x -> x[1] !== :pre || x[3][3] == 1, seen)
        empty!(seen); redirect_stdout(() -> migrate(; verbose = false), devnull)
        @test all(x -> x[1] !== :pre || x[3][3] == 0, seen) && !isempty(seen)
        empty!(seen); redirect_stdout(() -> migrate(; check = true), devnull)
        @test isempty(seen)
    finally
        disconnect!(pre_migrate; dispatch_uid = :test_pre)
        disconnect!(post_migrate; dispatch_uid = :test_post, sender = "auth")
    end
end

@testset "migrations: foreign keys between apps that point at each other (#108)" begin
    da, db = mktempdir(), mktempdir()
    configure!(MIGRATION_MODULES = Dict("migcyca" => da, "migcycb" => db))
    quiet(f) = redirect_stdout(f, devnull)
    try
        @eval @model struct CyPart
            name = CharField(max_length = 20)
            machine = ForeignKey(:CyMachine, on_delete = :CASCADE, null = true)
            Meta(table = "cy_part", app_label = "migcyca")
        end
        @eval @model struct CyMachine
            name = CharField(max_length = 20)
            default_part = ForeignKey(CyPart, on_delete = :PROTECT, null = true)
            Meta(table = "cy_machine", app_label = "migcycb")
        end
        @test sort(Juango.Migrations.app_order(["migcycb", "migcyca"])) == ["migcyca", "migcycb"]   # a cycle: either order
        paths = quiet(() -> Juango.Migrations.makemigrations_apps(["migcyca", "migcycb"]; questioner = _ -> false))
        @test length(paths) == 3
        f1, f2, f3 = read.(paths, String)
        # whichever app goes first creates its table without the foreign key to the other's
        first_part = occursin("CreateModel(\"cy_part\"", f1)
        (x, xt, xfk, y, yt) = first_part ? ("migcyca", "cy_part", "machine_id", "migcycb", "cy_machine") :
                                           ("migcycb", "cy_machine", "default_part_id", "migcyca", "cy_part")
        @test occursin("CreateModel(\"$xt\"", f1) && !occursin("references = \"$yt\"", f1) && !occursin(y, f1)
        @test occursin("CreateModel(\"$yt\"", f2) && occursin("references = \"$xt\"", f2) && occursin("(\"$x\", \"0001", f2)
        @test occursin("AlterField(\"$xt\", Column(\"$xfk\"", f3) && occursin("references = \"$yt\"", f3) &&
              occursin("(\"$y\", \"0001", f3) && dirname(paths[3]) == dirname(paths[1])
        @test isempty(quiet(() -> Juango.Migrations.makemigrations_apps(["migcyca", "migcycb"]; questioner = _ -> false)))
        # one "No changes detected" for the run, naming the apps only when they were named (#315)
        cap(f) = mktemp() do path, io
            redirect_stdout(f, io); flush(io); read(path, String)
        end
        @test cap(() -> Juango.Migrations.makemigrations_apps(["migcyca", "migcycb"]; questioner = _ -> false)) == "No changes detected\n"
        @test cap(() -> Juango.Migrations.makemigrations_apps(["migcyca", "migcycb"]; named = true, questioner = _ -> false)) ==
              "No changes detected in apps 'migcyca', 'migcycb'\n"
        quiet(() -> migrate())                                                  # PostgreSQL and MySQL create the constraints
        p = create(CyPart; name = "gear")
        m = create(CyMachine; name = "lathe", default_part = p)
        p.machine = m; save!(p)
        @test get(CyPart; id = p.id).machine.name == "lathe"
        # a cross-app foreign key to an app that already has migrations isn't deferred
        @test Juango.Migrations.app_order(["migcyca"]) == ["migcyca"]
        update!(objects(CyPart); machine = nothing); delete!(objects(CyMachine)); delete!(objects(CyPart))
        quiet(() -> migrate(app = "migcyca", target = "0001"))
        quiet(() -> migrate(app = "migcycb", target = "zero"))
        quiet(() -> migrate(app = "migcyca", target = "zero"))
        @test !Juango.table_exists(Juango.backend(), "cy_part") && !Juango.table_exists(Juango.backend(), "cy_machine")
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app in ("migcyca", "migcycb"), Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "a reference to the user model in a migration: its table as that migration's state names it (#252)" begin
    meta = Juango.modelmeta(Juango.get_user_model())
    st = Dict{String,Juango.Table}("legacy_user" => Juango.Table("legacy_user", meta.app, meta.name, Juango.Column[]))
    @test Juango.state_user_table(st) == "legacy_user" && Juango.state_user_table(Dict{String,Juango.Table}()) === nothing
    @test Juango.ref_table("__user_model__", st) == "legacy_user" && Juango.ref_table("__user_model__") == meta.table   # (outside a migration: today's)
    # the SQL of an operation, made as migration_actions makes it: a foreign key to the user model points at the
    # table as the state then names it, not at a name a later migration gives it (the table doesn't exist yet)
    op = Juango.Migrations.CreateModel("lg_note"; model = "Note", columns = [Juango.Column("user_id", :fk; null = true, references = "__user_model__")])
    to = merge(st, Dict("lg_note" => Juango.Migrations.to_table(op, "lg")))
    deferred = String[]
    sql = Base.ScopedValues.with(Juango.STATE_USER_TABLE => Juango.state_user_table(st)) do
        join(string.(vcat(Juango.Migrations.forwards(op, Juango.backend(), st, to, deferred), deferred)), "\n")
    end
    @test occursin(Juango.qname("legacy_user"), sql) && !occursin(Juango.qname(meta.table), sql)
end

@testset "migrations: a renamed table's migration runs after the apps that refer to it (#252)" begin
    configure!(MIGRATION_MODULES = Dict("rnb" => mktempdir(), "rna" => mktempdir()))
    quiet(f) = redirect_stdout(f, devnull)
    try
        @eval @model struct RnFormat
            name = CharField(max_length = 20)
            Meta(table = "rn_format", app_label = "rnb")
        end
        @eval @model struct RnReport
            format = ForeignKey(RnFormat; on_delete = :CASCADE)
            Meta(table = "rn_report", app_label = "rna")
        end
        quiet(() -> makemigrations(app = "rnb", questioner = _ -> false))
        pa = only(quiet(() -> makemigrations(app = "rna", questioner = _ -> false)))
        Juango.unregister_model!(RnReport); Juango.unregister_model!(RnFormat)
        @eval @model struct RnFormat2
            name = CharField(max_length = 20)
            Meta(table = "rnb_rnformat", name = "RnFormat", app_label = "rnb")
        end
        @eval @model struct RnReport2
            format = ForeignKey(RnFormat2; on_delete = :CASCADE)
            Meta(table = "rn_report", name = "RnReport", app_label = "rna")
        end
        # rna's 0001 names rn_format: the rename must not run before it, so it depends on rna's latest migration
        src = read(only(quiet(() -> makemigrations(app = "rnb", questioner = _ -> false))), String)
        @test occursin("RenameModel(\"rn_format\", \"rnb_rnformat\"", src)
        @test occursin("(\"rna\", \"$(splitext(basename(pa))[1])\")", src)
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app in ("rna", "rnb"), Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations: renaming a multi-table parent's table (#336)" begin
    configure!(MIGRATION_MODULES = Dict("mrp" => mktempdir()))
    quiet(f) = redirect_stdout(f, devnull)
    try
        @eval @model struct MrShop
            name = CharField(max_length = 20)
            Meta(table = "mr_shop", app_label = "mrp")
        end
        @eval @model struct MrCafe <: MrShop
            seats = IntegerField(default = 0)
            Meta(table = "mr_cafe", app_label = "mrp")
        end
        quiet(() -> makemigrations(app = "mrp", questioner = _ -> false)); quiet(() -> migrate())
        Juango.unregister_model!(MrCafe); Juango.unregister_model!(MrShop)
        @eval @model struct MrShop2
            name = CharField(max_length = 20)
            Meta(table = "mr_store", name = "MrShop", app_label = "mrp")
        end
        @eval @model struct MrCafe2 <: MrShop2
            seats = IntegerField(default = 0)
            Meta(table = "mr_cafe", name = "MrCafe", app_label = "mrp")
        end
        # (it threw "changing the parent model of table mr_cafe isn't supported")
        src = read(only(quiet(() -> makemigrations(app = "mrp", questioner = _ -> false))), String)
        @test occursin("RenameModel(\"mr_shop\", \"mr_store\"", src)
        quiet(() -> migrate())
        @test isempty(quiet(() -> makemigrations(app = "mrp", questioner = _ -> false)))
        g = Juango.Migrations.build_graph()
        st = Juango.Migrations.replay(g, keys(g.nodes))
        @test st["mr_cafe"].parent == "mr_store"
        c = create(MrCafe2; name = "Rio", seats = 4)
        @test get(objects(MrCafe2); pk = c.pk).name == "Rio"
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "mrp", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations: a changed primary key depends on the apps with foreign keys to it (#339)" begin
    configure!(MIGRATION_MODULES = Dict("pkb" => mktempdir(), "pka" => mktempdir()))
    quiet(f) = redirect_stdout(f, devnull)
    coltype(t, c) = only(filter(x -> x.name == c, Juango.introspect_columns(t))).type
    try
        @eval @model struct PkPost
            title = CharField(max_length = 20)
            Meta(table = "pk_post", app_label = "pkb", pk = AutoField())
        end
        @eval @model struct PkOrder
            post = ForeignKey(PkPost; on_delete = :CASCADE)
            Meta(table = "pk_order", app_label = "pka")
        end
        quiet(() -> makemigrations(app = "pkb", questioner = _ -> false))
        pa = only(quiet(() -> makemigrations(app = "pka", questioner = _ -> false)))
        quiet(() -> migrate())
        Juango.unregister_model!(PkOrder); Juango.unregister_model!(PkPost)
        @eval @model struct PkPost2
            title = CharField(max_length = 20)
            Meta(table = "pk_post", name = "PkPost", app_label = "pkb", pk = BigAutoField())
        end
        @eval @model struct PkOrder2
            post = ForeignKey(PkPost2; on_delete = :CASCADE)
            Meta(table = "pk_order", name = "PkOrder", app_label = "pka")
        end
        src = read(only(quiet(() -> makemigrations(app = "pkb", questioner = _ -> false))), String)
        @test occursin("AlterPrimaryKey(\"pk_post\", :auto)", src)
        @test occursin("(\"pka\", \"$(splitext(basename(pa))[1])\")", src)
        quiet(() -> migrate())
        @test isempty(quiet(() -> makemigrations(app = "pka", questioner = _ -> false))) &&
              isempty(quiet(() -> makemigrations(app = "pkb", questioner = _ -> false)))
        if IS_POSTGRES || IS_MYSQL                 # pk_order.post_id was left INTEGER while the state said bigint
            @test startswith(coltype("pk_order", "post_id"), "bigint")
        end
        p = create(PkPost2; title = "a"); o = create(PkOrder2; post = p)
        @test get(objects(PkOrder2); pk = o.pk).post_id == p.pk
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app in ("pka", "pkb"), Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end

@testset "migrations: a rename then a foreign key's change in one migration (#338)" begin
    configure!(MIGRATION_MODULES = Dict("rfk" => mktempdir()))
    quiet(f) = redirect_stdout(f, devnull)
    try
        @eval @model struct RfOne
            name = CharField(max_length = 20)
            Meta(table = "rf_one", app_label = "rfk")
        end
        @eval @model struct RfTwo
            name = CharField(max_length = 20)
            Meta(table = "rf_two", app_label = "rfk")
        end
        @eval @model struct RfLink
            target = ForeignKey(RfOne; on_delete = :CASCADE)
            Meta(table = "rf_a", app_label = "rfk")
        end
        quiet(() -> makemigrations(app = "rfk", questioner = _ -> false)); quiet(() -> migrate())
        p2 = joinpath(Juango.SETTINGS[:MIGRATION_MODULES]["rfk"], "0002_rename_alter.jl")
        p1 = only(filter(f -> startswith(f, "0001"), readdir(Juango.SETTINGS[:MIGRATION_MODULES]["rfk"])))
        # what the autodetector writes for a renamed table whose foreign key changed target
        write(p2, """
        using Juango.Migrations
        Migration(; dependencies = [("rfk", "$(splitext(p1)[1])")], operations = [
            RenameModel("rf_a", "rf_b"),
            AlterField("rf_b", Column("target_id", :fk; index = true, references = "rf_two")),
        ])
        """)
        Juango.unregister_model!(RfLink)
        @eval @model struct RfLink2
            target = ForeignKey(RfTwo; on_delete = :CASCADE)
            Meta(table = "rf_b", name = "RfLink", app_label = "rfk")
        end
        quiet(() -> migrate())
        # the old constraint was dropped: a link to a row of rf_two only (not of rf_one) is accepted
        @test length(Juango.foreign_key_names(Juango.backend(), "rf_b", "target_id")) == ((IS_POSTGRES || IS_MYSQL) ? 1 : 0)
        create(RfOne; name = "x")
        foreach(n -> create(RfTwo; name = n), ("y", "z")); t = create(RfTwo; name = "w")     # (no rf_one row has its id)
        @test create(RfLink2; target = t).target_id == t.pk
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "rfk", Juango.all_models()))
        configure!(MIGRATION_MODULES = Dict{String,String}())
    end
end
