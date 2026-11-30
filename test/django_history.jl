# Model history (#318), as django-simple-history: Meta(history = true), records on save and delete, the user and
# reason, as_of, diff_against, prev/next records, revert, bulk_create_with_history, the middleware.
# julia --project=test test/django_history.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct HistPlate
    name = CharField(max_length = 20)
    Meta(table = "hist_plate", app_label = "hist")
end
@model struct HistSample
    code = CharField(max_length = 10, unique = true)
    status = CharField(max_length = 20, default = "new")
    plate = ForeignKey(HistPlate; on_delete = :CASCADE, null = true, related_name = :samples)
    notes = TextField(blank = true, default = "")
    updated = DateTimeField(auto_now = true)
    Meta(table = "hist_sample", app_label = "hist", history = (excluded_fields = [:notes],))
end
@model struct HistKit
    sku = CharField(max_length = 10, primary_key = true)
    qty = IntegerField(default = 0)
    Meta(table = "hist_kit", app_label = "hist", history = true)
end
redirect_stdout(devnull) do
    ms = [HistPlate, HistSample, history_model(HistSample), HistKit, history_model(HistKit)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end

@testset "model history: the historical model" begin
    H = history_model(HistSample)
    @test has_history(HistSample) && !has_history(HistPlate)
    @test Juango.modelmeta(H).name == "HistoricalHistSample"
    @test Juango.modelmeta(H).table == "hist_historicalhistsample"
    @test Juango.history_source(H) === HistSample
    names = [f.name for f in Juango.modelmeta(H).fields]
    @test names == [:history_object_id, :code, :status, :plate, :updated, :history_id, :history_date, :history_change_reason,
                    :history_type, :history_user]                     # (notes excluded)
    code = Juango.getfield_meta(H, :code)
    @test !code.unique && code.db_index
    plate = Juango.getfield_meta(H, :plate)
    @test !plate.db_constraint && plate.on_delete === :DO_NOTHING
    @test !Juango.getfield_meta(H, :updated).auto_now
    @test Juango.is_auto_field(Juango.getfield_meta(H, :history_id))
    # a natural key is copied as a plain field (no history_object_id)
    HK = history_model(HistKit)
    @test [f.name for f in Juango.modelmeta(HK).fields][1:2] == [:sku, :qty]
    @test !Juango.getfield_meta(HK, :sku).primary_key
    @test_throws ArgumentError history_model(HistPlate)
    # makemigrations sees it as any other model
    @test HK in Juango.MODEL_LIST && H in Juango.MODEL_LIST
end

@testset "model history: records, users and reasons" begin
    p = create(HistPlate; name = "P1")
    s = create(HistSample; code = "S1", plate = p, notes = "n")
    @test count(history(s)) == 1
    h = first(history(s))
    @test h.history_type == "+" && h.code == "S1" && h.status == "new" && h.plate_id == p.id
    @test h.history_object_id == s.id && h.history_user === nothing && h.history_change_reason === nothing
    @test h.history_date isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
    s.status = "run"; set_change_reason!(s, "started"); save!(s)
    @test count(history(s)) == 2
    h2 = first(history(s))
    @test h2.history_type == "~" && h2.status == "run" && h2.history_change_reason == "started"
    s.status = "done"; save!(s)                             # (the reason was for one save)
    @test first(history(s)).history_change_reason === nothing
    u = create_user("hist_rec_user"; password = "pw")
    with_history_user(u) do
        s.status = "checked"; save!(s)
    end
    @test first(history(s)).history_user_id == u.id
    @test first(history(s)).history_user.username == "hist_rec_user"
    without_history() do
        s.status = "quiet"; save!(s)
    end
    @test count(history(s)) == 4
    # prev / next and diff
    recs = collect(order_by(history(s), "history_date", "history_id"))
    @test prev_record(recs[1]) === nothing && next_record(recs[end]) === nothing
    @test prev_record(recs[2]).history_id == recs[1].history_id
    @test next_record(recs[2]).history_id == recs[3].history_id
    d = diff_against(recs[2], recs[1])
    @test :status in d.changed_fields && !(:notes in d.changed_fields) && !(:code in d.changed_fields)
    c = only(filter(c -> c.field === :status, d.changes))
    @test (c.old, c.new) == ("new", "run")
    @test diff_against(recs[2], recs[1]; excluded_fields = [:status, :updated]).changed_fields == Symbol[]
    @test diff_against(recs[2], recs[1]; included_fields = [:code]).changed_fields == Symbol[]
    # history_instance: the object as it was
    o = history_instance(recs[1])
    @test o isa HistSample && o.id == s.id && o.status == "new" && o.code == "S1"
    @test o.notes == "n"                                    # (excluded: the object's own)
    # the model's records, all objects
    create(HistSample; code = "S2")
    @test count(history(HistSample)) == 5
end

@testset "model history: delete, revert and as_of" begin
    s = create(HistSample; code = "R1", status = "a")
    t1 = first(history(s)).history_date
    sleep(0.01)
    s.status = "b"; save!(s)
    t2 = first(history(s)).history_date
    sleep(0.01)
    id = s.id
    delete!(s)
    @test count(filter(HistSample; code = "R1")) == 0
    hs = history(HistSample(; id = id))
    @test count(hs) == 3 && first(hs).history_type == "-" && first(hs).status == "b"
    # as_of: as it was at each time; gone after the delete
    a1 = filter(o -> o.code == "R1", as_of(HistSample, t1))
    @test only(a1).status == "a"
    @test only(filter(o -> o.code == "R1", as_of(HistSample, t2))).status == "b"
    @test isempty(filter(o -> o.code == "R1", as_of(HistSample, first(hs).history_date)))
    # revert a deleted object: it comes back with its key, as a new record
    first_rec = last(collect(hs))
    o = revert!(first_rec; reason = "undeleted")
    back = get(HistSample; id = id)
    @test back.status == "a" && back.code == "R1"
    @test first(history(back)).history_change_reason == "undeleted"
    @test count(history(back)) == 4
    # a natural key's history
    k = create(HistKit; sku = "K1", qty = 3)
    k.qty = 5; save!(k)
    @test [h.qty for h in history(k)] == [5, 3]
    @test history_instance(last(collect(history(k)))).sku == "K1"
    revert!(last(collect(history(k))))
    @test get(HistKit; sku = "K1").qty == 3
end

@testset "model history: bulk_create_with_history, update! and the middleware" begin
    if !occursin("mysql", lowercase(get(ENV, "JUANGO_TEST_DATABASE", "")))
        objs = bulk_create_with_history([HistSample(; code = "B$i") for i in 1:3]; reason = "import")
        @test all(o -> count(history(o)) == 1 && first(history(o)).history_change_reason == "import", objs)
    end
    s = create(HistSample; code = "U1")
    update!(filter(HistSample; code = "U1"); status = "bulk")       # (no signal: no record, as simple-history)
    @test count(history(s)) == 1
    # HistoryRequestMiddleware: the request's user
    u = create_user("hist_mw_user"; password = "pw")
    view = function (req)
        x = get(HistSample; code = "U1"); x.status = "web"; save!(x)
        HttpResponse("ok")
    end
    req = Juango.Request("POST", "/")
    req.user = u
    @test text(HistoryRequestMiddleware(view)(req)) == "ok"
    @test first(history(s)).history_user_id == u.id
    req2 = Juango.Request("POST", "/"); req2.user = AnonymousUser()
    HistoryRequestMiddleware(view)(req2)
    @test first(history(s)).history_user === nothing
    # the undo recorder leaves the records alone, and undoing writes a record of its own
    data = recording() do rec
        x = get(HistSample; code = "U1"); x.status = "undo-me"; save!(x)
        recorded(rec)
    end
    n = count(history(s))
    undo_recorded!(data)
    @test get(HistSample; code = "U1").status == "web"
    @test count(history(s)) == n + 1
end

@testset "model history: the admin's history page and revert" begin
    Admin.register!(HistSample)
    su = create_superuser("histadmin"; password = "secret")
    c = Client(); force_login!(c, get(User; id = su.id))
    s = create(HistSample; code = "A1", status = "first")
    s.status = "second"; set_change_reason!(s, "fixed it"); save!(s)
    url = "/admin/hist/histsample/$(s.id)/history/"
    r = get(c, url)
    @test r.status == 200
    t = text(r)
    @test occursin("Changed", t) && occursin("Created", t) && occursin("fixed it", t)
    @test occursin(r"<td>Status(, Updated)?</td>", t)        # (the changed fields' labels; auto_now too, unless the same ms)
    old = last(collect(history(s)))
    rurl = "/admin/hist/histsample/$(s.id)/history/$(old.history_id)/revert/"
    @test occursin(rurl, t)
    @test !occursin("/history/$(first(history(s)).history_id)/revert/", t)      # (not the current one)
    r = get(c, rurl)
    @test r.status == 200 && occursin("first", text(r)) && occursin("Revert to this version", text(r))
    r = post(c, rurl, Dict{String,String}())
    @test r.status == 302 && getheader(r, "Location") == "/admin/hist/histsample/$(s.id)/change/"
    @test get(HistSample; id = s.id).status == "first"
    h = first(history(s))
    @test h.history_user_id == su.id && h.history_change_reason == "Reverted from the admin."
    @test get(c, "/admin/hist/histsample/$(s.id)/history/999999/revert/").status == 404
    # a user who can only view sees no revert links and can't revert
    v = create_user("hist_viewer"; password = "pw", is_staff = true)
    add!(v.user_permissions, get(Juango.Permission; codename = "view_histsample"))
    cv = Client(); force_login!(cv, get(User; id = v.id))
    @test get(cv, url).status == 200 && !occursin("/revert/", text(get(cv, url)))
    @test post(cv, rurl, Dict{String,String}()).status == 403
end
