# More of Django's ORM tests, ported (#227), for the parity audit's ORM issues: refresh_from_db(from_queryset),
# delete(keep_parents) and NotUpdated (#499; tests/basic, delete, model_inheritance, force_insert_update,
# update_only_fields).
# julia --project=test test/django_orm9.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

# --- tests/basic/models.py ----------------------------------------------------------------------------
@model struct DxaArticle
    headline = CharField(max_length = 100, default = "Default headline")
    pub_date = DateTimeField()
    Meta(table = "dxa_article")
end
@model struct DxaFeaturedArticle
    article = OneToOneField(DxaArticle; on_delete = :CASCADE, related_name = :featured)
    Meta(table = "dxa_featuredarticle")
end
# --- tests/delete/models.py ---------------------------------------------------------------------------
@model struct DxaR
    is_default = BooleanField(default = false)
    Meta(table = "dxa_r")
end
@model struct DxaRChild <: DxaR
    Meta(table = "dxa_rchild")
end
@model struct DxaRChildChild <: DxaRChild
    Meta(table = "dxa_rchildchild")
end
@model struct DxaRProxy <: DxaR
    Meta(proxy = true)
end
@model struct DxaS
    r = ForeignKey(DxaR; on_delete = :CASCADE)
    Meta(table = "dxa_s")
end
@model struct DxaOrigin
    r_proxy = ForeignKey(DxaRProxy; on_delete = :CASCADE, null = true)
    Meta(table = "dxa_origin")
end
# --- tests/model_inheritance, update_only_fields, force_insert_update ---------------------------------
@model struct DxaPlace
    name = CharField(max_length = 50)
    Meta(table = "dxa_place")
end
@model struct DxaRestaurant <: DxaPlace
    serves_pizza = BooleanField(default = false)
    Meta(table = "dxa_restaurant")
end
@model struct DxaPerson
    name = CharField(max_length = 20)
    Meta(table = "dxa_person")
end

redirect_stdout(devnull) do
    ms = [DxaArticle, DxaFeaturedArticle, DxaR, DxaRChild, DxaRChildChild, DxaS, DxaOrigin, DxaPlace, DxaRestaurant, DxaPerson]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
"The SQL statements `f()` runs."
function dxa_sql(f)
    seen = String[]
    execute_wrapper((ex, sql, ps, ctx) -> (push!(seen, sql); ex(sql, ps))) do
        f()
    end
    seen
end

