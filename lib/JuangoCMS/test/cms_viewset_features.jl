# The generic model admin's and snippets' optional features (src/admin/viewset_features.jl, viewsets.jl), with Wagtail's
# tests ported: wagtail/admin/tests/viewsets/test_model_viewset.py's TestModelViewSetGroup, TestAdminURLs, TestListFilter,
# TestListExport, TestInspectView, TestPermissionPolicyRegistration and TestIndexViewReordering; wagtail/snippets/tests/
# test_viewset.py's TestAdminURLs (the converters), TestFilterSetClass, TestListFilterWithList, TestListExport,
# TestCustomTemplates, TestCustomFormClass and TestInspectViewConfiguration; test_reordering.py; test_permissions.py; and
# the action menu hooks of test_create_view.py and test_edit_view.py. Wagtail's test classes are the testsets, their test
# methods the inner ones. Wagtail's test models (FeatureCompleteToy, FullFeaturedSnippet, VariousOnDeleteModel) are this
# file's own (SaToy, SaSnippet, SaMediaModel: the shared snippet test models' tables stay as they are). Differences, each
# noted where it is: BeautifulSoup lookups are regexes on the HTML; the "without app label and model name" template case
# isn't ported (a cms/admin/snippets/delete.html would be every snippet's, in every test file); the date-time chooser's
# script and Wagtail's markup (Stimulus controllers' values, icons) aren't JuangoCMS's.
# julia --project=test lib/JuangoCMS/test/cms_viewset_features.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

module SaViewSetTests
using Juango, JuangoCMS
# (Wagtail's FeatureCompleteToy: its sort_order is the custom order of feature_complete_toy's viewset)
@model struct SaToy
    name = CharField(max_length = 255)
    release_date = DateField(null = true, blank = true)
    is_cool = BooleanField(null = true, blank = true)
    strid = CharField(max_length = 255, blank = true, default = "")
    sort_order = IntegerField(null = true, blank = true, editable = false)
    Meta(app_label = "cmsvstests", table = "cmsvstests_satoy", verbose_name = "feature complete toy",
         verbose_name_plural = "feature complete toys")
end
Base.string(t::SaToy) = t.name
Base.show(io::IO, t::SaToy) = print(io, t.name)
# (Wagtail's FullFeaturedSnippet, a draft-state snippet with a custom order)
@model struct SaSnippet <: DraftStateMixin
    text = TextField()
    country_code = CharField(max_length = 2, choices = ["ID" => "Indonesia", "PH" => "Philippines", "UK" => "United Kingdom"],
                             default = "UK", blank = true)
    some_date = DateField(auto_now = true)
    some_number = IntegerField(default = 0, blank = true)
    sort_order = IntegerField(null = true, blank = true, editable = false)
    Meta(app_label = "cmsvstests", table = "cmsvstests_sasnippet", verbose_name = "sa snippet", verbose_name_plural = "sa snippets")
end
JuangoCMS.model_panels(::Type{SaSnippet}) = Any[:text, :country_code, :some_number]
Base.string(s::SaSnippet) = s.text
Base.show(io::IO, s::SaSnippet) = print(io, s.text)
# (Wagtail's VariousOnDeleteModel: an image and a document, for the inspect view)
@model struct SaMediaModel
    protected_image = ForeignKey(JuangoCMS.Image; null = true, blank = true, on_delete = :PROTECT, related_name = "+")
    protected_document = ForeignKey(JuangoCMS.Document; null = true, blank = true, on_delete = :PROTECT, related_name = "+")
    Meta(app_label = "cmsvstests", table = "cmsvstests_samediamodel", verbose_name = "various on delete model")
end
end # module SaViewSetTests
const SAV = SaViewSetTests
const SA_VS_MODELS = Any[SAV.SaToy, SAV.SaSnippet, SAV.SaMediaModel]
redirect_stdout(devnull) do
    Juango.sync_models!(SA_VS_MODELS); append!(PORT_MODELS, SA_VS_MODELS)
end

# --- the viewsets (Wagtail's test app's FeatureCompleteToyViewSet, FCToyAlt1ViewSet, FCToyAlt2ViewSet, ToyViewSetGroup,
# FullFeaturedSnippetViewSet's options and VariousOnDeleteModel's viewset) ------------------------------------------------

const SA_TOY_VS = JuangoCMS.ModelViewSet(SAV.SaToy; name = "feature_complete_toy", url_prefix = "feature-complete-toy",
                                         menu_label = "Feature Complete Toys", icon = "media", list_display = Any["name", "is_cool", :_updated_at],
                                         list_filter = ["name", "release_date"], list_export = ["name", "release_date", "is_cool"],
                                         export_filename = "feature-complete-toys", export_headings = Dict("release_date" => "Launch date"),
                                         list_per_page = 5, ordering = ["name", "-release_date"], inspect_view_enabled = true,
                                         inspect_view_fields = ["strid", "release_date"], sort_order_field = :sort_order)
const SA_TOY_ALT1_VS = JuangoCMS.ModelViewSet(SAV.SaToy; name = "fctoy_alt1", url_prefix = "fctoy_alt1", icon = "media",
                                              list_filter = Dict("name" => ["icontains"]), form_fields = [:name], menu_label = "FC Toys Alt 1",
                                              inspect_view_enabled = true, inspect_view_fields_exclude = ["strid", "release_date", "sort_order"],
                                              copy_view_enabled = false)
const SA_TOY_ALT2_VS = JuangoCMS.ModelViewSet(SAV.SaToy; name = "fctoy-alt2", url_prefix = "fctoy-alt2", menu_label = "FC Toys Alt 2",
                                              filterset_class = [:release_date__year__lte => NumberFilter(field_name = "release_date", lookup = "year__lte",
                                                                                                          label = "Release date year is less than or equal to")])
