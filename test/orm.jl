# orm: julia --project=test test/orm.jl   (JUANGO_TEST_DATABASE picks the database; see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "orm: basics" begin
    ann = ann_author()
    bob = create(Author; name = "Bob")
    @test ann.id isa Int && ann.pk == ann.id
    a1 = create(Article; title = "Julia rocks", body = "Fast & fun", author = ann, views = 10, published = true, status = "p")
    a2 = create(Article; title = "Django in Julia", body = "Batteries", author = ann, views = 5)
    a3 = create(Article; title = "Bob's post", author = bob, views = 1, rating = 4.5)
    @test a1.created isa DateTime && a1.updated isa DateTime
    @test count(Article) == 3
    @test [a.title for a in objects(Article)] == ["Bob's post", "Django in Julia", "Julia rocks"]   # Meta ordering -id
    @test [a.title for a in order_by(Article, "views")] == ["Bob's post", "Django in Julia", "Julia rocks"]
    @test objects(Article) |> order_by("-views") |> first == a1
    @test get(Article; title = "Julia rocks") == a1
    @test_throws DoesNotExist get(Article; title = "nope")
    @test_throws MultipleObjectsReturned get(Article; author = ann)
    @test count(filter(Article; title__icontains = "JULIA")) == 2
    @test count(filter(Article; title__contains = "julia")) == 0
    @test count(filter(Article; title__startswith = "Julia")) == 1
    @test count(filter(Article; title__endswith = "post")) == 1
    @test count(filter(Article; views__gte = 5)) == 2
    @test count(filter(Article; views__in = [1, 10])) == 2
    @test count(filter(Article; rating__isnull = true)) == 2
    @test count(filter(Article; author__name = "Ann")) == 2
    @test count(filter(Article; author__name__iexact = "bob")) == 1
    @test count(filter(Author; articles__views__gt = 8)) == 1          # reverse relation lookup
    @test count(filter(Article, Q(views = 1) | Q(published = true))) == 2
    @test count(filter(Article, !Q(author = ann))) == 1
    @test count(exclude(Article; author = ann)) == 1
    @test count(filter(Article; title__icontains = "100%")) == 0       # LIKE wildcard escaped
    @test exists(filter(Article; published = true)) && !exists(filter(Article; views = 999))
    @test isempty(none(Article)) && collect(none(Article)) == Article[]
    @test values_list(order_by(Article, "views"), :views; flat = true) == [1, 5, 10]
    @test aggregate(objects(Article), :sum, :views) == 16
    @test aggregate(filter(Article; author = ann), :max, :views) == 10
    @test length(order_by(Article, "views")[1:2]) == 2
    @test order_by(Article, "views")[2] == a2
    @test [a.title for a in order_by(Article, "views")[2:3]] == ["Django in Julia", "Julia rocks"]
    @test collect(values(filter(Article; id = a1.id), :title, :views)) == [Dict(:title => "Julia rocks", :views => 10)]
    @test count(filter(Article; created__year = year(now()))) == 3

    # FK access & reverse relations
    @test a1.author == ann && a1.author_id == ann.id && a1.author.name == "Ann"
    @test count(ann.articles) == 2
    @test a1.shout == "JULIA ROCKS"                                     # tattr-computed property

    # update / save
    a2.title = "Changed"
    save!(a2)
    @test get(Article; id = a2.id).title == "Changed"
    @test update!(filter(Article; author = ann); views = 0) == 2
    @test refresh!(a1).views == 0
    a1.author = bob
    save!(a1)
    @test count(bob.articles) == 2

    # get_or_create / update_or_create
    c, created = get_or_create(Author; name = "Cy", defaults = Dict(:email => "cy@x.io"))
    @test created && c.email == "cy@x.io"
    c2, created2 = get_or_create(Author; name = "Cy")
    @test !created2 && c2 == c
    c3, created3 = update_or_create(Author; name = "Cy", defaults = Dict(:email => "new@x.io"))
    @test !created3 && c3.email == "new@x.io"

    # validation
    bad = Article(title = "x"^60, author = ann, status = "z")
    errs = model_errors(bad)
    @test haskey(errs, :title) && haskey(errs, :status)
    @test haskey(model_errors(Author(name = "Ann")), :name)              # unique
    @test haskey(model_errors(Author(name = "Zed", email = "nope")), :email)
    @test_throws ArgumentError Article(nosuchfield = 1)

    # on_delete behaviours
    t = create(Tag; label = "t", article = a3)
    lk = create(Locked; article = a2)
    @test_throws ProtectedError delete!(a2)
    # #179: the error carries the blocking rows, and protected_message makes a sentence of them
    pe = try delete!(a2); nothing catch e; e end
    @test pe isa ProtectedError && pe.model === Article && count(pe.protected_objects) == 1
    @test protected_message(pe) == "Can't delete this article: 1 $(Juango.modelmeta(Locked).verbose_name) still refers to it (“$(lk)”)."
    lk2 = create(Locked; article = a2)
    pe = try delete!(a2); nothing catch e; e end
    @test startswith(protected_message(pe), "Can't delete this article: 2 $(Juango.modelmeta(Locked).verbose_name_plural) still refer to it (")
    @test occursin("and 1 more", protected_message(pe; limit = 1))
    @test protected_message(ProtectedError("plain")) == "plain"
    delete!(lk2)
    delete!(lk)
    delete!(a3)
    @test refresh!(t).article === nothing                               # SET_NULL
    n_before = count(Article)
    delete!(bob)                                                        # CASCADE
    @test count(Article) == n_before - 1
    @test delete!(filter(Tag; label = "t")).total == 1 && delete!(filter(Tag; label = "nope")) == (total = 0, counts = Dict{String,Int}())

    # transactions
    try
        atomic() do
            create(Author; name = "Rollback")
            error("fail")
        end
    catch
    end
    @test !exists(filter(Author; name = "Rollback"))
    atomic(() -> create(Author; name = "Committed"))
    @test exists(filter(Author; name = "Committed"))

    # on_commit
    ran = String[]
    on_commit(() -> push!(ran, "now"))                                  # no transaction: at once
    @test ran == ["now"]
    atomic() do
        on_commit(() -> push!(ran, "outer"))
        @test ran == ["now"]
        try
            atomic() do
                on_commit(() -> push!(ran, "dropped"))
                error("inner fails")
            end
        catch
        end
        atomic(() -> on_commit(() -> push!(ran, "inner")))
        @test ran == ["now"]
    end
    @test ran == ["now", "outer", "inner"]
    try
        atomic() do
            on_commit(() -> push!(ran, "rolled back"))
            error("fail")
        end
    catch
    end
    @test length(ran) == 3
    atomic() do
        on_commit(() -> error("boom"); robust = true)
        on_commit(() -> push!(ran, "after robust"))
    end
    @test ran[end] == "after robust"
    rollback_after() do
        _, cbs = capture_on_commit_callbacks(execute = true) do
            on_commit(() -> push!(ran, "captured"))
        end
        @test length(cbs) == 1 && ran[end] == "captured"
    end
    @test !Juango.in_atomic()
end

@testset "async API" begin
    a = fetch(acreate(Author; name = "Async Ann"))
    @test a isa Author && a.id !== nothing
    t1, t2 = acount(filter(Author; name = "Async Ann")), aexists(filter(Author; name = "Nobody async"))
    @test t1 isa Task && fetch(t1) == 1 && fetch(t2) == false
    @test fetch(aget(Author; name = "Async Ann")) == a && fetch(afirst(filter(Author; name = "Async Ann"))) == a
    @test [x.name for x in fetch(acollect(filter(Author; name = "Async Ann")))] == ["Async Ann"]
    @test_throws DoesNotExist Juango.await_task(aget(Author; name = "Nobody async"))
    o, created = fetch(aget_or_create(Author; name = "Async Bob"))
    @test created && fetch(aupdate!(filter(Author; id = o.id); name = "Async Bobby")) == 1
    @test fetch(arefresh!(o)).name == "Async Bobby"
    @test [x.name for x in aiterator(filter(Author; name__startswith = "Async "); chunk_size = 1)] |> sort == ["Async Ann", "Async Bobby"]
    # inside a transaction it runs in the calling task, so it sees uncommitted rows
    rollback_after() do
        create(Author; name = "Async Tx")
        @test fetch(acount(filter(Author; name = "Async Tx"))) == 1
        @test length(collect(aiterator(filter(Author; name = "Async Tx")))) == 1
    end
    @test fetch(adelete!(filter(Author; name__startswith = "Async "))).total >= 2
    add = sync_to_async((x, y) -> x + y)
    @test fetch(add(2, 3)) == 5
    @test Juango.to_response(run_async(() -> "from a task")).body == Vector{UInt8}("from a task")
end

@testset "relations: joins, select_related, prefetch_related" begin
    sel(qs) = Juango.select_sql(qs)[1]
    nq(f) = last(count_queries(f))
    A = create(Author; name = "Rel A")
    B = create(Author; name = "Rel B")
    C = create(Author; name = "Rel C")          # no articles
    a1 = create(Article; title = "rel-a1", author = A, published = true)
    a2 = create(Article; title = "rel-a2", author = A, published = false)
    b1 = create(Article; title = "rel-b1", author = B, published = true)
    t0 = create(Tag; label = "rel-none")
    tx = create(Tag; label = "rel-x", article = a1)
    ty = create(Tag; label = "rel-y", article = b1)
    rel = filter(Author; name__startswith = "Rel ")
    reltags = filter(Tag; label__startswith = "rel-")
    names(qs) = sort([x.name for x in qs])
    labels(qs) = sort([x.label for x in qs])

    # --- joins instead of IN subqueries ---------------------------------------------------
    @test occursin("INNER JOIN", sel(filter(Article; author__name = "Rel A"))) &&
          !occursin("IN (SELECT", sel(filter(Article; author__name = "Rel A")))
    @test occursin("LEFT OUTER JOIN", sel(filter(Tag; article__title = "rel-a1")))
    @test !occursin("JOIN", sel(filter(Article; author__id = A.id)))
    @test sort([x.title for x in filter(Article; author__name = "Rel A")]) == ["rel-a1", "rel-a2"]
    @test labels(filter(Tag; article__author__name = "Rel A")) == ["rel-x"]

    # reverse relations: DISTINCT, and the same-row rule within one filter() call
    @test occursin("SELECT DISTINCT", sel(filter(Author; articles__published = true)))
    @test names(filter(rel; articles__title__startswith = "rel-a")) == ["Rel A"]
    @test count(filter(rel; articles__title__startswith = "rel-a")) == 1
    @test isempty(filter(rel; articles__title = "rel-a2", articles__published = true))
    @test names(filter(filter(rel; articles__title = "rel-a2"); articles__published = true)) == ["Rel A"]
    @test names(filter(rel, Q(articles__title = "rel-a2") & Q(articles__published = true))) == String[]
    @test names(filter(rel; articles__isnull = true)) == ["Rel C"]
    @test names(filter(rel; articles__isnull = false)) == ["Rel A", "Rel B"]

    # negation uses EXISTS: rows without the related object survive an exclude
    @test labels(exclude(reltags; article__title = "rel-a1")) == ["rel-none", "rel-y"]
    @test names(exclude(rel; articles__published = false)) == ["Rel B", "Rel C"]
    @test labels(filter(reltags, !Q(article__author__name = "Rel B"))) == ["rel-none", "rel-x"]
    # OR across a nullable FK keeps rows whose FK is NULL
    @test labels(filter(reltags, Q(article__title = "rel-a1") | Q(label = "rel-none"))) == ["rel-none", "rel-x"]

    # ordering across a foreign key, also combined with DISTINCT
    @test [x.title for x in order_by(filter(Article; title__startswith = "rel-"), "-author__name", "title")] == ["rel-b1", "rel-a1", "rel-a2"]
    @test [x.name for x in order_by(filter(rel; articles__published = true), "name")] == ["Rel A", "Rel B"]
    @test [t.label for t in order_by(filter(reltags; article__isnull = false), "article__author__name")] == ["rel-x", "rel-y"]

    # counts, aggregates, updates and deletes over joined querysets
    @test aggregate(filter(Article; author__name = "Rel A"), :count, :id) == 2
    @test aggregate(filter(rel; articles__published = true), :count, :id) == 2
    @test update!(filter(Article; author__name = "Rel B"); views = 9) == 1 && get(Article; id = b1.id).views == 9
    @test count(filter(Article; id__in = filter(Article; author__name = "Rel A"))) == 2

    # --- select_related ---------------------------------------------------------------------
    arts, n = count_queries(() -> collect(select_related(filter(Article; title__startswith = "rel-"), :author)))
    @test n == 1 && length(arts) == 3
    @test nq(() -> [x.author.name for x in arts]) == 0
    tags, n = count_queries(() -> collect(order_by(select_related(reltags, :article__author), "label")))
    @test n == 1
    @test nq(() -> [t.article === nothing ? nothing : t.article.author.name for t in tags]) == 0
    @test [t.article === nothing ? nothing : t.article.author.name for t in tags] == [nothing, "Rel A", "Rel B"]
    @test occursin("LEFT OUTER JOIN", sel(select_related(reltags, :article)))
    @test_throws Juango.LookupError select_related(Author, :articles)
    @test count(select_related(filter(Article; title__startswith = "rel-"), :author)) == 3

    # --- prefetch_related -------------------------------------------------------------------
    authors, n = count_queries(() -> collect(order_by(prefetch_related(rel, :articles), "name")))
    @test n == 2
    @test nq(() -> [count(x.articles) for x in authors]) == 0
    @test [count(x.articles) for x in authors] == [2, 1, 0]
    @test nq(() -> [[y.title for y in x.articles] for x in authors]) == 0
    @test nq(() -> (first(authors[1].articles), exists(authors[3].articles))) == 0
    @test count(filter(authors[1].articles; published = true)) == 1          # further filtering queries again

    authors = collect(order_by(prefetch_related(rel, Prefetch(:articles; queryset = filter(Article; published = true), to_attr = :pub)), "name"))
    @test [length(x.pub) for x in authors] == [1, 1, 0] && authors[1].pub[1].title == "rel-a1"
    # (and in a template, as Django's: propertynames doesn't list to_attr names, #263)
    @test render(Template("{% for a in authors %}{{ a.pub|length }}{% endfor %}"), Dict{String,Any}("authors" => authors)) == "110"

    authors, n = count_queries(() -> collect(order_by(prefetch_related(rel, :articles__tag_set), "name")))
    @test n == 3
    @test nq(() -> sort([t.label for x in authors for y in x.articles for t in y.tag_set])) == 0
    @test sort([t.label for x in authors for y in x.articles for t in y.tag_set]) == ["rel-x", "rel-y"]

    tags, n = count_queries(() -> collect(prefetch_related(reltags, :article)))
    @test n == 2 && nq(() -> [t.article for t in tags]) == 0
    @test_throws Juango.LookupError collect(prefetch_related(rel, :nonsense))

    # --- the admin change list doesn't run a query per row ----------------------------------
    c = Client()
    force_login!(c, root_user())
    n1 = nq(() -> get(c, "/admin/project/article/"))
    for i in 1:5
        create(Article; title = "rel-extra-$i", author = create(Author; name = "Rel Extra $i"))
    end
    n2 = nq(() -> get(c, "/admin/project/article/"))
    @test n2 == n1
end

@testset "many-to-many" begin
    nq(f) = last(count_queries(f))
    b = Juango.backend()
    # (the join table: the model's table and the field's name, project_essay_topics, as Django's, #240)
    @test Juango.table_exists(b, "project_essay_topics")
    @test Set(Juango.table_columns(b, "project_essay_topics")) == Set(["id", "essay_id", "topic_id"])
    st = Juango.models_state()["project_essay_topics"]
    @test st.unique_together == [["essay_id", "topic_id"]] && st.app == "project"

    julia, web, db = create(Topic; name = "julia"), create(Topic; name = "web"), create(Topic; name = "db")
    e1 = create(Essay; title = "Fast web apps")
    e2 = create(Essay; title = "Databases")
    @test count(e1.topics) == 0
    add!(e1.topics, julia, web)
    add!(e1.topics, julia)                              # already there: skipped
    add!(e2.topics, db.id, julia)                       # ids work too
    @test sort([t.name for t in e1.topics]) == ["julia", "web"]
    @test count(julia.essays) == 2 && count(db.essays) == 1
    @test_throws IntegrityError Juango.execute("INSERT INTO " * Juango.qname("project_essay_topics") * " (" * Juango.qname("essay_id") * ", " * Juango.qname("topic_id") * ") VALUES (?, ?)", [e1.id, julia.id])
    @test_throws ArgumentError add!(filter(Topic; name = "x"), julia)
    @test_throws ArgumentError add!(Essay(title = "unsaved").topics, julia)

    # lookups in both directions
    @test sort([e.title for e in filter(Essay; topics__name = "julia")]) == ["Databases", "Fast web apps"]
    @test [e.title for e in filter(Essay; topics = web)] == ["Fast web apps"]
    @test [t.name for t in order_by(filter(Topic; essays__title = "Databases"), "name")] == ["db", "julia"]
    @test count(filter(Essay; topics__name__in = ["web", "db"])) == 2
    @test [e.title for e in exclude(Essay; topics__name = "web")] == ["Databases"]
    @test isempty(filter(Essay; topics__name = "web", topics__name__startswith = "j"))     # one join, same row
    @test count(filter(filter(Essay; topics__name = "web"); topics__name = "julia")) == 1  # two joins
    e3 = create(Essay; title = "")
    @test [e.title for e in filter(Essay; topics__isnull = true)] == [""]
    @test sort([t.name for t in filter(Topic; essays__isnull = false)]) == ["db", "julia", "web"]

    # changing the relation
    remove!(e1.topics, web)
    @test [t.name for t in e1.topics] == ["julia"]
    set!(e1.topics, [web, db])
    @test sort([t.name for t in e1.topics]) == ["db", "web"]
    clear!(e1.topics)
    @test count(e1.topics) == 0 && count(julia.essays) == 1
    set!(e1.topics, [julia, web])

    # deleting either side removes its rows in the join table
    tmp = create(Topic; name = "tmp")
    add!(e1.topics, tmp)
    delete!(tmp)
    @test sort([t.name for t in e1.topics]) == ["julia", "web"]
    gone = create(Essay; title = "gone")
    add!(gone.topics, julia)
    delete!(gone)
    @test count(julia.essays) == 2

    # prefetching
    essays, n = count_queries(() -> collect(order_by(prefetch_related(filter(Essay; title__in = ["Fast web apps", "Databases"]), :topics), "title")))
    @test n == 2      # essays, then the topics joined to their links
    @test nq(() -> [sort([t.name for t in e.topics]) for e in essays]) == 0
    @test [sort([t.name for t in e.topics]) for e in essays] == [["db", "julia"], ["julia", "web"]]
    @test count(filter(essays[1].topics; name = "db")) == 1
    add!(essays[1].topics, web)                      # prefetched querysets keep their add!/remove! context
    @test count(filter(Essay; title = "Databases", topics = web)) == 1
    topics = collect(order_by(prefetch_related(filter(Topic; name__in = ["julia", "db"]), :essays), "name"))
    @test nq(() -> [count(t.essays) for t in topics]) == 0
    @test [count(t.essays) for t in topics] == [1, 2]

    # self-referential, not symmetrical
    ann, bob = create(Person; name = "Ann"), create(Person; name = "Bob")
    add!(ann.friends, bob)
    @test [p.name for p in ann.friends] == ["Bob"] && count(bob.friends) == 0
    @test [p.name for p in bob.person_set] == ["Ann"]
    @test [p.name for p in filter(Person; friends__name = "Bob")] == ["Ann"]
    @test Set(Juango.table_columns(b, "project_person_friends")) == Set(["id", "from_person_id", "to_person_id"])

    # self-referential and symmetrical (the default for :self)
    cy = create(Person; name = "Cy")
    add!(ann.pals, bob, cy)
    @test sort([p.name for p in ann.pals]) == ["Bob", "Cy"] && [p.name for p in bob.pals] == ["Ann"]
    add!(bob.pals, ann)                                         # already there both ways
    @test count(objects(Juango.through_model(Juango.modelmeta(Person).m2m[2]))) == 4
    remove!(cy.pals, ann)
    @test [p.name for p in ann.pals] == ["Bob"] && count(cy.pals) == 0
    add!(cy.pals, cy)                                           # a relation to itself is one row
    @test [p.name for p in cy.pals] == ["Cy"]
    clear!(bob.pals)
    @test count(ann.pals) == 0 && count(bob.pals) == 0
    @test sort([p.name for p in filter(Person; pals__name = "Cy")]) == ["Cy"]
    @test_throws ArgumentError ManyToManyField(Topic; symmetrical = true)
    @test ManyToManyField(:self; through = :Membership).symmetrical        # (allowed, as Django's since 3.0)

    # custom intermediate model
    chess = create(Club; name = "Chess")
    add!(chess.members, ann; through_defaults = Dict(:role => "chair"))
    add!(chess.members, bob)
    @test sort([p.name for p in chess.members]) == ["Ann", "Bob"]
    @test get(Membership; person = ann).role == "chair" && get(Membership; person = bob).role == "member"
    @test [c.name for c in ann.clubs] == ["Chess"]
    @test [c.name for c in filter(Club; members__name = "Bob")] == ["Chess"]

    # ModelForm with a many-to-many field
    f = ModelForm(Essay; data = Dict("title" => "Formed", "topics" => [string(julia.id), string(db.id)]))
    @test is_valid(f)
    e = save!(f)
    @test sort([t.name for t in e.topics]) == ["db", "julia"]
    html = string(f[:topics].form |> as_p)
    @test occursin("multiple", html) && occursin("value=\"$(julia.id)\" selected", html)
    f = ModelForm(Essay; data = Dict("title" => "Formed", "topics" => [string(julia.id)]), instance = e)
    @test is_valid(f) && [t.name for t in save!(f).topics] == ["julia"]
    @test !is_valid(ModelForm(Essay; data = Dict("title" => "x", "topics" => ["999999"])))
    f2 = ModelForm(Essay; instance = e)
    @test occursin("value=\"$(julia.id)\" selected", string(as_p(f2)))
    f3 = ModelForm(Club; data = Dict("name" => "Empty"))
    @test !is_valid(f3) && haskey(f3.errors, :members)      # not blank: at least one required

    # admin add form saves the relation
    Admin.register!(Essay; list_display = [:title])
    c = Client()
    force_login!(c, root_user())
    r = get(c, "/admin/project/essay/add/")
    @test r.status == 200 && occursin("name=\"topics\"", text(r)) && occursin("multiple", text(r))
    r = post(c, "/admin/project/essay/add/", Dict("title" => "From admin", "topics" => [string(web.id)]))
    @test r.status == 302 && [t.name for t in get(Essay; title = "From admin").topics] == ["web"]
    Admin.unregister!(Essay)
end