@testset "django basic: refresh_from_db(from_queryset) (#499)" begin
  port_block() do                     # ModelRefreshTests.test_refresh_for_update
    a = create(DxaArticle; pub_date = DateTime(2024, 1, 1))
    if IS_POSTGRES || IS_MYSQL        # (skipUnlessDBFeature("has_select_for_update"))
        sql = atomic(() -> dxa_sql(() -> refresh!(a; from_queryset = select_for_update(objects(DxaArticle)))))
        @test any(s -> occursin("FOR UPDATE", s), sql)
    end
  end
  port_block() do                     # test_refresh_with_related
    a = create(DxaArticle; pub_date = DateTime(2024, 1, 1))
    fa = create(DxaFeaturedArticle; article = a)
    from_queryset = select_related(objects(DxaFeaturedArticle), :article)
    @test assert_num_queries(1) do
        refresh!(fa; from_queryset)
        @test fa.article.pub_date == a.pub_date
    end
    @test assert_num_queries(2) do
        refresh!(fa)
        @test fa.article.pub_date == a.pub_date
    end
  end
  port_block() do                     # test_refresh_overwrites_queryset_using
    a = create(DxaArticle; pub_date = DateTime(2024, 1, 1))
    from_queryset = using_db(objects(DxaArticle), "nonexistent")
    @test_throws Exception refresh!(a; from_queryset)
    @test refresh!(a; db = "default", from_queryset) === a
  end
  port_block() do                     # test_refresh_overwrites_queryset_fields
    a = create(DxaArticle; pub_date = DateTime(2024, 1, 1))
    headline = "headline"
    update!(filter(DxaArticle; pk = a.pk); headline)
    from_queryset = only(objects(DxaArticle), :pub_date)
    @test assert_num_queries(1) do
        refresh!(a; from_queryset)
        @test a.headline != headline
    end
    @test assert_num_queries(1) do
        refresh!(a; fields = [:headline], from_queryset)
        @test a.headline == headline
    end
  end
  port_block() do                     # test_refresh_copies_fetch_mode_from_plucked_instance
    a = create(DxaArticle; pub_date = DateTime(2024, 1, 1))
    fa = create(DxaFeaturedArticle; article = a)
    fa = get(fetch_mode(objects(DxaFeaturedArticle), FETCH_PEERS); pk = fa.pk)
    refresh!(fa; from_queryset = select_related(fetch_mode(objects(DxaFeaturedArticle), FETCH_RAISE), :article))
    @test fetch_mode(fa) === FETCH_PEERS
    @test fetch_mode(fa.article) === FETCH_RAISE
  end
  port_block() do                     # test_refresh_ignores_fetch_mode_if_no_instance_plucked
    a = create(DxaArticle; pub_date = DateTime(2024, 1, 1))
    fa = get(fetch_mode(objects(DxaFeaturedArticle), FETCH_PEERS); pk = create(DxaFeaturedArticle; article = a).pk)
    refresh!(fa; from_queryset = fetch_mode(objects(DxaFeaturedArticle), FETCH_RAISE))
    @test fetch_mode(fa) === FETCH_PEERS
    @test fetch_mode(fa.article) === FETCH_PEERS
  end
  port_block() do                     # test_refresh_fields_with_deferred (a deferred field stays deferred)
    a = create(DxaArticle; pub_date = DateTime(2024, 1, 1), headline = "x")
    d = get(only(objects(DxaArticle), :pub_date); pk = a.pk)
    refresh!(d)
    @test :headline in Juango.deferred_fields(d) && d.headline == "x"
  end
end

@testset "django delete: keep_parents (#499)" begin
  port_block() do                     # DeletionTests.test_delete_with_keeping_parents
    child = create(DxaRChild)
    parent_id = child.pk
    delete!(child; keep_parents = true)
    @test !exists(filter(DxaRChild; id = parent_id))
    @test exists(filter(DxaR; id = parent_id))
  end
  port_block() do                     # test_delete_with_keeping_parents_relationships
    child = create(DxaRChild)
    parent_id = child.pk
    parent_referent_id = create(DxaS; r = get(DxaR; pk = parent_id)).pk
    delete!(child; keep_parents = true)
    @test !exists(filter(DxaRChild; id = parent_id))
    @test exists(filter(DxaR; id = parent_id))
    @test exists(filter(DxaS; pk = parent_referent_id))

    childchild = create(DxaRChildChild)
    cid = childchild.pk
    parent_referent_id = create(DxaS; r = get(DxaR; pk = cid)).pk
    delete!(childchild; keep_parents = true)
    @test !exists(filter(DxaRChildChild; id = cid))
    @test exists(filter(DxaRChild; id = cid))
    @test exists(filter(DxaR; id = cid))
    @test exists(filter(DxaS; pk = parent_referent_id))
  end
  port_block() do                     # test_keep_parents_does_not_delete_proxy_related
    r_child = create(DxaRChild)
    r_proxy = get(DxaRProxy; pk = r_child.pk)
    create(DxaOrigin; r_proxy)
    @test count(objects(DxaOrigin)) == 1
    delete!(r_child; keep_parents = true)
    @test count(objects(DxaOrigin)) == 1
  end
  port_block() do                     # (without keep_parents the parents go, and what refers to them)
    child = create(DxaRChild)
    create(DxaS; r = get(DxaR; pk = child.pk))
    r = delete!(child)
    @test r.total == 3 && count(objects(DxaR)) == 0 && count(objects(DxaS)) == 0
  end
end