register_viewset_group!(ModelViewSetGroup([SA_TOY_VS, SA_TOY_ALT1_VS, SA_TOY_ALT2_VS]; menu_label = "Toys", menu_icon = "media"))
# (Wagtail's MiscellaneousViewSetGroup: in the Settings menu)
const SA_MEDIA_VS = JuangoCMS.ModelViewSet(SAV.SaMediaModel; name = "various_on_delete", url_prefix = "various-on-delete", inspect_view_enabled = true)
register_viewset_group!(ModelViewSetGroup([SA_MEDIA_VS]; menu_label = "Miscellaneous", add_to_settings_menu = true))

"FullFeaturedSnippetFilterSet: the country code as radio buttons, and a range of numbers."
function sa_snippet_filterset(data, qs, req)
    country = TypedChoiceField(["" => "All", "ID" => "Indonesia", "PH" => "Philippines", "UK" => "United Kingdom"];
                               blank = true, empty_value = nothing, widget = RadioSelect(), verbose_name = "Country code")
    FilterSet(SAV.SaSnippet, [:country_code => ChoiceFilter(form_field = country), :some_number => NumberRangeFilter(label = "Number range")];
              data = data, queryset = qs, request = req)
end
"Wagtail's DraftStateModelViewSet `get_form_class`: the text a text input on the edit view only."
function sa_snippet_form(T; for_update, data, files, instance, deferred, handler)
    for_update || return page_form(T; data = data, files = files, instance = instance, deferred = deferred, handler = handler)
    page_form(T; data = data, files = files, instance = instance, deferred = deferred,
              handler = ObjectList([FieldPanel(:text; widget = Juango.TextInput()), FieldPanel(:country_code), FieldPanel(:some_number)]))
end
register_snippet(SnippetViewSet(SAV.SaSnippet; filterset_class = sa_snippet_filterset,
                                list_export = Any["text", "country_code", "Custom FOO column" => s -> "Foo $(s.country_code)", "some_date",
                                                  "some_number", "first_published_at"],
                                export_filename = "all-fullfeatured-snippets", sort_order_field = :sort_order, inspect_view_enabled = true,
                                index_template_name = "tests/sasnippet_index.html", history_template_name = "tests/sasnippet_history.html",
                                form_class = sa_snippet_form, ordering = ["sort_order", "pk"]))
Juango.update_permissions!(SA_VS_MODELS)
create_snippet_permissions!(Any[SAV.SaSnippet])

# --- helpers (sa_: test files share one process) -----------------------------------------------------------------------

"A block of these tests: the cms fixture, a superuser logged in (Wagtail's `self.login()`)."
function sa_vs_block(f; fixture::Bool = true, kw...)
    cms_block(; fixture = fixture, kw...) do
        foreach(get_for_model, SA_VS_MODELS)
        c = Client(); u = cms_login(c)
        f(c, u)
    end
end
sa_vs_url(vs, view; kw...) = JuangoCMS.viewset_url(vs, view; kw...)
sa_vs_url(vs, view, obj; kw...) = JuangoCMS.viewset_url(vs, view, obj; kw...)
"A GET with query parameters."
function sa_vs_get(c, url; params...)
    q = [Juango.urlquote(string(k)) * "=" * Juango.urlquote(string(v)) for (k, v) in params]
    get(c, isempty(q) ? url : url * "?" * join(q, "&"))
end
sa_vs_html(r) = String(copy(r.body))
"Whether the HTML has a tag with these attributes (in any order), as BeautifulSoup's `select_one` finds one."
function sa_vs_has_tag(html, tag, attrs::Pair...)
    for m in eachmatch(Regex("<" * tag * "\\b[^>]*>"), html)
        all(a -> occursin(string(a.first, "=\"", a.second, "\""), m.match), attrs) && return true
    end
    false
end
"A fake request for the menus (Wagtail's RequestFactory)."
sa_vs_request(user) = (r = get(RequestFactory(), "/admin"); r.user = user; r)
sa_vs_demote!(u, perms...) = sn_demote!(u, perms...)
sa_vs_perm(@nospecialize(T), action) = sn_perm(T, action * "_" * lowercase(string(nameof(T))))
"The menu item named `name` in a rendered menu, or nothing."
sa_vs_item(items, name) = (i = findfirst(x -> get(x, "name", "") == name, items); i === nothing ? nothing : items[i])

# --- test_model_viewset.py ---------------------------------------------------------------------------------------------

@testset "TestModelViewSetGroup" begin
    sa_vs_block() do c, u
        @testset "test_menu_items" begin
            items = menu_items_for_request(JuangoCMS.ADMIN_MENU, sa_vs_request(u))
            toys = sa_vs_item(items, "toys")
            @test toys !== nothing && toys["label"] == "Toys" && toys["icon_name"] == "media"
            labels = [x["label"] for x in toys["children"]]
            @test labels == ["Feature Complete Toys", "FC Toys Alt 1", "FC Toys Alt 2"]
            @test toys["children"][1]["url"] == reverse_url("cmsadmin:feature_complete_toy:index") == "/admin/feature-complete-toy/"
            # (the viewsets of a group have no items of their own)
            @test sa_vs_item(items, "feature_complete_toy") === nothing
            # (the Settings menu's group: Wagtail's MiscellaneousViewSetGroup)
            settings_ = sa_vs_item(items, "settings")
            @test settings_ !== nothing && sa_vs_item(settings_["children"], "miscellaneous") !== nothing
        end
        @testset "test_menu_item_with_only_view_permission" begin
            other = cms_user("cmstest-viewonly"; access_admin = true)
            Juango.add!(other.user_permissions, sa_vs_perm(SAV.SaMediaModel, "view"))
            items = menu_items_for_request(JuangoCMS.ADMIN_MENU, sa_vs_request(reload_user(other)))
            # (the group is shown with the one viewset the user may see; the other group isn't)
            @test sa_vs_item(items, "toys") === nothing
            settings_ = sa_vs_item(items, "settings")
            misc = settings_ === nothing ? nothing : sa_vs_item(settings_["children"], "miscellaneous")
            @test misc !== nothing && [x["label"] for x in misc["children"]] == ["Various on delete models"]
        end
    end
end

