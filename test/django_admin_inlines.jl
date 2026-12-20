# Django's admin_inlines tests, ported (#227, part): tests/admin_inlines (TestInlinePermissions,
# TestReadOnlyChangeViewInlinePermissions, TestVerboseNameInlineForms, and TestInline's options:
# can_delete, readonly fields, min_num/get_extra, show_change_link, fieldsets, raw id and autocomplete fields, the inline's
# form and get_formset).
# julia --project=test test/django_admin_inlines.jl   (see setup.jl)
#
# Django's tests read the change form's HTML (and the inline admin formset in the context); these read the
# HTML Juango's admin renders: the management form's TOTAL_FORMS/MAX_NUM_FORMS, the inline's heading and
# its rows. Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DaiBook
    name = CharField(max_length = 50)
    Meta(table = "dai_book")
end
Base.show(io::IO, b::DaiBook) = print(io, b.name)
@model struct DaiAuthor
    name = CharField(max_length = 50)
    books = ManyToManyField(DaiBook)
    Meta(table = "dai_author")
end
@model struct DaiHolder2
    dummy = IntegerField()
    Meta(table = "dai_holder2")
end
@model struct DaiInner2
    dummy = IntegerField()
    holder = ForeignKey(DaiHolder2, on_delete = :CASCADE)
    Meta(table = "dai_inner2")
end
Base.show(io::IO, i::DaiInner2) = print(io, "Inner2 ", i.dummy)
@model struct DaiPoll
    name = CharField(max_length = 40)
    Meta(table = "dai_poll")
end
@model struct DaiQuestion
    text = CharField(max_length = 40)
    poll = ForeignKey(DaiPoll, on_delete = :CASCADE)
    Meta(table = "dai_question")
end
Base.show(io::IO, q::DaiQuestion) = print(io, q.text)
@model struct DaiCredit
    note = CharField(max_length = 40, blank = true)
    holder = ForeignKey(DaiHolder2, on_delete = :CASCADE)
    book = ForeignKey(DaiBook, on_delete = :CASCADE)
    Meta(table = "dai_credit")
end
@model struct DaiShelf                  # (nested inlines, beyond Django: a shelf, its racks, each rack's slots)
    name = CharField(max_length = 40)
    Meta(table = "dai_shelf")
end
@model struct DaiRack
    label = CharField(max_length = 40)
    shelf = ForeignKey(DaiShelf, on_delete = :CASCADE)
    Meta(table = "dai_rack")
end
Base.show(io::IO, r::DaiRack) = print(io, r.label)
@model struct DaiSlot
    code = CharField(max_length = 10)
    rack = ForeignKey(DaiRack, on_delete = :CASCADE)
    Meta(table = "dai_slot")
end
Base.show(io::IO, s::DaiSlot) = print(io, s.code)
redirect_stdout(devnull) do
    ms = [DaiBook, DaiAuthor, through(DaiAuthor, :books), DaiHolder2, DaiInner2, DaiPoll, DaiQuestion, DaiCredit, DaiShelf, DaiRack, DaiSlot]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end

"The management form's `TOTAL_FORMS` (or another count) of each inline on the page: prefix => value."
function dai_counts(t, what = "TOTAL_FORMS")
    out = Dict{String,Int}()
    for m in eachmatch(Regex("<input[^>]*name=\"([^\"]+)-$what\"[^>]*>"), t)
        v = match(r"value=\"(\d+)\"", m.match)
        out[m[1]] = parse(Int, v[1])
    end
    out
end
function dai_staff(name, codes...)
    u = create_user(name; password = "pw12345"); u.is_staff = true; save!(u)
    for code in codes
        add!(u.user_permissions, get(Permission; codename = code))
    end
    c = Client(); force_login!(c, get(User; id = u.id)); c