@testset "django NotUpdated (#499)" begin
  port_block() do                     # force_insert_update ForceTests.test_force_update (the NotUpdated part)
    obj = DxaPerson(id = 999, name = "x")
    e = try atomic(() -> save!(obj; force_update = true)); nothing catch e; e end
    @test e isa ObjectNotUpdated && e isa NotUpdated && e.model === DxaPerson && e.msg == "Forced update did not affect any rows."
    @test sprint(showerror, e) == "DxaPerson.NotUpdated: Forced update did not affect any rows."
  end
  port_block() do                     # update_only_fields test_update_fields_not_updated
    obj = create(DxaPerson; name = "Sara")
    delete!(filter(DxaPerson; pk = obj.pk))
    e = try atomic(() -> save!(obj; update_fields = [:name])); nothing catch e; e end
    @test e isa ObjectNotUpdated && e.model === DxaPerson && e.msg == "Save with update_fields did not affect any rows."
  end
  port_block() do                     # model_inheritance test_inherited_not_updated_exception
    obj = DxaRestaurant(id = 999)
    e = try atomic(() -> save!(obj; update_fields = [:name])); nothing catch e; e end
    @test e isa NotUpdated && e.model === DxaRestaurant && DxaPlace in Juango.lineage(e.model)
  end
end

# --- tests/model_inheritance/test_abstract_inheritance.py: several abstract bases (#493) -----------------
# (Django's class Child(ParentA, ParentB): Juango's `@model struct Child <: ParentA` takes the first base, and
# Meta(mixins = [...]) the others, or all of them)
@abstract_model struct DxbParentA
    name = CharField(max_length = 255)
end
@abstract_model struct DxbParentB
    name = IntegerField()
end
@model struct DxbChild
    Meta(mixins = [DxbParentA, DxbParentB], table = "dxb_child")
end
@abstract_model struct DxbRoot
    name = CharField(max_length = 255)
end
@abstract_model struct DxbRootA <: DxbRoot
end
@abstract_model struct DxbRootB <: DxbRoot
    name = IntegerField()
end
@model struct DxbDiamond <: DxbRootA
    Meta(mixins = [DxbRootB], table = "dxb_diamond")
end
@model struct DxbPushedDown <: DxbRootA
    name = IntegerField()
    Meta(mixins = [DxbRootB], table = "dxb_pusheddown")
end
# the issue's case: fields from both TimeStamped and SoftDeletable
@abstract_model struct DxbTimeStamped
    created = DateTimeField(auto_now_add = true)
    modified = DateTimeField(auto_now = true)
    Meta(ordering = ["-created"])
end
@abstract_model struct DxbSoftDeletable
    deleted_at = DateTimeField(null = true, blank = true)
    Meta(ordering = ["deleted_at"], verbose_name = "soft thing")
end
@abstract_model struct DxbOwned
    owner = ForeignKey(DxaPerson; on_delete = :CASCADE, related_name = "%(class)s_set")
    Meta(mixins = [DxbSoftDeletable])                   # (a mixin with mixins of its own)
end
@model struct DxbNote <: DxbTimeStamped
    text = CharField(max_length = 50)
    Meta(mixins = [DxbSoftDeletable], table = "dxb_note")
end
@model struct DxbTicket
    title = CharField(max_length = 50)
    Meta(mixins = [DxbOwned, DxbTimeStamped], table = "dxb_ticket")
end