@testset "TestAdminURLs (test_model_viewset.py and test_viewset.py)" begin
    sa_vs_block() do c, u
        # test_cannot_reverse_mismatched_converter_value
        @test_throws Juango.NoReverseMatch reverse_url("cmsadmin:feature_complete_toy:edit"; pk = "123abc")
        @test_throws Juango.NoReverseMatch sn_url(ST.AdvertWithCustomUUIDPrimaryKey, "edit"; pk = 123)
        # test_404_on_mismatched_converter_value
        @test get(c, "/admin/feature-complete-toy/edit/123abc/").status == 404
        @test get(c, "/admin/snippets/snippetstests/advertwithcustomuuidprimarykey/edit/123abc/").status == 404
        @test get(c, "/admin/deep/within/the/admin/edit/123abc/").status == 404
        # (a natural key of text still goes through)
        @test JuangoCMS.viewset_pk_converter(snippet_viewset(ST.AdvertWithCustomPrimaryKey)) == "str"
    end
end

@testset "TestListFilter" begin
    cases = [("list", SA_TOY_VS, "release_date", "Release date", "1999-09-09", "1995-11-19"),
             ("dict", SA_TOY_ALT1_VS, "name__icontains", "Name contains", "Woody", "Ightyear"),
             ("filterset_class", SA_TOY_ALT2_VS, "release_date__year__lte", "Release date year is less than or equal to", "1990", "2017")]
    label_ok(html, lookup, text) = occursin(Regex("<label[^>]*id=\"id_$(lookup)-label\"[^>]*>\\s*" * text * "\\s*</label>"), html)
    input_ok(html, lookup) = occursin(Regex("<input[^>]*id=\"id_$(lookup)\""), html)
    for (case, vs, lookup, label, no_value, value) in cases
        @testset "$case" begin
            sa_vs_block() do c, u
                index = sa_vs_url(vs, "index")
                # test_unfiltered_no_results
                html = sa_vs_html(get(c, index))
                @test occursin("There are no feature complete toys to display", html)
                @test !occursin("No feature complete toys match your query", html)
                @test label_ok(html, lookup, label) && input_ok(html, lookup)
                create(SAV.SaToy; name = "Buzz Lightyear", release_date = Date(1995, 11, 19))
                create(SAV.SaToy; name = "Forky", release_date = Date(2019, 6, 11))
                # test_unfiltered_with_results
                html = sa_vs_html(get(c, index))
                @test occursin("Buzz Lightyear", html) && occursin("Forky", html) && !occursin("There are 2 matches", html)
                @test !occursin("There are no feature complete toys to display", html) && !occursin("No feature complete toys match your query", html)
                @test label_ok(html, lookup, label) && input_ok(html, lookup)
                # test_empty_filter_with_results
                html = sa_vs_html(sa_vs_get(c, index; Symbol(lookup) => ""))
                @test occursin("Buzz Lightyear", html) && occursin("Forky", html) && !occursin("There are 2 matches", html)
                @test !occursin("No feature complete toys match your query", html) && label_ok(html, lookup, label)
                # test_filtered_no_results
                html = sa_vs_html(sa_vs_get(c, index; Symbol(lookup) => no_value))
                @test occursin("No feature complete toys match your query", html)
                @test !occursin("Buzz Lightyear", html) && !occursin("Forky", html) && !occursin("There are 2 matches", html)
                @test sa_vs_has_tag(html, "input", "id" => "id_$lookup", "value" => no_value)
                # (the active filters even without results; the pill's remove URL is the results view's, without the filter)
                m = match(r"class=\"w-active-filters\".*?data-w-swap-src-value=\"([^\"]*)\""s, html)
                @test m !== nothing && startswith(m.captures[1], sa_vs_url(vs, "index_results")) && !occursin("$lookup=", m.captures[1])
                # test_filtered_with_results
                html = sa_vs_html(sa_vs_get(c, index; Symbol(lookup) => value))
                @test occursin("Buzz Lightyear", html) && occursin("There is 1 match", html) && !occursin("Forky", html)
                @test !occursin("No feature complete toys match your query", html)
                @test sa_vs_has_tag(html, "input", "id" => "id_$lookup", "value" => value)
                m = match(r"class=\"w-active-filters\".*?data-w-swap-src-value=\"([^\"]*)\""s, html)
                @test m !== nothing && startswith(m.captures[1], sa_vs_url(vs, "index_results")) && !occursin("$lookup=", m.captures[1])
            end
        end
    end
end