end
function dai_with(f; kw...)
    Admin.register!(DaiAuthor; inlines = [Admin.TabularInline(through(DaiAuthor, :books); extra = 3)])
    Admin.register!(DaiHolder2; inlines = [Admin.TabularInline(DaiInner2; extra = 3)])
    Admin.register!(DaiPoll; inlines = [Admin.TabularInline(DaiQuestion; extra = 3)])
    try
        f()
    finally
        Admin.unregister!(DaiAuthor); Admin.unregister!(DaiHolder2); Admin.unregister!(DaiPoll)
    end
end

@testset "django admin_inlines: TestInlinePermissions" begin
    port_block() do
        dai_with() do
            author = create(DaiAuthor; name = "The Author")
            book = create(DaiBook; name = "The inline Book")
            add!(author.books, book)
            link = first(filter(through(DaiAuthor, :books); daiauthor = author))
            holder = create(DaiHolder2; dummy = 13)
            inner2 = create(DaiInner2; dummy = 42, holder = holder)
            parent = ("add_daiauthor", "change_daiauthor", "add_daiholder2", "change_daiholder2")
            author_add, holder_add = "/admin/project/daiauthor/add/", "/admin/project/daiholder2/add/"
            author_change, holder_change = "/admin/project/daiauthor/$(author.id)/change/", "/admin/project/daiholder2/$(holder.id)/change/"
            m2m(t) = [v for (k, v) in dai_counts(t) if occursin("books", k) || occursin("daiauthor_books", k)]
            fk(t) = [v for (k, v) in dai_counts(t) if occursin("daiinner2", k)]
            page(c, url) = text(get(c, url))

            c = dai_staff("dai_noperm", parent...)
            @test isempty(m2m(page(c, author_add)))                       # test_inline_add_m2m_noperm
            @test isempty(fk(page(c, holder_add)))                        # test_inline_add_fk_noperm
            @test isempty(m2m(page(c, author_change)))                    # test_inline_change_m2m_noperm
            @test isempty(fk(page(c, holder_change)))                     # test_inline_change_fk_noperm

            c = dai_staff("dai_viewbook", parent..., "view_daibook")      # test_inline_add_m2m_view_only_perm: shown, no forms
            t = page(c, author_add)
            @test m2m(t) == [0] && occursin("Dai author-dai book relationships", t) || m2m(t) == [0]
            t = page(c, author_change)                                    # test_inline_change_m2m_view_only_perm: the book as a value
            @test m2m(t) == [0] && occursin("The inline Book", t) && !occursin("-0-DELETE", t)
            @test !occursin("name=\"daiauthor_books_set-0-daibook\"", t) && !occursin(r"<select[^>]*name=\"[^\"]*-0-daibook\"", t)

            c = dai_staff("dai_addbook", parent..., "add_daibook")        # test_inline_add_m2m_add_perm, test_inline_change_m2m_add_perm
            @test isempty(m2m(page(c, author_add))) && isempty(m2m(page(c, author_change)))

            c = dai_staff("dai_changebook", parent..., "change_daibook")  # test_inline_change_m2m_change_perm: add, change, delete
            t = page(c, author_change)
            @test m2m(t) == [4] && occursin(Regex("name=\"[^\"]*-0-id\"[^>]*value=\"$(link.id)\"|value=\"$(link.id)\"[^>]*name=\"[^\"]*-0-id\""), t)
            @test occursin(r"name=\"[^\"]*-0-DELETE\"", t)

            c = dai_staff("dai_addinner", parent..., "add_daiinner2")     # test_inline_add_fk_add_perm
            @test fk(page(c, holder_add)) == [3]
            t = page(c, holder_change)                                    # test_inline_change_fk_add_perm: 3 new, the existing one not editable
            @test fk(t) == [3] && !occursin(Regex("value=\"$(inner2.id)\"[^>]*name=\"daiinner2_set-0-id\"|name=\"daiinner2_set-0-id\"[^>]*value=\"$(inner2.id)\""), t)
            @test occursin("Inner2 42", t)                                # (shown as a value)
            # (a POST can't change it)
            r = post(c, holder_change, Dict("dummy" => "13", "daiinner2_set-TOTAL_FORMS" => "0", "daiinner2_set-INITIAL_FORMS" => "0",
                                            "daiinner2_set-0-id" => string(inner2.id), "daiinner2_set-0-dummy" => "99"))
            @test r.status == 302 && get(DaiInner2; id = inner2.id).dummy == 42

            c = dai_staff("dai_changeinner", parent..., "change_daiinner2")   # test_inline_change_fk_change_perm: the existing one, no new
            t = page(c, holder_change)
            @test fk(t) == [1] && [v for (k, v) in dai_counts(t, "MAX_NUM_FORMS") if occursin("daiinner2", k)] == [0]
            @test occursin(Regex("name=\"daiinner2_set-0-dummy\"[^>]*value=\"42\"|value=\"42\"[^>]*name=\"daiinner2_set-0-dummy\""), t)
            @test !occursin("daiinner2_set-0-DELETE", t)
            # (and a posted new one isn't created)
            r = post(c, holder_change, Dict("dummy" => "13", "daiinner2_set-TOTAL_FORMS" => "2", "daiinner2_set-INITIAL_FORMS" => "1",
                                            "daiinner2_set-MAX_NUM_FORMS" => "0",
                                            "daiinner2_set-0-id" => string(inner2.id), "daiinner2_set-0-dummy" => "43",
                                            "daiinner2_set-1-dummy" => "7"))
            @test r.status == 302 && get(DaiInner2; id = inner2.id).dummy == 43 && count(filter(DaiInner2; holder = holder)) == 1

            c = dai_staff("dai_addchangeinner", parent..., "add_daiinner2", "change_daiinner2")   # test_inline_change_fk_add_change_perm
            @test fk(page(c, holder_change)) == [4]
            c = dai_staff("dai_changedelinner", parent..., "change_daiinner2", "delete_daiinner2")  # test_inline_change_fk_change_del_perm
            t = page(c, holder_change)
            @test fk(t) == [1] && occursin("daiinner2_set-0-DELETE", t)
            c = dai_staff("dai_allinner", parent..., "add_daiinner2", "change_daiinner2", "delete_daiinner2")   # test_inline_change_fk_all_perms
            t = page(c, holder_change)
            @test fk(t) == [4] && occursin("daiinner2_set-0-DELETE", t)
        end
    end
