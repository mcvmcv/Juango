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

# --- #566: m2m history, signals, commands, customisation, settings (simple-history's own tests, ported) ---

@model struct HistTag
    name = CharField(max_length = 20)
    Meta(table = "hist_tag", app_label = "hist")
end
@abstract_model struct HistIPBase
    ip_address = CharField(max_length = 45, null = true, blank = true)
end
@model struct HistPoll
    question = CharField(max_length = 50)
    plate = ForeignKey(HistPlate; on_delete = :SET_NULL, null = true, related_name = :polls)
    tags = ManyToManyField(HistTag; related_name = :polls)
    Meta(table = "hist_poll", app_label = "hist", history = (m2m_fields = [:tags], bases = [HistIPBase]))
end
Juango.SETTINGS[:SIMPLE_HISTORY_FILEFIELD_TO_CHARFIELD] = true
Juango.SETTINGS[:SIMPLE_HISTORY_DATE_INDEX] = "composite"
@model struct HistUuidThing
    name = CharField(max_length = 20)
    doc = FileField(upload_to = "hist", blank = true)
    Meta(table = "hist_uuid_thing", app_label = "hist",
         history = (history_id_field = UUIDField(default = Juango.uuid4), custom_model_name = n -> "Audit" * n,
                    table_name = "hist_audit_uuid", history_change_reason_field = TextField(null = true)))
end
delete!(Juango.SETTINGS, :SIMPLE_HISTORY_FILEFIELD_TO_CHARFIELD)
delete!(Juango.SETTINGS, :SIMPLE_HISTORY_DATE_INDEX)
@model struct HistDoc
    title = CharField(max_length = 20)
    doc = FileField(upload_to = "hist", blank = true, storage = Juango.InMemoryStorage())
    Meta(table = "hist_doc", app_label = "hist", history = (history_user_id_field = IntegerField(null = true, blank = true),
                                                           history_user_getter = h -> h.history_user_id === nothing ? nothing : string("user #", h.history_user_id)))