@testset "TestListExport (test_model_viewset.py)" begin
    sa_vs_block() do c, u
        create(SAV.SaToy; name = "Racecar", release_date = Date(1995, 11, 19))
        create(SAV.SaToy; name = "LEVEL", release_date = Date(2010, 6, 18), is_cool = true)
        create(SAV.SaToy; name = "Catso", release_date = Date(2010, 6, 18), is_cool = false)
        index = sa_vs_url(SA_TOY_VS, "index")
        @testset "test_export_disabled" begin
            alt = sa_vs_url(SA_TOY_ALT1_VS, "index")
            html = sa_vs_html(get(c, alt))
            @test !occursin("$alt?export=csv", html) && !occursin("$alt?export=xlsx", html)
        end
        @testset "test_get_not_export_shows_export_buttons" begin
            html = sa_vs_html(get(c, index))
            @test occursin(Regex("<a [^>]*href=\"" * index * "\\?export=csv\"[^>]*>Download CSV</a>"), html)
            @test occursin(Regex("<a [^>]*href=\"" * index * "\\?export=xlsx\"[^>]*>Download XLSX</a>"), html)
        end
        @testset "test_get_filtered_shows_export_buttons_with_filters" begin
            html = sa_vs_html(sa_vs_get(c, index; release_date = "2010-06-18"))
            @test occursin("href=\"$index?release_date=2010-06-18&amp;export=csv\"", html) || occursin("href=\"$index?release_date=2010-06-18&export=csv\"", html)
            @test occursin("export=xlsx", html)
        end
        @testset "test_csv_export" begin
            r = sa_vs_get(c, index; var"export" = "csv")
            @test r.status == 200 && Juango.getheader(r, "Content-Disposition") == "attachment; filename=\"feature-complete-toys.csv\""
            lines = split(strip(sa_vs_html(r)), "\r\n")
            @test lines == ["Name,Launch date,Is cool", "Catso,2010-06-18,False", "LEVEL,2010-06-18,True", "Racecar,1995-11-19,"]
        end
        @testset "test_csv_export_filtered" begin
            r = sa_vs_get(c, index; release_date = "2010-06-18", var"export" = "csv")
            @test r.status == 200 && Juango.getheader(r, "Content-Disposition") == "attachment; filename=\"feature-complete-toys.csv\""
            @test split(strip(sa_vs_html(r)), "\r\n") == ["Name,Launch date,Is cool", "Catso,2010-06-18,False", "LEVEL,2010-06-18,True"]
        end
        @testset "test_xlsx_export" begin
            r = sa_vs_get(c, index; var"export" = "xlsx")
            @test r.status == 200 && Juango.getheader(r, "Content-Disposition") == "attachment; filename=\"feature-complete-toys.xlsx\""
            cells = Juango.read_xlsx(Vector{UInt8}(r.body))
            @test cells[1] == ["Name", "Launch date", "Is cool"]
            @test cells[2][1] == "Catso" && Juango.excel_date(cells[2][2]) == Date(2010, 6, 18) && cells[2][3] === false
            @test cells[3][1] == "LEVEL" && cells[3][3] === true
            @test cells[4][1] == "Racecar" && Juango.excel_date(cells[4][2]) == Date(1995, 11, 19) && cells[4][3] === nothing
            @test length(cells) == 4
        end
        @testset "test_xlsx_export_filtered" begin
            r = sa_vs_get(c, index; release_date = "2010-06-18", var"export" = "xlsx")
            cells = Juango.read_xlsx(Vector{UInt8}(r.body))
            @test length(cells) == 3 && cells[2][1] == "Catso" && cells[3][1] == "LEVEL"
        end
    end
end

@testset "TestInspectView" begin
    sa_vs_block() do c, u
        toy = create(SAV.SaToy; name = "Buzz Lightyear", release_date = Date(1995, 11, 19), strid = "buzz")
        @testset "test_simple" begin
            html = sa_vs_html(get(c, sa_vs_url(SA_TOY_VS, "inspect", toy)))
            # (inspect_view_fields: strid and release_date only)
            @test occursin("<dt>Strid</dt><dd>buzz</dd>", html) && occursin("<dt>Release date</dt><dd>1995-11-19</dd>", html)
            @test !occursin("<dt>Name</dt>", html)
            @test occursin(sa_vs_url(SA_TOY_VS, "edit", toy), html) && occursin(sa_vs_url(SA_TOY_VS, "delete", toy), html)
        end
        @testset "test_fields_exclude" begin
            html = sa_vs_html(get(c, sa_vs_url(SA_TOY_ALT1_VS, "inspect", toy)))
            @test occursin("<dt>Name</dt><dd>Buzz Lightyear</dd>", html) && occursin("<dt>Is cool</dt><dd>None</dd>", html)
            @test !occursin("<dt>Strid</dt>", html) && !occursin("<dt>Release date</dt>", html) && !occursin("<dt>Sort order</dt>", html)
        end
        @testset "test_disabled" begin
            # (Wagtail's: no inspect URL without the inspect view)
            @test_throws Juango.NoReverseMatch reverse_url("cmsadmin:fctoy-alt2:inspect"; pk = toy.pk)
        end
    end
end

@testset "TestPermissionPolicyRegistration" begin
    # test_fallback_policy_registration
    policy = permission_policy_for(SAV.SaToy)
    @test policy isa ModelPermissionPolicy
    @test policy === SA_TOY_VS.permission_policy === SA_TOY_ALT1_VS.permission_policy
    @test JuangoCMS.fallback_permission_policy(SAV.SaToy) === policy
    # test_deprecated_policy_registration: a viewset's policy of its own is registered for its model
    ff = snippet_viewset(ST.FullFeaturedSnippet)
    @test permission_policy_for(ST.FullFeaturedSnippet) === ff.permission_policy
    @test JuangoCMS.fallback_permission_policy(ST.FullFeaturedSnippet) === nothing
    # (register_permission_policy: a model's, and its subtypes')
    @test permission_policy_for(ST.RevisableChildModel; fallback = false) === nothing
end

# --- test_viewset.py (snippets) ---------------------------------------------------------------------------------------

sa_sn_url(view; kw...) = sn_url(SAV.SaSnippet, view; kw...)
sa_sn_url(view, obj; kw...) = sn_url(SAV.SaSnippet, view, obj; kw...)
"The filter's radio button `i` (value, label), checked or not (`checked = nothing`: either)."
function sa_radio(html, i, value, label; checked = nothing)
    m = match(Regex("<label for=\"id_country_code_$i\">(<input [^>]*>)\\s*$label\\s*</label>"), html)
    m === nothing && return false
    tag = m.captures[1]
    occursin("type=\"radio\"", tag) && occursin("value=\"$value\"", tag) && (checked === nothing || occursin(r"\schecked[\s>]", tag) == checked)
end