@testset "managers" begin
    hidden = create(Essay; title = "Hidden", deleted = true)
    @test !exists(filter(Essay; title = "Hidden"))
    @test exists(filter(base_objects(Essay); title = "Hidden"))
    @test_throws DoesNotExist get(Essay; id = hidden.id)
    @test get(base_objects(Essay); id = hidden.id).title == "Hidden"
    add!(hidden.topics, create(Topic; name = "secret"))
    @test count(get(Topic; name = "secret").essays) == 0         # reverse relations use the default queryset
    @test all(e -> !isempty(e.topics), objects(Essay, :with_topics))
    @test count(objects(Essay, :with_topics)) < count(Essay)
    @test_throws ArgumentError objects(Essay, :nope)
    @test [e.title for e in objects(Essay) |> untitled] == [""]
    # the admin lists the default queryset, or its own `queryset`
    c = Client()
    force_login!(c, root_user())
    Admin.register!(Essay; list_display = [:title])
    @test !occursin("Hidden", text(get(c, "/admin/project/essay/")))
    @test get(c, "/admin/project/essay/$(hidden.id)/change/").status == 302      # (not in its queryset: missing, back to the index)
    Admin.register!(Essay; list_display = [:title], queryset = req -> filter(base_objects(Essay); title__startswith = "H"))
    r = get(c, "/admin/project/essay/")
    @test occursin("Hidden", text(r)) && !occursin("Databases", text(r))
    @test get(c, "/admin/project/essay/$(hidden.id)/change/").status == 200
    Admin.unregister!(Essay)
    delete!(filter(base_objects(Essay); title = "Hidden"))
    @test !exists(filter(base_objects(Essay); title = "Hidden"))
end

@testset "expressions and aggregation" begin
    sel(qs) = Juango.select_sql(qs)[1]
    A, B, C = create(Author; name = "Ex A"), create(Author; name = "Ex B"), create(Author; name = "Ex C")
    create(Article; title = "ex-1", author = A, views = 10, published = true, rating = 4.0)
    create(Article; title = "ex-2", author = A, views = 30, published = false, rating = 2.0)
    create(Article; title = "ex-3", author = B, views = 5, published = true)
    exa = filter(Article; title__startswith = "ex-")
    exau = filter(Author; name__startswith = "Ex ")
    titles(qs) = [x.title for x in order_by(qs, "title")]

    # --- annotate with aggregates (GROUP BY, HAVING) --------------------------------------------
    rows = collect(order_by(annotate(exau; n = Count(:articles)), "name"))
    @test [r.n for r in rows] == [2, 1, 0]
    @test occursin("GROUP BY", sel(annotate(exau; n = Count(:articles))))
    q = filter(annotate(exau; n = Count(:articles)); n__gte = 1)
    @test occursin("HAVING", sel(q)) && sort([a.name for a in q]) == ["Ex A", "Ex B"]
    @test count(q) == 2
    # NULL sorts differently per database (last on SQLite, first on Postgres), so coalesce
    @test [a.name for a in order_by(annotate(exau; total = Coalesce(Sum(:articles__views), Value(0))), "-total")] == ["Ex A", "Ex B", "Ex C"]
    rows = collect(order_by(annotate(exau; pub = Count(:articles; filter = Q(articles__published = true))), "name"))
    @test [r.pub for r in rows] == [1, 1, 0]
    # a HAVING on an aggregate with a filter: the filter's columns aren't grouped by, the groups stay whole (#316)
    q = order_by(filter(annotate(exau; nv = Count(:articles; filter = Q(articles__views__gte = 1))); nv__gt = 0), "-nv", "name")
    @test !occursin("views", match(r"GROUP BY (.*?) HAVING", sel(q))[1]) && [(a.name, a.nv) for a in q] == [("Ex A", 2), ("Ex B", 1)]
    rows = collect(order_by(annotate(exau; n = Count(:articles), mx = Max(:articles__views)), "name"))
    @test [(r.n, r.mx) for r in rows] == [(2, 30), (1, 5), (0, nothing)]
    @test [a.name for a in annotate(exau; n = Count(:articles)) |> filter(n = 0)] == ["Ex C"]

    # --- FilteredRelation ----------------------------------------------------------------------
    pubrel = annotate(exau; pub = FilteredRelation(:articles; condition = Q(articles__published = true)))
    rows = collect(order_by(annotate(pubrel; n = Count(:pub), v = Sum(:pub__views)), "name"))
    @test [(r.n, r.v) for r in rows] == [(1, 10), (1, 5), (0, nothing)]
    @test occursin(r"LEFT OUTER JOIN \S+ \S+ ON .* AND", sel(annotate(pubrel; n = Count(:pub))))
    @test sort([a.name for a in filter(pubrel; pub__views__gte = 5)]) == ["Ex A", "Ex B"]
    @test isempty(filter(pubrel; pub__title = "ex-2"))                     # ex-2 isn't published
    @test [a.name for a in filter(pubrel; pub__isnull = true)] == ["Ex C"]
    @test sort([a.name for a in exclude(pubrel; pub__views = 10)]) == ["Ex B", "Ex C"]
    @test aggregate(pubrel; n = Count(:pub))[:n] == 2
    @test values_list(order_by(filter(pubrel; pub__isnull = false), "pub__views"), :name; flat = true) == ["Ex B", "Ex A"]
    viewed = annotate(exa; who = FilteredRelation(:author; condition = Q(author__name = "Ex A")))
    @test titles(filter(viewed; who__isnull = false)) == ["ex-1", "ex-2"]
    @test_throws Juango.LookupError collect(annotate(exau; x = FilteredRelation(:articles; condition = Q(published = true))) |> filter(x__id = 1))
    @test_throws ArgumentError collect(annotate(exau; x = FilteredRelation(:articles; condition = Q(articles__author__name = "y"))) |> filter(x__id = 1))

    # --- custom lookups and transforms ------------------------------------------------------------
    try
        register_lookup("notequal"; kinds = [:char, :text]) do lhs, rhs
            "$lhs <> $rhs"
        end
        register_lookup("divisible_by"; kinds = :int, prepare = Int) do lhs, rhs
            "MOD($lhs, $rhs) = 0"
        end
        register_transform("lower"; kinds = [:char, :text]) do lhs
            "LOWER($lhs)"
        end
        register_transform("len"; kinds = [:char, :text], output = :int) do lhs
            (Juango.backend() isa Juango.SQLiteBackend ? "LENGTH" : "CHAR_LENGTH") * "($lhs)"
        end
        @test titles(filter(exa; title__notequal = "ex-2")) == ["ex-1", "ex-3"]
        @test titles(exclude(exa; title__notequal = "ex-2")) == ["ex-2"]
        @test titles(filter(exa; views__divisible_by = 10)) == ["ex-1", "ex-2"]
        @test_throws Juango.LookupError collect(filter(exa; views__notequal = 3))            # not for integers
        @test sort([a.name for a in filter(exau; name__lower = "ex a")]) == ["Ex A"]
        @test sort([a.name for a in filter(exau; name__lower__startswith = "ex ")]) == ["Ex A", "Ex B", "Ex C"]
        @test [a.name for a in filter(exau; name__lower__len__gte = 5)] == []
        @test length(collect(filter(exau; name__len = 4))) == 3
        @test titles(filter(exa; title__len__divisible_by = 4)) == ["ex-1", "ex-2", "ex-3"]
        @test count(filter(exa, Q(title__lower__notequal = "ex-1") | Q(views = 10))) == 3
        @test titles(filter(exa; title__notequal = F(:title))) == []
        @test titles(filter(exa; author__name__lower = "ex b")) == ["ex-3"]                 # through a relation
    finally
        foreach(Juango.unregister_lookup, ("notequal", "divisible_by", "lower", "len"))
    end
    @test_throws Juango.LookupError collect(filter(exau; name__lower = "x"))

    # --- values(): dict rows, relation paths, GROUP BY ------------------------------------------
    @test collect(values(order_by(exa, "title"), :title, :author__name)) ==
          [Dict(:title => "ex-1", :author__name => "Ex A"), Dict(:title => "ex-2", :author__name => "Ex A"),
           Dict(:title => "ex-3", :author__name => "Ex B")]
    g = order_by(annotate(values(exa, :published); n = Count(:id), v = Sum(:views)), "published")
    @test collect(g) == [Dict(:published => false, :n => 1, :v => 30), Dict(:published => true, :n => 2, :v => 15)]
    @test count(g) == 2
    @test collect(values(objects(Article), :author__name) |> annotate(n = Count()) |> filter(author__name__startswith = "Ex ") |>
                  order_by("author__name")) == [Dict(:author__name => "Ex A", :n => 2), Dict(:author__name => "Ex B", :n => 1)]
    @test values_list(order_by(exa, "title"), :title; flat = true) == ["ex-1", "ex-2", "ex-3"]
    @test values_list(order_by(exa, "title"), :title, :author__name)[3] == ("ex-3", "Ex B")
    @test values_list(order_by(annotate(exau; n = Count(:articles)), "name"), :n; flat = true) == [2, 1, 0]
    # #160: values_list is a lazy QuerySet
    # a queryset (or a vector of them) as a query value is an error, not its string bound as a parameter
    e = try collect(filter(Article; id__in = [values_list(exa, :id; flat = true); values_list(exa, :id; flat = true)])); nothing catch err; err end
    @test e isa ArgumentError && occursin("QuerySet{Article} was used as a query value", e.msg)
    # #185: every field, however many are passed literally (a precompiled caller lost the last one)
    r4 = first(values_list(order_by(exa, "title"), :id, :title, :views, :author_id))
    @test length(r4) == 4 && r4[2] == "ex-1"
    @test length(values_list(exa, :id, :title, :views).values_fields) == 3
    @test length(first(values_list(order_by(exa, "title"), :id, :title, :views, :author_id, :slug))) == 5
    vl = values_list(order_by(exa, "title"), :title; flat = true)
    @test vl isa QuerySet && collect(vl) == ["ex-1", "ex-2", "ex-3"] && first(vl) == "ex-1" && last(vl) == "ex-3"
    @test first(values_list(filter(exa; title = "nope"), :title; flat = true)) === nothing
    @test last(values_list(filter(exa; title = "nope"), :title)) === nothing
    @test count(vl) == 3 && exists(vl) && vl[2:3] == ["ex-2", "ex-3"] && vl[2] == "ex-2" && length(vl) == 3
    @test values_list(order_by(exa, "-title"), :title; flat = true)[1:1] == ["ex-3"]
    @test sort(values_list(exa, :title; flat = true); rev = true) == ["ex-3", "ex-2", "ex-1"]
    @test Set(values_list(exa, :title; flat = true)) == Set(["ex-1", "ex-2", "ex-3"])
    @test order_by(values_list(exa, :title, :author__name), "-title")[1] == ("ex-3", "Ex B")
    nt = first(values_list(order_by(exa, "title"), :title, :views; named = true))
    @test nt isa NamedTuple && nt.title == "ex-1" && keys(nt) == (:title, :views)
    @test distinct(values_list(exa, :author__name; flat = true)) |> collect |> sort == ["Ex A", "Ex B"]
    @test_throws ArgumentError values_list(exa, :title, :views; flat = true)
    @test_throws ArgumentError values_list(exa, :title; flat = true, named = true)
    # as a subquery: one query, not a fetch and a list of parameters
    sub = values_list(filter(exa; title__in = ["ex-1", "ex-2"]), :author_id; flat = true)
    nsub, nq = Juango.count_queries(() -> count(filter(exau; id__in = sub)))
    @test nq == 1 && nsub == length(unique(collect(sub)))
    @test values(values_list(order_by(exa, "title"), :title), :title)[1] == Dict(:title => "ex-1")      # values() turns rows back into Dicts
    @test JSON.parse(String(JsonResponse(values_list(order_by(exa, "title"), :title; flat = true)).body)) == ["ex-1", "ex-2", "ex-3"]
    @test first(values(exa, :id))[:id] isa Integer

    # --- aggregate() -----------------------------------------------------------------------------
    agg = aggregate(exa; total = Sum(:views), n = Count(), mx = Max(:views), avg = Avg(:rating))
    @test agg == Dict(:total => 45, :n => 3, :mx => 30, :avg => 3.0)
    @test aggregate(exau; n = Count(:articles))[:n] == 3
    @test aggregate(exa, :sum, :views) == 45
    @test aggregate(exa; pub = Count(; filter = Q(published = true)))[:pub] == 2

    # --- functions, Case/When --------------------------------------------------------------------
    rows = collect(order_by(annotate(exa; up = Upper(:title), len = Length(:title), both = Concat(:title, Value("/"), :author__name),
                                     r = Coalesce(:rating, Value(0.0)), v = Cast(:views, :float), lo = Lower(Value("ABC"))), "title"))
    @test [r.up for r in rows] == ["EX-1", "EX-2", "EX-3"] && all(r -> r.len == 4, rows)
    @test rows[1].both == "ex-1/Ex A" && rows[3].r == 0.0 && rows[1].v === 10.0 && rows[1].lo == "abc"
    @test titles(filter(annotate(exa; up = Upper(:title)); up = "EX-2")) == ["ex-2"]
    @test all(a -> a.y == year(now()), annotate(exa; y = ExtractYear(:created)))
    @test count(filter(exa; created__lte = Now())) == 3
    kinds = annotate(exa; kind = Case(When(; views__gte = 20, then = "big"), When(Q(published = true); then = "pub"); default = "other"))
    @test [a.kind for a in order_by(kinds, "title")] == ["pub", "big", "pub"]
    @test [a.v for a in order_by(annotate(exa; v = F(:views) * 2 + 1), "title")] == [21, 61, 11]
    @test [a.aname for a in order_by(annotate(exa; aname = F(:author__name)), "title")] == ["Ex A", "Ex A", "Ex B"]

    # --- subqueries --------------------------------------------------------------------------------
    top = values(order_by(filter(Article; author = OuterRef(:id)), "-views"), :title)[1:1]
    @test [a.top for a in order_by(annotate(exau; top = Subquery(top)), "name")] == ["ex-2", "ex-3", nothing]
    @test [a.name for a in filter(exau, Exists(filter(Article; author = OuterRef(:id), published = false)))] == ["Ex A"]
    @test [a.name for a in filter(exau, !Exists(filter(Article; author = OuterRef(:id))))] == ["Ex C"]
    @test count(filter(exa; author__in = filter(Author; name = "Ex A"))) == 2
    @test count(filter(exa; author__in = Subquery(values(filter(Author; name = "Ex B"), :id)))) == 1

    # --- window functions --------------------------------------------------------------------------
    w = annotate(exa; rn = Window(RowNumber(); partition_by = [:author], order_by = ["-views"]),
                 tot = Window(Sum(:views); partition_by = [:author]))
    @test [(a.title, a.rn, a.tot) for a in order_by(w, "title")] == [("ex-1", 2, 40), ("ex-2", 1, 40), ("ex-3", 1, 5)]
    @test [a.prev for a in order_by(annotate(exa; prev = Window(Lag(:views); order_by = ["title"])), "title")] == [nothing, 10, 30]
    # filtering on a window annotation wraps the query
    @test titles(filter(w; rn = 1)) == ["ex-2", "ex-3"] && count(filter(w; rn = 1)) == 2
    @test exists(filter(w; rn__gt = 1)) && !exists(filter(w; rn__gt = 2))
    @test titles(filter(w; rn = 1, views__gt = 6)) == ["ex-2"]            # with the model's own fields
    # plain conditions apply before the window is computed, as in Django
    @test titles(filter(filter(w; rn = 1), title__endswith = "1")) == ["ex-1"]
    @test values_list(order_by(filter(values(w, :title), rn = 1), "-title"), :title; flat = true) == ["ex-3", "ex-2"]
    @test first(order_by(filter(w; rn = 1), "-views")).title == "ex-2"

    # --- F() in filters and updates ------------------------------------------------------------------
    @test titles(filter(exa; views__gt = F(:rating) * 5)) == ["ex-2"]
    @test titles(filter(exa; views = F(:views))) == ["ex-1", "ex-2", "ex-3"]
    @test update!(filter(exa; title = "ex-1"); views = F(:views) + 1) == 1
    @test get(Article; title = "ex-1").views == 11
    update!(exa; views = F(:views) * 2)
    @test values_list(order_by(exa, "title"), :views; flat = true) == [22, 60, 10]
    @test_throws ArgumentError update!(exa; views = F(:author__name))     # a joined field: refused, as Django
    # author__id is the key column itself (no join), so it can be used, as in Django
    @test update!(filter(exa; title = "ex-1"); views = F(:author__id)) == 1 && get(Article; title = "ex-1").views == get(Article; title = "ex-1").author_id
    @test_throws ArgumentError annotate(exa; title = Upper(:title))
end

@testset "model inheritance" begin
    b = Juango.backend()
    cols(t) = Set(Juango.table_columns(b, t))
    nq(f) = last(count_queries(f))

    # --- abstract base models ------------------------------------------------------------------
    @test [f.name for f in Juango.all_fields(Doc)] == [:created, :note, :owner, :title]
    @test cols("project_doc") == Set(["id", "created", "note", "owner_id", "title"]) && !Juango.table_exists(b, "project_stamped")
    @test Doc <: Owned <: Stamped <: Model
    @test Juango.modelmeta(Doc).ordering == ["-id"]
    ann = create(Author; name = "Inh Ann")
    d1 = create(Doc; title = "first", note = "n1", owner = ann)
    d2 = create(Doc; title = "second")
    @test d1.created isa DateTime && d1.owner.name == "Inh Ann"
    @test [d.title for d in objects(Doc)] == ["second", "first"]          # inherited ordering
    @test [d.title for d in filter(Doc; owner__name = "Inh Ann")] == ["first"]

    # --- multi-table inheritance -----------------------------------------------------------------
    @test cols("project_restaurant") == Set(["id", "serves_pizza"]) && cols("project_pizzeria") == Set(["id", "oven"])
    r = create(Restaurant; name = "Pizza Hut", serves_pizza = true)
    plain = create(Place; name = "Library")
    @test count(filter(Place; name = "Pizza Hut")) == 1                  # a Place row too, same id
    @test get(Place; id = r.id).name == "Pizza Hut"
    got = get(Restaurant; name = "Pizza Hut")                             # inherited field lookup (join)
    @test got.id == r.id && got.serves_pizza && got.city == "Wellington"
    @test [x.name for x in filter(Restaurant; city = "Wellington")] == ["Pizza Hut"]
    @test get(Place; id = r.id).restaurant.serves_pizza                  # parent -> child
    @test get(Place; id = plain.id).restaurant === nothing
    @test got.place_ptr isa Place && got.place_ptr.name == "Pizza Hut"   # child -> parent
    @test [p.name for p in filter(Place; restaurant__serves_pizza = true)] == ["Pizza Hut"]
    @test "Library" in [p.name for p in filter(Place; restaurant__isnull = true)]

    got.name = "Pizza Palace"; got.serves_pizza = false
    save!(got)
    @test get(Place; id = r.id).name == "Pizza Palace" && !get(Restaurant; id = r.id).serves_pizza
    @test update!(filter(Restaurant; id = r.id); name = "PP", serves_pizza = true) >= 1
    @test get(Place; id = r.id).name == "PP" && get(Restaurant; id = r.id).serves_pizza
    @test [v[:name] for v in values(filter(Restaurant; id = r.id))] == ["PP"]
    @test values_list(filter(Restaurant; id = r.id), :name, :serves_pizza) == [("PP", true)]

    # three levels
    nap = create(Pizzeria; name = "Napoli", serves_pizza = true, oven = "coal", city = "Auckland")
    g = get(Pizzeria; name = "Napoli")
    # a parent's computed attribute reaches its children and proxies: tattr(::Type{Place}, obj, ::Val{name})
    @test g.place_label == "NAPOLI (Auckland)" && get(Restaurant; id = r.id).place_label == "PP (Wellington)"
    @test plain.place_label == "LIBRARY (Wellington)"
    @test render(Template("{{ p.place_label }}"), Dict{String,Any}("p" => g)) == "NAPOLI (Auckland)"
    @test get(BigPlace; id = nap.id).place_label == "NAPOLI (Auckland)"                      # (a proxy: its default queryset is Auckland)
    @test Juango.tattr(Review(; stars = 1), Val(:place_label)) === Juango.NOTFOUND           # (not a place)
    @test g.oven == "coal" && g.serves_pizza && g.city == "Auckland"
    @test count(filter(Pizzeria; city = "Auckland", serves_pizza = true)) == 1
    @test get(Place; id = nap.id).restaurant.pizzeria.oven == "coal"
    @test [p.name for p in order_by(filter(Restaurant; name__in = ["PP", "Napoli"]), "name")] == ["Napoli", "PP"]
    # select_related into a model that extends other tables loads the inherited fields too
    create(Delivery; pizzeria = nap, note = "fast"); create(Delivery; note = "none")
    ds, n = count_queries(() -> collect(order_by(select_related(objects(Delivery), :pizzeria), "note")))
    @test n == 1 && ds[1].note == "fast" && ds[2].pizzeria === nothing
    @test last(count_queries(() -> (ds[1].pizzeria.oven, ds[1].pizzeria.name, ds[1].pizzeria.city, ds[1].pizzeria.serves_pizza))) == 0
    @test (ds[1].pizzeria.oven, ds[1].pizzeria.name, ds[1].pizzeria.city, ds[1].pizzeria.serves_pizza) == ("coal", "Napoli", "Auckland", true)
    # #425: select_related over a parent link (restaurant.place_ptr, pizzeria.restaurant_ptr.place_ptr), as Django's join to the parent
    ps, n = count_queries(() -> collect(select_related(filter(Pizzeria; id = nap.id), :restaurant_ptr__place_ptr)))
    @test n == 1 && last(count_queries(() -> (ps[1].restaurant_ptr.serves_pizza, ps[1].restaurant_ptr.place_ptr.name))) == 0
    @test ps[1].restaurant_ptr isa Restaurant && ps[1].restaurant_ptr.place_ptr isa Place && ps[1].restaurant_ptr.place_ptr.city == "Auckland"
    rs, n = count_queries(() -> collect(select_related(filter(Restaurant; id = nap.id), :place_ptr)))
    @test n == 1 && last(count_queries(() -> rs[1].place_ptr.name)) == 0 && rs[1].place_ptr.name == "Napoli"
    @test_throws "Choices are: " select_related(objects(Restaurant), :nope)
    @test occursin("place_ptr", try collect(select_related(objects(Restaurant), :nope)); "" catch e; e.msg end)

    # reverse relations of the parent work from the child
    create(Review; place = get(Place; id = r.id), stars = 5)
    @test count(get(Restaurant; id = r.id).reviews) == 1
    @test [x.name for x in filter(Restaurant; reviews__stars__gte = 4)] == ["PP"]

    # forms see inherited fields; saving writes both tables
    f = ModelForm(Restaurant; data = Dict("name" => "Formed", "city" => "Nelson", "serves_pizza" => "on"))
    @test [x.name for x in f.fields] == [:name, :city, :serves_pizza]
    @test is_valid(f)
    fr = save!(f)
    @test get(Place; id = fr.id).city == "Nelson" && get(Restaurant; id = fr.id).serves_pizza
    # #425: a fixture's multi-table child row alone (Django's dumpdata writes the parent's row as its own object): the
    # child's table only, the parent's row as it is
    cg_lib = create(Place; name = "Raw Library", city = "Dunedin")
    for o in deserialize(:json, "[{\"model\": \"$(Juango.serial_label(Restaurant))\", \"pk\": $(cg_lib.id), \"fields\": {\"serves_pizza\": true}}]")
        save!(o)
    end
    @test get(Restaurant; id = cg_lib.id).serves_pizza && get(Restaurant; id = cg_lib.id).name == "Raw Library" &&
          get(Place; id = cg_lib.id).city == "Dunedin"
    # (with the parent's fields too, as Juango's dumpdata writes a child: its parents' rows as well)
    for o in deserialize(:json, "[{\"model\": \"$(Juango.serial_label(Restaurant))\", \"pk\": $(cg_lib.id), \"fields\": {\"serves_pizza\": false, \"name\": \"Cooked\", \"city\": \"Dunedin\"}}]")
        save!(o)
    end
    @test !get(Restaurant; id = cg_lib.id).serves_pizza && get(Place; id = cg_lib.id).name == "Cooked"
    delete!(get(Place; id = cg_lib.id))

    # deletes remove the child and parent rows (and cascade)
    delete!(get(Restaurant; id = r.id))
    @test !exists(filter(Place; id = r.id)) && !exists(filter(Review; stars = 5))
    delete!(get(Place; id = nap.id))
    @test !exists(filter(Restaurant; id = nap.id)) && !exists(filter(Pizzeria; id = nap.id))

    # --- proxy models ------------------------------------------------------------------------------
    @test !Juango.table_exists(b, "project_bigplace")
    create(Place; name = "Sky Tower", city = "Auckland")
    create(Place; name = "Auckland Museum", city = "Auckland")
    bp = collect(objects(BigPlace))
    @test [p.name for p in bp] == ["Sky Tower", "Auckland Museum"] && all(p -> p isa BigPlace, bp)
    nb = create(BigPlace; name = "Harbour Bridge", city = "Auckland")
    @test get(Place; id = nb.id).name == "Harbour Bridge"
    delete!(nb)
    @test !exists(filter(Place; name = "Harbour Bridge"))

    # --- OneToOneField -------------------------------------------------------------------------------
    bob = create(Author; name = "Inh Bob")
    @test bob.profile === nothing
    create(Profile; user = ann, bio = "writes")
    @test get(Author; id = ann.id).profile.bio == "writes"
    @test_throws IntegrityError create(Profile; user = ann)
    @test [a.name for a in filter(Author; profile__bio = "writes")] == ["Inh Ann"]
    authors = collect(order_by(prefetch_related(filter(Author; name__startswith = "Inh "), :profile), "name"))
    @test nq(() -> [a.profile === nothing ? nothing : a.profile.bio for a in authors]) == 0
    @test [a.profile === nothing ? nothing : a.profile.bio for a in authors] == ["writes", nothing]