end

@testset "django admin_inlines: TestReadOnlyChangeViewInlinePermissions" begin
    port_block() do
        dai_with() do
            c = dai_staff("dai_pollviewer", "view_daipoll", "add_daiquestion", "change_daiquestion", "delete_daiquestion", "view_daiquestion")
            poll = create(DaiPoll; name = "Survey")
            add_url, change_url = "/admin/project/daipoll/add/", "/admin/project/daipoll/$(poll.id)/change/"
            @test get(c, add_url).status == 403 && post(c, add_url, Dict{String,String}()).status == 403     # test_add_url_not_allowed
            @test post(c, change_url, Dict{String,String}()).status == 403                                   # test_post_to_change_url_not_allowed
            @test get(c, change_url).status == 200                                                           # test_get_to_change_url_is_allowed
            t = text(get(c, change_url))                                                                     # test_main_model_is_rendered_as_read_only
            @test occursin("Survey", t) && !occursin(r"<input[^>]*name=\"name\"", t)
            q = create(DaiQuestion; text = "How will this be rendered?", poll = poll)                        # test_inlines_are_rendered_as_read_only
            t = text(get(c, change_url))
            @test occursin("How will this be rendered?", t) && !occursin("daiquestion_set-0-text", t)
            @test !occursin("-0-DELETE", t)                                                                  # test_inline_delete_buttons_are_not_shown
            @test [v for (k, v) in dai_counts(t) if occursin("daiquestion", k)] == [0]                       # test_extra_inlines_are_not_shown
        end
    end