@testset "TestFilterSetClass" begin
    sa_vs_block() do c, u
        @testset "test_unfiltered_no_results" begin
            html = sa_vs_html(get(c, sa_sn_url("list")))
            @test occursin("There are no sa snippets to display.", html)
            @test sa_radio(html, 0, "", "All"; checked = true)
        end
        create(SAV.SaSnippet; text = "Nasi goreng from Indonesia", country_code = "ID", some_number = 123)
        create(SAV.SaSnippet; text = "Fish and chips from the UK", country_code = "UK", some_number = 456)
        @testset "test_unfiltered_with_results" begin
            html = sa_vs_html(get(c, sa_sn_url("list")))
            @test occursin("Nasi goreng from Indonesia", html) && occursin("Fish and chips from the UK", html)
            @test !occursin("There are 2 matches", html) && sa_radio(html, 0, "", "All"; checked = true)
        end
        @testset "test_empty_filter_with_results" begin
            html = sa_vs_html(sa_vs_get(c, sa_sn_url("list"); country_code = ""))
            @test occursin("Nasi goreng from Indonesia", html) && occursin("Fish and chips from the UK", html)
            @test !occursin("There are 2 matches", html) && sa_radio(html, 0, "", "All"; checked = true)
        end
        @testset "test_filtered_no_results" begin
            html = sa_vs_html(sa_vs_get(c, sa_sn_url("list"); country_code = "PH"))
            @test occursin("No sa snippets match your query", html)
            @test sa_radio(html, 2, "PH", "Philippines"; checked = true)
            m = match(r"class=\"w-active-filters\".*?data-w-swap-src-value=\"([^\"]*)\""s, html)
            @test m !== nothing && startswith(m.captures[1], sa_sn_url("list_results")) && !occursin("country_code=PH", m.captures[1])
        end
        @testset "test_filtered_with_results" begin
            html = sa_vs_html(sa_vs_get(c, sa_sn_url("list"); country_code = "ID"))
            @test occursin("Nasi goreng from Indonesia", html) && occursin("There is 1 match", html)
            @test sa_radio(html, 1, "ID", "Indonesia"; checked = true)
            # (the pill shows the choice's label)
            @test occursin(r"<span class=\"w-pill__content\">Country code: Indonesia</span>", html)
        end
        @testset "test_range_filter" begin
            html = sa_vs_html(sa_vs_get(c, sa_sn_url("list"); some_number_min = 100, some_number_max = 200))
            @test occursin("Nasi goreng from Indonesia", html) && !occursin("Fish and chips from the UK", html) && occursin("There is 1 match", html)
            m = match(r"<span class=\"w-pill\"><span class=\"w-pill__content\">([^<]*)</span>.*?data-w-swap-src-value=\"([^\"]*)\""s, html)
            @test m !== nothing && m.captures[1] == "Number range: 100 - 200"
            @test m !== nothing && startswith(m.captures[2], sa_sn_url("list_results")) && !occursin("some_number_min=100", m.captures[2]) &&
                  !occursin("some_number_max=200", m.captures[2])
        end
    end
end

@testset "TestListFilterWithList" begin
    # (DraftStateModel's list_filter: text and first_published_at, a datetime given to the second, as JuangoCMS's
    # DateTimeField reads it; Wagtail's isoformat has microseconds)
    sa_vs_block() do c, u
        url = sn_url(ST.DraftStateModel, "list")
        label_ok(html) = occursin(r"<label class=\"w-field__label\" for=\"id_first_published_at\" id=\"id_first_published_at-label\">First published at</label>", html)
        @testset "test_unfiltered_no_results" begin
            html = sa_vs_html(get(c, url))
            @test occursin("There are no draft state models to display.", html) || occursin("There are no ", html)
            @test occursin("Why not <a href=\"$(sn_url(ST.DraftStateModel, "add"))\">add one</a>?", html)
            @test label_ok(html) && sa_vs_has_tag(html, "input", "name" => "first_published_at", "id" => "id_first_published_at")
        end
        date = Dates.DateTime(2024, 5, 6, 7, 8, 9)
        create(ST.DraftStateModel; text = "The first created object")
        create(ST.DraftStateModel; text = "A second one after that", first_published_at = date)
        @testset "test_unfiltered_with_results" begin
            html = sa_vs_html(get(c, url))
            @test occursin("The first created object", html) && occursin("A second one after that", html) && !occursin("There are 2 matches", html)
            @test label_ok(html)
        end
        @testset "test_filtered_no_results" begin
            html = sa_vs_html(sa_vs_get(c, url; first_published_at = "1970-01-01 00:00:00"))
            @test occursin("No draft state models match your query", html)
            @test sa_vs_has_tag(html, "input", "name" => "first_published_at", "value" => "1970-01-01 00:00:00")
        end
        @testset "test_filtered_with_results" begin
            html = sa_vs_html(sa_vs_get(c, url; first_published_at = "2024-05-06 07:08:09"))
            @test occursin("A second one after that", html) && occursin("There is 1 match", html) && !occursin("The first created object", html)
        end
        @testset "test_filtered_contains_with_results (TestListFilterWithDict, by text)" begin
            html = sa_vs_html(sa_vs_get(c, url; text = "A second one after that"))
            @test occursin("A second one after that", html) && occursin("There is 1 match", html)
            @test occursin(r"<label class=\"w-field__label\" for=\"id_text\" id=\"id_text-label\">Text</label>", html)
        end
    end
end