end

@testset "content types and generic relations" begin
    nq(f) = last(count_queries(f))
    ct = get_for_model(Gallery)
    @test ct.app_label == "project" && ct.model == "gallery" && string(ct) == "project | gallery"
    @test get_for_model(Gallery).id == ct.id && model_class(ct) === Gallery
    @test get_for_model(BigPlace).id == get_for_model(Place).id
    @test exists(filter(ContentType; app_label = "auth", model = "user"))     # filled in by migrate
    @test Juango.table_exists(Juango.backend(), "juango_content_type")

    g1, g2 = create(Gallery; name = "Te Papa"), create(Gallery; name = "City Gallery")
    au = create(Author; name = "GR Author")
    r1 = create(Remark; content_object = g1, text = "nice")
    r2 = create(Remark; content_object = g1, text = "busy")
    r3 = create(Remark; content_object = au, text = "prolific")
    @test r1.content_object === g1 && r1.content_type_id == ct.id && r1.object_id == g1.id
    @test get(Remark; id = r1.id).content_object == g1
    @test get(Remark; id = r3.id).content_object isa Author
    @test sort([r.text for r in g1.remarks]) == ["busy", "nice"] && count(g2.remarks) == 0
    @test_throws ArgumentError create(Remark; content_object = Gallery(name = "unsaved"), text = "x")

    # lookups through the generic relation (the content type is part of the join)
    @test [g.name for g in filter(Gallery; remarks__text = "nice")] == ["Te Papa"]
    @test isempty(filter(Gallery; remarks__text = "prolific"))          # same object_id space, other type
    @test "City Gallery" in [g.name for g in filter(Gallery; remarks__isnull = true)]
    @test [g.name for g in exclude(filter(Gallery; name__in = ["Te Papa", "City Gallery"]); remarks__text = "busy")] == ["City Gallery"]
    @test [g.n for g in order_by(annotate(filter(Gallery; name__in = ["Te Papa", "City Gallery"]); n = Count(:remarks)), "name")] == [0, 2]

    # reassigning and clearing
    r2.content_object = g2
    save!(r2)
    @test [r.text for r in g2.remarks] == ["busy"]
    r2.content_object = nothing
    save!(r2)
    @test get(Remark; id = r2.id).content_object === nothing

    # prefetching both directions
    rs = collect(prefetch_related(filter(Remark; id__in = [r1.id, r3.id]), :content_object))
    @test nq(() -> [r.content_object for r in rs]) == 0
    @test Set(typeof(r.content_object) for r in rs) == Set([Gallery, Author])
    gs = collect(order_by(prefetch_related(filter(Gallery; name__in = ["Te Papa", "City Gallery"]), :remarks), "name"))
    @test nq(() -> [count(g.remarks) for g in gs]) == 0
    @test [count(g.remarks) for g in gs] == [0, 1]

    # deleting the target deletes its generic relations (only where a GenericRelation is declared)
    delete!(g1)
    @test !exists(filter(Remark; id = r1.id)) && exists(filter(Remark; id = r3.id))
    delete!(au)
    @test exists(filter(Remark; id = r3.id))
    @test get(Remark; id = r3.id).content_object === nothing           # points at a deleted row
end

@testset "JSON, array, UUID, range and text-search fields" begin
    ids(qs) = sort([x.title for x in qs])
    g1 = create(Gadget; data = Dict("owner" => Dict("name" => "Ann", "age" => 30), "tags" => ["a", "b"], "active" => true),
                tags = ["julia", "web"], scores = [3, 5, 8], nick = "MiXeD", ages = ValueRange(18, 30; bounds = "[]"),
                window = ValueRange(DateTime(2024, 1, 1, 10), DateTime(2024, 1, 1, 12)),
                title = "Julia web apps", body = "Fast servers with multiple dispatch")
    g2 = create(Gadget; data = Dict("owner" => Dict("name" => "Bob", "age" => 41)), tags = ["db"], nick = "other",
                title = "Databases", body = "Postgres and SQLite")
    gs = filter(Gadget; title__in = ["Julia web apps", "Databases"])

    # round trip
    r = get(Gadget; id = g1.id)
    @test r.data == Dict("owner" => Dict("name" => "Ann", "age" => 30), "tags" => ["a", "b"], "active" => true)
    @test r.tags == ["julia", "web"] && r.scores == [3, 5, 8] && r.token isa UUID && r.token == g1.token
    @test r.ages == ValueRange(18, 31) && 30 in r.ages && !(31 in r.ages)
    @test r.window == ValueRange(DateTime(2024, 1, 1, 10), DateTime(2024, 1, 1, 12))
    @test get(Gadget; id = g2.id).scores === nothing && get(Gadget; id = g2.id).ages === nothing
    @test Gadget().data == Dict() && Gadget().tags == String[]

    # JSON lookups
    @test ids(filter(gs; data__owner__name = "Ann")) == ["Julia web apps"]
    @test ids(filter(gs; data__owner__age__gt = 35)) == ["Databases"]
    @test ids(filter(gs; data__owner__age__in = [30, 41])) == ["Databases", "Julia web apps"]
    @test ids(filter(gs; data__active = true)) == ["Julia web apps"]
    @test ids(filter(gs; data__tags__0 = "a")) == ["Julia web apps"]
    # a negative index counts from the end (#483; Django's test_shallow_list_negative_lookup); MySQL has none
    neg(k, v) = filter(gs; (Symbol(k) => v,)...)
    if IS_MYSQL
        @test_throws Juango.NotSupportedError collect(neg("data__tags__-1", "b"))
    else
        @test ids(neg("data__tags__-1", "b")) == ["Julia web apps"]
        @test ids(neg("data__tags__-2", "a")) == ["Julia web apps"]
        @test isempty(neg("data__tags__-1", "a"))
        @test isempty(neg("data__tags__-3", "a"))
        @test [r[:last] for r in values(annotate(filter(gs; title = "Julia web apps"); last = KT("data__tags__-1")), :last)] == ["b"]
    end
    @test ids(filter(gs; data__has_key = "active")) == ["Julia web apps"]
    @test ids(filter(gs; data__has_keys = ["owner", "tags"])) == ["Julia web apps"]
    @test ids(filter(gs; data__has_any_keys = ["tags", "zzz"])) == ["Julia web apps"]
    @test ids(filter(gs; data__contains = Dict("active" => true))) == ["Julia web apps"]
    @test ids(filter(gs; data__missing__isnull = true)) == ["Databases", "Julia web apps"]
    @test ids(filter(gs; data__active__isnull = false)) == ["Julia web apps"]
    @test ids(exclude(gs; data__owner__name = "Ann")) == ["Databases"]

    # arrays
    @test ids(filter(gs; tags__contains = ["julia"])) == ["Julia web apps"]
    @test ids(filter(gs; tags__overlap = ["db", "web"])) == ["Databases", "Julia web apps"]
    @test ids(filter(gs; tags__contained_by = ["julia", "web", "x"])) == ["Julia web apps"]
    @test ids(filter(gs; tags__len = 2)) == ["Julia web apps"]
    @test ids(filter(gs; scores__len__gt = 1)) == ["Julia web apps"]
    @test ids(filter(gs; tags__0 = "db")) == ["Databases"]
    @test ids(filter(gs; tags = ["db"])) == ["Databases"]

    # UUID and case-insensitive text
    @test ids(filter(gs; token = g1.token)) == ["Julia web apps"]
    @test ids(filter(gs; token = string(g2.token))) == ["Databases"]
    @test ids(filter(gs; nick = "mixed")) == ["Julia web apps"]

    # ranges
    @test ids(filter(gs; ages__contains = 20)) == ["Julia web apps"]
    @test isempty(filter(gs; ages__contains = 31))
    @test ids(filter(gs; ages__overlap = ValueRange(29, 40))) == ["Julia web apps"]
    @test isempty(filter(gs; ages__overlap = ValueRange(31, 40)))
    @test ids(filter(gs; ages__contained_by = ValueRange(0, 100))) == ["Julia web apps"]
    @test ids(filter(gs; ages__contains = ValueRange(20, 25))) == ["Julia web apps"]
    @test ids(filter(gs; window__contains = DateTime(2024, 1, 1, 11))) == ["Julia web apps"]

    # full-text search: the lookup works everywhere, expressions need PostgreSQL
    @test ids(filter(gs; title__search = "julia web")) == ["Julia web apps"]
    @test ids(filter(gs; body__search = "postgres sqlite")) == ["Databases"]
    sv = annotate(gs; search = SearchVector(:title, :body))
    if IS_POSTGRES
        @test ids(filter(sv; search = SearchQuery("dispatch"))) == ["Julia web apps"]
        @test ids(filter(sv; search = SearchQuery("\"multiple dispatch\""; search_type = :websearch))) == ["Julia web apps"]
        ranked = order_by(annotate(gs; rank = SearchRank(SearchVector(:title; weight = "A") + SearchVector(:body), SearchQuery("julia"))), "-rank")
        @test first(ranked).title == "Julia web apps"
        @test !isempty(Juango.execute("SELECT 1 FROM pg_indexes WHERE indexname = 'project_gadget_data_gin'"))     # (the table's name first, #240)
    else
        @test_throws ArgumentError collect(filter(sv; search = SearchQuery("dispatch")))
    end

    # forms
    f = ModelForm(Gadget; fields = [:data, :tags, :ages, :token],
                  data = Dict("data" => "{\"k\": [1, 2]}", "tags" => "x, y", "ages" => "1, 5", "token" => string(g1.token)))
    @test is_valid(f)
    @test f.cleaned_data[:data] == Dict("k" => [1, 2]) && f.cleaned_data[:tags] == ["x", "y"]
    @test f.cleaned_data[:ages] == ValueRange(1, 5) && f.cleaned_data[:token] == g1.token
    bad = ModelForm(Gadget; fields = [:data, :token], data = Dict("data" => "{nope", "token" => "zzz"))
    @test !is_valid(bad) && haskey(bad.errors, :data) && haskey(bad.errors, :token)
    @test occursin("&quot;owner&quot;", string(as_p(ModelForm(Gadget; fields = [:data], instance = g1))))

    # UUID primary keys
    t = create(Ticket; name = "t1")
    @test t.id isa UUID && get(Ticket; id = t.id).name == "t1" && get(Ticket; id = string(t.id)).name == "t1"
    st = create(Stub; ticket = t)
    @test get(Stub; id = st.id).ticket.name == "t1" && get(Stub; id = st.id).ticket_id == t.id
    @test count(filter(Stub; ticket__name = "t1")) == 1
    @test [x.ticket.name for x in select_related(objects(Stub), :ticket)] == ["t1"]
    c = Client()
    force_login!(c, root_user())
    Admin.register!(Ticket)
    @test get(c, "/admin/project/ticket/$(t.id)/change/").status == 200
    @test get(c, "/admin/project/ticket/not-a-uuid/change/").status == 302      # (no such object: back to the index, as Django's)
    @test occursin("t1", text(get(c, "/admin/project/ticket/")))
    Admin.unregister!(Ticket)
    delete!(t)
    @test !exists(filter(Stub; id = st.id))

    # migration snapshots know the new column kinds
    st_ = Juango.models_state()
    @test Juango.Migrations.column_code(only(filter(c -> c.name == "tags", st_["project_gadget"].columns))) ==
          "Column(\"tags\", :array; default = Vector{String}, max_length = 20, of = :string)"     # (a callable default is kept, #460)
    @test st_["project_ticket"].pk === :uuid && only(filter(c -> c.name == "ticket_id", st_["project_stub"].columns)).of === :uuid
    @test only(st_["project_gadget"].indexes).method === :gin
end

@testset "hstore, exclusion constraints, trigram, unaccent" begin
    pg = Juango.backend() isa Juango.PostgresBackend
    s1 = create(Shelf; attrs = Dict("color" => "red", "size" => "L", "gift" => nothing), label = "Café crème")
    s2 = create(Shelf; attrs = Dict("color" => "blue"), label = "Cafe noir")
    s3 = create(Shelf; label = "Tea")
    shelves = filter(Shelf; id__in = [s1.id, s2.id, s3.id])
    labels(qs) = sort([x.label for x in qs])
    @test get(Shelf; id = s1.id).attrs == Dict("color" => "red", "size" => "L", "gift" => nothing)
    @test get(Shelf; id = s3.id).attrs == Dict()
    @test labels(filter(shelves; attrs__color = "red")) == ["Café crème"]
    @test labels(filter(shelves; attrs__has_key = "color")) == ["Cafe noir", "Café crème"]
    @test labels(filter(shelves; attrs__has_keys = ["color", "size"])) == ["Café crème"]
    @test labels(filter(shelves; attrs__has_any_keys = ["size", "nope"])) == ["Café crème"]
    @test labels(filter(shelves; attrs__contains = Dict("color" => "blue"))) == ["Cafe noir"]
    Juango.backend() isa Juango.SQLiteBackend ||                      # SQLite's JSON has no contained_by
        @test labels(filter(shelves; attrs__contained_by = Dict("color" => "blue", "x" => "y"))) == ["Cafe noir", "Tea"]
    @test labels(filter(shelves; attrs = Dict("color" => "blue"))) == ["Cafe noir"]
    @test Juango.decode_hstore("\"a\"=>\"1\", \"q\\\"x\"=>NULL") == Dict("a" => "1", "q\"x" => nothing)
    @test Juango.decode_hstore(Juango.encode_hstore(Juango.PostgresBackend(""), Dict("k\\" => "v\"", "n" => nothing))) ==
          Dict("k\\" => "v\"", "n" => nothing)

    spec = Juango.constraint_spec(Reservation, only(Juango.model_constraints(Reservation)))
    @test Juango.constraint_code(spec) == "ConstraintSpec(:exclusion, \"reservation_no_overlap\"; expressions = [(\"during\", \"&&\")], " *
                                           "condition = Q(:AND, Any[:cancelled => false], false), index_type = \"gist\")"
    create(Reservation; room = 1, during = ValueRange(Date(2025, 1, 1), Date(2025, 1, 5)))
    create(Reservation; room = 1, during = ValueRange(Date(2025, 1, 5), Date(2025, 1, 8)))       # touching is fine
    create(Reservation; room = 1, during = ValueRange(Date(2025, 1, 2), Date(2025, 1, 3)), cancelled = true)
    clash = Reservation(room = 2, during = ValueRange(Date(2025, 1, 3), Date(2025, 1, 4)))
    if pg
        @test_throws IntegrityError save!(clash)
        @test model_errors(clash)[:__all__] == ["Constraint “reservation_no_overlap” is violated."]
        @test !isempty(Juango.Migrations.forwards(Juango.Migrations.HStoreExtension(), Juango.backend(), nothing, nothing, []))
        Juango.execute("CREATE EXTENSION IF NOT EXISTS pg_trgm")
        Juango.execute("CREATE EXTENSION IF NOT EXISTS unaccent")
        @test labels(filter(shelves; label__unaccent = "Cafe creme")) == ["Café crème"]
        @test labels(filter(shelves; label__unaccent__icontains = "cafe")) == ["Cafe noir", "Café crème"]
        @test labels(filter(shelves; label__trigram_similar = "Cafe noire")) == ["Cafe noir"]
        @test labels(filter(shelves; label__trigram_word_similar = "noir")) == ["Cafe noir"]
        r = collect(order_by(annotate(shelves; sim = TrigramSimilarity(:label, "Cafe noir")), "-sim"))
        @test r[1].label == "Cafe noir" && r[1].sim ≈ 1.0
        r = collect(order_by(annotate(shelves; d = TrigramDistance(:label, "Tea")), "d"))
        @test r[1].label == "Tea" && r[1].d ≈ 0.0
        @test only(values_list(filter(shelves; id = s1.id) |> annotate(u = Unaccent(:label)), :u; flat = true)) == "Cafe creme"
    else
        save!(clash)                                               # other databases skip the constraint
        @test isempty(Juango.Migrations.forwards(Juango.Migrations.HStoreExtension(), Juango.backend(), nothing, nothing, []))
    end
end