end
redirect_stdout(devnull) do
    ms = Any[HistTag, HistPoll, Juango.through(HistPoll, :tags), history_model(HistPoll), Juango.HISTORY_M2M[HistPoll][1][3],
             HistUuidThing, history_model(HistUuidThing), HistDoc, history_model(HistDoc)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end

@testset "model history: many-to-many fields (simple-history's m2m tests)" begin
    HM = Juango.HISTORY_M2M[HistPoll][1][3]
    @test Juango.modelmeta(HM).name == "HistoricalHistPoll_tags"
    @test [f.name for f in Juango.modelmeta(HM).fields] == [:m2m_history_id, :history, :histpoll, :histtag]
    t1, t2 = create(HistTag; name = "a"), create(HistTag; name = "b")
    p = create(HistPoll; question = "why?")
    @test count(history(p)) == 1
    add!(p.tags, t1)
    @test count(history(p)) == 2
    h = first(history(p))
    @test h.history_type == "~"
    @test [r.histtag_id for r in h.tags] == [t1.id]          # (the record's copies of the rows)
    add!(p.tags, t2)
    remove!(p.tags, t1)
    @test count(history(p)) == 4
    @test [r.histtag_id for r in first(history(p)).tags] == [t2.id]
    recs = collect(history(p))
    d = diff_against(recs[1], recs[2])
    @test d.changed_fields == [:tags]
    c = only(d.changes)
    @test c.old == [Dict(:histpoll => p.id, :histtag => t1.id), Dict(:histpoll => p.id, :histtag => t2.id)]
    @test c.new == [Dict(:histpoll => p.id, :histtag => t2.id)]
    d2 = diff_against(recs[1], recs[2]; foreign_keys_are_objs = true)
    @test only(d2.changes).new[1][:histtag].name == "b"
    @test diff_against(recs[1], recs[2]; excluded_fields = [:tags]).changed_fields == Symbol[]
    clear!(p.tags)
    @test isempty(first(history(p)).tags)
    # from the other side: a record of each object it touched
    add!(t1.polls, p)
    @test [r.histtag_id for r in first(history(p)).tags] == [t1.id]
    # a save copies the rows too
    p.question = "how?"; save!(p)
    @test [r.histtag_id for r in first(history(p)).tags] == [t1.id]
    # skip_history_when_saving: no record of the change either
    n = count(history(p))
    skip_history_when_saving!(p)
    add!(p.tags, t2)
    skip_history_when_saving!(p, false)
    @test count(history(p)) == n
    # the m2m signals
    seen = Any[]
    rcv = (sender; rows = nothing, created_rows = nothing, history_instance = nothing, field = nothing, kw...) ->
        push!(seen, (sender, rows === nothing ? :post : :pre, field, length(something(rows, created_rows))))
    connect!(pre_create_historical_m2m_records, rcv; sender = HM)
    connect!(post_create_historical_m2m_records, rcv; sender = HM)
    try
        remove!(p.tags, t2)
    finally
        disconnect!(pre_create_historical_m2m_records, rcv; sender = HM)
        disconnect!(post_create_historical_m2m_records, rcv; sender = HM)
    end
    @test seen == [(HM, :pre, :tags, 1), (HM, :post, :tags, 1)]
end

@testset "model history: pre/post_create_historical_record and bases (simple-history's test_signals)" begin
    H = history_model(HistPoll)
    @test Juango.hasfield_meta(H, :ip_address)
    seen = Any[]
    pre = function (sender; instance = nothing, history_instance = nothing, history_user = nothing, history_change_reason = nothing,
                    history_date = nothing, database = nothing, kw...)
        history_instance.ip_address = "192.0.2.1"
        push!(seen, (:pre, sender, instance.question, history_instance.pk === nothing, history_change_reason, history_date !== nothing, database))
    end
    post = (sender; instance = nothing, history_instance = nothing, history_user = nothing, kw...) ->
        push!(seen, (:post, sender, history_instance.pk !== nothing, history_user))
    connect!(pre_create_historical_record, pre; sender = H)
    connect!(post_create_historical_record, post; sender = H)
    u = create_user("hist_sig_user"; password = "pw")
    try
        with_history_user(u) do
            p = HistPoll(; question = "signals?")
            set_change_reason!(p, "because")
            save!(p)
        end
    finally
        disconnect!(pre_create_historical_record, pre; sender = H)
        disconnect!(post_create_historical_record, post; sender = H)
    end
    @test seen[1][1:6] == (:pre, H, "signals?", true, "because", true) && seen[1][7] isa AbstractString
    @test seen[2][1:3] == (:post, H, true) && seen[2][4].id == u.id
    @test first(history(get(HistPoll; question = "signals?"))).ip_address == "192.0.2.1"
end

@testset "model history: saving without records, change reasons, users, bulk updates (simple-history's test_utils)" begin
    s = create(HistSample; code = "W1")
    @test count(history(s)) == 1
    s.status = "silent"; save_without_historical_record!(s)
    @test count(history(s)) == 1 && get(HistSample; code = "W1").status == "silent"
    s.status = "loud"; save!(s)                       # (only that save)
    @test count(history(s)) == 2
    skip_history_when_saving!(s); s.status = "x"; save!(s); s.status = "y"; save!(s)
    @test count(history(s)) == 2
    skip_history_when_saving!(s, false)
    # update_change_reason!: the latest record of the object as it is now
    s.status = "z"; save!(s)
    h = update_change_reason!(s, "after the fact")
    @test first(history(s)).history_change_reason == "after the fact" && h.status == "z"
    # an object's own user
    u = create_user("hist_own_user"; password = "pw")
    set_history_user!(s, u); s.status = "mine"; save!(s)
    @test first(history(s)).history_user_id == u.id
    # SIMPLE_HISTORY_ENABLED = false: no records
    n = count(history(s))
    override_settings(SIMPLE_HISTORY_ENABLED = false) do
        s.status = "off"; save!(s)
        create(HistSample; code = "W2")
    end
    @test count(history(s)) == n && count(history(get(HistSample; code = "W2"))) == 0
    # bulk_update_with_history: one "~" record each; an object's own reason before the default
    objs = [create(HistSample; code = "BU$i") for i in 1:3]
    foreach(o -> o.status = "bulk", objs)
    set_change_reason!(objs[1], "own reason")
    @test bulk_update_with_history(objs, [:status]; reason = "bulk reason", user = u) == 3
    @test all(o -> get(HistSample; id = o.id).status == "bulk", objs)
    @test [first(history(o)).history_change_reason for o in objs] == ["own reason", "bulk reason", "bulk reason"]
    @test all(o -> count(history(o)) == 2 && first(history(o)).history_type == "~" && first(history(o)).history_user_id == u.id, objs)
    @test bulk_update_with_history(objs, Symbol[]) == 0 && count(history(objs[1])) == 3   # (no fields: only the records)
end

@testset "model history: is_historic, to_historic, as_of(obj) and foreign keys as objects" begin
    pl = create(HistPlate; name = "FKP")
    s = create(HistSample; code = "FK1", plate = pl)
    @test !is_historic(s) && to_historic(s) === nothing
    h = first(history(s))
    o = history_instance(h)
    @test is_historic(o) && to_historic(o).history_id == h.history_id
    t = h.history_date
    sleep(0.01)
    s.plate = nothing; save!(s)
    @test as_of(s, t).plate_id == pl.id
    @test is_historic(as_of(s, t))
    @test_throws Juango.DoesNotExist as_of(s, t - Dates.Second(10))
    recs = collect(history(s))
    d = diff_against(recs[1], recs[2]; foreign_keys_are_objs = true)
    c = only(filter(c -> c.field === :plate, d.changes))
    @test c.old.id == pl.id && c.new === nothing
    pid = pl.id
    delete!(pl)
    c = only(filter(c -> c.field === :plate, diff_against(recs[1], recs[2]; foreign_keys_are_objs = true).changes))
    @test c.old == DeletedObject(HistPlate, pid)
    @test diff_against(recs[1], recs[2]).changes[1].old == pid
    id = s.id; delete!(s)
    @test_throws Juango.DoesNotExist as_of(HistSample(; id = id), Juango.timezone_now())
end

@testset "model history: the historical model's options and settings (simple-history's test_models)" begin
    H = history_model(HistUuidThing)
    m = Juango.modelmeta(H)
    @test m.name == "AuditHistUuidThing" && m.table == "hist_audit_uuid"
    @test Juango.getfield_meta(H, :history_id).kind === :uuid && Juango.getfield_meta(H, :history_id).primary_key
    @test Juango.getfield_meta(H, :history_change_reason).kind === :text
    @test Juango.getfield_meta(H, :doc).kind === :char            # (SIMPLE_HISTORY_FILEFIELD_TO_CHARFIELD)
    @test !Juango.getfield_meta(H, :history_date).db_index         # (SIMPLE_HISTORY_DATE_INDEX = "composite")
    @test length(get(m.extra, :indexes, [])) == 1
    x = create(HistUuidThing; name = "u")
    x.name = "v"; set_change_reason!(x, repeat("long reason ", 20)); save!(x)
    h = first(history(x))
    @test h.history_id isa Juango.UUID && length(h.history_change_reason) > 100
    @test prev_record(h).name == "u"
    @test history_instance(h).name == "v"
    # a file field: its name, as text (by default)
    HD = history_model(HistDoc)
    @test Juango.getfield_meta(HD, :doc).kind === :text
    @test Juango.getfield_meta(HD, :history_user_id).kind === :int && !Juango.hasfield_meta(HD, :history_user)
    d = HistDoc(; title = "t")
    save!(d.doc, "notes.txt", "hello"; save = false)
    u = create_user("hist_uid_user"; password = "pw")
    with_history_user(() -> save!(d), u)
    hd = first(history(d))
    @test hd.doc isa AbstractString && endswith(hd.doc, ".txt")
    @test hd.history_user_id == u.id && history_user_of(hd) == "user #$(u.id)"
    @test history_instance(hd).doc isa Juango.FieldFile && history_instance(hd).doc.name == hd.doc
end

@testset "model history: populate_history, clean_duplicate_history, clean_old_history (simple-history's test_commands)" begin
    H = history_model(HistKit)
    delete!(objects(H))
    kits = [create(HistKit; sku = "PC$i", qty = i) for i in 1:3]
    delete!(objects(H))
    io, err = IOBuffer(), IOBuffer()
    call_command("populate_history", "hist.HistKit"; stdout = io, stderr = err)
    @test occursin("Saving historical records for HistKit", String(take!(io)))
    nk = count(objects(HistKit))
    @test nk >= 3 && count(objects(H)) == nk && all(h -> h.history_type == "+", objects(H))
    call_command("populate_history", "hist.HistKit"; stdout = io, stderr = err)     # (a model with a history already: skipped)
    @test occursin("Existing history found, skipping model", String(take!(err))) && count(objects(H)) == nk
    @test_throws CommandError call_command("populate_history", "hist.Nope"; stdout = io, stderr = err)
    @test occursin("Unable to find model < hist.Nope >", String(take!(err)))
    @test_throws CommandError call_command("populate_history", "hist.HistPlate"; stdout = io, stderr = err)
    @test occursin("No history model found < hist.HistPlate >", String(take!(err)))
    call_command("populate_history"; stdout = io, stderr = err)
    @test occursin("Please specify a model or use the --auto option", String(take!(io)))
    # clean_duplicate_history: identical consecutive records go (the latest of each run)
    k = kits[1]
    save!(k); save!(k)                                    # (two records that change nothing)
    k.qty = 99; save!(k)
    @test count(history(k)) == 4
    call_command("clean_duplicate_history", "hist.HistKit", "--dry"; stdout = io)
    @test occursin("Removed 2 historical records for HistKit", String(take!(io))) && count(history(k)) == 4
    call_command("clean_duplicate_history", "hist.HistKit"; stdout = io)
    @test count(history(k)) == 2 && [h.qty for h in history(k)] == [99, 1]
    @test last(collect(history(k))).history_type == "+"   # (the oldest of a run stays)
    k.qty = 98; save!(k); k.qty = 99; save!(k)
    call_command("clean_duplicate_history", "hist.HistKit", "--excluded_fields", "qty"; stdout = io)
    @test count(history(k)) == 1
    # clean_old_history: records older than --days
    h = first(history(kits[2]))
    update!(filter(H; history_id = h.history_id); history_date = Juango.timezone_now() - Dates.Day(40))
    call_command("clean_old_history", "--auto", "--days", "30", "--dry"; stdout = io)
    @test count(history(kits[2])) == 1
    call_command("clean_old_history", "hist.HistKit", "--days", "30"; stdout = io)
    @test occursin("Removed 1 historical records for HistKit", String(take!(io)))
    @test count(history(kits[2])) == 0 && count(history(kits[3])) == 1
end

@testset "model history: the admin's history_list_display and the settings" begin
    Admin.register!(HistKit; history_list_display = [:qty, "Double" => h -> 2 * h.qty])
    su = create_superuser("histadmin2"; password = "secret")
    c = Client(); force_login!(c, get(User; id = su.id))
    k = create(HistKit; sku = "ADM", qty = 2); k.qty = 3; save!(k)
    url = "/admin/hist/histkit/ADM/history/"
    t = text(get(c, url))
    @test occursin("<th>Qty</th>", t) && occursin("<th>Double</th>", t) && occursin("<td>6</td>", t) && occursin("<td>4</td>", t)
    old = last(collect(history(k)))
    rurl = "/admin/hist/histkit/ADM/history/$(old.history_id)/revert/"
    @test occursin(rurl, t)
    override_settings(SIMPLE_HISTORY_REVERT_DISABLED = true) do
        @test !occursin("/revert/", text(get(c, url)))
        @test get(c, rurl).status == 403
    end
    # SIMPLE_HISTORY_ENFORCE_HISTORY_MODEL_PERMISSIONS: the historical model's permissions
    v = create_user("hist_enforced"; password = "pw", is_staff = true)
    add!(v.user_permissions, get(Juango.Permission; codename = "view_histkit"), get(Juango.Permission; codename = "change_histkit"))
    cv = Client(); force_login!(cv, get(User; id = v.id))
    @test get(cv, url).status == 200 && occursin(rurl, text(get(cv, url)))
    override_settings(SIMPLE_HISTORY_ENFORCE_HISTORY_MODEL_PERMISSIONS = true) do
        @test get(cv, url).status == 403
        add!(v.user_permissions, get(Juango.Permission; codename = "view_historicalhistkit"))
        cv2 = Client(); force_login!(cv2, get(User; id = v.id))
        @test get(cv2, url).status == 200 && !occursin("/revert/", text(get(cv2, url)))
        @test get(cv2, rurl).status == 403
        add!(v.user_permissions, get(Juango.Permission; codename = "change_historicalhistkit"))
        cv3 = Client(); force_login!(cv3, get(User; id = v.id))
        @test occursin(rurl, text(get(cv3, url)))
    end
end

# --- #590: HistoricForeignKey/HistoricOneToOneField, inherit, m2m rows restored, clean_duplicate_history --base-manager ---

@model struct HistOrg
    name = CharField(max_length = 20)
    Meta(table = "hist_org", app_label = "hist", history = true)
end
@model struct HistOrgPlain                       # (TestOrganization: no history)
    name = CharField(max_length = 20)
    Meta(table = "hist_org_plain", app_label = "hist")
end
@model struct HistMember                         # TestHistoricParticipantToHistoricOrganization
    name = CharField(max_length = 20, unique = true)
    org = HistoricForeignKey(HistOrg; on_delete = :CASCADE, related_name = :historic_members)
    Meta(table = "hist_member", app_label = "hist", history = true)
end
@model struct HistMemberPlain                    # TestParticipantToHistoricOrganization
    name = CharField(max_length = 20, unique = true)
    org = HistoricForeignKey(HistOrg; on_delete = :CASCADE, related_name = :members)
    Meta(table = "hist_member_plain", app_label = "hist")
end
@model struct HistMemberToPlain                  # TestHistoricParticipantToOrganization
    name = CharField(max_length = 20, unique = true)
    org = HistoricForeignKey(HistOrgPlain; on_delete = :CASCADE, related_name = :members)
    Meta(table = "hist_member_to_plain", app_label = "hist", history = true)
end
@model struct HistSeat                           # TestHistoricParticipantToHistoricOrganizationOneToOne
    name = CharField(max_length = 20, unique = true)
    org = HistoricOneToOneField(HistOrg; on_delete = :CASCADE, related_name = :historic_seat)
    Meta(table = "hist_seat", app_label = "hist", history = true)
end
# inherit (simple-history's registry_tests): an abstract model's history only with inherit = true; a concrete
# model's goes to its multi-table children with inherit = true, without its table_name
@abstract_model struct HistTrackedBase
    note = CharField(max_length = 20, default = "")
    Meta(history = (inherit = true,))
end
@model struct HistTrackedChild <: HistTrackedBase
    title = CharField(max_length = 20)
    Meta(table = "hist_tracked_child", app_label = "hist")
end
@test_logs (:warn, r"abstract model \(HistUntrackedBase\) without inherit = true") @eval @abstract_model struct HistUntrackedBase
    note = CharField(max_length = 20, default = "")
    Meta(history = true)
end
@model struct HistUntrackedChild <: HistUntrackedBase
    title = CharField(max_length = 20)
    Meta(table = "hist_untracked_child", app_label = "hist")
end
@model struct HistBasePlace
    name = CharField(max_length = 20)
    Meta(table = "hist_base_place", app_label = "hist", history = (inherit = true, table_name = "hist_base_places_history"))
end
@model struct HistInhRestaurant <: HistBasePlace
    serves_hot_dogs = BooleanField(default = false)
    Meta(table = "hist_inh_restaurant", app_label = "hist")
end
@model struct HistPlainPlace
    name = CharField(max_length = 20)
    Meta(table = "hist_plain_place", app_label = "hist", history = true)
end
@model struct HistPlainRestaurant <: HistPlainPlace
    stars = IntegerField(default = 0)
    Meta(table = "hist_plain_restaurant", app_label = "hist")
end
# clean_duplicate_history --base-manager: PollWithCustomManager
@model struct HistHidePoll
    question = CharField(max_length = 50)
    hidden = BooleanField(default = false)
    Meta(table = "hist_hide_poll", app_label = "hist", history = true)
end
Juango.default_queryset(::Type{HistHidePoll}) = filter(base_objects(HistHidePoll); hidden = false)
redirect_stdout(devnull) do
    ms = Any[HistOrg, history_model(HistOrg), HistOrgPlain, HistMember, history_model(HistMember), HistMemberPlain,
             HistMemberToPlain, history_model(HistMemberToPlain), HistSeat, history_model(HistSeat),
             HistTrackedChild, history_model(HistTrackedChild), HistUntrackedChild, HistBasePlace, history_model(HistBasePlace),
             HistInhRestaurant, history_model(HistInhRestaurant), HistPlainPlace, history_model(HistPlainPlace), HistPlainRestaurant,
             HistHidePoll, history_model(HistHidePoll)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end
hist_tick() = (sleep(0.01); t = Juango.timezone_now(); sleep(0.01); t)

@testset "model history: HistoricForeignKey (simple-history's HistoricForeignKeyTest)" begin
    # non-historic to historic: an ordinary foreign key
    org = create(HistOrg; name = "original")
    part = create(HistMemberPlain; name = "part", org = org)
    before_mod = hist_tick()
    @test part.org.id == org.id && count(org.members) == 1 && first(org.members).id == part.id
    historg = only(filter(o -> o.name == "original", as_of(HistOrg, before_mod)))
    @test count(historg.members) == 1 && first(historg.members).id == part.id
    org.name = "modified"; save!(org)
    @test get(HistMemberPlain; name = "part").org.name == "modified"
    # historic to non-historic: an ordinary foreign key
    porg = create(HistOrgPlain; name = "org")
    hp = create(HistMemberToPlain; name = "original", org = porg)
    @test count(porg.members) == 1
    @test history_instance(first(history(hp))).org.id == porg.id
    # historic to historic: across the relation at the same time
    org = create(HistOrg; name = "original")
    p1 = create(HistMember; name = "p1", org = org)
    t1 = hist_tick()
    p2 = create(HistMember; name = "p2", org = org)
    sleep(0.01)                                   # (DateTime is in milliseconds: p2's record before the rename's)
    org.name = "modified"; save!(org)
    t2 = hist_tick()
    delete!(p1)
    t3 = hist_tick()
    at(t, n) = only(filter(o -> o.name == n, as_of(HistMember, t)))
    p1t1 = at(t1, "p1")
    @test p1t1.org.id == org.id && p1t1.org.name == "original"
    @test at(t2, "p1").org.name == "modified"
    @test at(t2, "p2").org.name == "modified" && at(t3, "p2").org.name == "modified"
    @test is_historic(p1t1.org)
    # reverse
    ot(t) = only(filter(o -> o.id == org.id, as_of(HistOrg, t)))
    @test [m.name for m in ot(t1).historic_members] == ["p1"]
    @test sort([m.name for m in ot(t2).historic_members]) == ["p1", "p2"]
    @test [m.name for m in ot(t3).historic_members] == ["p2"]
    @test all(is_historic, ot(t2).historic_members)
    @test [m.name for m in org.historic_members] == ["p2"]            # (current: a queryset)
    @test is_historic(ot(t1)) && !is_historic(org)
    @test to_historic(ot(t1)) isa history_model(HistOrg) && to_historic(org) === nothing
    # an object from a record (no as_of): the record's time
    recs = collect(order_by(history(HistMember), "history_date", "history_id"))
    p2rec = only(filter(h -> h.name == "p2", recs))
    @test history_instance(p2rec).org.name == "original"
    @test history_instance(first(history(p2))).org.name == "original"   # (p2's only record: before the rename)
    # related object not there yet: DoesNotExist
    late = create(HistOrg; name = "late")
    mv = create(HistMember; name = "mover", org = org)
    tm = hist_tick()
    mv.org = late; save!(mv)
    @test history_instance(first(history(mv))).org.name == "late"
    update!(filter(history_model(HistOrg); history_object_id = late.id); history_date = Juango.timezone_now() + Dates.Day(1))
    @test_throws Juango.DoesNotExist history_instance(first(history(mv))).org
    @test at(tm, "mover").org.name == "modified"
    # the historical model's own key is a plain foreign key
    @test !Juango.historic_fk(Juango.getfield_meta(history_model(HistMember), :org))
end

@testset "model history: HistoricOneToOneField (simple-history's HistoricOneToOneFieldTest)" begin
    org = create(HistOrg; name = "original")
    p1 = create(HistSeat; name = "p1", org = org)
    t1 = hist_tick()
    org.name = "modified"; save!(org)
    p1.name = "p1_modified"; save!(p1)
    t2 = hist_tick()
    p1t1 = only(filter(o -> o.name == "p1", as_of(HistSeat, t1)))
    @test p1t1.org.id == org.id && p1t1.org.name == "original"
    p1t2 = only(filter(o -> o.name == "p1_modified", as_of(HistSeat, t2)))
    @test p1t2.org.name == "modified"
    ot(t) = only(filter(o -> o.id == org.id, as_of(HistOrg, t)))
    @test ot(t1).historic_seat.name == "p1"
    @test ot(t2).historic_seat.name == "p1_modified"
    @test org.historic_seat.name == "p1_modified"
    lone = create(HistOrg; name = "lone")
    @test as_of(lone, hist_tick()).historic_seat === nothing
end

@testset "model history: inherit (simple-history's registry_tests)" begin
    @test has_history(HistTrackedChild)
    @test [f.name for f in Juango.modelmeta(history_model(HistTrackedChild)).fields] ==
          [:history_object_id, :note, :title, :history_id, :history_date, :history_change_reason, :history_type, :history_user]
    @test !has_history(HistUntrackedChild)
    c = create(HistTrackedChild; title = "t")
    @test count(history(c)) == 1
    # a concrete model's: its multi-table children get their own, with the default table (test_history_table_name_is_not_inherited)
    @test Juango.modelmeta(history_model(HistBasePlace)).table == "hist_base_places_history"
    @test has_history(HistInhRestaurant)
    @test Juango.modelmeta(history_model(HistInhRestaurant)).name == "HistoricalHistInhRestaurant"
    @test Juango.modelmeta(history_model(HistInhRestaurant)).table == "hist_historicalhistinhrestaurant"
    r = create(HistInhRestaurant; name = "KFC", serves_hot_dogs = true)
    @test count(history(r)) == 1 && first(history(r)).serves_hot_dogs == true && first(history(r)).name == "KFC"
    # without inherit, a multi-table child has none of its own
    @test !has_history(HistPlainRestaurant)
end

@testset "model history: history_instance and revert! restore many-to-many rows" begin
    t1, t2, t3 = create(HistTag; name = "m1"), create(HistTag; name = "m2"), create(HistTag; name = "m3")
    p = create(HistPoll; question = "m2m?")
    add!(p.tags, t1, t2)
    h12 = first(history(p))
    remove!(p.tags, t1); add!(p.tags, t3)
    @test sort([t.name for t in p.tags]) == ["m2", "m3"]
    # the object as it was: its many-to-many fields as the record has them, without a query
    o = history_instance(h12)
    @test sort([t.name for t in o.tags]) == ["m1", "m2"]
    tm = first(history(p)).history_date
    @test sort([t.name for t in as_of(p, tm).tags]) == ["m2", "m3"]
    @test sort([t.name for t in only(filter(x -> x.id == p.id, as_of(HistPoll, tm))).tags]) == ["m2", "m3"]
    # revert!: the rows come back too, and the new record has them
    n = count(history(p))
    revert!(h12)
    @test sort([t.name for t in get(HistPoll; id = p.id).tags]) == ["m1", "m2"]
    @test count(history(p)) == n + 1
    nh = first(history(p))
    @test nh.history_type == "~" && sort([r.histtag_id for r in nh.tags]) == sort([t1.id, t2.id])
    # a deleted object comes back with its rows; a row naming a deleted tag is left out
    pid = p.id
    delete!(p)
    @test count(filter(Juango.through(HistPoll, :tags); histpoll_id = pid)) == 0
    delete!(t2)
    back = revert!(h12)
    @test [t.name for t in get(HistPoll; id = pid).tags] == ["m1"]
    @test first(history(back)).history_type == "+" && [r.histtag_id for r in first(history(back)).tags] == [t1.id]
end

@testset "model history: clean_duplicate_history --base-manager (simple-history's test_auto_cleanup_basemanage)" begin
    H = history_model(HistHidePoll)
    function prepare()
        without_history(() -> delete!(base_objects(HistHidePoll))); delete!(base_objects(H))
        one = create(HistHidePoll; question = "hidden in the default queryset", hidden = true); save!(one)
        two = create(HistHidePoll; question = "visible"); save!(two)
        @test count(base_objects(H)) == 4
    end
    io = IOBuffer()
    prepare()
    call_command("clean_duplicate_history", "--auto"; stdout = io)
    @test count(base_objects(H)) == 3
    prepare()
    call_command("clean_duplicate_history", "--auto", "--base-manager"; stdout = io)
    @test count(base_objects(H)) == 2
end