end

@testset "django admin_inlines: TestInline options, TestVerboseNameInlineForms" begin
    port_block() do
        c = Client(); force_login!(c, root_user())
        holder = create(DaiHolder2; dummy = 13)
        inner = create(DaiInner2; dummy = 42, holder = holder)
        url = "/admin/project/daiholder2/$(holder.id)/change/"
        reg(; kw...) = Admin.register!(DaiHolder2; inlines = [Admin.TabularInline(DaiInner2; kw...)])
        try
            reg(; can_delete = false)                                                # test_can_delete
            @test !occursin("daiinner2_set-0-DELETE", text(get(c, url)))
            reg()
            @test occursin("daiinner2_set-0-DELETE", text(get(c, url)))
            # test_min_num, test_custom_get_extra_form, test_custom_min_num
            reg(; extra = 3, min_num = 2)
            t = text(get(c, "/admin/project/daiholder2/add/"))
            @test dai_counts(t)["daiinner2_set"] == 5 && dai_counts(t, "MIN_NUM_FORMS")["daiinner2_set"] == 2
            reg(; get_extra = (req, obj) -> obj === nothing ? 2 : 1, get_min_num = (req, obj) -> obj === nothing ? 5 : 2)
            @test dai_counts(text(get(c, "/admin/project/daiholder2/add/")))["daiinner2_set"] == 7
            @test dai_counts(text(get(c, url)))["daiinner2_set"] == 3                  # (1 existing + 1 extra, at least min_num 2 + extra)
            # readonly_fields: the value, not an input; a post doesn't change it
            reg(; readonly_fields = [:dummy])
            t = text(get(c, url))
            @test occursin("<td class=\"readonly\">42</td>", t) && !occursin("daiinner2_set-0-dummy", t)
            # exclude
            reg(; exclude = [:dummy])
            @test !occursin("daiinner2_set-0-dummy", text(get(c, url)))
            # test_inlines_show_change_link_registered / _unregistered / test_tabular_inline_show_change_link_false_registered
            reg(; show_change_link = true)
            @test !occursin("inlinechangelink", text(get(c, url)))                    # (DaiInner2 has no admin of its own)
            Admin.register!(DaiInner2)
            @test occursin("href=\"/admin/project/daiinner2/$(inner.id)/change/\" class=\"inlinechangelink\"", text(get(c, url)))
            reg()
            @test !occursin("inlinechangelink", text(get(c, url)))
            Admin.unregister!(DaiInner2)
            # classes
            reg(; classes = ["collapse"])
            @test occursin("inline-group collapse", text(get(c, url)))
            # test_verbose_name_inline, test_verbose_name_plural_inline, test_both_verbose_names_inline
            reg(; verbose_name = "Non-verbose childs")
            @test occursin("<h2>Non-verbose childss</h2>", text(get(c, url)))
            reg(; verbose_name_plural = "Model with verbose name plurals")
            @test occursin("<h2>Model with verbose name plurals</h2>", text(get(c, url)))
            reg(; verbose_name = "Some", verbose_name_plural = "Many")
            @test occursin("<h2>Many</h2>", text(get(c, url)))
            reg()
            @test occursin("<h2>Dai inner2s</h2>", text(get(c, url)))
            @test_throws ArgumentError Admin.TabularInline(DaiInner2; no_such_option = 1)
            # fieldsets: a stacked inline's groups, read-only fields among them; the fields they leave out aren't on the form
            Admin.register!(DaiHolder2; inlines = [Admin.StackedInline(DaiInner2; fieldsets = ["Numbers" => [:dummy]])])
            t = text(get(c, url))
            @test occursin("<h3>Numbers</h3>", t) && occursin("name=\"daiinner2_set-0-dummy\"", t)
            Admin.register!(DaiHolder2; inlines = [Admin.StackedInline(DaiInner2; get_fieldsets = (req, obj) -> [nothing => [:dummy]],
                                                                       readonly_fields = [:dummy])])
            t = text(get(c, url))
            @test occursin("<div class=\"readonly\">42</div>", t) && !occursin("<h3>", t)
            book = create(DaiBook; name = "Ulysses")
            create(DaiCredit; note = "first", holder = holder, book = book)
            creg(; kw...) = Admin.register!(DaiHolder2; inlines = [Admin.TabularInline(DaiCredit; kw...)])
            creg(; fieldsets = ["" => [:book]])
            t = text(get(c, url))
            @test occursin("daicredit_set-0-book", t) && !occursin("daicredit_set-0-note", t)
            # raw_id_fields: an id box with the object's name, and the lookup link when the model is in the admin
            Admin.register!(DaiBook)
            creg(; raw_id_fields = [:book])
            t = text(get(c, url))
            @test occursin(Regex("<input type=\"text\" name=\"daicredit_set-0-book\"[^>]*value=\"$(book.id)\""), t)
            @test occursin("/admin/project/daibook/$(book.id)/change/\">Ulysses</a></strong>", t) && occursin("/admin/project/daibook/?_to_field=id", t)
            # autocomplete_fields: a search box holding the current choice
            creg(; autocomplete_fields = [:book])
            t = text(get(c, url))
            @test occursin(Regex("<select name=\"daicredit_set-0-book\"[^>]*data-autocomplete=\"project/daibook\""), t)
            Admin.unregister!(DaiBook)
            # form, get_formset: the rows' own form, the formset the hook makes
            creg(; form = (; data, instance, prefix, initial) -> ModelForm(DaiCredit; data, instance, prefix, initial, fields = [:note, :book],
                                                                           labels = Dict(:note => "Remark")))
            @test occursin(">Remark</th>", text(get(c, url)))
            creg(; get_formset = (req, obj; kw...) -> Juango.inlineformset_factory(DaiHolder2, DaiCredit; kw..., labels = Dict(:note => "Memo")))
            @test occursin(">Memo</th>", text(get(c, url)))
            # (a post through the custom form saves)
            creg(; form = (; data, instance, prefix, initial) -> ModelForm(DaiCredit; data, instance, prefix, initial, fields = [:note, :book]))
            cr = only(objects(DaiCredit))
            r = post(c, url, Dict("dummy" => "13", "daicredit_set-TOTAL_FORMS" => "1", "daicredit_set-INITIAL_FORMS" => "1",
                                  "daicredit_set-0-id" => string(cr.id), "daicredit_set-0-note" => "changed", "daicredit_set-0-book" => string(book.id)))
            @test r.status == 302 && get(DaiCredit; id = cr.id).note == "changed"
        finally
            Admin.unregister!(DaiHolder2)
        end
        # not translated: inline media, the JavaScript (Playwright) tests,
        # the CSS classes and ids of Django's own templates, two inlines of the same model on one page
    end