@testset "only/defer, distinct, latest/earliest, in_bulk, dates, raw, explain" begin
    au = create(Author; name = "QS Extra")
    mk(t, d; kw...) = (a = create(Article; title = t, body = "body of $t", author = au, views = length(t), kw...);
                       Juango.execute("UPDATE " * Juango.qname(Juango.modelmeta(Article).table) * " SET " * Juango.qname("created") * " = ? WHERE id = ?",
                                      Any[d, a.id]); refresh!(a))
    a1 = mk("qx-one", DateTime(2024, 1, 15, 9, 30))
    a2 = mk("qx-two", DateTime(2024, 1, 20, 18, 5); status = "p")
    a3 = mk("qx-three", DateTime(2024, 3, 2, 7, 0); status = "p")
    qs = filter(Article; title__startswith = "qx-")

    # defer / only: left out of the query, loaded with one query on first access
    o = first(order_by(defer(qs, :body, :views), "id"))
    @test Set(deferred_fields(o)) == Set([:body, :views])
    @test o.title == "qx-one"
    v, n = count_queries(() -> o.body)
    @test v == "body of qx-one" && n == 1 && isempty(deferred_fields(o))
    @test last(count_queries(() -> o.views)) == 0
    o = first(order_by(only(qs, :title), "id"))
    @test :body in deferred_fields(o) && :author_id in deferred_fields(o) && o.title == "qx-one"
    @test o.author.name == "QS Extra"                                 # the FK id loads on demand too
    @test isempty(deferred_fields(first(defer(defer(qs, :body), nothing))))
    @test_throws Juango.LookupError defer(qs, :nope)
    @test_throws ArgumentError defer(qs, :id)
    # saving a deferred object writes only the loaded fields
    o = first(order_by(only(qs, :title), "id")); o.title = "qx-one!"; save!(o)
    r = get(Article; id = a1.id)
    @test r.title == "qx-one!" && r.body == "body of qx-one" && r.views == 6
    @test only(collect(filter(qs; id = a2.id))).title == "qx-two"     # Base.only still works

    # distinct
    statuses = values_list(order_by(distinct(values(qs, :status)), "status"), :status; flat = true)
    @test statuses == ["d", "p"]
    @test count(distinct(filter(Author; articles__title__startswith = "qx-"))) == 1
    if IS_POSTGRES
        firsts = collect(order_by(distinct(qs, :status), "status", "id"))
        @test [a.title for a in firsts] == ["qx-one!", "qx-two"]
    else
        @test_throws ArgumentError collect(distinct(qs, :status))
    end

    # latest / earliest
    @test latest(qs, :created).id == a3.id && earliest(qs, :created).id == a1.id
    @test latest(qs, :status, :created).id == a3.id && earliest(qs, "-views").id == a3.id
    @test_throws DoesNotExist latest(filter(qs; views = -1), :created)
    @test_throws ArgumentError latest(qs)                              # no Meta(get_latest_by)

    # in_bulk
    b = in_bulk(qs)
    @test Set(keys(b)) == Set([a1.id, a2.id, a3.id]) && b[a2.id].title == "qx-two"
    @test collect(keys(in_bulk(qs, [a1.id, 999_999]))) == [a1.id] && isempty(in_bulk(qs, Int[]))
    @test in_bulk(Author, ["QS Extra"]; field_name = :name)["QS Extra"].id == au.id
    @test_throws ArgumentError in_bulk(qs; field_name = :title)

    # dates / datetimes
    @test dates(qs, :created, :month) == [Date(2024, 1, 1), Date(2024, 3, 1)]
    @test dates(qs, :created, :year) == [Date(2024, 1, 1)]
    @test dates(qs, :created; order = :desc) == [Date(2024, 3, 2), Date(2024, 1, 20), Date(2024, 1, 15)]
    @test dates(qs, :created, :week) == [Date(2024, 1, 15), Date(2024, 2, 26)]
    @test datetimes(qs, :created, :hour) == [DateTime(2024, 1, 15, 9), DateTime(2024, 1, 20, 18), DateTime(2024, 3, 2, 7)]
    @test_throws ArgumentError dates(qs, :created, :hour)

    # raw SQL
    t = Juango.qname(Juango.modelmeta(Article).table)
    rs = raw(Article, "SELECT id, title, views * 2 AS double_views FROM $t WHERE title LIKE ? ORDER BY id", ["qx-%"])
    @test [x.title for x in rs] == ["qx-one!", "qx-two", "qx-three"]
    @test rs[2].double_views == 12 && :body in deferred_fields(rs[2]) && rs[2].body == "body of qx-two"
    @test_throws Juango.FieldDoesNotExist collect(raw(Article, "SELECT title FROM $t"))   # (raw runs when used)

    # explain
    plan = explain(filter(qs; status = "p"))
    @test plan isa String && !isempty(plan)
    # (#498) Django's queries/test_explain.py: formats and options
    function explained_sql(f)
        sqls = String[]
        r = Juango.execute_wrapper((ex, sql, ps, ctx) -> (push!(sqls, sql); ex(sql, ps))) do
            f()
        end
        r, sqls
    end
    exerr(f) = try f(); nothing catch err; err end
    formats = IS_POSTGRES ? ["JSON", "TEXT", "XML", "YAML"] : IS_MYSQL ? ["JSON", "TEXT", "TRADITIONAL"] : String[]
    for q in (filter(qs; status = "p"), select_related(filter(qs; status = "p"), :author), values_list(qs, :title),
              annotate(qs; n = Count("id")), union(order_by(qs), order_by(filter(qs; status = "p"))))
        for fmt in vcat([nothing], formats, lowercase.(formats))                       # test_basic
            r, sqls = explained_sql(() -> explain(q; format = fmt))
            @test r isa String && !isempty(r) && length(sqls) == 1 && startswith(sqls[1], IS_POSTGRES || IS_MYSQL ? "EXPLAIN" : "EXPLAIN QUERY PLAN")
            # (MariaDB's JSON plan doesn't escape the quotes of a quoted column name, "status", in attached_condition)
            fmt !== nothing && lowercase(fmt) == "json" && @test IS_MYSQL ? startswith(r, "{") : Juango.JSON.parse(r) isa Union{AbstractDict,AbstractVector}
            fmt !== nothing && lowercase(fmt) == "xml" && @test startswith(r, "<explain")
        end
    end
    e = exerr(() -> explain(qs; TEST = 1, TEST2 = 1))                                  # test_unknown_options
    @test e isa ArgumentError && e.msg == "Unknown options: TEST, TEST2"
    e = exerr(() -> explain(qs; format = "does not exist"))                            # test_unknown_format
    @test e isa ArgumentError && e.msg == "DOES NOT EXIST is not a recognized format." *
          (isempty(formats) ? " SQLite does not support any formats." : " Allowed formats: " * join(sort(IS_MYSQL ? ["JSON", "TEXT", "TRADITIONAL"] : formats), ", "))
    for bad in ("SUMMARY true) SELECT 1; --", "opt\"ion", "o'ption", "op`tion", "opti on", "option--", "optio\tn", "option;", "你 好", "option[")
        e = exerr(() -> explain(qs; (Symbol(bad) => true,)...))                       # test_option_sql_injection, test_invalid_option_names
        @test e isa ArgumentError && e.msg == "Invalid option name: '$bad'."
    end
    if IS_POSTGRES                                                                     # test_postgres_options
        for opts in ((COSTS = false, BUFFERS = true, ANALYZE = true), (costs = false, buffers = true, analyze = true),
                     (verbose = true, timing = true, analyze = true), (verbose = false, timing = false, analyze = true),
                     (summary = true,), (settings = true,), (analyze = true, wal = true), (serialize = "text", analyze = true))
            _, sqls = explained_sql(() -> atomic(() -> explain(filter(qs; status = "p"); format = "text", opts...)))
            filter!(q -> startswith(q, "EXPLAIN"), sqls)                               # (not BEGIN and COMMIT)
            @test length(sqls) == 1
            for (k, v) in pairs(opts)
                @test occursin(uppercase(string(k)) * " " * (v isa String ? uppercase(v) : string(v)), sqls[1])
            end
        end
    end
    if IS_MYSQL                                                                        # test_mysql_text_to_traditional, test_mysql_analyze
        _, sqls = explained_sql(() -> explain(qs; format = "text"))
        @test occursin("FORMAT=TRADITIONAL", only(sqls))
        mariadb = Juango.is_mariadb(Juango.backend())
        _, sqls = explained_sql(() -> explain(qs; analyze = true))
        @test startswith(only(sqls), mariadb ? "ANALYZE " : "EXPLAIN ANALYZE ")
        _, sqls = explained_sql(() -> explain(qs; analyze = true, format = "JSON"))
        @test occursin("FORMAT=JSON", only(sqls)) == mariadb
    end
    # (#498) a queryset's SQL, as Django's str(qs.query) and qs.query.sql_with_params()
    sql, ps = sql_with_params(filter(qs; status = "p"))
    @test startswith(sql, "SELECT ") && "p" in ps && any(p -> p isa AbstractString && startswith(p, "qx-"), ps)
    @test length(Juango.execute(sql, ps)) == 2
    s = query_sql(filter(qs; status = "p", title = "it's"))
    @test occursin("'p'", s) && occursin("'it''s'", s) && !occursin("?", s)
    @test occursin(Juango.qname(Juango.modelmeta(Article).table), s)
end

@testset "bulk_create, bulk_update, iterator, select_for_update, union" begin
    au = create(Author; name = "Bulk Author")
    # bulk_create: one INSERT per batch; ids come back where the database can return them
    arts = [Article(; title = "bu-$i", author = au, views = i) for i in 1:5]
    objs, n = count_queries(() -> bulk_create(arts; batch_size = 2))
    @test objs === arts && n <= 4                   # 3 INSERTs (+ MariaDB's one-time version check; BEGIN and COMMIT aren't counted)
    qs = filter(Article; title__startswith = "bu-")
    @test count(qs) == 5 && all(a -> a.created !== nothing, arts)
    got_ids = all(a -> a.id !== nothing, arts)
    @test got_ids == Juango.supports_insert_returning(Juango.backend())
    got_ids && @test get(Article; id = arts[3].id).title == "bu-3"
    # explicit ids, then the sequence still works for save!
    mx = maximum(values_list(objects(Author), :id; flat = true))
    bulk_create([Author(; id = mx + 10, name = "Bulk Explicit")])
    @test get(Author; name = "Bulk Explicit").id == mx + 10 && create(Author; name = "Bulk After").id > mx + 10
    # (#451) the sequence never goes back: delete the top rows, insert a lower id by hand, and new ids stay above every id used
    top = create(Author; name = "Seq Top").id
    delete!(filter(Author; id = top))
    create(Author; id = mx + 5, name = "Seq Low")
    @test create(Author; name = "Seq Next").id > top
    delete!(filter(Author; name__startswith = "Seq "))
    # conflicts on a unique field
    bulk_create([Author(; name = "Bulk Author"), Author(; name = "Bulk New")]; ignore_conflicts = true)
    @test count(filter(Author; name__startswith = "Bulk")) == 4
    @test_throws IntegrityError bulk_create([Author(; name = "Bulk Author")])
    bulk_create([Author(; name = "Bulk Author", email = "up@x.io")]; update_conflicts = true,
                update_fields = [:email], unique_fields = [:name])
    @test get(Author; name = "Bulk Author").email == "up@x.io"
    # #168: two objects with the same key in one upsert: written once, the last wins
    bulk_create([Author(; name = "Bulk Author", email = "first@x.io"), Author(; name = "Bulk Dup", email = "d1@x.io"),
                 Author(; name = "Bulk Author", email = "last@x.io")]; update_conflicts = true,
                update_fields = [:email], unique_fields = [:name])
    @test get(Author; name = "Bulk Author").email == "last@x.io" && get(Author; name = "Bulk Dup").email == "d1@x.io"
    # #183: bulk writes stamp auto_now fields (updated) unless touch_auto_now = false
    stamped = create(Article; title = "auto now bulk", author = create(Author; name = "Auto Now Author"))
    t0 = get(Article; id = stamped.id).updated
    sleep(0.01)
    update!(filter(Article; id = stamped.id); views = 7)
    t1 = get(Article; id = stamped.id).updated
    @test t1 > t0
    sleep(0.01)
    update!(filter(Article; id = stamped.id); views = 8, touch_auto_now = false)
    @test get(Article; id = stamped.id).updated == t1 && get(Article; id = stamped.id).views == 8
    fixed = DateTime(2020, 1, 2, 3, 4, 5)
    update!(filter(Article; id = stamped.id); updated = fixed)                    # set by the call: kept
    @test get(Article; id = stamped.id).updated == (Juango.settings.USE_TZ ? Juango.make_aware(fixed) : fixed)
    s2 = get(Article; id = stamped.id); s2.views = 9
    bulk_update([s2], [:views])
    t2 = get(Article; id = stamped.id).updated
    @test t2 > t1 && s2.updated == t2
    s2.views = 10; bulk_update([s2], [:views]; touch_auto_now = false)
    @test get(Article; id = stamped.id).updated == t2 && get(Article; id = stamped.id).views == 10
    @test_throws ArgumentError bulk_create([Author(; name = "x")]; update_conflicts = true)
    @test isempty(bulk_create(Author[]))

    # bulk_update
    objs = collect(order_by(qs, "views"))
    for o in objs
        o.views *= 10; o.title *= "!"; o.rating = 1.5
    end
    @test bulk_update(objs, [:views, :title, :rating]; batch_size = 2) == 5
    @test values_list(order_by(filter(Article; author = au), "views"), :views; flat = true) == [10, 20, 30, 40, 50]
    @test get(Article; id = objs[1].id).title == "bu-1!" && get(Article; id = objs[1].id).rating == 1.5
    @test_throws ArgumentError bulk_update(objs, [:id])
    @test_throws Juango.LookupError bulk_update(objs, [:nope])
    qs = filter(Article; author = au)

    # iterator (#485, Django's): one query, its rows read in chunks of 2, in order
    titles, n = count_queries(() -> [a.title for a in iterator(order_by(qs, "views"); chunk_size = 2)])
    @test titles == ["bu-$(i)!" for i in 1:5] && n == 1
    @test length(collect(iterator(qs; chunk_size = 10))) == 5
    @test [a.title for a in iterator(qs; chunk_size = 2)] == [a.title for a in qs]            # (Meta.ordering, -id)
    @test [d[:views] for d in iterator(order_by(values(qs, :views), "-views"); chunk_size = 3)] == [50, 40, 30, 20, 10]
    @test collect(iterator(order_by(values_list(qs, :views; flat = true), "views"); chunk_size = 2)) == [10, 20, 30, 40, 50]
    @test sort([a.views for a in iterator(order_by(qs, "?"); chunk_size = 2)]) == [10, 20, 30, 40, 50]     # (no pages to overlap)
    @test [a.views for a in iterator(order_by(qs, "views")[2:3]; chunk_size = 1)] == [20, 30]
    @test isempty(collect(iterator(none(Article))))
    it = iterator(order_by(qs, "views"); chunk_size = 2)
    @test [a.views for a in it] == [a.views for a in it] == [10, 20, 30, 40, 50]               # (each loop runs it again)
    # test_iterator_invalid_chunk_size
    for size in (0, -1)
        e = try iterator(qs; chunk_size = size); nothing catch err; err end
        @test e isa ArgumentError && e.msg == "Chunk size must be strictly positive."
    end
    # test_m2m_prefetching_iterator_with_chunks (a forward key here): the prefetch runs per chunk
    names, n = count_queries(() -> [a.author.name for a in iterator(prefetch_related(order_by(qs, "views"), :author); chunk_size = 2)])
    @test names == fill(au.name, 5) && n == 1 + 3
    # test_m2m_prefetching_iterator_without_chunks_error
    e = try iterator(prefetch_related(qs, :author)); nothing catch err; err end
    @test e isa ArgumentError && e.msg == "chunk_size must be provided when using QuerySet.iterator() after prefetch_related()."
    # one statement: rows written while it's read don't shift what comes next (pages did: a row could repeat or be skipped)
    got = Int[]
    for a in iterator(order_by(qs, "views"); chunk_size = 1)
        push!(got, a.views)
        length(got) == 1 && update!(filter(qs; views = 50); views = 5)     # (would move into the pages already read)
        length(got) == 2 && create(Article; title = "bu-new", author = au, views = 15)
    end
    if IS_POSTGRES || IS_MYSQL
        @test got == [10, 20, 30, 40, 50]                     # a snapshot (a cursor; MySQL's buffered result)
    else
        @test length(got) == length(unique(got)) && got[1:2] == [10, 20]      # (SQLite doesn't isolate it, as Django's notes)
    end
    delete!(filter(qs; title = "bu-new")); update!(filter(qs; views = 5); views = 50)
    if IS_POSTGRES
        # (the query reading pg_cursors is one too, unnamed)
        curs() = [String(r[:name]) for r in Juango.execute("SELECT name FROM pg_cursors WHERE name <> ''")]
        # test_server_side_cursor (in a transaction, as Django's TestCase: on its connection, not holdable)
        atomic() do
            st = iterate(iterator(qs; chunk_size = 2))
            @test st !== nothing && length(curs()) == 1 && startswith(only(curs()), "_juango_curs_")
            @test only(Juango.execute("SELECT is_holdable FROM pg_cursors WHERE name <> ''"))[:is_holdable] == false
            while st !== nothing                 # read to the end: closed
                st = iterate(iterator(qs; chunk_size = 2), st[2])
            end
            @test isempty(curs())
            # test_server_side_cursor_many_cursors, test_values, test_values_list_flat
            i1 = iterate(iterator(qs; chunk_size = 1))
            i2 = iterate(iterator(values_list(qs, :title; flat = true); chunk_size = 1))
            @test length(curs()) == 2 && i2[1] isa String
            set_rollback!(true)
        end
        # outside a transaction: a holdable cursor, on a connection the iterator keeps until it's done
        before = Juango.pool_status().in_use
        st = iterate(iterator(qs; chunk_size = 2))
        @test Juango.pool_status().in_use == before + 1
        while st !== nothing
            st = iterate(iterator(qs; chunk_size = 2), st[2])
        end
        @test Juango.pool_status().in_use == before
        # test_closed_server_side_cursor: an iterator left early gives its connection back when it's collected
        # (in a function of its own: a local of this one would stay on the stack, reachable)
        Base.invokelatest(() -> (iterate(iterator(qs; chunk_size = 1)); @test Juango.pool_status().in_use == before + 1; nothing))
        for _ in 1:20
            GC.gc(); sleep(0.05)
            Juango.pool_status().in_use == before && break
        end
        @test Juango.pool_status().in_use == before
        # test_server_side_cursors_setting: DISABLE_SERVER_SIDE_CURSORS reads the rows in one go
        override_settings(DATABASE = Dict("URL" => Juango.db_setting_url(Juango.settings.DATABASE), "DISABLE_SERVER_SIDE_CURSORS" => true)) do
            atomic() do
                st = iterate(iterator(qs; chunk_size = 2))
                @test st !== nothing && isempty(curs())
                @test length(collect(iterator(qs; chunk_size = 2))) == 5
                set_rollback!(true)
            end
        end
    end
    # (#578) an iterator left unfinished in a transaction that has ended: reading on is a clear error, and it doesn't
    # touch the transaction now on its (pooled) connection, which a FETCH of the vanished cursor would abort
    let it = iterator(order_by(qs, "views"); chunk_size = 1), st = nothing, pc1 = nothing
        atomic() do
            st = iterate(it)
            pc1 = Juango.task_db().conn
        end
        @test st[1].views == 10
        atomic() do
            Juango.supports_pooling(Juango.backend()) && @test Juango.task_db().conn === pc1      # (the same connection again)
            if Juango.supports_pooling(Juango.backend())
                e = try iterate(it, st[2]); nothing catch err; err end
                @test e isa TransactionManagementError && occursin("has ended", e.msg)
            end
            @test count(qs) == 5                                       # the new transaction is still usable
        end
        # the same after commit() with autocommit off: the transaction ends, the connection stays
        if Juango.supports_pooling(Juango.backend())
            set_autocommit(false)
            try
                st = iterate(it)
                commit()
                e = try iterate(it, st[2]); nothing catch err; err end
                @test e isa TransactionManagementError
                @test count(qs) == 5
            finally
                set_autocommit(true)
            end
        end
    end

    # select_for_update
    target = first(qs)
    @test_throws TransactionManagementError collect(select_for_update(qs))
    @test atomic(() -> length(collect(select_for_update(filter(qs; id = target.id))))) == 1
    sql = first(Juango.select_sql(select_for_update(qs; nowait = true)))
    @test occursin("FOR UPDATE NOWAIT", sql) == !occursin("SQLite", Juango.vendor(Juango.backend()))
    if IS_POSTGRES || IS_MYSQL
        locked, release = Channel{Bool}(1), Channel{Bool}(1)
        holder = @async atomic() do
            collect(select_for_update(filter(Article; id = target.id))); put!(locked, true); take!(release)
        end
        take!(locked)
        err = try
            atomic(() -> collect(select_for_update(filter(Article; id = target.id); nowait = true))); nothing
        catch e
            e
        end
        @test err !== nothing                                   # the row is locked by the other transaction
        @test isempty(atomic(() -> collect(select_for_update(filter(Article; id = target.id); skip_locked = true))))
        put!(release, true); wait(holder)
        IS_POSTGRES && @test occursin("FOR UPDATE OF", first(Juango.select_sql(select_for_update(select_related(qs, :author); of = ("self", "author")))))
    end

    # union / intersection / difference
    low, high = filter(qs; views__lte = 20), filter(qs; views__gte = 40)
    u = union(low, high)
    @test count(u) == 4 && sort([a.views for a in u]) == [10, 20, 40, 50]
    @test [a.views for a in order_by(u, "-views")] == [50, 40, 20, 10]
    @test [a.views for a in order_by(u, "views")[2:3]] == [20, 40] && first(order_by(u, "views")).views == 10
    @test count(union(low, low)) == 2 && count(union(low, low; all = true)) == 4
    @test count(union(low, high, filter(qs; views = 30))) == 5
    mid = filter(qs; views__gte = 20, views__lte = 40)
    @test sort([a.views for a in intersection(qs, mid)]) == [20, 30, 40]
    @test sort([a.views for a in difference(qs, mid)]) == [10, 50]
    @test values_list(order_by(union(values(low, :title), values(high, :title)), "title"), :title; flat = true) ==
          ["bu-1!", "bu-2!", "bu-4!", "bu-5!"]
    @test exists(u) && !exists(intersection(low, high))
    @test_throws ArgumentError filter(u; views = 10)
    @test_throws ArgumentError union(low, filter(Author; name = "x"))
    @test union(low) === low
end

# natural keys for the serialization tests
Juango.natural_key(t::Topic) = (t.name,)
Juango.get_by_natural_key(::Type{Topic}, name) = get(Topic; name = name)

@testset "serializers, dumpdata and loaddata" begin
    t1, t2 = create(Topic; name = "ser-one"), create(Topic; name = "ser-two")
    e = create(Essay; title = "ser-essay"); add!(e.topics, t1, t2)
    au = create(Author; name = "Ser Author", email = "s@x.io")
    a = create(Article; title = "ser-art", body = "b", author = au, rating = 2.5)
    s = serialize(:json, [a, e]; indent = 2)
    d = JSON.parse(s)
    @test d[1]["model"] == "project.article" && d[1]["pk"] == a.id && d[1]["fields"]["author"] == au.id
    @test d[1]["fields"]["rating"] == 2.5 && startswith(d[1]["fields"]["created"], string(year(a.created)))
    @test sort(d[2]["fields"]["topics"]) == sort([t1.id, t2.id]) && occursin("\n", s)
    @test serialize(:json, [a]; fields = [:title]) |> JSON.parse |> only |> x -> collect(keys(x["fields"])) == ["title"]

    # round trip: delete, then load back with the same ids and relations
    objs = deserialize(:json, s)
    @test length(objs) == 2 && objs[1].object isa Article && objs[1].object.id == a.id
    aid, eid, acreated = a.id, e.id, a.created
    delete!(a); delete!(e)
    foreach(save!, objs)
    a2, e2 = get(Article; id = aid), get(Essay; id = eid)
    @test a2.title == "ser-art" && a2.author.name == "Ser Author" && a2.rating == 2.5 && a2.created == acreated
    @test sort([t.name for t in e2.topics]) == ["ser-one", "ser-two"]
    @test create(Article; title = "after-load", author = au).id > aid           # the id sequence moved past them

    # natural foreign keys: topics by name
    s = serialize(:json, [e2]; natural_foreign = true)
    @test sort(JSON.parse(s)[1]["fields"]["topics"]) == [["ser-one"], ["ser-two"]]
    remove!(e2.topics, t2)
    foreach(save!, deserialize(:json, s))
    @test count(get(Essay; id = eid).topics) == 2

    # dumpdata / loaddata
    dir = mktempdir()
    out = joinpath(dir, "topics.json")
    txt = dumpdata("project.Topic"; indent = 2, output = out)
    @test isfile(out) && occursin("ser-two", txt) && all(x -> x["model"] == "project.topic", JSON.parse(txt))
    rows = JSON.parse(dumpdata("project"; exclude = ["project.article", "project.essay"]))
    models = unique(x["model"] for x in rows)
    @test "project.author" in models && !("project.article" in models)
    @test findfirst(==("project.topic"), models) !== nothing
    update!(filter(Topic; name = "ser-one"); name = "renamed")
    write(joinpath(dir, "extra.jsonl"), serialize(:jsonl, [Topic(; name = "from-fixture")]))
    configure!(FIXTURE_DIRS = [dir])
    try
        @test loaddata(out) == count(objects(Topic)) - 0              # every topic, back as dumped
        @test exists(filter(Topic; name = "ser-one")) && !exists(filter(Topic; name = "renamed"))
        @test load_fixtures("extra") == 1 && exists(filter(Topic; name = "from-fixture"))
        @test_throws ArgumentError loaddata("no-such-fixture")
    finally
        configure!(FIXTURE_DIRS = String[])
    end
    # a bad object rolls the whole load back
    bad = joinpath(dir, "bad.json")
    write(bad, """[{"model": "project.topic", "pk": null, "fields": {"name": "rolled-back"}},
                   {"model": "project.nosuchmodel", "pk": 1, "fields": {}}]""")
    @test_throws Exception loaddata(bad)
    @test !exists(filter(Topic; name = "rolled-back"))

    # YAML and XML: the same objects, relations and natural keys as JSON
    for fmt in (:yaml, :xml)
        art = create(Article; title = "fmt <&> \"$fmt\": #1", body = "two\nlines", author = au, rating = 1.5, published = true)
        es = create(Essay; title = "fmt-essay-$fmt"); add!(es.topics, t1, t2)
        g = create(Gadget; data = Dict("k" => [1, "x"]), tags = ["a b", "c"], scores = [1, 2], ages = ValueRange(1, 5),
                   nick = "", title = "yes", body = "null")
        txt = serialize(fmt, [art, es, g]; indent = 2)
        fmt === :yaml ? @test(startswith(txt, "- model: project.article\n")) : @test(occursin("<django-objects version=\"1.0\">", txt))
        objs = deserialize(fmt, txt)
        @test [typeof(o.object) for o in objs] == [Article, Essay, Gadget]
        ids = (art.id, es.id, g.id, art.created)
        delete!(art); delete!(es); delete!(g)
        foreach(save!, objs)
        a3, e3, g3 = get(Article; id = ids[1]), get(Essay; id = ids[2]), get(Gadget; id = ids[3])
        @test a3.title == "fmt <&> \"$fmt\": #1" && a3.body == "two\nlines" && a3.rating == 1.5 && a3.published &&
              a3.author_id == au.id && a3.created == ids[4]
        @test sort([t.name for t in e3.topics]) == sort([t1.name, t2.name])
        @test g3.data == Dict("k" => Any[1, "x"]) && g3.tags == ["a b", "c"] && g3.scores == [1, 2] && g3.title == "yes" &&
              g3.body == "null" && g3.token == g.token && g3.ages == g.ages && g3.window === nothing
        nat = serialize(fmt, [e3]; natural_foreign = true)
        remove!(e3.topics, t2)
        foreach(save!, deserialize(fmt, nat))
        @test count(get(Essay; id = ids[2]).topics) == 2
    end
    dumpdata("project.Topic"; format = :yaml, output = joinpath(dir, "tops.yaml"))
    dumpdata("project.Topic"; format = :xml, output = joinpath(dir, "tops.xml"))
    @test loaddata(joinpath(dir, "tops.yaml")) == loaddata(joinpath(dir, "tops.xml")) == count(objects(Topic))
    write(joinpath(dir, "hand.yml"), """
        # written by hand
        - model: project.topic
          fields:
            name: 'hand: written'   # a comment
        - model: project.topic
          fields: {name: flow-style}
        """)
    write(joinpath(dir, "hand.xml"), """<?xml version="1.0" encoding="utf-8"?>
        <django-objects version="1.0"><object model="project.topic"><field name="name" type="CharField">x&amp;y</field></object></django-objects>""")
    configure!(FIXTURE_DIRS = [dir])
    try
        e = try loaddata("hand") catch e; e end      # hand.yml and hand.xml: which one? (as Django: refused)
        @test e isa ArgumentError && occursin("Multiple fixtures named 'hand'", e.msg)
        @test loaddata("hand.yml") + loaddata("hand.xml") == 3
        @test exists(filter(Topic; name = "hand: written")) && exists(filter(Topic; name = "flow-style")) && exists(filter(Topic; name = "x&y"))
    finally
        configure!(FIXTURE_DIRS = String[])
    end
    @test Juango.parse_yaml("a: [1, {b: 'c'}]\nd: |\n  x\n  y\ne: >-\n  p\n  q\n") ==
          Dict("a" => Any[1, Dict("b" => "c")], "d" => "x\ny\n", "e" => "p q")
    @test Juango.parse_yaml("a: &x 1\nb: *x") == Dict("a" => 1, "b" => 1)          # (anchors and aliases, as PyYAML's safe loader: #601)
    @test Juango.parse_yaml("d: 2006-06-16 11:00:00+02:00\ne: 2006-06-16") == Dict("d" => "2006-06-16 11:00:00+02:00", "e" => "2006-06-16")
    @test_throws Juango.YAMLError Juango.parse_yaml("a: !!python/object:os.system x")     # (no language tags: a safe load)
    @test_throws Juango.YAMLError Juango.parse_yaml("{")
