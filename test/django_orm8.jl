# Django's model_options tests (default_related_name), absolute_url_overrides and basic's SelectOnSaveTests, translated (#227);
# tests/async's test_async_queryset and test_async_related_managers for the async variants (#500).
#
# Not translated: model_options' test_default_pk (DEFAULT_AUTO_FIELD and AppConfig.default_auto_field: Juango's is
# Meta(pk = ...), tested in orm.jl). test_tablespaces is at the end (#495).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

# --- tests/model_options/models/default_related_name.py ---------------------------------------------------
@model struct DmoAuthor
    first_name = CharField(max_length = 128)
    last_name = CharField(max_length = 128)
    Meta(table = "dmo_author")
end
@model struct DmoEditor
    name = CharField(max_length = 128)
    bestselling_author = ForeignKey(DmoAuthor; on_delete = :CASCADE)
    Meta(table = "dmo_editor")
end
@model struct DmoBook
    title = CharField(max_length = 128)
    authors = ManyToManyField(DmoAuthor)
    editor = ForeignKey(DmoEditor; on_delete = :CASCADE, related_name = "edited_books")
    Meta(table = "dmo_book", default_related_name = "books")
end
@abstract_model struct DmoStore
    name = CharField(max_length = 128)
    address = CharField(max_length = 128)
    Meta(default_related_name = "%(app_label)s_%(model_name)ss")
end
@model struct DmoBookStore <: DmoStore
    available_books = ManyToManyField(DmoBook)
    Meta(table = "dmo_bookstore")
end
@model struct DmoEditorStore <: DmoStore
    editor = ForeignKey(DmoEditor; on_delete = :CASCADE)
    available_books = ManyToManyField(DmoBook)
    Meta(table = "dmo_editorstore", default_related_name = "editor_stores")
end