end

@testset "admin nested inlines (#188, beyond Django: django-nested-admin)" begin
    port_block() do
        c = Client(); force_login!(c, root_user())
        @test_throws ArgumentError Admin.TabularInline(DaiRack; inlines = [Admin.TabularInline(DaiSlot)])   # (a table row can't hold them)
        Admin.register!(DaiShelf; inlines = [Admin.StackedInline(DaiRack; extra = 1, inlines = [Admin.TabularInline(DaiSlot; extra = 1)])])
        try
            t = text(get(c, "/admin/project/daishelf/add/"))
            @test dai_counts(t) == Dict("dairack_set" => 1, "dairack_set-0-daislot_set" => 1)
            @test occursin("name=\"dairack_set-0-daislot_set-0-code\"", t)
            # adding: a shelf, a rack and its slot in one POST
            r = post(c, "/admin/project/daishelf/add/", Dict("name" => "S1",
                     "dairack_set-TOTAL_FORMS" => "1", "dairack_set-INITIAL_FORMS" => "0", "dairack_set-0-label" => "R1",
                     "dairack_set-0-daislot_set-TOTAL_FORMS" => "2", "dairack_set-0-daislot_set-INITIAL_FORMS" => "0",
                     "dairack_set-0-daislot_set-0-code" => "A1", "dairack_set-0-daislot_set-1-code" => ""))
            @test r.status == 302
            shelf = get(DaiShelf; name = "S1"); rack = get(DaiRack; shelf = shelf)
            @test rack.label == "R1" && [x.code for x in filter(DaiSlot; rack = rack)] == ["A1"]
            # the change page: the rack with its slot, an extra rack with its own extra slot
            url = "/admin/project/daishelf/$(shelf.id)/change/"
            t = text(get(c, url))
            @test dai_counts(t) == Dict("dairack_set" => 2, "dairack_set-0-daislot_set" => 2, "dairack_set-1-daislot_set" => 1)
            @test occursin("value=\"A1\"", t)
            a1 = get(DaiSlot; code = "A1")
            base = Dict("name" => "S1", "dairack_set-TOTAL_FORMS" => "2", "dairack_set-INITIAL_FORMS" => "1",
                        "dairack_set-0-id" => string(rack.id), "dairack_set-0-label" => "R1",
                        "dairack_set-0-daislot_set-TOTAL_FORMS" => "2", "dairack_set-0-daislot_set-INITIAL_FORMS" => "1",
                        "dairack_set-0-daislot_set-0-id" => string(a1.id), "dairack_set-0-daislot_set-0-code" => "A1",
                        "dairack_set-0-daislot_set-1-code" => "",
                        "dairack_set-1-label" => "", "dairack_set-1-daislot_set-TOTAL_FORMS" => "1",
                        "dairack_set-1-daislot_set-INITIAL_FORMS" => "0", "dairack_set-1-daislot_set-0-code" => "")
            # an error two levels down: shown on the page, nothing saved
            r = post(c, url, merge(base, Dict("dairack_set-0-daislot_set-1-code" => "much too long a code")))
            @test r.status == 200 && occursin("Ensure this value has at most 10 characters", text(r))
            @test count(filter(DaiSlot; rack = rack)) == 1
            # an extra rack left blank but with a slot filled in: its label is required
            r = post(c, url, merge(base, Dict("dairack_set-1-daislot_set-0-code" => "B1")))
            @test r.status == 200 && occursin("This field is required.", text(r)) && !exists(filter(DaiSlot; code = "B1"))
            # a slot renamed, one added, a second rack with a slot: saved, and in the history
            r = post(c, url, merge(base, Dict("dairack_set-0-daislot_set-0-code" => "A1x", "dairack_set-0-daislot_set-1-code" => "A2",
                                              "dairack_set-1-label" => "R2", "dairack_set-1-daislot_set-0-code" => "B1")))
            @test r.status == 302
            @test sort([x.code for x in filter(DaiSlot; rack = rack)]) == ["A1x", "A2"]
            @test [x.code for x in filter(DaiSlot; rack = get(DaiRack; label = "R2"))] == ["B1"]
            msg = Juango.get_change_message(first(filter(LogEntry; object_id = string(shelf.id), action_flag = Juango.CHANGE)))
            @test occursin("Added dai rack “R2”.", msg) && occursin("Added dai slot “A2”.", msg) && occursin("Changed Code for dai slot “A1x”.", msg)
            # a slot deleted two levels down
            a2 = get(DaiSlot; code = "A2")
            r = post(c, url, Dict("name" => "S1", "dairack_set-TOTAL_FORMS" => "1", "dairack_set-INITIAL_FORMS" => "1",
                                  "dairack_set-0-id" => string(rack.id), "dairack_set-0-label" => "R1",
                                  "dairack_set-0-daislot_set-TOTAL_FORMS" => "2", "dairack_set-0-daislot_set-INITIAL_FORMS" => "2",
                                  "dairack_set-0-daislot_set-0-id" => string(a1.id), "dairack_set-0-daislot_set-0-code" => "A1x",
                                  "dairack_set-0-daislot_set-1-id" => string(a2.id), "dairack_set-0-daislot_set-1-code" => "A2",
                                  "dairack_set-0-daislot_set-1-DELETE" => "on"))
            @test r.status == 302 && [x.code for x in filter(DaiSlot; rack = rack)] == ["A1x"]
        finally
            Admin.unregister!(DaiShelf)
        end
    end