end

@testset "aware datetimes round-trip through the serializers (#141)" begin
    rollback_after() do      # (leaves no rows for later testsets)
        P = Juango.parse_aware_datetime
        utc(y, mo, d, h, mi, s = 0, ms = 0) = Juango.TimeZones.ZonedDateTime(DateTime(y, mo, d, h, mi, s, ms), Juango.UTC_TZ)
        @test P("2026-11-14T18:21:17.605Z") == utc(2026, 11, 14, 18, 21, 17, 605)
        @test P("2026-11-14T18:21:17.605+00:00") == utc(2026, 11, 14, 18, 21, 17, 605)
        @test P("2026-11-15 07:21:17.605123+13:00") == utc(2026, 11, 14, 18, 21, 17, 605)     # microseconds dropped
        @test P("2026-11-14T13:21-0500") == utc(2026, 11, 14, 18, 21) && P("2026-11-14T20:21:00+02") == utc(2026, 11, 14, 18, 21)
        @test P("2026-11-14T18:21:17") === nothing && P("2026-11-14") === nothing && P("nonsense") === nothing && P(42) === nothing
        override_settings(USE_TZ = true, TIME_ZONE = "Pacific/Auckland") do
            au = create(Author; name = "TZ141", email = "tz141@x")
            a = create(Article; title = "tz141", author = au)
            s = serialize(:json, [a])
            stamp = JSON.parse(s)[1]["fields"]["created"]
            @test endswith(stamp, "Z") && length(stamp) == 24                      # as Django: 2026-11-14T18:21:17.605Z
            d = only(deserialize(:json, s)).object
            @test d.created isa Juango.TimeZones.ZonedDateTime
            @test d.created == a.created
            # an ISO string with an offset assigned to the field is stored as that instant
            a.created = "2026-01-02T03:04:05+13:00"
            save!(a; update_fields = [:created])
            @test refresh!(a).created == utc(2026, 1, 1, 14, 4, 5)
        end
    end
end

@testset "model introspection API (#139)" begin
    rollback_after() do      # (leaves no rows for later testsets)
        fs = concrete_fields(Article)
        @test [f.name for f in fs] == [:title, :slug, :body, :status, :views, :rating, :published, :author, :created, :updated]
        au = only(filter(f -> f.name === :author, fs))
        @test attname(au) === :author_id && column(au) == "author_id" && is_relation(au) && related_model(au) === Author
        @test !is_relation(fs[1]) && attname(fs[1]) === :title && !is_primary_key(Article, fs[1])
        @test [f.name for f in many_to_many(Essay)] == [:topics] && related_model(only(many_to_many(Essay))) === Topic
        @test isempty(many_to_many(Article)) && through(Essay, :topics) isa Type

        a1 = create(Author; name = "Intro139", email = "i139@x")
        art = create(Article; title = "intro139", author = a1, rating = 1.5)
        led = create(Ledger; label = "intro139", amount = Juango.Decimal("19.90"))
        # snapshot every column as JSON, change the row, put it back: what an undo recorder does
        for obj in (art, led)
            T = typeof(obj)
            snap = Dict(string(attname(f)) => value_to_json(f, value_from_object(f, obj)) for f in concrete_fields(T) if f.generated === nothing)
            stored = JSON.parse(JSON.json(snap))
            for f in concrete_fields(T)
                v = value_from_object(f, obj)
                @test isequal(value_from_json(f, stored[string(attname(f))]), v)
            end
        end
        @test value_from_object(au, art) == a1.id                       # the id, not the Author
        @test value_to_json(only(filter(f -> f.name === :amount, concrete_fields(Ledger))), led.amount) == "19.90"
        ts = only(filter(f -> f.name === :created, concrete_fields(Article)))
        @test value_from_json(ts, "2026-11-14T18:21:17.605Z") isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
        vals = Dict(attname(f) => value_from_json(f, value_to_json(f, value_from_object(f, art))) for f in concrete_fields(Article)
                    if f.name in (:title, :rating))
        update!(filter(Article; id = art.id); title = "changed", rating = 9.0)
        update!(filter(Article; id = art.id); vals...)
        @test (a = get(Article; id = art.id); a.title == "intro139" && a.rating == 1.5)
    end
end

@testset "grouped values() drop Meta.ordering; order_by() clears it (#153)" begin
    rollback_after() do      # (leaves no rows for later testsets)
        au = create(Author; name = "G153", email = "g153@x")
        for (t, st) in (("g153 a", "p"), ("g153 b", "p"), ("g153 c", "d"))
            create(Article; title = t, author = au, status = st)
        end
        base = filter(Article; title__startswith = "g153")               # Article has Meta(ordering = ["-id"])
        grouped = annotate(values(base, :status); n = Count(:id))
        sql = first(Juango.select_sql(grouped))
        @test !occursin("ORDER BY", sql)                                 # PostgreSQL refused the GROUP BY with it
        @test Dict(r[:status] => r[:n] for r in grouped) == Dict("p" => 2, "d" => 1)
        @test [r[:status] for r in order_by(grouped, "-n")] == ["p", "d"]     # an explicit order_by is kept
        @test occursin("ORDER BY", first(Juango.select_sql(values(base, :status))))   # not grouped: Meta.ordering applies
        # any aggregate annotate groups, so Meta.ordering is dropped there too (Django ≥ 3.1), but not an explicit order_by
        per_obj = annotate(base; n = Count(:id))
        @test !occursin("ORDER BY", first(Juango.select_sql(per_obj))) && length(collect(per_obj)) == 3
        @test [a.title for a in order_by(per_obj, "-title")] == ["g153 c", "g153 b", "g153 a"]
        @test occursin("ORDER BY", first(Juango.select_sql(annotate(base; up = Upper(:title)))))   # not an aggregate: kept
        # order_by() with no fields clears the ordering, Meta.ordering included, as in Django
        @test !occursin("ORDER BY", first(Juango.select_sql(order_by(base))))
        @test occursin("ORDER BY", first(Juango.select_sql(order_by(order_by(base), "title"))))
        ids = sort([a.id for a in base])
        @test first(order_by(base)).id == ids[1] && last(order_by(base)).id == ids[end]    # first/last: by id
        @test first(base).id == ids[end]                                 # (Meta.ordering = ["-id"] otherwise)
        @test length(collect(Juango.iterator(order_by(base); chunk_size = 2))) == 3
    end
end

@testset "computed values take their output field's type (#154)" begin
    rollback_after() do      # (leaves no rows for later testsets)
        for (i, d) in enumerate((Date(2026, 7, 15), Date(2026, 3, 1), Date(2025, 12, 31)))
            create(Bulletin; slug = "b154-$i", pub_date = DateTime(d) + Hour(9), title = "b154 $i", day = d)
        end
        bs = filter(Bulletin; slug__startswith = "b154-")
        agg = aggregate(bs; last = Max(:day), first = Min(:day), latest = Max(:pub_date))
        @test agg[:last] === Date(2026, 7, 15) && agg[:first] === Date(2025, 12, 31)
        @test agg[:latest] isa Union{DateTime,Juango.TimeZones.ZonedDateTime} && Dates.year(agg[:latest]) == 2026
        r = only(annotate(values(bs, :score), last = Max(:day)))                  # grouped values()
        @test r[:last] === Date(2026, 7, 15)
        @test all(b -> b.d isa Date, annotate(bs; d = Coalesce(:day, Value(Date(2000, 1, 1)))))
        @test all(b -> b.same === b.day, annotate(bs; same = F(:day)))
        au = create(Author; name = "S154", email = "s154@x")
        create(Article; title = "s154 one", author = au, published = true)
        latest = values(order_by(filter(Article; author = OuterRef(:id)), "-created"), :created)[1:1]
        a = only(annotate(filter(Author; id = au.id); made = Subquery(latest), pub = Subquery(values(filter(Article; author = OuterRef(:id)), :published)[1:1])))
        @test a.made isa Union{DateTime,Juango.TimeZones.ZonedDateTime} && a.pub === true
        @test aggregate(bs; n = Count(:id))[:n] == 3                              # counts stay integers
    end
end

@testset "ORM: window frames and functions, JSONObject, contains, create_defaults, refresh fields (#146)" begin
    rollback_after() do      # (leaves no rows for later testsets)
        au = create(Author; name = "W146", email = "w146@x")
        for (t, v) in (("w146 a", 10), ("w146 b", 20), ("w146 c", 30), ("w146 d", 40))
            create(Article; title = t, author = au, views = v)
        end
        qs = filter(Article; title__startswith = "w146")
        get_(name; kw...) = [a.x for a in order_by(annotate(qs; x = Window(kw[:e]; order_by = ["title"], frame = get(kw, :frame, nothing))), "title")]
        @test get_(:x; e = Sum(:views), frame = RowRange(start = -1, stop = 0)) == [10, 30, 50, 70]      # moving sum of two
        @test get_(:x; e = Sum(:views), frame = RowRange(start = nothing, stop = 0)) == [10, 30, 60, 100] # running total
        @test get_(:x; e = Sum(:views), frame = RowRange()) == [100, 100, 100, 100]
        within10 = annotate(qs; x = Window(Sum(:views); order_by = ["views"], frame = ValueRange(start = -10, stop = 10)))
        @test [a.x for a in order_by(within10, "views")] == [30, 60, 90, 70]      # RANGE: the views within 10 of the row's
        @test get_(:x; e = FirstValue(:views)) == [10, 10, 10, 10]
        @test get_(:x; e = LastValue(:views), frame = RowRange()) == [40, 40, 40, 40]
        @test get_(:x; e = NthValue(:views, 2), frame = RowRange()) == [20, 20, 20, 20]
        @test get_(:x; e = Ntile(2)) == [1, 1, 2, 2]
        @test get_(:x; e = PercentRank()) ≈ [0, 1/3, 2/3, 1] && get_(:x; e = CumeDist()) ≈ [0.25, 0.5, 0.75, 1]
        @test_throws ArgumentError RowRange(start = 2, stop = 1)
        @test_throws ArgumentError RowRange(exclusion = :everything)
        if !IS_MYSQL
            @test get_(:x; e = Sum(:views), frame = RowRange(start = -1, stop = 1, exclusion = :current_row)) == [20, 40, 60, 30]
        end
        firsts = [a.f for a in annotate(qs; f = Window(FirstValue(:created); order_by = ["title"]))]
        @test all(f -> f isa Union{DateTime,Juango.TimeZones.ZonedDateTime}, firsts)                     # typed, on SQLite too
        # JSONObject
        o = first(annotate(order_by(qs, "title"); j = JSONObject(title = :title, views = :views, who = "author__name")))
        @test o.j == Dict("title" => "w146 a", "views" => 10, "who" => "W146")
        # contains / in
        a1 = first(order_by(qs, "title"))
        @test contains(qs, a1) && a1 in qs && !contains(filter(qs; views__gt = 10), a1)
        @test_throws ArgumentError contains(qs, Article(; title = "unsaved", author = au))
        # update_or_create with create_defaults
        o, created = update_or_create(Topic; name = "w146 topic", defaults = Dict(:name => "w146 updated"), create_defaults = Dict(:name => "w146 created"))
        @test created && o.name == "w146 created"
        o2, created2 = update_or_create(Topic; name = "w146 created", defaults = Dict(:name => "w146 updated"), create_defaults = Dict(:name => "x"))
        @test !created2 && o2.name == "w146 updated"
        # refresh!(obj; fields)
        a1.title = "local change"; a1.views = -1
        update!(filter(Article; id = a1.id); views = 99, title = "w146 z")
        refresh!(a1; fields = [:views])
        @test a1.views == 99 && a1.title == "local change"              # only that field reloaded
        @test refresh!(a1).title == "w146 z"
        # Meta(default_related_name): Doc's owner has no related_name
        m = Juango.modelmeta(Doc)
        try
            m.extra[:default_related_name] = "%(class)s_files"
            Juango.invalidate_relations!()
            d = create(Doc; title = "d146", owner = au)
            @test [x.title for x in getproperty(au, :doc_files)] == ["d146"]
            @test only(filter(Author; doc_files__title = "d146")).id == au.id
        finally
            delete!(m.extra, :default_related_name)
            Juango.invalidate_relations!()
        end
    end
end

@testset "DecimalRangeField (#146)" begin
    rollback_after() do
        D = Juango.Decimal
        g = create(Gadget; title = "dr146", nick = "dr", amounts = ValueRange(D("1.50"), D("9.75")))
        h = create(Gadget; title = "dr146b", nick = "drb", amounts = ValueRange(D("20"), nothing))
        @test get(Gadget; id = g.id).amounts == ValueRange(D("1.50"), D("9.75"))
        gs = filter(Gadget; title__startswith = "dr146")
        @test [x.title for x in filter(gs; amounts__contains = D("2.25"))] == ["dr146"]
        @test [x.title for x in filter(gs; amounts__contains = D("100"))] == ["dr146b"]
        @test [x.title for x in order_by(filter(gs; amounts__overlap = ValueRange(D("5"), D("25"))), "title")] == ["dr146", "dr146b"]
        @test [x.title for x in filter(gs; amounts__contained_by = ValueRange(D("0"), D("10")))] == ["dr146"]
        d = only(deserialize(:json, serialize(:json, [g]))).object
        @test d.amounts == ValueRange(D("1.50"), D("9.75"))
    end
end

@testset "Meta(order_with_respect_to) (#146)" begin
    rollback_after() do
        e1 = create(Essay; title = "ow146 a"); e2 = create(Essay; title = "ow146 b")
        s1 = create(Step146; essay = e1, text = "one"); s2 = create(Step146; essay = e1, text = "two")
        s3 = create(Step146; essay = e1, text = "three"); t1 = create(Step146; essay = e2, text = "other")
        @test (s1._order, s2._order, s3._order, t1._order) == (0, 1, 2, 0)             # numbered per parent
        @test get_order(e1, Step146) == [s1.id, s2.id, s3.id]
        @test [s.text for s in filter(Step146; essay = e1)] == ["one", "two", "three"]   # the default ordering
        set_order!(e1, Step146, [s3.id, s1.id, s2.id])
        @test get_order(e1, Step146) == [s3.id, s1.id, s2.id]
        @test [s.text for s in filter(Step146; essay = e1)] == ["three", "one", "two"]
        @test get_next_in_order(refresh!(s3)).id == s1.id && get_previous_in_order(refresh!(s3)) === nothing
        @test get_previous_in_order(refresh!(s2)).id == s1.id && get_next_in_order(refresh!(s2)) === nothing
        set_order!(e1, Step146, [s1.id, t1.id])           # (as Django: just the ids given, and only this parent's)
        @test refresh!(t1)._order == 0 && refresh!(s1)._order == 0
        @test_throws ArgumentError get_order(e1, Topic)
        @test !any(f -> f.name === :_order, ModelForm(Step146).fields)                   # not editable
        @test any(f -> f.name === :_order, Juango.concrete_fields(Step146))
    end
end

@testset "DecimalField" begin
    @test_throws ArgumentError DecimalField(max_digits = 3, decimal_places = 4)
    # a form field may leave decimal_places out, a model's may not
    @test DecimalField(max_digits = 3).decimal_places === nothing
    @test_throws ArgumentError Juango.register_model!(Ledger, [:amount => DecimalField(max_digits = 3)], (table = "x",))
    f = Juango.getfield_meta(Ledger, :amount)
    c = Juango.column_state(f)
    @test c.kind === :decimal && c.max_digits == 8 && c.decimal_places == 2
    @test Juango.column_type_for(Juango.backend(), c) == (IS_MYSQL ? "DECIMAL(8, 2)" : "NUMERIC(8, 2)")
    @test occursin("max_digits = 8, decimal_places = 2", Juango.Migrations.column_code(c))

    # (#342) PostgreSQL: a NUL in a parameter is refused (a C string would end there, and "admin\0x" match "admin")
    IS_POSTGRES && @test_throws "cannot contain NUL" count(filter(Author; name = "admin\0x"))
    # (#347) a number with a huge exponent (or digits not ASCII) isn't one: comparing it would build big(10)^exponent
    @test tryparse(Juango.Decimal, "1e999999999") === nothing && tryparse(Juango.Decimal, "1e99999999999999999999") === nothing
    @test tryparse(Juango.Decimal, "١٢") === nothing && tryparse(Juango.Decimal, "1.5e3") == dec"1500"
    a = create(Ledger; label = "a", amount = dec"19.99", rate = dec"0.0000001234")
    b = create(Ledger; label = "b", amount = 5, rate = nothing)               # integers and floats convert
    cc = create(Ledger; label = "c", amount = 0.1)
    for o in (a, b, cc); refresh!(o); end
    @test a.amount isa Decimal && string(a.amount) == "19.99" && string(a.rate) == "0.0000001234"
    @test string(b.amount) == "5.00" && b.rate === nothing && string(cc.amount) == "0.10"
    d = create(Ledger; label = "d", amount = dec"2.675"); refresh!(d)
    @test string(d.amount) == "2.68"                                            # rounded to decimal_places, half to even
    @test [o.label for o in filter(Ledger; amount__gte = dec"5", amount__lt = 20) |> order_by("amount")] == ["b", "a"]
    @test get(Ledger; amount = dec"19.990").label == "a" && count(filter(Ledger; amount__in = [5, dec"0.1"])) == 2

    # sums are exact (no 0.1 + 0.2 trouble) and come back as Decimals
    for i in 1:3; create(Ledger; label = "s$i", amount = dec"0.1"); end
    agg = aggregate(filter(Ledger; label__startswith = "s"); total = Sum(:amount), top = Max(:amount), avg = Avg(:amount), n = Count())
    @test agg[:total] isa Decimal && agg[:total] == dec"0.3" && string(agg[:total]) == "0.30" && agg[:top] == dec"0.1" && agg[:n] == 3
    @test agg[:avg] isa Decimal && agg[:avg] == dec"0.1"
    @test aggregate(objects(Ledger); m = Avg(:id))[:m] isa Real                 # other averages are numbers as before
    rows = values(annotate(filter(Ledger; label = "a"); double = F(:amount) * 2), :label, :amount, :double)
    @test only(collect(rows))[:amount] == dec"19.99" && only(collect(rows))[:double] == dec"39.98"
    @test only(values_list(filter(Ledger; label = "a"), :amount; flat = true)) isa Decimal
    update!(filter(Ledger; label = "a"); amount = F(:amount) + dec"0.01")
    @test get(Ledger; label = "a").amount == dec"20.00"

    # validation (Django's DecimalValidator)
    @test isempty(model_errors(Ledger(label = "ok", amount = dec"123456.78")))
    @test model_errors(Ledger(label = "x", amount = dec"1234567.8"))[:amount] == ["Ensure that there are no more than 6 digits before the decimal point."]
    @test model_errors(Ledger(label = "x", amount = dec"1.234"))[:amount] == ["Ensure that there are no more than 2 decimal places."]
    @test model_errors(Ledger(label = "x", amount = dec"123456789"))[:amount] == ["Ensure that there are no more than 8 digits in total."]
    with_language("de") do
        @test model_errors(Ledger(label = "x", amount = dec"1.234"))[:amount] == ["Bitte geben Sie nicht mehr als 2 Dezimalstellen ein."]
    end

    # forms
    F_(data = nothing) = ModelForm(Ledger; fields = [:label, :amount], data = data)
    form = F_(Dict("label" => "f", "amount" => "12.50"))
    @test is_valid(form) && cleaned_data(form)[:amount] isa Decimal && cleaned_data(form)[:amount] == dec"12.5"
    @test !is_valid(F_(Dict("label" => "f", "amount" => "abc"))) && !is_valid(F_(Dict("label" => "f", "amount" => "1.999")))
    html = Juango.widget_html(F_()[:amount])
    @test occursin("type=\"number\"", html) && occursin("step=\"0.01\"", html)
    obj = save!(form); refresh!(obj)
    @test obj.amount == dec"12.50"

    # fixtures keep the digits; the cache stores Decimals
    s = Juango.serialize(:json, filter(Ledger; label = "a"))
    @test occursin("\"amount\":\"20.00\"", s)
    back = only(Juango.deserialize(:json, s)).object
    @test back.amount == dec"20.00" && string(back.amount) == "20.00"
    @test only(Juango.deserialize(:yaml, Juango.serialize(:yaml, filter(Ledger; label = "a")))).object.amount == dec"20.00"
    @test only(Juango.deserialize(:xml, Juango.serialize(:xml, filter(Ledger; label = "a")))).object.amount == dec"20.00"

    # template filters format decimals exactly
    t(s, ctx) = render(Template(s), ctx)
    @test t("{{ x }} {{ x|floatformat:1 }} {{ x|floatformat }} {{ y|floatformat }}", Dict("x" => dec"2.25", "y" => dec"3.00")) == "2.25 2.3 2.3 3"
    @test t("{% load humanize l10n %}{{ x|intcomma }} {{ x|localize }}", Dict("x" => dec"1234567.10")) == "1,234,567.10 1234567.10"
    @test with_language(() -> Juango.number_format(dec"1234.565"; decimals = 2), "de") == "1234,57"