redirect_stdout(devnull) do
    ms = [DxbChild, DxbDiamond, DxbPushedDown, DxbNote, DxbTicket]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django model_inheritance: several abstract bases (#493)" begin
    gf(T, n) = Juango.getfield_meta(T, n)
    # test_multiple_inheritance_allows_inherited_field: the first base's field
    @test gf(DxbChild, :name).kind === :char && gf(DxbChild, :name).max_length == 255
    # test_diamond_shaped_multiple_inheritance_is_depth_first: Root's, through the first base
    @test gf(DxbDiamond, :name).kind === :char && gf(DxbDiamond, :name).max_length == 255
    # test_target_field_may_be_pushed_down
    @test gf(DxbPushedDown, :name).kind === :int
    # fields from every base, Meta options from the first base that sets them
    @test [f.name for f in Juango.modelmeta(DxbNote).fields] == [:created, :modified, :deleted_at, :text]
    @test Juango.modelmeta(DxbNote).ordering == ["-created"] && Juango.modelmeta(DxbNote).verbose_name == "soft thing"
    @test Set(f.name for f in Juango.modelmeta(DxbTicket).fields) == Set([:owner, :deleted_at, :created, :modified, :title])
    @test Juango.modelmeta(DxbTicket).ordering == ["deleted_at"]
    @test DxbNote <: DxbTimeStamped && !(DxbNote <: DxbSoftDeletable)
    port_block() do
        n = create(DxbNote; text = "hi")
        @test refresh!(n).created !== nothing && n.deleted_at === nothing
        p = create(DxaPerson; name = "Ann")
        t = create(DxbTicket; title = "t", owner = p)
        @test collect(p.dxbticket_set) == [t]
    end
    @test_throws ArgumentError Juango.mixins_of(DxbNote, (mixins = [DxaPerson],))
end

# --- tests/db_functions (json/test_json_array.py, test_uuid.py), aggregation AnyValue, model_fields JSONNull,
# postgres_tests ArraySubquery (#491) -----------------------------------------------------------------------
@model struct DxcAuthor
    name = CharField(max_length = 50)
    alias = CharField(max_length = 50, null = true, blank = true)
    goes_by = CharField(max_length = 50, null = true, blank = true)
    age = PositiveSmallIntegerField(default = 30)
    Meta(table = "dxc_author")
end
@model struct DxcArticle
    authors = ManyToManyField(DxcAuthor; related_name = "articles")
    title = CharField(max_length = 50)
    text = TextField()
    written = DateTimeField()
    Meta(table = "dxc_article")
end
@model struct DxcBook
    author = ForeignKey(DxcAuthor; on_delete = :CASCADE)
    title = CharField(max_length = 50)
    pages = IntegerField(default = 10)
    Meta(table = "dxc_book")
end
@model struct DxcUUIDModel
    uuid = UUIDField(null = true)
    shift = DurationField(null = true)
    Meta(table = "dxc_uuidmodel")
end
@model struct DxcJSONModel
    value = JSONField()
    Meta(table = "dxc_jsonmodel")
end
@model struct DxcNullableJSONModel
    value = JSONField(null = true, blank = true)
    Meta(table = "dxc_nullablejsonmodel")
end

redirect_stdout(devnull) do
    ms = [DxcAuthor, DxcArticle, through(DxcArticle, :authors), DxcBook, DxcUUIDModel, DxcJSONModel, DxcNullableJSONModel]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
dxc_mariadb() = IS_MYSQL && Juango.is_mariadb(Juango.backend())
dxc_uuid_fn() = !IS_MYSQL || (dxc_mariadb() && Juango.mysql_version_tuple(Juango.backend()) >= (11, 7, 0))
dxc_uuid7() = IS_POSTGRES ? Juango.pg_server_version(Juango.backend()) >= 180000 : dxc_uuid_fn()

@testset "django db_functions: JSONArray (#491)" begin
  port_block() do
    create(DxcAuthor; name = "Ivan Ivanov", alias = "iivanov")
    # test_empty
    @test first(annotate(objects(DxcAuthor); json_array = JSONArray())).json_array == []
    # test_basic
    @test first(annotate(objects(DxcAuthor); json_array = JSONArray(Value("name"), F(:name)))).json_array == ["name", "Ivan Ivanov"]
    # test_expressions
    o = first(annotate(objects(DxcAuthor); json_array = JSONArray(Lower(:name), F(:alias), F(:goes_by), Value(30000.15), F(:age) * 2)))
    @test o.json_array == ["ivan ivanov", "iivanov", nothing, 30000.15, 60]
    # test_nested_json_array, test_nested_empty_json_array
    @test first(annotate(objects(DxcAuthor); json_array = JSONArray(F(:name), JSONArray(F(:alias), F(:age))))).json_array == ["Ivan Ivanov", ["iivanov", 30]]
    @test first(annotate(objects(DxcAuthor); json_array = JSONArray(F(:name), JSONArray()))).json_array == ["Ivan Ivanov", []]
    # JSONArrayObjectTests: test_nested_json_array_object, test_nested_json_object_array
    o = first(annotate(objects(DxcAuthor); json_array = JSONArray(JSONObject(name1 = "name", nested_json_object1 = JSONObject(alias1 = "alias", age1 = "age")))))
    @test o.json_array == [Dict("name1" => "Ivan Ivanov", "nested_json_object1" => Dict("alias1" => "iivanov", "age1" => 30))]
    o = first(annotate(objects(DxcAuthor); json_object = JSONObject(name = "name", nested_json_array = JSONArray(JSONObject(alias1 = "alias", age1 = "age")))))
    @test o.json_object == Dict("name" => "Ivan Ivanov", "nested_json_array" => [Dict("alias1" => "iivanov", "age1" => 30)])
    # test_textfield
    create(DxcArticle; title = "The Title", text = "x"^4000, written = DateTime(2024, 1, 1))
    @test first(annotate(objects(DxcArticle); json_array = JSONArray(F(:text)))).json_array == ["x"^4000]
  end
end

@testset "django db_functions: UUID4, UUID7 (#491)" begin
  port_block() do
    if dxc_uuid_fn()
        # test_uuid4
        m1 = create(DxcUUIDModel); m2 = create(DxcUUIDModel)
        update!(objects(DxcUUIDModel); uuid = UUID4())
        refresh!(m1); refresh!(m2)
        @test m1.uuid isa Juango.UUID && Int((m1.uuid.value >> 76) & 0xf) == 4 && m1.uuid != m2.uuid
        # test_uuid4_lookup
        m = create(DxcUUIDModel; uuid = UUID4())
        @test get(DxcUUIDModel; uuid = m.uuid) == m
    else
        # test_uuid4_unsupported
        @test_throws NotSupportedError(dxc_mariadb() ? "UUID4 requires MariaDB version 11.7 or later." : "UUID4 is not supported on MySQL.") update!(objects(DxcUUIDModel); uuid = UUID4())
    end
    if dxc_uuid7()
        # test_uuid7
        m1 = create(DxcUUIDModel); m2 = create(DxcUUIDModel)
        update!(objects(DxcUUIDModel); uuid = UUID7())
        refresh!(m1); refresh!(m2)
        @test m1.uuid isa Juango.UUID && Int((m1.uuid.value >> 76) & 0xf) == 7 && m1.uuid != m2.uuid
        if !IS_POSTGRES                # test_uuid7_shift_unsupported
            @test_throws NotSupportedError("The shift argument to UUID7 is not supported on this database backend.") update!(objects(DxcUUIDModel); uuid = UUID7(Hour(12)))
        else                           # test_uuid7_shift
            m = create(DxcUUIDModel; uuid = UUID7(Minute(1)))
            ts = Int(m.uuid.value >> 80) / 1000
            @test abs(ts - (time() + 60)) < 5
        end
    else
        # test_uuid7_unsupported
        msg = IS_POSTGRES ? "UUID7 requires PostgreSQL version 18 or later." :
              dxc_mariadb() ? "UUID7 requires MariaDB version 11.7 or later." : "UUID7 is not supported on MySQL."
        @test_throws NotSupportedError(msg) update!(objects(DxcUUIDModel); uuid = UUID7())
    end
    u = Juango.new_uuid7()                   # (SQLite's: RFC 9562's layout)
    @test Int((u.value >> 76) & 0xf) == 7 && Int((u.value >> 62) & 0x3) == 2 && abs(Int(u.value >> 80) / 1000 - time()) < 5
  end
end

@testset "django aggregation: AnyValue (#491)" begin
  port_block() do
    a1 = create(DxcAuthor; name = "a1", age = 30); a2 = create(DxcAuthor; name = "a2", age = 40)
    create(DxcBook; author = a1, title = "b1", pages = 100); create(DxcBook; author = a1, title = "b2", pages = 100)
    create(DxcBook; author = a2, title = "b3", pages = 300)
    if dxc_mariadb()
        @test_throws NotSupportedError("ANY_VALUE is not supported on this database backend.") aggregate(objects(DxcBook); x = AnyValue(:pages))
    else
        # test_any_value: one of the values
        @test aggregate(objects(DxcBook); x = AnyValue(:pages))[:x] in (100, 300)
        # test_any_value_aggregate_clause: per group
        rows = collect(order_by(annotate(values(objects(DxcBook), :author), pages = AnyValue(:pages)), "author"))
        @test [r[:pages] for r in rows] == [100, 300]
        # with a filter
        @test aggregate(objects(DxcBook); x = AnyValue(:pages; filter = Q(title = "b3")))[:x] == 300
    end
  end
end

@testset "django model_fields: JSONNull (#491)" begin
  port_block() do
    @test repr(JSONNull()) == "JSONNull()"                                          # test_repr
    obj = DxcJSONModel(value = JSONNull()); save!(obj)                              # test_save_load
    @test obj.value === nothing
    @test create(DxcJSONModel; value = JSONNull()).value === nothing                # test_create
    obj = create(DxcJSONModel; value = Dict("key" => "value"))                      # test_update
    update!(objects(DxcJSONModel); value = JSONNull())
    @test refresh!(obj).value === nothing
    @test count(filter(DxcJSONModel; value = JSONNull())) == 3
    # test_filter
    json_null = create(DxcNullableJSONModel; value = JSONNull())
    sql_null = create(DxcNullableJSONModel; value = nothing)
    @test collect(filter(DxcNullableJSONModel; value = JSONNull())) == [json_null]
    @test collect(filter(DxcNullableJSONModel; value__isnull = true)) == [sql_null]
    @test collect(filter(DxcNullableJSONModel; value = nothing)) == [sql_null]      # (nothing is SQL NULL: Django after its deprecation)
    @test collect(exclude(DxcNullableJSONModel; value = JSONNull())) == [sql_null] || collect(exclude(DxcNullableJSONModel; value = JSONNull())) == []
    # test_filter_in
    obj2 = create(DxcNullableJSONModel; value = [1])
    @test Set(o.pk for o in filter(DxcNullableJSONModel; value__in = [JSONNull(), [1], "foo"])) == Set([json_null.pk, obj2.pk])
    # test_key_transform_exact_filter
    o = create(DxcNullableJSONModel; value = Dict("key" => nothing))
    create(DxcNullableJSONModel; value = Dict("other" => 1))
    @test collect(filter(DxcNullableJSONModel; value__key = JSONNull())) == [o]
    # test_case_expression_with_jsonnull_then
    obj = create(DxcJSONModel; value = Dict("key" => "value"))
    update!(filter(DxcJSONModel; pk = obj.pk); value = Case(When(Q(pk = obj.pk); then = JSONNull())))
    @test refresh!(obj).value === nothing
  end
end

if IS_POSTGRES
@testset "django postgres_tests: ArraySubquery (#491)" begin
  port_block() do
    a = create(DxcAuthor; name = "a"); create(DxcAuthor; name = "empty")
    create(DxcBook; author = a, title = "b", pages = 2); create(DxcBook; author = a, title = "a", pages = 1)
    qs = order_by(annotate(objects(DxcAuthor); titles = ArraySubquery(order_by(values(filter(DxcBook; author = OuterRef(:pk)), :title), "title")),
                                              pages = ArraySubquery(order_by(values(filter(DxcBook; author = OuterRef(:pk)), :pages), "pages"))), "name")
    rows = collect(qs)
    @test rows[1].titles == ["a", "b"] && rows[1].pages == [1, 2]
    @test rows[2].titles == [] && rows[2].pages == []
  end
end
else
@testset "django postgres_tests: ArraySubquery elsewhere (#491)" begin
    @test_throws NotSupportedError collect(annotate(objects(DxcAuthor); t = ArraySubquery(values(filter(DxcBook; author = OuterRef(:pk)), :title))))
end
end