@testset "TestListExport (test_viewset.py)" begin
    sa_vs_block() do c, u
        create(SAV.SaSnippet; text = "Pot Noodle", country_code = "UK")
        obj = create(SAV.SaSnippet; text = "Indomie", country_code = "ID", some_number = 1,
                     first_published_at = Dates.DateTime(2023, 7, 1, 13, 12, 11, 100))
        obj = get(objects(SAV.SaSnippet); pk = obj.pk)
        list = sa_sn_url("list")
        @testset "test_get_not_export_shows_export_buttons" begin
            html = sa_vs_html(get(c, list))
            @test occursin("Download CSV", html) && occursin("$list?export=csv", html)
            @test occursin("Download XLSX", html) && occursin("$list?export=xlsx", html)
        end
        @testset "test_csv_export" begin
            r = post(c, list; query_params = Dict("export" => "csv"))
            @test r.status == 200 && Juango.getheader(r, "Content-Disposition") == "attachment; filename=\"all-fullfeatured-snippets.csv\""
            lines = split(sa_vs_html(r), "\n")
            @test lines[1] == "Text,Country code,Custom FOO column,Some date,Some number,First published at\r"
            # (ordered by the viewset's ordering: by the custom order, then the key)
            @test lines[2] == "Pot Noodle,UK,Foo UK,$(obj.some_date),0,\r"
            # (Wagtail's has the time zone: USE_TZ is off in these tests)
            @test startswith(lines[3], "Indomie,ID,Foo ID,$(obj.some_date),1,2023-07-01 13:12:11")
        end
        @testset "test_csv_export_requires_post" begin
            r = sa_vs_get(c, list; var"export" = "csv")
            @test startswith(Juango.getheader(r, "Content-Type"), "text/html")
        end
        @testset "test_xlsx_export" begin
            r = post(c, list; query_params = Dict("export" => "xlsx"))
            @test r.status == 200 && Juango.getheader(r, "Content-Disposition") == "attachment; filename=\"all-fullfeatured-snippets.xlsx\""
            cells = Juango.read_xlsx(Vector{UInt8}(r.body))
            @test cells[1] == ["Text", "Country code", "Custom FOO column", "Some date", "Some number", "First published at"]
            @test cells[2][1:3] == ["Pot Noodle", "UK", "Foo UK"] && cells[2][5] == 0 && cells[2][6] === nothing
            @test cells[3][1:3] == ["Indomie", "ID", "Foo ID"] && cells[3][5] == 1
            @test cells[3][6] == Dates.DateTime(2023, 7, 1, 13, 12, 11)          # (XLSX.jl reads a date-time to the second: #601)
            sheet = String(Juango.unzip_entries(Vector{UInt8}(r.body))["xl/worksheets/sheet1.xml"])   # (the file holds the milliseconds)
            serial = match(r"<c r=\"F3\"[^>]*><v>([^<]+)</v>", sheet)
            @test serial !== nothing && Juango.excel_date(parse(Float64, serial[1])) == Dates.DateTime(2023, 7, 1, 13, 12, 11, 100)
            @test length(cells) == 3
        end
        @testset "test_xlsx_export_requires_post" begin
            @test startswith(Juango.getheader(sa_vs_get(c, list; var"export" = "xlsx"), "Content-Type"), "text/html")
        end
        @testset "test_post_non_export_redirects_to_get" begin
            r = post(c, list)
            @test r.status == 302 && Juango.getheader(r, "Location") == list
        end
    end
end

@testset "TestCustomTemplates" begin
    sa_vs_block() do c, u
        obj = create(SAV.SaSnippet; text = "Some snippet")
        pk = Juango.Admin.admin_pk(obj)
        cases = [("with app label and model name", sa_sn_url("add"), ["cms/admin/snippets/cmsvstests/sasnippet/create.html"]),
                 ("with app label", sa_sn_url("edit"; pk = pk), ["cms/admin/snippets/cmsvstests/edit.html"]),
                 ("override with index_template_name and index results template with namespaced template", sa_sn_url("list"),
                  ["tests/sasnippet_index.html", "cms/admin/snippets/cmsvstests/sasnippet/index_results.html"]),
                 ("override index results template with namespaced template", sa_sn_url("list_results"),
                  ["cms/admin/snippets/cmsvstests/sasnippet/index_results.html"]),
                 ("override with get_history_template", sa_sn_url("history"; pk = pk), ["tests/sasnippet_history.html"])]
        for (case, url, names) in cases
            @testset "$case" begin
                r = get(c, url)
                @test r.status == 200
                for n in names
                    @test n in r.templates
                end
                @test occursin("<p>An added paragraph</p>", sa_vs_html(r))
            end
        end
    end
end

@testset "TestCustomFormClass" begin
    sa_vs_block() do c, u
        html = sa_vs_html(get(c, sa_sn_url("add")))
        @test !occursin("<input type=\"text\" name=\"text\"", html) && occursin("<textarea name=\"text\"", html)
        obj = create(SAV.SaSnippet; text = "Hello World")
        html = sa_vs_html(get(c, sa_sn_url("edit", obj)))
        @test occursin("<input type=\"text\" name=\"text\"", html) && !occursin("<textarea name=\"text\"", html)
    end
end

@testset "TestInspectViewConfiguration" begin
    sa_vs_block() do c, u
        obj = create(SAV.SaSnippet; text = "Perkedel", country_code = "ID")
        obj = get(objects(SAV.SaSnippet); pk = obj.pk)
        url = sa_sn_url("inspect", obj)
        @testset "test_enabled" begin
            html = sa_vs_html(get(c, url))
            @test occursin("<dt>Text</dt><dd>Perkedel</dd>", html) && occursin("<dt>Country code</dt><dd>Indonesia</dd>", html)
            @test occursin("<dt>Some date</dt><dd>$(obj.some_date)</dd>", html)
            @test occursin(sa_sn_url("edit", obj), html) && occursin(sa_sn_url("delete", obj), html)
        end
        @testset "test_disabled" begin
            @test_throws Juango.NoReverseMatch sn_url(CT.Advert, "inspect"; pk = 1)
        end
        @testset "test_only_add_permission" begin
            other = cms_user("cmstest-addonly"; access_admin = true)
            Juango.add!(other.user_permissions, sa_vs_perm(SAV.SaSnippet, "add"))
            c2 = Client(); force_login!(c2, reload_user(other))
            html = sa_vs_html(get(c2, url))
            @test occursin("<dt>Text</dt><dd>Perkedel</dd>", html) && occursin("<dt>Country code</dt><dd>Indonesia</dd>", html)
            @test !occursin(sa_sn_url("edit", obj), html) && !occursin(sa_sn_url("delete", obj), html)
        end
        @testset "test_image_and_document_fields" begin
            image = create(Image; title = "Test image", file = UploadedFile("test.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(640, 480, (255, 255, 255, 255)));
                                                                             content_type = "image/png"))
            document = create(Document; title = "Test document", file = UploadedFile("test.txt", Vector{UInt8}("Hello world!")))
            m = create(SAV.SaMediaModel; protected_image = image, protected_document = document)
            r = get(c, sa_vs_url(SA_MEDIA_VS, "inspect", m))
            html = sa_vs_html(r)
            @test r.status == 200
            rendition = JuangoCMS.get_rendition_or_not_found(image, "max-400x400")
            @test occursin("<dt>Protected image</dt><dd>" * JuangoCMS.img_tag(rendition), html)
            @test occursin("<dt>Protected document</dt>", html) && occursin("<a href=\"$(JuangoCMS.document_url(document))\">", html)
            @test occursin("Test document", html) && occursin("TXT", html) && occursin("$(document.file.size)\u00a0bytes", html)
        end
        @testset "test_image_and_document_fields_none_values" begin
            m = create(SAV.SaMediaModel)
            html = sa_vs_html(get(c, sa_vs_url(SA_MEDIA_VS, "inspect", m)))
            @test occursin("<dt>Protected image</dt><dd>None</dd>", html) && occursin("<dt>Protected document</dt><dd>None</dd>", html)
        end
    end