end

@testset "TimeField and DurationField" begin
    @test Juango.tryparse_time("9:05") == Dates.Time(9, 5) && Juango.tryparse_time("12:30:05.25") == Dates.Time(12, 30, 5, 250)
    @test Juango.tryparse_time("24:00") === nothing && Juango.time_string(Dates.Time(1, 2, 3, 4, 5)) == "01:02:03.004005"
    @test Juango.duration_string(Day(1) + Hour(2) + Minute(3)) == "1 day, 2:03:00" && Juango.duration_string(Second(-90)) == "-1 day, 23:58:30"   # (Python's: a negative day and the time after)
    @test Juango.duration_string(Day(2) + Millisecond(5); serial = true) == "2 00:00:00.005000"
    @test Juango.parse_duration_us("1 day, 2:03:04") == Juango.parse_duration_us("1 02:03:04") == Juango.duration_us(Day(1) + Hour(2) + Minute(3) + Second(4))
    @test Juango.parse_duration_us("90") == 90_000_000 && Juango.parse_duration_us("P1DT2H0.5S") == 93_600_500_000 &&
          Juango.parse_duration_us("P-1DT2H") == -79_200_000_000
    @test Juango.to_duration(Hour(26)) == Day(1) + Hour(2)
    @test_throws ArgumentError Juango.duration_us(Month(1))

    s = create(Shift; name = "early", starts = Dates.Time(6, 30), length = Hour(8) + Minute(30),
               opened = DateTime(2026, 3, 1, 6, 30))
    create(Shift; name = "late", starts = Dates.Time(14, 0, 0, 500), length = Minute(45), opened = DateTime(2026, 3, 1, 23, 50))
    create(Shift; name = "none", starts = Dates.Time(0))
    refresh!(s)
    @test s.starts == Dates.Time(6, 30) && s.starts isa Dates.Time && s.stamp isa Dates.Time
    @test s.length == Hour(8) + Minute(30) && s.length isa Dates.CompoundPeriod
    @test get(Shift; name = "late").starts == Dates.Time(14, 0, 0, 500)
    @test [x.name for x in filter(Shift; starts__gt = Dates.Time(6)) |> order_by("starts")] == ["early", "late"]
    @test [x.name for x in filter(Shift; length__lt = Hour(1))] == ["late"] && get(Shift; length = Minute(510)).name == "early"
    @test aggregate(filter(Shift; length__isnull = false); total = Sum(:length))[:total] == Hour(9) + Minute(15)

    # arithmetic: datetime + duration, datetime - datetime
    ends = Dict(r[:name] => r[:ends] for r in values(annotate(filter(Shift; length__isnull = false); ends = F(:opened) + F(:length)), :name, :ends))
    @test ends["early"] == DateTime(2026, 3, 1, 15, 0) && ends["late"] == DateTime(2026, 3, 2, 0, 35)
    @test [x.name for x in filter(Shift; opened__lt = F(:opened) + Value(Hour(1)), length__isnull = false) |> order_by("name")] == ["early", "late"]
    @test count(filter(Shift; opened__gt = Value(DateTime(2026, 3, 2)) - F(:length))) == 1
    took = only(values(annotate(filter(Shift; name = "early"); took = Value(DateTime(2026, 3, 1, 8, 0)) - F(:opened)), :name, :took))[:took]
    @test took == Hour(1) + Minute(30)
    update!(filter(Shift; name = "late"); length = F(:length) + Value(Minute(15)))
    @test get(Shift; name = "late").length == Hour(1)

    # forms, fixtures, display
    f = ModelForm(Shift; fields = [:name, :starts, :length], data = Dict("name" => "x", "starts" => "07:15", "length" => "1 day, 1:00:00"))
    @test is_valid(f) && cleaned_data(f)[:starts] == Dates.Time(7, 15) && cleaned_data(f)[:length] == Day(1) + Hour(1)
    bad = ModelForm(Shift; fields = [:name, :starts, :length], data = Dict("name" => "x", "starts" => "25:00", "length" => "soon"))
    @test !is_valid(bad) && bad.errors[:starts] == ["Enter a valid time."] && bad.errors[:length] == ["Enter a valid duration."]
    @test occursin("type=\"time\"", Juango.widget_html(ModelForm(Shift; fields = [:starts])[:starts]))
    @test occursin("value=\"08:30:00\"", Juango.widget_html(ModelForm(Shift; instance = s, fields = [:length])[:length]))   # (Django's duration_string)
    js = Juango.serialize(:json, filter(Shift; name = "early"))
    @test occursin("\"starts\":\"06:30:00\"", js) && occursin("\"length\":\"08:30:00\"", js)
    back = only(Juango.deserialize(:json, js)).object
    @test back.starts == Dates.Time(6, 30) && back.length == Hour(8) + Minute(30)
    @test render(Template("{{ s.starts }} {{ s.starts|time:\"H:i\" }} {{ s.length }}"), Dict("s" => s)) == "6:30 a.m. 06:30 8:30:00"     # (localized: TIME_FORMAT, #271)
end

@testset "integer sizes" begin
    b = Juango.backend()
    ty(n) = Juango.column_type_for(b, Juango.column_state(Juango.getfield_meta(Tally, n)))
    if IS_MYSQL
        @test (ty(:small), ty(:big), ty(:count), ty(:tiny), ty(:huge)) == ("SMALLINT", "BIGINT", "INT UNSIGNED", "SMALLINT UNSIGNED", "BIGINT UNSIGNED")
    elseif IS_POSTGRES
        @test (ty(:small), ty(:big), ty(:count), ty(:tiny), ty(:huge)) == ("SMALLINT", "BIGINT", "INTEGER", "SMALLINT", "BIGINT")
    end
    @test Juango.column_type_for(b, Juango.column_state(Juango.getfield_meta(Article, :views))) == (IS_MYSQL ? "INT" : IS_POSTGRES ? "INTEGER" : "INTEGER")
    t = create(Tally; small = -32768, big = typemax(Int64), count = 2147483647, tiny = 32767, huge = typemax(Int64))
    refresh!(t)
    @test t.big == typemax(Int64) && t.small == -32768 && t.count == 2147483647
    @test isempty(model_errors(Tally(small = 5, count = 0)))
    errs = model_errors(Tally(small = 40000, count = -1, tiny = 32768, huge = -5))
    @test errs[:small] == ["Ensure this value is less than or equal to 32767."]
    @test errs[:count] == ["Ensure this value is greater than or equal to 0."] && haskey(errs, :tiny) && haskey(errs, :huge)
    @test model_errors(Article(title = "x", author = create(Author; name = "Range author"), views = 2^31))[:views] ==
          ["Ensure this value is less than or equal to 2147483647."]
    with_language("de") do
        @test model_errors(Tally(count = -1))[:count] == ["Dieser Wert muss größer oder gleich 0 sein."]
    end
    # the database refuses negative values in positive fields too (CHECK, or UNSIGNED on MySQL)
    @test_throws Exception Juango.execute("INSERT INTO " * Juango.qname(Juango.modelmeta(Tally).table) * " (" *
        join(Juango.qname.(["small", "big", "count", "tiny", "huge"]), ", ") * ") VALUES (0, 0, -1, 0, 0)")
    @test occursin("min=\"0\"", Juango.widget_html(ModelForm(Tally; fields = [:count])[:count]))
    f = ModelForm(Tally; fields = [:small, :count], data = Dict("small" => "99999", "count" => "3"))
    @test !is_valid(f) && f.errors[:small] == ["Ensure this value is less than or equal to 32767."]
end

@testset "BinaryField, GenericIPAddressField, FilePathField" begin
    @test Juango.clean_ip("2001:DB8:0:0:0:0:0:1") == "2001:db8::1" && Juango.clean_ip(" 10.0.0.1 ") == "10.0.0.1"
    @test Juango.clean_ip("::ffff:1.2.3.4", "both", true) == "1.2.3.4" && Juango.clean_ip("300.1.1.1") == ("Enter a valid IPv4 or IPv6 address.",)
    @test Juango.clean_ip("10.0.0.1", "IPv6") == ("Enter a valid IPv6 address.",)
    @test_throws ArgumentError GenericIPAddressField(protocol = "IPv4", unpack_ipv4 = true)

    bytes = UInt8[0x00, 0xff, 0x10, 0x80, 0x5c, 0x27]          # NUL, high bytes, a backslash and a quote
    d = create(Device; name = "r1", ip = "2001:DB8::0:1", ip6 = "::1", mapped = "::ffff:10.1.2.3", blob = bytes,
               script = joinpath(FILEPATH_DIR, "a.txt"))
    create(Device; name = "r2", ip = "192.168.0.7")
    refresh!(d)
    @test d.ip == "2001:db8::1" && d.ip6 == "::1" && d.mapped == "10.1.2.3"
    @test d.blob == bytes && d.blob isa Vector{UInt8}
    @test get(Device; ip = "192.168.0.7").name == "r2" && get(Device; ip = "2001:db8::0:1").name == "r1"
    @test get(Device; name = "r2").ip6 === nothing && get(Device; name = "r2").blob === nothing
    @test model_errors(Device(name = "x", ip = "nope"))[:ip] == ["Enter a valid IPv4 or IPv6 address."]
    @test model_errors(Device(name = "x", ip6 = "1.2.3.4"))[:ip6] == ["Enter a valid IPv6 address."]
    @test Juango.validate_field(Juango.getfield_meta(Device, :blob), zeros(UInt8, 17)) == ["Ensure this value has at most 16 bytes (it has 17)."]
    @test Juango.clean_ip("1.2.3") == ("Enter a valid IPv4 or IPv6 address.",) && Juango.clean_ip("01.2.3.4") isa Tuple
    @test isempty(model_errors(Device(name = "x", ip = "::1")))

    # forms: the binary field isn't editable; file paths are a select of the matching files
    f = ModelForm(Device)
    @test !(:blob in [x.name for x in f.fields])
    html = Juango.widget_html(f[:script])
    @test occursin("<select", html) && occursin(">a.txt</option>", html) && occursin(">b.txt</option>", html) && !occursin("c.log", html)
    @test occursin(joinpath("sub", "d.txt"), Juango.widget_html(f[:tree])) && !occursin("d.txt", html)
    ok = ModelForm(Device; fields = [:name, :ip, :script], data = Dict("name" => "f", "ip" => "::FFFF:1:2", "script" => joinpath(FILEPATH_DIR, "b.txt")))
    @test is_valid(ok) && cleaned_data(ok)[:ip] == "::ffff:1:2"
    bad = ModelForm(Device; fields = [:name, :ip, :script], data = Dict("name" => "f", "ip" => "1.2.3", "script" => "/etc/passwd"))
    @test !is_valid(bad) && haskey(bad.errors, :ip) && haskey(bad.errors, :script)

    # fixtures carry bytes as base64
    js = Juango.serialize(:json, filter(Device; name = "r1"))
    @test occursin("\"blob\":\"AP8QgFwn\"", js)
    @test only(Juango.deserialize(:json, js)).object.blob == bytes
    @test only(Juango.deserialize(:xml, Juango.serialize(:xml, filter(Device; name = "r1")))).object.blob == bytes
end

@testset "on_delete: RESTRICT, SET_DEFAULT, SET(...)" begin
    @test_throws ArgumentError ForeignKey(Venue, on_delete = :SET_DEFAULT)
    @test_throws ArgumentError ForeignKey(Venue, on_delete = :SET_NULL)
    @test_throws ArgumentError ForeignKey(Venue, on_delete = :EXPLODE)
    # (a one-to-one field's on_delete is checked as a foreign key's)
    @test_throws ArgumentError OneToOneField(Venue, on_delete = :SET_NULL)
    @test_throws ArgumentError OneToOneField(Venue, on_delete = :SET_DEFAULT)
    @test OneToOneField(Venue, on_delete = :SET_NULL, null = true).on_delete === :SET_NULL

    # RESTRICT: a record with tracks can't be deleted on its own...
    band = create(Band; name = "The Julias")
    rec = create(Record; band = band, title = "Multiple Dispatch")
    create(Track; band = band, record = rec)
    @test_throws RestrictedError delete!(rec)
    re_ = try delete!(rec); nothing catch e; e end
    @test re_.model === Record && occursin("still refers to it", protected_message(re_))
    @test exists(filter(Record; id = rec.id))
    # ...but deleting the band takes the records and the tracks together
    delete!(band)
    @test !exists(filter(Record; id = rec.id)) && !exists(filter(Track; record_id = rec.id))
    # a track of another band keeps the record restricted
    b1, b2 = create(Band; name = "One"), create(Band; name = "Two")
    r1 = create(Record; band = b1, title = "Shared")
    create(Track; band = b1, record = r1); create(Track; band = b2, record = r1)
    @test_throws RestrictedError delete!(b1)
    @test exists(filter(Record; id = r1.id)) && count(filter(Track; record_id = r1.id)) == 2
    delete!(filter(Band; id__in = [b1.id, b2.id]))            # both bands at once: everything goes
    @test !exists(filter(Record; id = r1.id))

    # SET_DEFAULT and SET(...)
    stage = create(Venue; name = "Stage")
    g = create(Gig; venue = stage, backup = stage)
    delete!(stage)
    refresh!(g)
    @test g.venue.name == "TBA" && g.backup.name == "TBA"
end

@testset "choices: enumerations, groups, callables, get_FOO_display" begin
    @test Phase.DRAFT.value == "d" && Phase.IN_PRINT.label == "In Print" && Phase.values == ["d", "r", "p"]
    @test Phase.DRAFT == "d" && "d" == Phase.DRAFT && Phase.DRAFT != Phase.REVIEW && hash(Phase.DRAFT) == hash("d")
    @test Phase.label("r") == "In review" && Phase.label("zz") == "zz" && Priority.HIGH == 3 && string(Phase.DRAFT) == "d"
    @test Dict(Phase.DRAFT => 1)["d"] == 1

    c = create(Chapter; medium = "cd")
    @test c.phase == Phase.DRAFT && c.priority == Priority.LOW
    refresh!(c)
    @test c.phase == "d" && c.phase == Phase.DRAFT && c.priority == 1
    c.phase = Phase.REVIEW; c.priority = Priority.HIGH; c.shelf = "b"; save!(c)
    @test get(Chapter; phase = Phase.REVIEW).id == c.id && count(filter(Chapter; priority = Priority.HIGH)) == 1
    refresh!(c)
    @test c.get_phase_display == "In review" && get_display(c, :priority) == "High!" && c.get_medium_display == "CD"
    @test c.get_shelf_display == "B"
    with_language("de") do
        @test string(c.get_phase_display) == "In review"            # (no German catalogue entry: unchanged)
    end
    @test render(Template("{{ c.get_phase_display }} / {{ c.get_priority_display }}"), Dict("c" => c)) == "In review / High!"

    @test isempty(model_errors(c))
    c.medium = "tape"; c.shelf = "z"
    errs = model_errors(c)
    @test haskey(errs, :medium) && haskey(errs, :shelf)
    push!(SHELVES, "z")                                                # callable choices are read each time
    @test !haskey(model_errors(c), :shelf)

    html = Juango.widget_html(ModelForm(Chapter; fields = [:medium])[:medium])
    @test occursin("<optgroup label=\"Audio\"><option value=\"vinyl\">Vinyl</option><option value=\"cd\">CD</option></optgroup>", html)
    @test occursin("<option value=\"unknown\">Unknown</option>", html)
    @test occursin("<option value=\"z\">Z</option>", Juango.widget_html(ModelForm(Chapter; fields = [:shelf])[:shelf]))
    @test occursin("<option value=\"r\">In review</option>", Juango.widget_html(ModelForm(Chapter; fields = [:phase])[:phase]))
    @test Juango.column_state(Juango.getfield_meta(Chapter, :phase)).default == "d"
end

@testset "date and time transforms, Extract and Trunc" begin
    create(Shift; name = "tz1", starts = Dates.Time(9, 15, 30), opened = DateTime(2026, 3, 1, 23, 30, 45))   # a Sunday
    create(Shift; name = "tz2", starts = Dates.Time(18), opened = DateTime(2026, 7, 15, 6))
    base = filter(Shift; name__startswith = "tz")
    nm(qs) = sort([x.name for x in qs])
    @test nm(filter(base; opened__year = 2026)) == ["tz1", "tz2"] && nm(filter(base; opened__month__gte = 6)) == ["tz2"]
    @test nm(filter(base; opened__quarter = 1, opened__day = 1, opened__hour = 23, opened__minute = 30, opened__second = 45)) == ["tz1"]
    @test nm(filter(base; opened__week = 9, opened__week_day = 1, opened__iso_week_day = 7, opened__iso_year = 2026)) == ["tz1"]
    @test nm(filter(base; opened__date = Date(2026, 7, 15))) == ["tz2"] && nm(filter(base; opened__date__lt = Date(2026, 5, 1))) == ["tz1"]
    @test nm(filter(base; opened__time__gt = Dates.Time(12))) == ["tz1"] && nm(filter(base; starts__hour__lt = 10)) == ["tz1"]
    @test nm(exclude(base; opened__month = 3)) == ["tz2"] && nm(filter(base; opened__year__in = [2025, 2026], opened__day__range = (10, 20))) == ["tz2"]

    r = only(values(annotate(filter(base; name = "tz1"); y = ExtractYear(:opened), q = ExtractQuarter(:opened), w = ExtractWeek(:opened),
                             wd = ExtractWeekDay(:opened), iwd = ExtractIsoWeekDay(:opened), h = ExtractHour(:opened), s = ExtractSecond(:opened),
                             m = TruncMonth(:opened), d = TruncDate(:opened), t = TruncTime(:opened), wk = TruncWeek(:opened),
                             hr = TruncHour(:opened), qu = TruncQuarter(:opened), sh = ExtractHour(:starts))))
    @test (r[:y], r[:q], r[:w], r[:wd], r[:iwd], r[:h], r[:s], r[:sh]) == (2026, 1, 9, 1, 7, 23, 45, 9)
    @test r[:m] == DateTime(2026, 3, 1) && r[:d] == Date(2026, 3, 1) && r[:t] == Dates.Time(23, 30, 45)
    @test r[:wk] == DateTime(2026, 2, 23) && r[:hr] == DateTime(2026, 3, 1, 23) && r[:qu] == DateTime(2026, 1, 1)
    counts = Dict(x[:m] => x[:n] for x in annotate(values(annotate(base; m = TruncMonth(:opened)), :m); n = Count(:id)))
    @test counts == Dict(DateTime(2026, 3, 1) => 1, DateTime(2026, 7, 1) => 1)
    @test_throws ArgumentError Trunc(:opened, :fortnight)

    # with USE_TZ, in the current time zone (MySQL needs its time zone tables for that)
    tz_ok = !IS_MYSQL || Juango.execute("SELECT CONVERT_TZ('2026-01-01 00:00:00', '+00:00', 'Pacific/Auckland') AS x")[1][:x] !== nothing
    if tz_ok
        configure!(USE_TZ = true, TIME_ZONE = "Pacific/Auckland")           # UTC+13 in March: Monday the 2nd, 12:30
        try
            @test nm(filter(base; opened__day = 2, opened__hour = 12, opened__week_day = 2)) == ["tz1"]
            @test nm(filter(base; opened__date = Date(2026, 3, 2))) == ["tz1"]
            r = only(values(annotate(filter(base; name = "tz1"); d = TruncDay(:opened), h = ExtractHour(:opened))))
            @test r[:h] == 12 && r[:d] == Juango.TimeZones.ZonedDateTime(2026, 3, 2, Juango.TimeZones.tz"Pacific/Auckland")
        finally
            configure!(USE_TZ = false, TIME_ZONE = "UTC")
        end
    end
end

@testset "database functions, aggregates, regex lookups" begin
    for n in ("fn Alice", "fn Bob", "fn carol"); create(Author; name = n); end
    one(; kw...) = only(values(annotate(filter(Author; name = "fn Alice"); kw...)))      # (no fields: the annotations too)
    r = one(a = Replace(:name, "fn ", ""), b = Substr(:name, 4), c = Substr(:name, 4, 2), d = Left(:name, 2), e = Right(:name, 3),
            f = Trim(Value("  x  ")), g = LTrim(Value("  x")), h = RTrim(Value("x  ")), i = LPad(Value("7"), 3, "0"),
            j = RPad(Value("ab"), 4, "-"), k = Repeat(Value("ab"), 3), l = Reverse(Value("abc")), m = StrIndex(:name, Value("Al")),
            n = Chr(Value(65)), o = Ord(Value("A")), p = Upper(Replace(:name, "fn ", "")))
    @test (r[:a], r[:b], r[:c], r[:d], r[:e]) == ("Alice", "Alice", "Al", "fn", "ice")
    @test (r[:f], r[:g], r[:h], r[:i], r[:j], r[:k], r[:l]) == ("x", "x", "x", "007", "ab--", "ababab", "cba")
    @test (r[:m], r[:n], r[:o], r[:p]) == (4, "A", 65, "ALICE")
    h = one(m5 = MD5(Value("abc")), s2 = SHA256(Value("abc")))
    @test h[:m5] == "900150983cd24fb0d6963f7d28e17f72" && h[:s2] == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    c = one(g = Greatest(Value(3), Value(7), Value(5)), l = Least(Value(3), Value(7), Value(5)), n = NullIf(Value(1), Value(1)),
            k = NullIf(Value(2), Value(1)), co = Collate(:name, IS_POSTGRES ? "C" : IS_MYSQL ? "utf8mb4_bin" : "BINARY"))
    @test (c[:g], c[:l], c[:n], c[:k], c[:co]) == (7, 3, nothing, 2, "fn Alice")

    m = one(a = Abs(Value(-3)), r = Round(Value(2.567), 2), ce = Ceil(Value(2.1)), fl = Floor(Value(2.9)), mo = Mod(Value(10), Value(3)),
            po = Power(Value(2), Value(10)), sq = Sqrt(Value(16)), sg = Sign(Value(-5)), ln = Ln(Value(1)), lg = Log(Value(10), Value(1000)),
            ex = Exp(Value(0)), si = Sin(Value(0)), at = ATan2(Value(1), Value(1)), de = Degrees(Pi()), ra = Radians(Value(180)))
    @test m[:a] == 3 && m[:r] ≈ 2.57 && m[:ce] == 3 && m[:fl] == 2 && m[:mo] == 1 && m[:po] == 1024 && m[:sq] == 4 && m[:sg] == -1
    @test m[:ln] == 0 && m[:lg] ≈ 3 && m[:ex] ≈ 1 && m[:si] == 0 && m[:at] ≈ π / 4 && m[:de] ≈ 180 && m[:ra] ≈ π

    # aggregates
    for k in 1:3; create(Tally; small = -77, count = k); end
    t = aggregate(filter(Tally; small = -77); sd = StdDev(:count), sds = StdDev(:count; sample = true), v = Variance(:count),
                  vs = Variance(:count; sample = true), ba = BitAnd(:count), bo = BitOr(:count),
                  none = Sum(:count; filter = Q(count__gt = 10), default = 0))
    @test t[:sd] ≈ sqrt(2 / 3) && t[:sds] ≈ 1 && t[:v] ≈ 2 / 3 && t[:vs] ≈ 1 && t[:ba] == 0 && t[:bo] == 3 && t[:none] == 0
    au = create(Author; name = "fn bools")
    create(Article; title = "fn yes", author = au, published = true); create(Article; title = "fn no", author = au, published = false)
    b = aggregate(filter(Article; author = au); all = BoolAnd(:published), any = BoolOr(:published))
    @test b[:all] === false && b[:any] === true
    names = aggregate(filter(Author; name__startswith = "fn ", name__regex = "^fn [A-Za-z]+\$"); s = StringAgg(:name, ", "; ordering = "name"),
                      a = ArrayAgg(:name; ordering = "-name"), d = ArrayAgg(:name; distinct = true))
    @test sort(split(names[:s], ", ")) == ["fn Alice", "fn Bob", "fn bools", "fn carol"] && sort(names[:a]) == sort(names[:d])
    IS_POSTGRES && @test names[:s] == "fn Alice, fn Bob, fn bools, fn carol" && names[:a] == ["fn carol", "fn bools", "fn Bob", "fn Alice"]

    # regex lookups
    qs = filter(Author; name__startswith = "fn ")
    @test sort([x.name for x in filter(qs; name__regex = "^fn [A-B]")]) == ["fn Alice", "fn Bob"]
    @test [x.name for x in filter(qs; name__iregex = "^FN C")] == ["fn carol"] && isempty(filter(qs; name__regex = "^FN"))
    @test [x.name for x in exclude(qs; name__regex = r"o")] == ["fn Alice"]