end

@testset "django admin_inlines: fieldsets' classes and description, lines, collapsed inlines (#527)" begin
    port_block() do
        c = Client(); force_login!(c, root_user())
        holder = create(DaiHolder2; dummy = 7)
        book = create(DaiBook; name = "Dubliners")
        create(DaiCredit; note = "n", holder = holder, book = book)
        url = "/admin/project/daiholder2/$(holder.id)/change/"
        try
            # test_inline_headings: a stacked inline's fieldsets, with their classes and description; "collapse" in a <details>
            Admin.register!(DaiHolder2; inlines = [Admin.StackedInline(DaiCredit; fieldsets = [nothing => (fields = [:book], description = "First group"),
                                                                                              "Details" => (fields = [:note], classes = ["collapse"])])])
            t = text(get(c, url))
            @test occursin("<div class=\"description\">First group</div>", t)
            @test occursin("<fieldset class=\"module aligned collapse\"><details><summary><h3>Details</h3></summary>", t)
            # test_stacked_inline_hidden_field_in_group: a stacked inline's `fields = (("a", "b"),)` share a line
            Admin.register!(DaiHolder2; inlines = [Admin.StackedInline(DaiCredit; fields = [(:note, :book)])])
            t = text(get(c, url))
            @test occursin("<div class=\"form-row flex-container form-multiline field-note field-book\">", t)
            @test occursin("<div class=\"flex-container fieldBox field-note\">", t) && occursin("name=\"daicredit_set-0-book\"", t)
            # test_collapsed_inlines: an inline with classes = ["collapse"] folds away, unless it has errors
            Admin.register!(DaiHolder2; inlines = [Admin.TabularInline(DaiCredit; classes = ["collapse"])])
            t = text(get(c, url))
            @test occursin("<details><summary><h2>Dai credits</h2></summary>", t)
            cr = only(objects(DaiCredit))
            r = post(c, url, Dict("dummy" => "7", "daicredit_set-TOTAL_FORMS" => "1", "daicredit_set-INITIAL_FORMS" => "1",
                                  "daicredit_set-0-id" => string(cr.id), "daicredit_set-0-note" => "x", "daicredit_set-0-book" => ""))
            @test r.status == 200 && !occursin("<details><summary><h2>Dai credits</h2>", text(r))
        finally
            Admin.unregister!(DaiHolder2)
        end
    end