end

# --- test_reordering.py (and test_model_viewset.py's reordering) --------------------------------------------------------

function sa_toys!()
    (create(SAV.SaSnippet; text = "Toy 1", sort_order = 0), create(SAV.SaSnippet; text = "Toy 2", sort_order = 1),
     create(SAV.SaSnippet; text = "Toy 3", sort_order = 2))
end
sa_order() = [(o.text, o.sort_order) for o in order_by(objects(SAV.SaSnippet), "sort_order")]

@testset "TestIndexViewReordering" begin
    function header_button_rendered(c)
        index = sa_sn_url("list")
        html = sa_vs_html(get(c, index))
        @test occursin("<a class=\"button button-secondary\" href=\"$index?ordering=sort_order\">Sort item order</a>", html)
        # (not sorted by the custom order: no reordering, the bulk actions instead)
        @test !occursin("data-controller=\"w-orderable\"", html) && occursin("data-bulk-action-checkbox", html)
    end
    function show_ordering_column(c, objs)
        html = sa_vs_html(get(c, sa_sn_url("list") * "?ordering=sort_order"))
        @test occursin("data-controller=\"w-orderable\"", html)
        @test occursin("data-w-orderable-message-value=\"&#x27;__LABEL__&#x27; has been moved successfully.\"", html)
        @test occursin("data-w-orderable-url-value=\"$(sa_sn_url("reorder"; pk = "999999"))\"", html)
        @test !occursin("data-bulk-action-checkbox", html)
        @test occursin(r"<thead><tr><th>Sort</th>", html)
        rows = collect(eachmatch(r"<tr id=\"item_([^\"]*)\" data-w-orderable-item-id=\"([^\"]*)\" data-w-orderable-item-label=\"([^\"]*)\" data-w-orderable-target=\"item\">", html))
        @test [(m.captures[1], m.captures[2], m.captures[3]) for m in rows] == [(string(o.pk), string(o.pk), o.text) for o in objs]
        @test length(collect(eachmatch(r"<button[^>]*data-w-orderable-target=\"handle\"", html))) == 3
    end
    @testset "test_header_button_rendered and test_show_ordering_column" begin
        sa_vs_block() do c, u
            objs = sa_toys!()
            header_button_rendered(c)
            show_ordering_column(c, objs)
        end
    end
    @testset "test_reordering_disabled_with_insufficient_permission" begin
        sa_vs_block() do c, u
            sa_toys!()
            sa_vs_demote!(u, (SAV.SaSnippet, "view_sasnippet"), (SAV.SaSnippet, "change_sasnippet"))
            index = sa_sn_url("list")
            html = sa_vs_html(get(c, index * "?ordering=sort_order"))
            @test !occursin("Sort item order", html)
            @test !occursin("data-controller=\"w-orderable\"", html) && occursin("data-bulk-action-checkbox", html)
        end
    end
    @testset "test_minimal_permission" begin
        sa_vs_block() do c, u
            objs = sa_toys!()
            sa_vs_demote!(u, (SAV.SaSnippet, "change_sasnippet"), (SAV.SaSnippet, "publish_sasnippet"))
            header_button_rendered(c)
            show_ordering_column(c, objs)
        end
    end
end

@testset "TestCreateViewReordering" begin
    sa_vs_block() do c, u
        sa_toys!()
        r = post(c, sa_sn_url("add"), Dict("text" => "New Toy", "country_code" => "UK", "some_number" => "0"))
        new = get(objects(SAV.SaSnippet); text = "New Toy")
        @test r.status == 302 && Juango.getheader(r, "Location") == sa_sn_url("edit", new)
        @test new.sort_order == 3
    end
end

@testset "TestReorderView" begin
    url(o) = sa_sn_url("reorder", o)
    for (name, f) in (
            ("test_get_request_does_not_alter_order", (c, a, b, d) -> begin
                @test get(c, url(a)).status == 405
                @test sa_order() == [("Toy 1", 0), ("Toy 2", 1), ("Toy 3", 2)]
            end),
            ("test_post_request_without_position_argument_moves_to_the_end", (c, a, b, d) -> begin
                @test post(c, url(a)).status == 200
                @test sa_order() == [("Toy 2", 0), ("Toy 3", 1), ("Toy 1", 2)]
            end),
            ("test_post_request_with_non_integer_position_moves_to_the_end", (c, a, b, d) -> begin
                @test post(c, url(a) * "?position=good").status == 200
                @test sa_order() == [("Toy 2", 0), ("Toy 3", 1), ("Toy 1", 2)]
            end),
            ("test_move_position_up", (c, a, b, d) -> begin
                @test post(c, url(d) * "?position=0").status == 200
                @test sa_order() == [("Toy 3", 0), ("Toy 1", 1), ("Toy 2", 2)]
            end),
            ("test_move_position_down", (c, a, b, d) -> begin
                r = post(c, url(a) * "?position=1")
                @test r.status == 200 && Juango.JSON.parse(sa_vs_html(r)) == Dict("success" => true)
                @test sa_order() == [("Toy 2", 0), ("Toy 1", 1), ("Toy 3", 2)]
            end),
            ("test_move_position_to_same_position", (c, a, b, d) -> begin
                @test post(c, url(a) * "?position=0").status == 200
                @test sa_order() == [("Toy 1", 0), ("Toy 2", 1), ("Toy 3", 2)]
            end),
            ("test_move_position_with_invalid_target_position", (c, a, b, d) -> begin
                @test post(c, url(a) * "?position=99").status == 200
                @test sa_order() == [("Toy 2", 0), ("Toy 3", 1), ("Toy 1", 2)]
            end))
        @testset "$name" begin
            sa_vs_block() do c, u
                f(c, sa_toys!()...)
            end
        end
    end
    @testset "test_insufficient_permission" begin
        sa_vs_block() do c, u
            a, _, _ = sa_toys!()
            sa_vs_demote!(u, (SAV.SaSnippet, "view_sasnippet"))
            r = post(c, url(a) * "?position=1")
            @test r.status == 302 && Juango.getheader(r, "Location") == reverse_url("cmsadmin:home")
            @test sa_order() == [("Toy 1", 0), ("Toy 2", 1), ("Toy 3", 2)]
            # (change isn't enough for a draft-state model)
            Juango.add!(u.user_permissions, sn_perm(SAV.SaSnippet, "change_sasnippet")); reload_user(u)
            r = post(c, url(a) * "?position=1")
            @test r.status == 302 && sa_order() == [("Toy 1", 0), ("Toy 2", 1), ("Toy 3", 2)]
        end
    end
    @testset "test_minimal_permission" begin
        sa_vs_block() do c, u
            a, _, _ = sa_toys!()
            sa_vs_demote!(u, (SAV.SaSnippet, "publish_sasnippet"))
            @test post(c, url(a) * "?position=1").status == 200
            @test sa_order() == [("Toy 2", 0), ("Toy 1", 1), ("Toy 3", 2)]
        end
    end