end

@testset "validate_unique, validate_constraints, unique_for_date, get_next_by" begin
    b1 = create(Bulletin; slug = "news", pub_date = DateTime(2026, 3, 1, 10), title = "Spring", day = Date(2026, 1, 5))
    b2 = create(Bulletin; slug = "more", pub_date = DateTime(2026, 3, 2, 9), title = "Summer", day = Date(2026, 2, 1))
    b3 = create(Bulletin; slug = "tie", pub_date = DateTime(2026, 3, 2, 9), title = "Autumn", day = Date(2026, 3, 1))

    same_day = Bulletin(slug = "news", pub_date = DateTime(2026, 3, 1, 18), title = "Other", day = Date(2025, 1, 1))
    @test validate_unique(same_day)[:slug] == ["Slug must be unique for Pub date date."]
    @test isempty(validate_unique(Bulletin(slug = "news", pub_date = DateTime(2026, 3, 3), title = "x", day = Date(2025, 1, 1))))
    @test validate_unique(Bulletin(slug = "x", pub_date = DateTime(2026, 5, 1), title = "Spring", day = Date(2026, 12, 31)))[:title] ==
          ["Title must be unique for Day year."]
    @test isempty(validate_unique(b1))                                  # itself doesn't count
    @test isempty(validate_unique(same_day; exclude = [:slug]))
    @test model_errors(same_day)[:slug] == ["Slug must be unique for Pub date date."] && isempty(model_errors(same_day; validate_unique = false))
    bad = Bulletin(slug = "neg", pub_date = DateTime(2026, 6, 1), title = "Neg", day = Date(2026, 6, 1), score = -1)
    @test validate_constraints(bad) == Dict(:__all__ => ["Constraint “bulletin_score_positive” is violated."])
    @test isempty(validate_constraints(bad; exclude = [:score])) && isempty(clean_fields(bad))
    with_language("de") do
        @test validate_unique(same_day)[:slug] == ["Slug muss für Pub date date eindeutig sein."]
    end

    # next and previous by date, ties broken by primary key
    @test get_next_by(b1, :pub_date).id == b2.id && get_next_by(b2, :pub_date).id == b3.id
    @test_throws DoesNotExist get_next_by(b3, :pub_date)
    @test get_previous_by(b3, :pub_date).id == b2.id && get_previous_by(b2, :pub_date).id == b1.id
    @test get_next_by(b1, :pub_date; title = "Autumn").id == b3.id
    @test b1.get_next_by_pub_date.id == b2.id && b3.get_previous_by_pub_date.id == b2.id
    @test get_next_by(b1, :day).id == b2.id
    @test_throws ArgumentError get_next_by(b1, :title)
end

@testset "docstrings on @model, @abstract_model, @form and @choices (#107)" begin
    m = Module(:DocModels)
    Core.eval(m, :(using Juango))
    Base.include_string(m, """
        "A documented base."
        @abstract_model struct DocBase
            note = CharField(max_length = 10, blank = true)
        end
        "An organisation that sends us samples."
        @model struct DocClient <: DocBase
            name = CharField(max_length = 100)
            Meta(managed = false, table = "doc_client")
        end
        "A form with a docstring."
        @form DocForm begin
            name = CharField(max_length = 10)
        end
        "Colours."
        @choices DocColour begin
            RED = "r"
        end
        """)
    try
        T = getfield(m, :DocClient)
        docof(s) = (d = get(Base.Docs.meta(m), Base.Docs.Binding(m, s), nothing); d === nothing ? "" :
                    join([join(string.(x.text)) for x in values(d.docs)]))
        @test startswith(Juango.docstring(T), "An organisation that sends us samples.")     # the admin docs' reader
        @test startswith(docof(:DocBase), "A documented base.")
        @test startswith(docof(:DocForm), "A form with a docstring.")
        @test startswith(docof(:DocColour), "Colours.")
        @test T(name = "x").name == "x" && Juango.modelmeta(T).table == "doc_client"
    finally
        foreach(Juango.unregister_model!, filter(T -> parentmodule(T) === m, Juango.all_models()))
    end
end

# --- from porting a Django app (#104, #105, #106, #109) -----------------------------------------

@model struct EcBlock
    first = PositiveIntegerField()
    last = PositiveIntegerField()
    position = PositiveSmallIntegerField(default = 0)
    container = CharField(max_length = 10, null = true, blank = true)
    material = CharField(max_length = 10, null = true, blank = true)
    Meta(table = "ec_block", app_label = "ectest", constraints = [
        CheckConstraint(condition = xor(Q(container__isnull = true), Q(material__isnull = true)), name = "ec_one_of")])
end
function Juango.clean(b::EcBlock)
    b.first > b.last && throw(ValidationError("The first number comes after the last."))
    exists(filter(exclude(objects(EcBlock); id = b.id), first__lte = b.last, last__gte = b.first)) &&
        throw(ValidationError(Dict(:last => ["The numbers overlap another block."])))
end
const EC_ROWS = "ABCDEFGH"
Juango.tattr(b::EcBlock, ::Val{:well}) = string(EC_ROWS[b.position ÷ 12 + 1], b.position % 12 + 1)
Juango.tattr!(b::EcBlock, ::Val{:well}, v) = (b.position = (findfirst(v[1], EC_ROWS) - 1) * 12 + parse(Int, v[2:end]) - 1)

@testset "Django porting: clean hook, update_fields, setters, instance_cache, Q xor" begin
    quiet(f) = redirect_stdout(f, devnull)
    quiet(() -> Juango.sync_models!([EcBlock]))
    try
        # #105: Juango.clean in full_clean and ModelForms
        b = EcBlock(first = 5, last = 1, container = "box")
        @test model_errors(b)[:__all__] == ["The first number comes after the last."]
        @test haskey(model_errors(EcBlock(first = 5, last = 1)), :__all__)          # runs with field errors too
        create(EcBlock; first = 1, last = 10, container = "box")
        @test model_errors(EcBlock(first = 5, last = 20, container = "box"))[:last] == ["The numbers overlap another block."]
        @test isempty(model_errors(EcBlock(first = 11, last = 20, container = "box")))
        # full_clean raises them, as Django's (#426), and returns nothing for a valid object
        err = try full_clean(EcBlock(first = 5, last = 20, container = "box")); nothing catch e; e end
        @test err isa ValidationError && err.errors[:last] == ["The numbers overlap another block."]
        @test full_clean(EcBlock(first = 11, last = 20, container = "box")) === nothing
        F = ModelForm(EcBlock; fields = [:first, :last, :container], data = Dict("first" => "30", "last" => "25", "container" => "x"))
        @test !is_valid(F) && F.errors[:__all__] == ["The first number comes after the last."]
        F = ModelForm(EcBlock; fields = [:first, :last, :container], data = Dict("first" => "5", "last" => "25", "container" => "x"))
        @test !is_valid(F) && F.errors[:last] == ["The numbers overlap another block."]
        F = ModelForm(EcBlock; fields = [:first, :last, :container], data = Dict("first" => "30", "last" => "35", "container" => "x"))
        @test is_valid(F) && save!(F).id !== nothing
        @test sprint(showerror, ValidationError(Dict(:last => "bad"))) == "ValidationError: last: bad"
        # a form clean function may throw ValidationError too
        G = ModelForm(EcBlock; fields = [:first, :last, :container], data = Dict("first" => "40", "last" => "45", "container" => "x"),
                      clean = f -> throw(ValidationError("Not today.")))
        @test !is_valid(G) && G.errors[:__all__] == ["Not today."]

        # #106: computed setters, in constructors and assignment; instance_cache
        w = EcBlock(first = 50, last = 60, container = "plate", well = "B3")
        @test w.position == 14 && w.well == "B3"
        w.well = "C1"
        @test w.position == 24
        save!(w)
        @test get(EcBlock; id = w.id).well == "C1"
        @test_throws ArgumentError (w.wel = "A1")                                 # typos still fail
        @test occursin("instance_cache", sprint(showerror, try w.wel = 1 catch e e end))
        @test_throws ArgumentError EcBlock(first = 1, last = 2, colour = "red")
        get!(() -> 42, instance_cache(w), :total)
        @test w.total == 42 && hasproperty(w, :total) && tr("{{ b.total }} {{ b.well }}", Dict("b" => w)) == "42 C1"
        @test_throws ArgumentError get(EcBlock; id = w.id).total                  # per instance, never saved

        # #104: update_fields
        au = create(Author; name = "UF Author")
        a = create(Article; title = "uf", author = au, views = 1)
        stamp = a.updated
        sleep(0.01)
        log = Any[]
        rec(sender; update_fields, kw...) = push!(log, update_fields)
        connect!(pre_save, rec; sender = Article)
        try
            other = get(Article; id = a.id)
            other.title = "changed elsewhere"; save!(other)
            st1 = get(Article; id = a.id).updated
            sleep(0.01)
            a.views = 5; a.title = "stale title"
            save!(a; update_fields = [:views])
            fresh = get(Article; id = a.id)
            @test fresh.views == 5 && fresh.title == "changed elsewhere"         # the other change survives
            @test fresh.updated > st1 && log[end] == Set([:views, :updated])      # #183: auto_now is written with them
            sleep(0.01)
            save!(a; update_fields = [:views], touch_auto_now = false)          # Django's behaviour
            @test get(Article; id = a.id).updated == fresh.updated && log[end] == Set([:views])
            save!(a; update_fields = [:views, :updated], touch_auto_now = false) # listed: written
            @test get(Article; id = a.id).updated > fresh.updated
            n = length(log)
            save!(a; update_fields = Symbol[])                                   # nothing, no signals
            @test length(log) == n
            save!(a)
            @test log[end] === nothing
            @test_throws ArgumentError save!(a; update_fields = [:nonexistent])
            a.author = au; save!(a; update_fields = [:author])                   # field name or attname
            save!(a; update_fields = [:author_id])
            @test_throws ArgumentError save!(Article(title = "new", author = au); update_fields = [:title])
            gone = get(Article; id = a.id); delete!(get(Article; id = a.id))
            @test_throws ObjectNotUpdated save!(gone; update_fields = [:views])     # no row (Django's NotUpdated)
        finally
            disconnect!(pre_save, rec; sender = Article)
        end
        # multi-table inheritance: only the tables with listed fields
        p = create(Pizzeria; name = "UF Pizza", oven = "gas")
        p.oven = "wood"; p.name = "not saved"
        save!(p; update_fields = [:oven])
        q = get(Pizzeria; id = p.id)
        @test q.oven == "wood" && q.name == "UF Pizza"

        # #109: xor in filters, check constraints and Julia-side validation
        delete!(objects(EcBlock))
        create(EcBlock; first = 1, last = 2, container = "box")
        create(EcBlock; first = 3, last = 4, material = "steel")
        @test count(filter(EcBlock, xor(Q(container = "box"), Q(first = 1)))) == 0
        @test count(filter(EcBlock, Q(container = "box") ⊻ Q(first = 3))) == 2
        @test count(filter(EcBlock, xor(Q(first = 1), Q(last = 2), Q(container = "box")))) == 1   # odd count
        @test count(exclude(EcBlock, Q(container = "box") ⊻ Q(first = 3))) == 0
        @test count(filter(EcBlock, !(Q(container = "box") ⊻ Q(first = 3)))) == 0
        @test haskey(model_errors(EcBlock(first = 7, last = 8, container = "a", material = "b")), :__all__)
        @test isempty(Juango.validate_constraints(EcBlock(first = 7, last = 8, material = "b")))
        @test_throws IntegrityError create(EcBlock; first = 9, last = 10)                         # neither: the CHECK
        @test_throws IntegrityError create(EcBlock; first = 9, last = 10, container = "a", material = "b")
        sub = filter(Author; name = "UF Author")
        @test count(filter(EcBlock, xor(Q(container = "box"), Exists(sub)))) == 1
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "ectest", Juango.all_models()))
        Juango.execute("DROP TABLE IF EXISTS " * Juango.quote_name(Juango.backend(), "ec_block"))
    end
end

@model struct EcLot
    code = CharField(max_length = 20)
    Meta(table = "ec_lot", app_label = "ectest2")
end
@model struct EcSample
    name = CharField(max_length = 20)
    lots = ManyToManyField(EcLot; blank = true)                                     # no related_name
    tags = ManyToManyField(Tag; blank = true, related_name = :ec_samples, related_query_name = :ecs)
    lot = ForeignKey(EcLot; null = true, on_delete = :SET_NULL, related_name = :main_samples, related_query_name = :mainsample)
    Meta(table = "ec_sample", app_label = "ectest2")
end
@model struct EcProject
    title = CharField(max_length = 20)
    pinned_by = ManyToManyField(USER_MODEL; blank = true, related_name = :pinned_projects)
    Meta(table = "ec_project", app_label = "ectest2")
end

@testset "reverse m2m query names, related_query_name, USER_MODEL m2m, Exists as Bool, get_or_set do (#124-#126)" begin
    quiet(f) = redirect_stdout(f, devnull)
    models = Juango.all_models()
    ec = filter(T -> Juango.modelmeta(T).app == "ectest2", models)
    quiet(() -> Juango.sync_models!(ec))
    try
        # #125: the join table's column is user_id, and the relation works both ways
        Th = through(EcProject, :pinned_by)
        @test Set(Juango.attname(f) for f in Juango.modelmeta(Th).fields) == Set([:ecproject_id, :user_id])
        st = Juango.models_state(ec)
        @test any(c -> c.name == "user_id" && c.references == "__user_model__", st["ec_project_pinned_by"].columns)
        u = create_user("pinner"; password = "pin-Pass-123")
        p = create(EcProject; title = "p1")
        add!(p.pinned_by, u)
        @test count(p.pinned_by) == 1 && first(u.pinned_projects).title == "p1"
        @test count(filter(EcProject; pinned_by = u)) == 1
        remove!(p.pinned_by, u)
        @test count(p.pinned_by) == 0

        # #124: reverse lookups by the default query name, and related_query_name
        l1 = create(EcLot; code = "L1"); l2 = create(EcLot; code = "L2")
        s1 = create(EcSample; name = "x", lot = l1); s2 = create(EcSample; name = "y")
        add!(s1.lots, l1, l2); add!(s2.lots, l1)
        @test count(l1.ecsample_set) == 2                                      # the accessor
        @test [l.code for l in order_by(filter(EcLot; ecsample__name = "y"), "code")] == ["L1"]
        @test Dict(l.code => l.n for l in annotate(objects(EcLot); n = Count(:ecsample))) == Dict("L1" => 2, "L2" => 1)
        t = create(Tag; label = "rq"); add!(s1.tags, t)
        @test count(filter(Tag; ecs__name = "x")) == 1 && count(t.ec_samples) == 1
        @test count(filter(EcLot; mainsample__name = "x")) == 1                 # FK related_query_name
        # Exists annotations are Bool on every database
        a = annotate(order_by(objects(EcLot), "code"); has_main = Exists(filter(EcSample; lot = OuterRef(:id))))
        @test [x.has_main for x in a] == [true, false] && all(x -> x.has_main isa Bool, a)

        # #126: get_or_set(f, key) for do-blocks
        old_caches = settings.CACHES
        configure!(CACHES = Dict("default" => Dict(:BACKEND => :locmem)))
        n = Ref(0)
        v1 = get_or_set("ec-key"; timeout = 60) do
            n[] += 1; 41 + n[]
        end
        v2 = get_or_set(() -> (n[] += 1; 0), "ec-key")
        @test v1 == 42 && v2 == 42 && n[] == 1 && get_or_set("ec-other", 5) == 5
        configure!(CACHES = old_caches)
    finally
        foreach(Juango.unregister_model!, filter(T -> Juango.modelmeta(T).app == "ectest2", Juango.all_models()))
        for t in ("ec_sample_tags", "ec_sample_lots", "ec_project_pinned_by", "ec_sample", "ec_project", "ec_lot")
            Juango.execute("DROP TABLE IF EXISTS " * Juango.quote_name(Juango.backend(), t))
        end
    end
end