redirect_stdout(devnull) do
    ms = Any[DmoAuthor, DmoEditor, DmoBook, through(DmoBook, :authors), DmoBookStore, through(DmoBookStore, :available_books),
             DmoEditorStore, through(DmoEditorStore, :available_books)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django model_options: DefaultRelatedNameTests" begin
    port_block() do
        author = create(DmoAuthor; first_name = "Dave", last_name = "Loper")
        editor = create(DmoEditor; name = "Test Editions", bestselling_author = author)
        book = create(DmoBook; title = "Test Book", editor = editor)
        add!(book.authors, author)
        pks(qs) = [x.pk for x in collect(qs)]
        @test pks(author.dmoeditor_set) == [editor.pk]                               # test_no_default_related_name
        @test pks(author.books) == [book.pk]                                         # test_default_related_name
        @test get(DmoAuthor; books = book).pk == author.pk                           # test_default_related_name_in_queryset_lookup
        @test_throws Juango.LookupError get(DmoAuthor; dmobook = book)                # test_model_name_not_available_in_queryset_lookup
        @test pks(editor.edited_books) == [book.pk]                                  # test_related_name_overrides_default_related_name
        app = lowercase(Juango.modelmeta(DmoBookStore).app)
        @test isempty(collect(getproperty(book, Symbol(app, "_dmobookstores"))))   # test_inheritance
        @test isempty(collect(book.editor_stores))                                   # test_inheritance_with_overridden_default_related_name
    end
end

# --- tests/absolute_url_overrides ---------------------------------------------------------------------------
@model struct DauTestA
    name = CharField(max_length = 50)
    Meta(table = "dau_testa", app_label = "absolute_url_overrides")
end
@model struct DauTestB
    name = CharField(max_length = 50)
    Meta(table = "dau_testb", app_label = "absolute_url_overrides")
end
@model struct DauTestC
    name = CharField(max_length = 50)
    Meta(table = "dau_testc", app_label = "absolute_url_overrides")
end
Juango.get_absolute_url(o::DauTestA) = "/test-a/$(o.pk)/"
Juango.get_absolute_url(o::DauTestB) = "/test-b/$(o.pk)/"

@testset "django absolute_url_overrides" begin
    # test_get_absolute_url
    obj = DauTestA(; id = 1, name = "Foo")
    @test absolute_url(obj) == "/test-a/1/" == get_absolute_url(obj)
    # test_override_get_absolute_url: ABSOLUTE_URL_OVERRIDES wins (keyed by the lowercase "app.model")
    override_settings(ABSOLUTE_URL_OVERRIDES = Dict("absolute_url_overrides.dautestb" => o -> "/overridden-test-b/$(o.pk)/")) do
        @test absolute_url(DauTestB(; id = 1, name = "Foo")) == "/overridden-test-b/1/"
        @test render(Template("{{ o.get_absolute_url }}"), Dict("o" => DauTestB(; id = 1, name = "Foo"))) == "/overridden-test-b/1/"
    end
    # test_insert_get_absolute_url: also for a model without get_absolute_url
    @test absolute_url(DauTestC(; id = 1, name = "Foo")) === nothing
    override_settings(ABSOLUTE_URL_OVERRIDES = Dict("absolute_url_overrides.dautestc" => o -> "/test-c/$(o.pk)/")) do
        @test absolute_url(DauTestC(; id = 1, name = "Foo")) == "/test-c/1/"
    end
end

# --- Meta(select_on_save, required_db_vendor, required_db_features) (#497): tests/basic SelectOnSaveTests --------
@model struct DsvArticle
    headline = CharField(max_length = 100, default = "Default headline")
    pub_date = DateTimeField()
    Meta(table = "dsv_article")
end
@model struct DsvArticleSelectOnSave <: DsvArticle
    Meta(proxy = true, select_on_save = true)
end
@model struct DsvPgOnlyTag
    name = CharField(max_length = 20)
    Meta(table = "dsv_pgonlytag", required_db_vendor = "PostgreSQL")
end
@model struct DsvPgOnly                       # (Django's postgres_tests models: required_db_vendor = "postgresql")
    name = CharField(max_length = 20)
    tags = ManyToManyField(DsvPgOnlyTag)      # (a join table between two of them: deleting a DsvArticle mustn't look for one)
    Meta(table = "dsv_pgonly", required_db_vendor = "postgresql")
end
@model struct DsvWithComments                 # (only where the database keeps table comments)
    name = CharField(max_length = 20)
    Meta(table = "dsv_withcomments", required_db_features = [:supports_comments, :supports_json_field])
end
@model struct DsvNeverHere
    name = CharField(max_length = 20)
    Meta(table = "dsv_neverhere", required_db_features = ["no_such_feature"])
end
redirect_stdout(devnull) do
    ms = Any[DsvArticle, DsvArticleSelectOnSave, DsvPgOnlyTag, DsvPgOnly, through(DsvPgOnly, :tags), DsvWithComments, DsvNeverHere]
    Juango.sync_models!(ms); append!(PORT_MODELS, filter(T -> Juango.can_migrate(T), ms))     # (the tables made here)
end

@testset "django basic: SelectOnSaveTests; Meta(required_db_vendor, required_db_features)" begin
    port_block() do
        nq(f) = Juango.count_queries(f)[2]
        # test_select_on_save
        a1 = create(DsvArticle; pub_date = DateTime(2020, 1, 1))
        @test nq(() -> save!(a1)) == 1
        asos = create(DsvArticleSelectOnSave; pub_date = DateTime(2020, 1, 1))
        @test nq(() -> save!(asos)) == 2
        @test nq(() -> save!(asos; force_update = true)) == 1
        delete!(objects(DsvArticle))
        @test_throws "Forced update did not affect any rows." save!(asos; force_update = true)
        # a row that's gone: the SELECT finds nothing and the object is INSERTed again (no UPDATE tried)
        save!(asos); @test count(objects(DsvArticle)) == 1
        asos.headline = "changed"; save!(asos)
        @test get(DsvArticle; pk = asos.pk).headline == "changed"
        # an unchanged row (MySQL's UPDATE says 0 rows changed): still an update, no second row
        save!(asos); @test count(objects(DsvArticle)) == 1
    end
    b = Juango.backend()
    pg = b isa Juango.PostgresBackend
    tables = Set(Juango.introspect_tables())
    @test ("dsv_pgonly" in tables) == pg && ("dsv_pgonly_tags" in tables) == pg && ("dsv_pgonlytag" in tables) == pg
    @test ("dsv_withcomments" in tables) == !(b isa Juango.SQLiteBackend)
    @test !("dsv_neverhere" in tables) && "dsv_article" in tables
    @test Juango.can_migrate(DsvPgOnly) == pg && Juango.can_migrate(through(DsvPgOnly, :tags)) == pg
    @test Juango.can_migrate(DsvArticle) && !Juango.can_migrate(DsvArticleSelectOnSave) && !Juango.can_migrate(DsvNeverHere)
    @test Juango.db_feature(b, :supports_json_field) && !Juango.db_feature(b, :no_such_feature)
    @test ("dsv_pgonly" in Juango.managed_tables()) == pg && !("dsv_neverhere" in Juango.managed_tables())
    # migrations keep the model in their state, but run nothing for it on another database (Django's allow_migrate_model)
    DSVM = Juango.Migrations
    st = Juango.table_state(DsvNeverHere)
    op = DSVM.CreateModel(st.name; model = st.model, columns = st.columns)
    before = Juango.SchemaState()
    after = DSVM.state_forwards!(op, Juango.copy_state(before), Juango.modelmeta(DsvNeverHere).app)
    @test haskey(after, "dsv_neverhere")
    @test isempty(DSVM.op_actions(op, b, before, after, String[]; app = Juango.modelmeta(DsvNeverHere).app))
    st2 = Juango.table_state(DsvArticle)
    op2 = DSVM.CreateModel(st2.name; model = st2.model, columns = st2.columns)
    @test !isempty(DSVM.op_actions(op2, b, before, DSVM.state_forwards!(op2, Juango.copy_state(before), Juango.modelmeta(DsvArticle).app),
                                  String[]; app = Juango.modelmeta(DsvArticle).app))
end

# --- tests/model_fields/test_jsonfield.py: encoder and decoder (#502) ---------------------------------------
dsv_as_uuid(d) = d isa AbstractDict && haskey(d, "uuid") ? merge(d, Dict{String,Any}("uuid" => UUID(d["uuid"]))) : d
@model struct DsvNullableJSONModel
    value = JSONField(blank = true, null = true)
    value_custom = JSONField(encoder = v -> Juango.JSON.json(Dict(string(k) => string(x) for (k, x) in v)),
                             decoder = s -> dsv_as_uuid(Juango.JSON.parse(s)), null = true)
    Meta(table = "dsv_nullablejson", required_db_features = [:supports_json_field])
end
redirect_stdout(devnull) do
    Juango.sync_models!([DsvNullableJSONModel]); append!(PORT_MODELS, [DsvNullableJSONModel])
end

@testset "django model_fields: JSONField encoder and decoder" begin
    port_block() do
        # test_custom_encoder_decoder
        value = Dict{String,Any}("uuid" => UUID("d85e2076-b67c-4ee7-8c3a-2bf5a2cc2475"))
        obj = DsvNullableJSONModel(value_custom = value)
        full_clean(obj)
        save!(obj)
        refresh!(obj)
        @test obj.value_custom == value && obj.value_custom["uuid"] isa UUID
        @test get(DsvNullableJSONModel; pk = obj.pk).value_custom == value
        # the plain field reads plain values back (Juango writes a UUID as its text, as DjangoJSONEncoder)
        o2 = create(DsvNullableJSONModel; value = value)
        @test get(DsvNullableJSONModel; pk = o2.pk).value == Dict("uuid" => "d85e2076-b67c-4ee7-8c3a-2bf5a2cc2475")
        # an encoder that refuses the value: "Value must be valid JSON." (test_validation_error's message)
        bad = DsvNullableJSONModel(value_custom = [1, 2])
        @test_throws "Value must be valid JSON." full_clean(bad)
        # test_formfield_custom_encoder_decoder: the model field's form field has them
        f = Juango.getfield_meta(DsvNullableJSONModel, :value_custom)
        @test Juango.json_encoder(f) !== nothing && Juango.json_decoder(f) !== nothing
        @test Juango.json_encoder(Juango.getfield_meta(DsvNullableJSONModel, :value)) === nothing
    end
end
# --- tests/async (#500): AsyncQuerySetTest's alatest, aearliest, acontains, aexplain; AsyncRelatedManagersOperationTest -----
@model struct DasSimple
    field = IntegerField()
    created = DateTimeField(default = Dates.now)
    Meta(table = "das_simplemodel")
end
@model struct DasRelated
    simple = ForeignKey(DasSimple; on_delete = :CASCADE, null = true)
    Meta(table = "das_relatedmodel")
end
@model struct DasMtm
    simples = ManyToManyField(DasSimple)
    Meta(table = "das_manytomanymodel")
end
redirect_stdout(devnull) do
    ms = Any[DasSimple, DasRelated, DasMtm, through(DasMtm, :simples)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django async: AsyncQuerySetTest (#500)" begin
  port_block() do
    s1 = create(DasSimple; field = 1, created = DateTime(2022, 1, 1, 0, 0, 0))
    s2 = create(DasSimple; field = 2, created = DateTime(2022, 1, 1, 0, 0, 1))
    s3 = create(DasSimple; field = 3, created = DateTime(2022, 1, 1, 0, 0, 2))
    r1 = create(DasRelated; simple = s1); r2 = create(DasRelated; simple = s2); r3 = create(DasRelated; simple = s3)
    S = objects(DasSimple)
    # test_alatest, test_aearliest
    t = alatest(S, "created")
    @test t isa Task && fetch(t) == s3
    @test fetch(alatest(S, "-created")) == s1
    @test fetch(aearliest(S, "created")) == s1 && fetch(aearliest(S, "-created")) == s3
    # test_acontains (an unsaved instance isn't allowed: an id known not to exist)
    @test fetch(acontains(S, s1)) === true
    @test fetch(acontains(S, DasSimple(id = s3.id + 1, field = 4))) === false
    # test_aexplain: each format the database has
    for fmt in Any[nothing, Juango.explain_formats(Juango.backend())...]
        r = fetch(aexplain(filter(S; field = 1); format = fmt))
        @test r isa String && !isempty(r)
        fmt !== nothing && uppercase(fmt) == "JSON" && @test JSON.parse(r) !== nothing
    end
    # aprefetch_related_objects: the objects' relations loaded, as prefetch_related_objects
    objs = collect(order_by(S, "pk"))
    fetch(aprefetch_related_objects(objs, :dasrelated_set))
    @test last(count_queries(() -> [collect(o.dasrelated_set) for o in objs])) == 0
    @test [only(collect(o.dasrelated_set)) for o in objs] == [r1, r2, r3]
  end
end

@testset "django async: AsyncRelatedManagersOperationTest (#500)" begin
  port_block() do
    mtm1 = create(DasMtm); s1 = create(DasSimple; field = 0); mtm2 = create(DasMtm); set!(mtm2.simples, [s1])
    # test_acreate, test_acreate_reverse
    fetch(acreate(mtm1.simples; field = 2))
    @test fetch(aget(mtm1.simples)).field == 2
    fetch(acreate(s1.dasrelated_set))
    @test fetch(aget(s1.dasrelated_set)).simple == s1
    clear!(mtm1.simples); delete!(s1.dasrelated_set)
    # test_aadd, test_aadd_reverse
    fetch(aadd!(mtm1.simples, s1))
    @test fetch(aget(mtm1.simples)) == s1
    r1 = fetch(acreate(DasRelated))
    fetch(aadd!(s1.dasrelated_set, r1; bulk = false))
    @test fetch(aget(s1.dasrelated_set)) == r1
    # test_aremove, test_aremove_reverse
    @test fetch(acount(mtm2.simples)) == 1
    fetch(aremove!(mtm2.simples, s1))
    @test fetch(acount(mtm2.simples)) == 0
    @test fetch(acount(s1.dasrelated_set)) == 1
    fetch(aremove!(s1.dasrelated_set, r1))
    @test fetch(acount(s1.dasrelated_set)) == 0
    # test_aset, test_aset_reverse
    fetch(aset!(mtm1.simples, [s1]))
    @test fetch(aget(mtm1.simples)) == s1
    fetch(aset!(mtm1.simples, DasSimple[]))
    @test fetch(acount(mtm1.simples)) == 0
    fetch(aset!(mtm1.simples, [s1]; clear = true))
    @test fetch(aget(mtm1.simples)) == s1
    fetch(aset!(s1.dasrelated_set, [r1]))
    @test fetch(aget(s1.dasrelated_set)) == r1
    fetch(aset!(s1.dasrelated_set, DasRelated[]))
    @test fetch(acount(s1.dasrelated_set)) == 0
    fetch(aset!(s1.dasrelated_set, [r1]; bulk = false, clear = true))
    @test fetch(aget(s1.dasrelated_set)) == r1
    # test_aclear, test_aclear_reverse
    set!(mtm2.simples, [s1])
    @test fetch(acount(mtm2.simples)) == 1
    fetch(aclear!(mtm2.simples))
    @test fetch(acount(mtm2.simples)) == 0
    @test fetch(acount(s1.dasrelated_set)) == 1
    fetch(aclear!(s1.dasrelated_set; bulk = false))
    @test fetch(acount(s1.dasrelated_set)) == 0
  end
end

# --- tests/model_options/test_tablespaces.py (#495): PostgreSQL writes TABLESPACE clauses, the others ignore them --------
@model struct DtsScientist
    name = CharField(max_length = 50)
    Meta(table = "dts_scientist", db_tablespace = "tbl_tbsp", managed = false)
end
@model struct DtsArticle
    title = CharField(max_length = 50, unique = true)
    code = CharField(max_length = 50, unique = true, db_tablespace = "idx_tbsp")
    authors = ManyToManyField(DtsScientist; related_name = :articles_written_set)
    reviewers = ManyToManyField(DtsScientist; related_name = :articles_reviewed_set, db_tablespace = "idx_tbsp")
    Meta(table = "dts_article", db_tablespace = "tbl_tbsp", managed = false)
end
# (pg_default always exists: the tables are made on PostgreSQL too)
@model struct DtsLive
    tag = CharField(max_length = 20, unique = true, db_tablespace = "pg_default")
    Meta(table = "dts_live", db_tablespace = "pg_default")
end
redirect_stdout(devnull) do
    Juango.sync_models!([DtsLive]); push!(PORT_MODELS, DtsLive)
end

@testset "django model_options: TablespacesTests (#495)" begin
    pg = Juango.PostgresBackend("postgresql://x@localhost/y")
    ddl(T, b = pg) = first(Juango.create_table_sql(b, Juango.table_state(T)))
    cnt(stmts, needle) = count(needle, lowercase(join(stmts, "\n")))
    create_stmt(stmts) = only(filter(x -> startswith(x, "CREATE TABLE"), stmts))
    # test_tablespace_for_model: the table and its primary key's index
    @test cnt(ddl(DtsScientist), "tbl_tbsp") == 2
    @test endswith(create_stmt(ddl(DtsScientist)), ") TABLESPACE \"tbl_tbsp\"")
    @test occursin("PRIMARY KEY USING INDEX TABLESPACE \"tbl_tbsp\"", create_stmt(ddl(DtsScientist)))
    # test_tablespace_for_indexed_field: the table, the primary key, title's unique index; code's in its own
    @test cnt(ddl(DtsArticle), "tbl_tbsp") == 3 && cnt(ddl(DtsArticle), "idx_tbsp") == 1
    # test_tablespace_for_many_to_many_field: the join table in the model's tablespace, and its indexes too unless the
    # many-to-many field has a db_tablespace
    Authors, Reviewers = through(DtsArticle, :authors), through(DtsArticle, :reviewers)
    @test cnt([create_stmt(ddl(Authors))], "tbl_tbsp") == 2 && cnt(ddl(Authors), "idx_tbsp") == 0
    @test cnt([create_stmt(ddl(Reviewers))], "tbl_tbsp") == 2 && cnt(ddl(Reviewers), "idx_tbsp") >= 1
    onecol = [x for x in ddl(Reviewers) if occursin("INDEX", x) && !startswith(x, "CREATE TABLE") && !occursin(", ", x)]
    @test all(x -> endswith(x, "TABLESPACE \"idx_tbsp\""), onecol)
    # DEFAULT_INDEX_TABLESPACE: the indexes without a db_tablespace of their own; DEFAULT_TABLESPACE: the tables without one
    override_settings(DEFAULT_INDEX_TABLESPACE = "dflt_idx", DEFAULT_TABLESPACE = "dflt_tbl") do
        @test cnt(ddl(DtsScientist), "tbl_tbsp") == 1 && cnt(ddl(DtsScientist), "dflt_idx") == 1
        @test cnt(ddl(DtsArticle), "tbl_tbsp") == 1 && cnt(ddl(DtsArticle), "dflt_idx") == 2 && cnt(ddl(DtsArticle), "idx_tbsp") == 1
        @test cnt(ddl(Authors), "dflt_idx") >= 2
        @test endswith(create_stmt(ddl(DtsLive)), ") TABLESPACE \"pg_default\"")
        st = Juango.table_state(DtsLive); st.tablespace = nothing
        @test endswith(create_stmt(first(Juango.create_table_sql(pg, st))), ") TABLESPACE \"dflt_tbl\"")
    end
    # test_tablespace_ignored_for_model, test_tablespace_ignored_for_indexed_field: no tablespace SQL elsewhere
    for b in (Juango.SQLiteBackend(":memory:"), Juango.backend())
        b isa Juango.PostgresBackend && continue
        for T in (DtsScientist, DtsArticle, Reviewers)
            t = Juango.table_state(T); t0 = copy(t); t0.tablespace = nothing
            t0.columns = [Juango.with_column(c; tablespace = nothing) for c in t0.columns]
            @test first(Juango.create_table_sql(b, t)) == first(Juango.create_table_sql(b, t0))
            @test cnt(first(Juango.create_table_sql(b, t)), "tbsp") == 0
        end
    end
    # the state keeps the explicit ones (as Django's migrations: the settings are read when the SQL is made)
    @test Juango.table_state(DtsArticle).tablespace == "tbl_tbsp" && Juango.table_state(Reviewers).tablespace == "tbl_tbsp"
    @test Juango.column_state(Juango.getfield_meta(DtsArticle, :code)).tablespace == "idx_tbsp"
    @test Juango.column_state(Juango.getfield_meta(DtsArticle, :title)).tablespace === nothing
    code = Juango.Migrations.column_code(Juango.column_state(Juango.getfield_meta(DtsArticle, :code)))
    @test occursin("tablespace = \"idx_tbsp\"", code) && Core.eval(Juango.Migrations, Meta.parse(code)) == Juango.column_state(Juango.getfield_meta(DtsArticle, :code))
    t = Juango.table_state(DtsArticle)
    op = Juango.Migrations.CreateModel(t.name; model = t.model, columns = t.columns, tablespace = t.tablespace)
    opc = Juango.Migrations.op_code(op)
    @test occursin("tablespace = \"tbl_tbsp\"", opc) && Core.eval(Juango.Migrations, Meta.parse(opc)).tablespace == "tbl_tbsp"
    @test Juango.Migrations.to_table(op, "project").tablespace == "tbl_tbsp"
    # a field's db_tablespace isn't refused any more, nor Meta's; the tables are made everywhere (pg_default on PostgreSQL)
    port_block() do
        create(DtsLive; tag = "x")
        @test count(objects(DtsLive)) == 1
    end
end