end

# --- test_permissions.py ---------------------------------------------------------------------------------------------

@testset "test_permissions.py" begin
    for (cls, perm, index_add, add_ok, edit_ok, delete_ok) in (("TestAddOnlyPermissions", "add_advert", true, true, false, false),
                                                               ("TestEditOnlyPermissions", "change_advert", false, false, true, false),
                                                               ("TestDeleteOnlyPermissions", "delete_advert", false, false, false, true))
        @testset "$cls" begin
            sn_block(; fixture = true) do
                u = cms_user("cmstest-" * perm; access_admin = true)
                Juango.add!(u.user_permissions, sn_perm(CT.Advert, perm))
                c = Client(); force_login!(c, reload_user(u))
                home = reverse_url("cmsadmin:home")
                # test_get_index
                r = get(c, sn_rev("wagtailsnippets_tests_advert:list"))
                @test r.status == 200 && "cms/admin/snippets/index.html" in r.templates
                @test occursin("Add advert", sa_vs_html(r)) == index_add
                # test_get_add
                r = get(c, sn_rev("wagtailsnippets_tests_advert:add"))
                if add_ok
                    @test r.status == 200 && "cms/admin/snippets/create.html" in r.templates && r.context["header_icon"] == "snippet"
                else
                    @test sn_redirects(r, home)
                end
                # test_get_edit
                r = get(c, sn_rev("wagtailsnippets_tests_advert:edit"; pk = 1))
                edit_ok ? (@test r.status == 200 && "cms/admin/snippets/edit.html" in r.templates && r.context["header_icon"] == "snippet") :
                          (@test sn_redirects(r, home))
                # test_get_delete
                r = get(c, sn_rev("wagtailsnippets_tests_advert:delete"; pk = 1))
                delete_ok ? (@test r.status == 200 && "cms/admin/generic/confirm_delete.html" in r.templates && r.context["header_icon"] == "snippet") :
                            (@test sn_redirects(r, home))
            end
        end
    end
end

# --- the action menu hooks (test_create_view.py, test_edit_view.py) --------------------------------------------------------

@testset "TestSnippetCreateView and TestSnippetEditView: the action menu hooks" begin
    test_item() = ActionMenuItem("Test", "test"; icon_name = "check", classname = "custom-class", order = 0, is_shown = ctx -> true)
    expected = "<button type=\"submit\" name=\"test\" value=\"Test\" class=\"button custom-class\"><svg class=\"icon icon-check icon\" aria-hidden=\"true\"><use href=\"#icon-check\"></use></svg>Test</button>"
    sn_block(; fixture = true) do
        c, _ = sn_login()
        for (view, url) in (("create", sn_rev("wagtailsnippets_tests_advert:add")), ("edit", sn_rev("wagtailsnippets_tests_advert:edit"; pk = 1)))
            @testset "test_register_snippet_action_menu_item ($view)" begin
                r = with_hook(() -> get(c, url), "register_snippet_action_menu_item", model -> test_item())
                @test r.status == 200 && occursin(expected, sa_vs_html(r))
            end
            @testset "test_register_snippet_action_menu_item_as_none ($view)" begin
                @test with_hook(() -> get(c, url), "register_snippet_action_menu_item", model -> nothing).status == 200
            end
            @testset "test_construct_snippet_action_menu ($view)" begin
                seen = Any[]
                replace_items = (items, req, ctx) -> begin
                    push!(seen, (ctx["view"], ctx["model"], req isa Juango.Request))
                    empty!(items)
                    push!(items, ActionMenuItem("Test", "test"; icon_name = "check", classname = "custom-class", order = 0,
                                                js = ["js/some-default-item.js"], css = ["css/some-default-item.css"]))
                end
                r = with_hook(() -> get(c, url), "construct_snippet_action_menu", replace_items)
                html = sa_vs_html(r)
                @test seen == [(view, CT.Advert, true)]
                @test occursin(expected, html)
                # (the save button is replaced)
                @test !occursin(r"<button type=\"submit\" class=\"button\">Save</button>", html)
                @test occursin("<script src=\"/static/js/some-default-item.js\"></script>", html)
                @test occursin("<link rel=\"stylesheet\" href=\"/static/css/some-default-item.css\">", html)
            end
        end
    end
end

# --- form pages: the precompile workload (forms/builder.jl) ---------------------------------------------------------------

@testset "the forms' precompile workload" begin
    @test JuangoCMS.cms_forms_precompile_workload() === nothing
end