@testset "Asc/Desc with NULL placement, expressions in order_by (#111); reverse one-to-one select_related (#115); JSON key paths (#116)" begin
    au = create(Author; name = "Ord Author")
    a1 = create(Article; title = "ord-a", author = au, rating = 3.0, views = 1)
    a2 = create(Article; title = "ord-b", author = au, rating = nothing, views = 5)
    a3 = create(Article; title = "ord-c", author = au, rating = 1.0, views = 5)
    qs = filter(Article; title__startswith = "ord-")
    titles(q) = [x.title for x in q]
    # NULLs placed the same way on every database
    @test titles(order_by(qs, Asc(:rating; nulls_last = true))) == ["ord-c", "ord-a", "ord-b"]
    @test titles(order_by(qs, Asc(:rating; nulls_first = true))) == ["ord-b", "ord-c", "ord-a"]
    @test titles(order_by(qs, Desc(:rating; nulls_last = true))) == ["ord-a", "ord-c", "ord-b"]
    @test titles(order_by(qs, Desc(:rating; nulls_first = true))) == ["ord-b", "ord-a", "ord-c"]
    @test_throws ArgumentError Asc(:rating; nulls_first = true, nulls_last = true)
    # any expression, mixed with field names
    @test titles(order_by(qs, Asc(Coalesce(:rating, Value(2.0))), "title")) == ["ord-c", "ord-b", "ord-a"]
    @test titles(order_by(qs, Desc(:views), Asc(:title))) == ["ord-b", "ord-c", "ord-a"]
    @test titles(order_by(qs, F(:views) * Value(-1), "title")) == ["ord-b", "ord-c", "ord-a"]   # a plain expression: ascending
    @test titles(order_by(qs, "author__name", Desc(:title))) == ["ord-c", "ord-b", "ord-a"]
    # last() and latest() flip the direction and the NULL placement
    @test last(order_by(qs, Asc(:rating; nulls_last = true))).title == "ord-b"
    @test first(order_by(qs, Asc(:rating; nulls_last = true))).title == "ord-c"
    # in Window and aggregate ordering
    w = annotate(qs; r = Window(RowNumber(); order_by = [Desc(:rating; nulls_last = true)]))
    @test Dict(x.title => x.r for x in w) == Dict("ord-a" => 1, "ord-c" => 2, "ord-b" => 3)
    @test aggregate(qs; s = StringAgg(:title, ","; ordering = Desc(:title)))[:s] == "ord-c,ord-b,ord-a"

    # #115: select_related through a reverse one-to-one, present and missing, and onward
    au2 = create(Author; name = "No Profile")
    create(Profile; user = au, bio = "hello")
    rows = collect(order_by(select_related(filter(Author; name__in = ["Ord Author", "No Profile"]), :profile), "name"))
    _, n = count_queries() do
        rows[2].profile.bio == "hello" && rows[1].profile === nothing
    end
    @test n == 0 && rows[2].profile.bio == "hello" && rows[1].profile === nothing
    @test_throws Juango.LookupError select_related(objects(Author), :article_set)
    p = only(collect(select_related(filter(Profile; user = au), :user__profile)))
    bio, n2 = count_queries(() -> p.user.profile.bio)
    @test bio == "hello" && n2 == 0

    # #171: paginating or offset-slicing an unordered queryset warns in DEBUG (once per model and use)
    empty!(Juango.WARNED_UNORDERED)
    uq = filter(Author; name__startswith = "Ex")
    @test !Juango.is_ordered(uq) && Juango.is_ordered(order_by(uq, "name")) && !Juango.is_ordered(order_by(order_by(uq, "name")))
    @test_logs (:warn, r"Paginating an unordered Author queryset") Paginator(uq, 2)
    @test_logs Paginator(uq, 2)                                                          # once
    @test_logs Paginator(order_by(uq, "name"), 2)
    @test_logs (:warn, r"Slicing \(from row 2\) an unordered Author") collect(uq[2:3])
    @test_logs collect(uq[1:2])
    @test_logs collect(order_by(uq, "name")[5:6])
    # (a Meta.ordering a GROUP BY drops: the warning says so instead of suggesting Meta.ordering, #246)
    @test_logs (:warn, r"Article's Meta.ordering isn't applied to a query with aggregates \(GROUP BY\)") Paginator(annotate(objects(Article); ntags = Count(:tag_set)), 2)
    # #169: post_write sees every write, bulk ones included
    wlog = Any[]
    wrec(sender; action, via, ids, fields, instances, kw...) = push!(wlog, (sender, action, via, ids === nothing ? nothing : sort(collect(ids)), fields))
    connect!(post_write, wrec)
    try
        wa = create(Author; name = "PW Author")
        @test wlog[end] == (Author, :insert, :save, [wa.id], nothing)
        wa.email = "pw@x.io"; save!(wa; update_fields = [:email])
        @test wlog[end][2:3] == (:update, :save) && wlog[end][5] == [:email]
        w1, w2 = create(Article; title = "pw1", author = wa), create(Article; title = "pw2", author = wa)
        empty!(wlog)
        update!(filter(Article; author = wa); views = 3)
        @test only(wlog)[1:4] == (Article, :update, :update, sort([w1.id, w2.id])) && :views in only(wlog)[5] && :updated in only(wlog)[5]
        empty!(wlog)
        update!(filter(Article; title = "no such"); views = 1)
        @test isempty(wlog)                                                        # nothing matched: nothing reported
        w1.views = 9; bulk_update([w1], [:views])
        @test wlog[end][2:4] == (:update, :bulk_update, [w1.id])
        bulk_create([Author(; name = "PW Bulk 1"), Author(; name = "PW Bulk 2")])
        @test wlog[end][1:3] == (Author, :insert, :bulk_create)
        empty!(wlog)
        aid, artids = wa.id, sort([w1.id, w2.id])                                 # (delete! clears the object's id)
        delete!(wa)                                                                # cascades to its articles
        @test (Article, :delete, :delete, artids, nothing) in wlog && (Author, :delete, :delete, [aid], nothing) in wlog
        es, tp = create(Essay; title = "pw essay"), create(Topic; name = "pw topic")
        empty!(wlog)
        add!(es.topics, tp)
        @test any(e -> e[2] == :m2m && e[3] == :post_add, wlog)
        delete!(filter(Author; name__startswith = "PW Bulk"))
        @test wlog[end][2:3] == (:delete, :delete) && length(wlog[end][4]) == 2
    finally
        disconnect!(post_write, wrec)
    end
    # #190: hasproperty is true for an annotation the object has, even when it's nothing
    create(Author; name = "HP Author")
    an = first(annotate(filter(Author; name = "HP Author"); n = Count(:articles), none_ = Max(:articles__rating)))
    @test hasproperty(an, :n) && an.n == 0 && hasproperty(an, :none_) && an.none_ === nothing
    @test !hasproperty(first(filter(Author; name = "HP Author")), :n)
    # #180: lookup paths on instances
    lv = create(Article; title = "lv", author = create(Author; name = "LV Author"))
    @test lookup_value(lv, "author__name") == "LV Author" && lookup_value(lv, :author__name) == "LV Author" && lookup_value(lv, "author.name") == "LV Author"
    @test lookup_value(Dict("a" => (b = 1,)), "a__b") == 1 && lookup_value(Dict("a" => nothing), "a__b"; default = "-") == "-"
    @test (@test_logs (:warn, r"lookup_value") lookup_value(lv, "author__nosuch"; default = 0)) == 0
    # #173: JSON can't hold NaN or infinity: refused with the place named
    @test_throws ArgumentError create(Gadget; data = Dict("runs" => [1.0, NaN]))
    @test Juango.json_nonfinite_path(Dict("runs" => [1.0, NaN])) == "runs[1]" && Juango.json_nonfinite_path(Inf) == "value"
    @test Juango.json_nonfinite_path(Dict("a" => Dict("b" => -Inf))) == "a.b" && Juango.json_nonfinite_path(Dict("a" => [1, 2.5])) === nothing
    @test occursin("runs[1]", only(Juango.clean_fields(Gadget(data = Dict("runs" => [1.0, NaN])))[:data]))
    # #116: JSON key paths in values, values_list and order_by
    g1 = create(Gadget; nick = "g1", data = Dict("run" => 2, "meta" => Dict("by" => "ann"), "list" => [10, 20]))
    g2 = create(Gadget; nick = "g2", data = Dict("run" => 10, "meta" => Dict("by" => "bob"), "list" => [30]))
    gq = filter(Gadget; id__in = [g1.id, g2.id])
    @test values_list(order_by(gq, "id"), :data__run; flat = true) == [2, 10]
    @test values_list(order_by(gq, "id"), :data__meta__by; flat = true) == ["ann", "bob"]
    @test values_list(order_by(gq, "id"), :data__list__0; flat = true) == [10, 30]
    @test [d[:data__meta] for d in values(order_by(gq, "id"), :data__meta)] == [Dict("by" => "ann"), Dict("by" => "bob")]
    @test [g.id for g in order_by(gq, "-data__run")] == [g2.id, g1.id]          # numbers sort as numbers
    @test [g.id for g in order_by(gq, "data__meta__by")] == [g1.id, g2.id]
    # KT: a key's value as text (Django's KeyTextTransform, #299): text lookups, ordering, numbers as text
    @test [g.k for g in order_by(annotate(gq; k = KT("data__meta__by")), "id")] == ["ann", "bob"]
    @test [g.id for g in filter(annotate(gq; k = KT("data__meta__by")); k__startswith = "b")] == [g2.id]
    @test [g.id for g in filter(annotate(gq; k = KeyTextTransform("by", "data__meta")); k__iexact = "ANN")] == [g1.id]
    @test values_list(order_by(annotate(gq; r = KT("data__run")), "id"), :r; flat = true) == ["2", "10"]
    @test [g.id for g in order_by(gq, Desc(KT("data__meta__by")))] == [g2.id, g1.id]
    @test values_list(order_by(annotate(gq; l = KT("data__list__0")), "id"), :l; flat = true) == ["10", "30"]
    @test values_list(annotate(filter(gq; id = g1.id); m = KT("data__missing")), :m; flat = true) == [nothing]
    @test_throws Juango.LookupError collect(annotate(gq; k = KT("nick__x")))
    # key paths through an annotation that's a JSON value (a Subquery of the field: #297)
    sq = annotate(gq; d = Subquery(values(filter(Gadget; pk = OuterRef(:pk)), :data)))
    @test [g.id for g in filter(sq; d__meta__by = "bob")] == [g2.id]
    @test [g.id for g in filter(sq; d__run__gt = 5)] == [g2.id]
    @test Set(g.id for g in filter(sq; d__missing__isnull = true)) == Set([g1.id, g2.id])
end

@testset "annotate after filter on the same multi-valued relation reuses its join (#132)" begin
    au = create(Author; name = "Join Author")
    for (t, p) in (("j1", true), ("j2", true), ("j3", false))
        create(Article; title = t, author = au, published = p)
    end
    # filter, then annotate: counts the filtered rows (Django's rule)
    a = only(collect(annotate(filter(Author; name = "Join Author", articles__published = true); n = Count(:articles))))
    @test a.n == 2
    @test_throws Juango.LookupError collect(filter(Author; name = "Join Author", article__published = true))    # (a related_name replaces the model's name: #275)
    # with a further filter on the same relation in a later call, the annotation keeps the earlier join
    @test only(collect(annotate(filter(Author; name = "Join Author", articles__title__startswith = "j"); n = Count(:articles)))).n == 3
    # annotate, then filter: separate joins, so the count covers all of them (distinct, as Django's docs advise)
    b = only(collect(filter(annotate(filter(Author; name = "Join Author"); n = Count(:articles; distinct = true)); articles__published = true)))
    @test b.n == 3
    # an aggregate's own filter= condition still works next to it
    c = only(collect(annotate(filter(Author; name = "Join Author", articles__published = true);
                              n = Count(:articles), m = Count(:articles; filter = Q(articles__title = "j1")))))
    @test c.n == 2 && c.m == 1
    # many-to-many
    t1 = create(Topic; name = "jt"); e1 = create(Essay; title = "keep"); e2 = create(Essay; title = "keep"); e3 = create(Essay; title = "drop")
    for e in (e1, e2, e3); add!(e.topics, t1); end
    @test only(collect(annotate(filter(Topic; name = "jt", essays__title = "keep"); n = Count(:essays)))).n == 2
    @test only(collect(annotate(filter(Topic; name = "jt"); n = Count(:essays)))).n == 3
end

@testset "aggregate after filter on a relation reuses its join (#135)" begin
    au = create(Author; name = "Agg Join A"); au2 = create(Author; name = "Agg Join B")
    for (t, p, v) in (("aj1", true, 10), ("aj2", true, 20), ("aj3", false, 40))
        create(Article; title = t, author = au, published = p, views = v)
    end
    create(Article; title = "aj4", author = au2, published = false, views = 5)
    qs = filter(Author; name__startswith = "Agg Join", articles__published = true)
    r = aggregate(qs; n = Count(:articles), s = Sum("articles__views"), authors = Count(:id))
    @test r[:n] == 2 && r[:s] == 30 && r[:authors] == 1        # relation aggregates over the filtered rows; the model's own as before
    @test aggregate(filter(Author; name__startswith = "Agg Join"); n = Count(:articles))[:n] == 4
    @test aggregate(qs[1:1]; n = Count(:articles))[:n] == 3       # a sliced queryset: over the objects (as before)
end

@testset "no implicit DISTINCT for reverse one-to-one or values(); values reuse filter joins (#138)" begin
    a1 = create(Author; name = "dq same"); a2 = create(Author; name = "dq same2")
    create(Profile; user = a1, bio = "red"); create(Profile; user = a2, bio = "red")
    qs = filter(Author; name__startswith = "dq same", profile__bio = "red")
    sql = Juango.select_sql(qs)[1]
    @test !occursin("DISTINCT", sql)                                            # one-to-one: no duplicates possible
    # values_list ordered by a column it doesn't select: PostgreSQL refused this under DISTINCT
    @test values_list(order_by(qs, "-id"), :name; flat = true) == ["dq same2", "dq same"]
    # a value read through the filtered relation uses the filter's join
    vsql = Juango.select_sql(values(qs, :profile__bio))[1]
    @test count("JOIN", vsql) == 1
    @test values_list(qs, :profile__bio; flat = true) == ["red", "red"]
    # equal rows from values() are all returned (no implicit DISTINCT), as in Django
    au = create(Author; name = "dq multi")
    for t in ("x", "y"); create(Article; title = "dq-$t", author = au, published = true); end
    @test values_list(filter(Author; name = "dq multi", articles__published = true), :name; flat = true) == ["dq multi", "dq multi"]
    # objects are still made distinct after a multi-valued join
    @test length(collect(filter(Author; name = "dq multi", articles__published = true))) == 1
end

# A Julia 1.13 compiler bug: a @nospecializeinfer method with a @nospecialize argument and a positional
# vararg, called from compiled code with literal arguments, iterated only the first two (#185). Juango's
# vararg methods no longer use @nospecializeinfer; these calls are inside functions, where it showed.
vararg_order(qs) = order_by(qs, "-views", "title", "id").order
vararg_filter(qs) = filter(qs, Q(views__gte = 0), Q(title__startswith = "va"), Q(views = 99))
vararg_exclude(qs) = exclude(qs, Q(title__startswith = "va"), Q(views__gte = 0), Q(views = 99))
vararg_values(qs) = values(qs, :id, :title, :views).values_fields
vararg_values_list(qs) = values_list(qs, :id, :title, :views, :slug).values_fields
vararg_related(qs) = select_related(qs, :author, :author, :nosuch)
vararg_defer(qs) = defer(qs, :slug, :body, :rating).deferred
vararg_only(qs) = only(qs, :title, :views, :slug).deferred
vararg_get(qs) = get(qs, Q(title__startswith = "va"), Q(views = 99), Q(slug = "nope"))
@testset "vararg methods take every argument when called from compiled code (#185)" begin
    au = create(Author; name = "VA Author")
    create(Article; title = "va one", author = au, views = 1)
    create(Article; title = "va two", author = au, views = 99, slug = "two")
    qs = filter(Article; title__startswith = "va")
    @test length(vararg_order(qs)) == 3
    @test [a.title for a in vararg_filter(qs)] == ["va two"]                                                # all three conditions
    @test [a.title for a in vararg_exclude(qs)] == ["va one"]                                              # the third narrows what's excluded
    @test vararg_values(qs) == ["id", "title", "views"]
    @test vararg_values_list(qs) == ["id", "title", "views", "slug"]
    @test_throws Juango.LookupError vararg_related(qs)                                                    # the third path is read
    @test Set(vararg_defer(qs)) == Set([:slug, :body, :rating])
    @test !(:slug in vararg_only(qs)) && :body in vararg_only(qs)
    @test_throws Juango.DoesNotExist vararg_get(qs)                                                        # slug = "nope" applies
end

@testset "values subqueries select one column; union of values across models (#186, #187)" begin
    a1, a2 = create(Author; name = "SQ One"), create(Author; name = "SQ Two")
    create(Article; title = "sq x", author = a1, views = 5); create(Article; title = "sq y", author = a1, views = 9)
    create(Article; title = "sq z", author = a2, views = 1)
    arts = filter(Article; title__startswith = "sq ")
    # #186: a distinct, ordered values_list as a subquery: its ordering (and the columns DISTINCT needs for it) goes
    sub = values_list(distinct(order_by(arts, "-views")), :author_id; flat = true)
    @test Set(a.name for a in filter(Author; id__in = sub)) == Set(["SQ One", "SQ Two"])
    # an annotated values_list selects only its named column inside the subquery; the annotation still filters
    busy = values_list(filter(annotate(filter(Author; name__startswith = "SQ "); n = Count(:articles)), n__gte = 2), :id; flat = true)
    @test [a.name for a in filter(Author; id__in = busy)] == ["SQ One"]
    # sliced: the order decides which rows are in it, so it stays
    top = values_list(order_by(arts, "-views")[1:1], :author_id; flat = true)
    @test [a.name for a in filter(Author; id__in = collect(top))] == ["SQ One"]
    # #187: union of values_list querysets of different models, with the same number of columns
    u = union(values_list(arts, :author_id; flat = true), values_list(filter(Author; name = "SQ Two"), :id; flat = true))
    @test sort(collect(u)) == sort([a1.id, a2.id])                     # UNION: each id once
    ua = union(values_list(arts, :author_id; flat = true), values_list(filter(Author; name__startswith = "SQ "), :id; flat = true); all = true)
    @test length(collect(ua)) == 5
    t = union(values_list(arts, :author_id, :title), values_list(filter(Author; name = "SQ Two"), :id, :name))
    @test (a2.id, "SQ Two") in collect(t)                              # names from the first queryset's columns
    @test_throws ArgumentError union(values_list(arts, :author_id; flat = true), values_list(objects(Author), :id, :name))
    @test_throws ArgumentError union(arts, filter(Author; name = "SQ Two"))                   # objects: one model
    @test_throws ArgumentError union(arts, values_list(arts, :id; flat = true))
end

@testset "pre_write: before every write, the rows as they were (#189)" begin
    au = create(Author; name = "PRW Author")
    a = create(Article; title = "prw", author = au, views = 1)
    seen = Any[]
    function rec(sender; action, via, ids, fields, instances, kw...)
        old = ids === nothing || action === :m2m ? nothing :
              [x.views for x in filter(Article; id__in = [i for i in ids if i !== nothing])]
        push!(seen, (action, via, old))
    end
    connect!(pre_write, rec; sender = Article)
    try
        update!(filter(Article; id = a.id); views = 7)
        @test seen[end] == (:update, :update, [1])                                 # read before the UPDATE ran
        a = get(Article; id = a.id); a.views = 9; bulk_update([a], [:views])
        @test seen[end] == (:update, :bulk_update, [7])
        a.views = 11; save!(a)
        @test seen[end] == (:update, :save, [9])
        bulk_create([Article(; title = "prw bulk", author = au)])
        @test seen[end] == (:insert, :bulk_create, nothing)
        delete!(a)
        @test seen[end] == (:delete, :delete, [11])
    finally
        disconnect!(pre_write, rec; sender = Article)
    end
end

@testset "undo: recording what an action writes, and putting it back (#194)" begin
    au = create(Author; name = "Undo Author")
    keep = create(Article; title = "undo keep", author = au, views = 1)
    gone = create(Article; title = "undo gone", author = au, views = 2)
    t1 = create(Tag; label = "undo t1", article = gone)
    p1, p2 = create(Topic; name = "undo p1"), create(Topic; name = "undo p2")
    e = create(Essay; title = "undo essay"); add!(e.topics, p1)
    gone_id = gone.id                                                # (delete! clears gone.id)
    created_at = get(Article; id = gone_id).created
    data = recording() do rec
        keep.views = 10; keep.title = "undo kept"; save!(keep)
        made = create(Article; title = "undo made", author = au)
        update!(filter(Article; id = made.id); views = 5)            # made then changed: still just made
        delete!(gone)                                                # SET_NULL on its tag
        add!(e.topics, p2); remove!(e.topics, p1)
        recorded(rec)
    end
    L = Juango.model_label(Article)
    @test has_changes(data) && haskey(data["made"], L) && haskey(data["deleted"], L)
    @test data["changed"][L][string(keep.id)]["views"] == [1, 10]
    @test Juango.JSON.parse(Juango.JSON.json(data)) == data           # storable as JSON
    @test undo_problem(data) === nothing
    @test exists(filter(Article; title = "undo made"))              # (trying it changed nothing)
    undo_recorded!(data)
    @test get(Article; id = keep.id).views == 1 && get(Article; id = keep.id).title == "undo keep"
    @test !exists(filter(Article; title = "undo made"))
    g = get(Article; id = gone_id)
    @test g.title == "undo gone" && g.created == created_at         # back with its own key and stamps
    @test get(Tag; id = t1.id).article_id == gone_id                 # the link the delete emptied
    @test Set(t.name for t in e.topics) == Set(["undo p1"])
    # changed again since: refused, and nothing is changed
    data2 = recording() do rec
        k = get(Article; id = keep.id); k.views = 20; save!(k)
        recorded(rec)
    end
    update!(filter(Article; id = keep.id); views = 30)
    @test occursin("changed or deleted since", something(undo_problem(data2), ""))
    @test_throws UndoProblem undo_recorded!(data2)
    @test get(Article; id = keep.id).views == 30
    # what it made is used since: refused
    data3 = recording() do rec
        a = create(Author; name = "Undo Made Author")
        recorded(rec)
    end
    create(Article; title = "uses it", author = get(Author; name = "Undo Made Author"))
    @test occursin("since", something(undo_problem(data3), ""))
    # (#390) a deleted row whose foreign key's target was deleted since: refused, on every database
    au5 = create(Author; name = "Undo Gone Author")
    a5 = create(Article; title = "undo orphan", author = au5)
    data5 = recording() do rec
        delete!(a5); recorded(rec)
    end
    delete!(au5)
    @test occursin("deleted since", something(undo_problem(data5), ""))
    @test_throws UndoProblem undo_recorded!(data5)
    @test !exists(filter(Article; title = "undo orphan"))
    # outside recording(), and the writes undo makes, aren't recorded; excluded models aren't either
    data4 = recording(; exclude = [Tag]) do rec
        create(Tag; label = "undo excluded")
        recorded(rec)
    end
    @test !has_changes(data4)
    delete!(filter(Article; title__startswith = "undo")); delete!(filter(Article; title = "uses it"))
    delete!(filter(Author; name__startswith = "Undo")); delete!(e); delete!(filter(Topic; name__startswith = "undo"))
    delete!(filter(Tag; label__startswith = "undo"))
end

@testset "ORM fixes from the review (#326, #328, #329, #330, #332)" begin
    @eval @model struct RvCountry
        iso = CharField(max_length = 5, primary_key = true)
        name = CharField(max_length = 30)
        Meta(table = "rv_country")
    end
    redirect_stdout(() -> Juango.sync_models!([RvCountry]), devnull)
    try
        # (#326) bulk_update of a model whose key is a field of its own (no id column)
        cs = [create(RvCountry; iso = "NZ", name = "nz"), create(RvCountry; iso = "AU", name = "au")]
        cs[1].name = "New Zealand"; cs[2].name = "Australia"
        @test bulk_update(cs, [:name]) == 2 && get(RvCountry; pk = "NZ").name == "New Zealand" && get(RvCountry; pk = "AU").name == "Australia"
        # (#427) an unsaved object's pk is its key field's value, as Django's (a CharField key's default "" while unset)
        @test RvCountry(; iso = "FJ", name = "fiji").pk == "FJ" && RvCountry(; name = "x").pk == ""
        # (#328) bulk_create's batches all or none: a duplicate in the third leaves none of them
        @test_throws IntegrityError bulk_create([Author(; name = "rv-a1"), Author(; name = "rv-a2"), Author(; name = "rv-a1")]; batch_size = 1)
        @test !exists(filter(Author; name__startswith = "rv-a"))
        # (#329) iterator() with an expression in the ordering
        create(Author; name = "rv-it1"); create(Author; name = "rv-it2")
        @test [a.name for a in iterator(order_by(filter(Author; name__startswith = "rv-it"), Desc(:name)); chunk_size = 1)] == ["rv-it2", "rv-it1"]
        # (#332) exclude(Model, expression), as exclude(queryset, expression)
        @test sort([a.name for a in exclude(Author, Exists(filter(Article; author = OuterRef(:id)))) if startswith(a.name, "rv-it")]) == ["rv-it1", "rv-it2"]
        @test get(Author, Exists(filter(Author; name = "rv-it1")); name = "rv-it1").name == "rv-it1"
        # (#330) a datetime with a UTC offset is that instant
        @test Juango.clean_value(DateTimeField(), "2024-01-01T10:00:00+05:00") == Juango.TimeZones.ZonedDateTime(DateTime(2024, 1, 1, 5), Juango.UTC_TZ)
    finally
        delete!(filter(Author; name__startswith = "rv-"))
        Juango.execute("DROP TABLE " * Juango.qname("rv_country"))
        Juango.unregister_model!(RvCountry)
    end
end

@testset "ORM review fixes, part 2 (#325, #327, #331)" begin
    a1, a2 = create(Author; name = "rv2-a1"), create(Author; name = "rv2-a2")
    for i in 1:3; create(Article; title = "rv2-x$i", author = a2); end
    create(Article; title = "rv2-y", author = a1)
    try
        # (#325) a sliced queryset ordered by an annotation, as a subquery: the expression, not a column it doesn't select
        top = order_by(annotate(filter(Author; name__startswith = "rv2-"); n = Count(:articles)), "-n")[1:1]
        @test [a.name for a in filter(Author; pk__in = top)] == ["rv2-a2"]
        # (#331) a FilteredRelation named with a multi-byte character
        qs = annotate(filter(Author; name__startswith = "rv2-"); récents = FilteredRelation("articles"; condition = Q(articles__title__startswith = "rv2-x")))
        @test sort(unique([a.name for a in filter(qs; récents__title = "rv2-x1")])) == ["rv2-a2"]
    finally
        delete!(filter(Article; title__startswith = "rv2-")); delete!(filter(Author; name__startswith = "rv2-"))
    end
    # (#327) a reverse relation to a model with a natural key counts its key column
    @eval @model struct RvBook
        isbn = CharField(max_length = 13, primary_key = true)
        author = ForeignKey(Author; on_delete = :CASCADE, related_name = :rvbooks)
        Meta(table = "rv_book")
    end
    redirect_stdout(() -> Juango.sync_models!([RvBook]), devnull)
    try
        au = create(Author; name = "rv2-isbn")
        create(RvBook; isbn = "978-1", author = au); create(RvBook; isbn = "978-2", author = au)
        @test get(annotate(filter(Author; name = "rv2-isbn"); n = Count(:rvbooks))).n == 2
    finally
        delete!(filter(Author; name__startswith = "rv2-"))
        Juango.execute("DROP TABLE " * Juango.qname("rv_book")); Juango.unregister_model!(RvBook)
    end
end