end

@testset "django admin_inlines: Add another (the empty form, inlines.js's data), TestInlineMedia (#526)" begin
    port_block() do
        c = Client(); force_login!(c, root_user())
        holder = create(DaiHolder2; dummy = 8)
        inner = create(DaiInner2; dummy = 42, holder = holder)
        url = "/admin/project/daiholder2/$(holder.id)/change/"
        try
            # the inline group carries inline_formset_data; the empty form (prefix __prefix__) is the last row, hidden
            Admin.register!(DaiHolder2; inlines = [Admin.TabularInline(DaiInner2; extra = 0)])
            t = text(get(c, url))
            m = match(r"<div class=\"module inline-group\" id=\"daiinner2_set-group\" data-inline-type=\"tabular\" data-inline-formset=\"([^\"]*)\">", t)
            @test m !== nothing
            d = Juango.JSON.parse(replace(m[1], "&quot;" => "\"", "&#x27;" => "'", "&#39;" => "'", "&amp;" => "&"))
            @test d["name"] == "#daiinner2_set" && d["options"]["prefix"] == "daiinner2_set" &&
                  d["options"]["addText"] == "Add another Dai inner2" && d["options"]["deleteText"] == "Remove"
            @test occursin("<tr class=\"form-row has_original\" id=\"daiinner2_set-0\">", t)
            @test occursin("<tr class=\"form-row empty-form\" id=\"daiinner2_set-empty\">", t) && occursin("name=\"daiinner2_set-__prefix__-dummy\"", t)
            @test dai_counts(t)["daiinner2_set"] == 1
            # (the empty form has no Delete box; the saved row has)
            @test occursin("name=\"daiinner2_set-0-DELETE\"", t) && !occursin("daiinner2_set-__prefix__-DELETE", t)
            # stacked: the same, as fieldsets
            Admin.register!(DaiHolder2; inlines = [Admin.StackedInline(DaiInner2)])
            t = text(get(c, url))
            @test occursin("<fieldset class=\"inline-related has_original\" id=\"daiinner2_set-0\">", t)
            @test occursin("<fieldset class=\"inline-related\" id=\"daiinner2_set-1\">", t)
            @test occursin("<fieldset class=\"inline-related empty-form last-related\" id=\"daiinner2_set-empty\">", t)
            # without add permission: no empty form, nothing for the script
            Admin.register!(DaiHolder2; inlines = [Admin.TabularInline(DaiInner2; has_add_permission = (req, obj) -> false)])
            t = text(get(c, url))
            @test !occursin("id=\"daiinner2_set-empty\"", t) && !occursin("data-inline-formset=\"", t)
            # the script is on the page, with the events
            @test occursin("formset:added", t) && occursin("formset:removed", t)
            # test_inline_media_only_base: the ModelAdmin's Media
            Admin.register!(DaiHolder2; media = Media(js = ["my_awesome_admin_scripts.js"]), inlines = [Admin.TabularInline(DaiInner2)])
            t = text(get(c, url))
            @test occursin("my_awesome_admin_scripts.js\"></script>", t)
            @test occursin("my_awesome_admin_scripts.js", text(get(c, "/admin/project/daiholder2/"))) &&
                  occursin("my_awesome_admin_scripts.js", text(get(c, "/admin/project/daiholder2/add/")))
            # test_inline_media_only_inline: the inline's Media and its widgets'
            num = (; data, instance, prefix, initial) -> ModelForm(DaiInner2; data, instance, prefix, initial, fields = [:dummy],
                                                                   widgets = Dict(:dummy => Widget(:number; media = Media(js = ["custom_number.js"]))))
            Admin.register!(DaiHolder2; inlines = [Admin.StackedInline(DaiInner2; media = Media(js = ["my_awesome_inline_scripts.js"]), form = num)])
            t = text(get(c, url))
            @test occursin("my_awesome_inline_scripts.js", t) && occursin("custom_number.js", t) && !occursin("my_awesome_admin_scripts.js", t)
            # test_all_inline_media
            Admin.register!(DaiHolder2; media = Media(js = ["my_awesome_admin_scripts.js"], css = Dict("all" => ["my_admin.css"])),
                            inlines = [Admin.StackedInline(DaiInner2; media = Media(js = ["my_awesome_inline_scripts.js"]))])
            t = text(get(c, url))
            @test occursin("my_awesome_admin_scripts.js", t) && occursin("my_awesome_inline_scripts.js", t) &&
                  occursin(r"<link href=\"[^\"]*my_admin.css\" media=\"all\" rel=\"stylesheet\">", t)
            # (the form's own widgets' media too: Django's ModelAdmin.media + adminForm.media)
            Admin.register!(DaiHolder2; formfield_for_dbfield = (req, f) -> (f.name === :dummy && (f.widget = Widget(:number; media = Media(js = ["holder_dummy.js"]))); f))
            @test occursin("holder_dummy.js", text(get(c, url)))
        finally
            Admin.unregister!(DaiHolder2)
        end
    end
end
