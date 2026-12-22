# What the snippets' test files share (cms_snippets*.jl): Wagtail's snippet test models (wagtail/test/snippets/models.py
# and the snippet models of wagtail/test/testapp/models.py, under the app labels "snippetstests" and "cmstests"),
# registered as Wagtail's test app registers them (wagtail/test/testapp/wagtail_hooks.py: the viewsets of
# FullFeaturedSnippet, DraftStateModel, RevisableModel ...), their tables, the extra fixture rows of Wagtail's
# test.json, and the helpers (all named sn_: test files share one process). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module SnTests
using Juango, JuangoCMS
import ..CmsTests

# --- wagtail/test/snippets/models.py (app "snippetstests") -----------------------------------------------------------
@model struct AlphaSnippet
    text = CharField(max_length = 255)
    Meta(app_label = "snippetstests", table = "snippetstests_alphasnippet")
end
@model struct ZuluSnippet
    text = CharField(max_length = 255)
    Meta(app_label = "snippetstests", table = "snippetstests_zulusnippet")
end
@model struct RegisterFunction
    Meta(app_label = "snippetstests", table = "snippetstests_registerfunction")
end
@model struct RegisterDecorator
    Meta(app_label = "snippetstests", table = "snippetstests_registerdecorator")
end
"(Wagtail's index.Indexed with SearchField and AutocompleteField: here the viewset's `search_fields`)"
@model struct SearchableSnippet
    text = CharField(max_length = 255)
    Meta(app_label = "snippetstests", table = "snippetstests_searchablesnippet")
end
@model struct StandardSnippet
    text = CharField(max_length = 255)
    Meta(app_label = "snippetstests", table = "snippetstests_standardsnippet")
end
@model struct FileUploadSnippet
    file = FileField(upload_to = "snippets")
    Meta(app_label = "snippetstests", table = "snippetstests_fileuploadsnippet")
end
@model struct StandardSnippetWithCustomPrimaryKey
    snippet_id = CharField(max_length = 255, primary_key = true)
    text = CharField(max_length = 255)
    Meta(app_label = "snippetstests", table = "snippetstests_standardsnippetwithcustomprimarykey")
end
for T in (AlphaSnippet, ZuluSnippet, SearchableSnippet, StandardSnippet)
    @eval Base.show(io::IO, s::$T) = print(io, s.text)
end

# --- the snippets of wagtail/test/testapp/models.py (app "cmstests", Wagtail's "tests") -------------------------------
@model struct AdvertWithCustomPrimaryKey
    advert_id = CharField(max_length = 255, primary_key = true)
    url = URLField(null = true, blank = true)
    text = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_advertwithcustomprimarykey")
end
@model struct AdvertWithCustomUUIDPrimaryKey
    url = URLField(null = true, blank = true)
    text = CharField(max_length = 255)
    page = ForeignKey(Page; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_advertwithcustomuuidprimarykey", pk = :uuid)
end
@model struct AdvertWithTabbedInterface
    url = URLField(null = true, blank = true)
    text = CharField(max_length = 255)
    something_else = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_advertwithtabbedinterface", ordering = ["text"])
end
JuangoCMS.model_panels(::Type{AdvertWithTabbedInterface}) =
    TabbedInterface([ObjectList([FieldPanel(:url), FieldPanel(:text)]; heading = "Advert"),
                     ObjectList([FieldPanel(:something_else)]; heading = "Other", help_text = "Other panels help text")];
                    help_text = "Top-level help text")
JuangoCMS.model_panels(::Type{AdvertWithCustomPrimaryKey}) = Any[:url, :text]
JuangoCMS.model_panels(::Type{AdvertWithCustomUUIDPrimaryKey}) = Any[:url, :text, :page]

# Models with RevisionMixin
@model struct RevisableModel <: RevisionMixin
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_revisablemodel")
end
@model struct RevisableChildModel <: RevisableModel
    secret_text = TextField(blank = true, default = "")
    Meta(app_label = "cmstests", table = "cmstests_revisablechildmodel")
end
@model struct RevisableGrandChildModel <: RevisableChildModel
    Meta(app_label = "cmstests", table = "cmstests_revisablegrandchildmodel")
end
# Models with DraftStateMixin (Wagtail's DraftStateModel is lockable too)
@model struct DraftStateModel <: LockableDraftStateMixin
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_draftstatemodel")
end
@model struct DraftStateCustomPrimaryKeyModel <: DraftStateMixin
    custom_id = CharField(max_length = 255, primary_key = true)
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_draftstatecustomprimarykeymodel")
end
JuangoCMS.model_panels(::Type{DraftStateCustomPrimaryKeyModel}) = Any[FieldPanel(:text), FieldPanel(:first_published_at), PublishingPanel()]
# Models with PreviewableMixin
@model struct PreviewableModel
    text = TextField()
    categories = ParentalManyToManyField(CmsTests.EventCategory; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_previewablemodel")
end
@model struct MultiPreviewModesModel <: RevisionMixin
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_multipreviewmodesmodel")
end
@model struct NonPreviewableModel <: RevisionMixin
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_nonpreviewablemodel")
end
# Models with LockableMixin
@model struct LockableModel <: LockableMixin
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_lockablemodel")
end
# Snippet with all mixins enabled (but TranslatableMixin: JuangoCMS has none; WorkflowMixin is `is_workflow_model` below)
@model struct FullFeaturedSnippet <: LockableDraftStateMixin
    text = TextField()
    country_code = CharField(max_length = 2, choices = ["ID" => "Indonesia", "PH" => "Philippines", "UK" => "United Kingdom"],
                             default = "UK", blank = true)
    some_date = DateField(auto_now = true)
    some_number = IntegerField(default = 0, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_fullfeaturedsnippet", verbose_name = "full-featured snippet",
         verbose_name_plural = "full-featured snippets")
end
JuangoCMS.model_panels(::Type{FullFeaturedSnippet}) = Any[:text, :country_code, :some_number]
modulo_two(s::FullFeaturedSnippet) = s.pk % 2
tristate(s::FullFeaturedSnippet) = (nothing, true, false)[s.pk % 3 + 1]
@model struct RevisableCluster <: RevisionMixin
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_revisablecluster")
end
@model struct RevisableClusterChild
    parent = ParentalKey(RevisableCluster; related_name = :children, on_delete = :CASCADE)
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_revisableclusterchild")
end
JuangoCMS.model_panels(::Type{RevisableCluster}) = Any[:text, :children]
JuangoCMS.model_panels(::Type{RevisableClusterChild}) = Any[:text]
@model struct SnippetChooserModel
    advert = ForeignKey(CmsTests.Advert; help_text = "help text", on_delete = :CASCADE, related_name = "+")
    full_featured = ForeignKey(FullFeaturedSnippet; on_delete = :CASCADE, null = true, blank = true, verbose_name = "Chosen snippet",
                               related_name = "+")
    Meta(app_label = "cmstests", table = "cmstests_snippetchoosermodel")
end
JuangoCMS.model_panels(::Type{SnippetChooserModel}) = Any[FieldPanel(:advert), FieldPanel(:full_featured)]
@model struct SnippetChooserModelWithCustomPrimaryKey
    advertwithcustomprimarykey = ForeignKey(AdvertWithCustomPrimaryKey; help_text = "help text", on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_snippetchoosermodelwithcustomprimarykey")
end
JuangoCMS.model_panels(::Type{SnippetChooserModelWithCustomPrimaryKey}) = Any[FieldPanel(:advertwithcustomprimarykey)]

for T in (AdvertWithCustomPrimaryKey, AdvertWithCustomUUIDPrimaryKey, AdvertWithTabbedInterface, RevisableModel, DraftStateModel,
          DraftStateCustomPrimaryKeyModel, PreviewableModel, MultiPreviewModesModel, NonPreviewableModel, LockableModel, FullFeaturedSnippet,
          RevisableCluster, RevisableClusterChild)
    @eval Base.show(io::IO, s::$T) = print(io, s.text)
end

# previews (Wagtail's PreviewableMixin methods)
JuangoCMS.is_previewable_model(::Type{AdvertWithCustomUUIDPrimaryKey}) = true
JuangoCMS.is_previewable_model(::Type{PreviewableModel}) = true
JuangoCMS.is_previewable_model(::Type{MultiPreviewModesModel}) = true
JuangoCMS.is_previewable_model(::Type{NonPreviewableModel}) = true
JuangoCMS.is_previewable_model(::Type{FullFeaturedSnippet}) = true
# (Wagtail's WorkflowMixin)
JuangoCMS.is_workflow_model(::Type{FullFeaturedSnippet}) = true
JuangoCMS.preview_template(::Union{AdvertWithCustomUUIDPrimaryKey,PreviewableModel,FullFeaturedSnippet}, req, mode) = "tests/previewable_model.html"
JuangoCMS.preview_modes(::MultiPreviewModesModel) = [("", "Normal"), ("alt#1", "Alternate")]
JuangoCMS.default_preview_mode(::MultiPreviewModesModel) = "alt#1"
JuangoCMS.preview_template(::MultiPreviewModesModel, req, mode) = mode == "alt#1" ? "tests/previewable_model_alt.html" : "tests/previewable_model.html"
JuangoCMS.preview_modes(::NonPreviewableModel) = Tuple{String,String}[]

"Wagtail's FullFeaturedPermissionPolicy: a ModelPermissionPolicy that refuses users with \"[FORBIDDEN]\" in their name."
struct FullFeaturedPermissionPolicy <: JuangoCMS.PermissionPolicy
    base::ModelPermissionPolicy
end
JuangoCMS.user_has_permission(p::FullFeaturedPermissionPolicy, user, action) =
    !(Juango.is_authenticated(user) && occursin("[FORBIDDEN]", Juango.get_full_name(user))) && user_has_permission(p.base, user, action)
end # module SnTests

const ST = SnTests
const SN_MODELS = Any[ST.AlphaSnippet, ST.ZuluSnippet, ST.RegisterFunction, ST.RegisterDecorator, ST.SearchableSnippet, ST.StandardSnippet,
                      ST.FileUploadSnippet, ST.StandardSnippetWithCustomPrimaryKey, ST.AdvertWithCustomPrimaryKey,
                      ST.AdvertWithCustomUUIDPrimaryKey, ST.AdvertWithTabbedInterface, ST.RevisableModel, ST.RevisableChildModel,
                      ST.RevisableGrandChildModel, ST.DraftStateModel, ST.DraftStateCustomPrimaryKeyModel, ST.PreviewableModel,
                      Juango.through(ST.PreviewableModel, :categories), ST.MultiPreviewModesModel, ST.NonPreviewableModel, ST.LockableModel,
                      ST.FullFeaturedSnippet, ST.RevisableCluster, ST.RevisableClusterChild, ST.SnippetChooserModel,
                      ST.SnippetChooserModelWithCustomPrimaryKey]

redirect_stdout(devnull) do
    Juango.sync_models!(SN_MODELS); append!(PORT_MODELS, SN_MODELS)
end

# --- the registrations (Wagtail's register_snippet calls and wagtail_hooks.py viewsets) ------------------------------------
register_snippet(CT.Advert)
register_snippet(ST.AdvertWithCustomPrimaryKey)
register_snippet(ST.AdvertWithCustomUUIDPrimaryKey)
register_snippet(ST.AdvertWithTabbedInterface)
register_snippet(ST.RegisterFunction)
register_snippet(ST.RegisterDecorator)
register_snippet(ST.SearchableSnippet; search_fields = [:text])
register_snippet(ST.StandardSnippet)
register_snippet(ST.FileUploadSnippet)
register_snippet(ST.StandardSnippetWithCustomPrimaryKey)
register_snippet(ST.DraftStateCustomPrimaryKeyModel)
register_snippet(ST.PreviewableModel)
register_snippet(ST.MultiPreviewModesModel)
register_snippet(ST.NonPreviewableModel)
register_snippet(ST.LockableModel)
register_snippet(ST.RevisableCluster)
# (TestSnippetOrdering's setUp: registered once here, a second registration is an error)
register_snippet(ST.ZuluSnippet)
register_snippet(ST.AlphaSnippet)
# FullFeaturedSnippetViewSet (without its filterset, list_export and custom index template: cms_viewset_features.jl's SaSnippet has them)
register_snippet(SnippetViewSet(ST.FullFeaturedSnippet; icon = "cog", name = "some_namespace", url_prefix = "deep/within/the/admin",
                                chooser_name = "my_chooser_namespace", chooser_url_prefix = "choose/wisely", list_per_page = 5,
                                chooser_per_page = 15,
                                list_display = Any["text", "country_code", "custom FOO column" => s -> "Foo $(s.country_code)", :_updated_at,
                                                   "Modulo two" => ST.modulo_two, "Tristate" => ST.tristate],
                                ordering = ["text", "-_updated_at", "-pk"], add_to_admin_menu = true,
                                menu_label = "Full-Featured MenuItem", menu_name = "fullfeatured", menu_order = 999999,
                                inspect_view_enabled = true, permission_policy = ST.FullFeaturedPermissionPolicy(ModelPermissionPolicy(ST.FullFeaturedSnippet)),
                                queryset = req -> exclude(objects(ST.FullFeaturedSnippet); text__contains = "[HIDDEN]")))
# DraftStateModelViewSet (its own menu item: Wagtail's is in the settings menu)
register_snippet(SnippetViewSet(ST.DraftStateModel; list_filter = ["text", "first_published_at"], search_fields = [:text],
                                add_to_admin_menu = true, menu_label = "Publishables", menu_order = -999999,
                                panels = Any[FieldPanel(:text), PublishingPanel()]))
# RevisableViewSetGroup's viewsets (each on its own here: viewset groups are tested in cms_viewset_features.jl)
register_snippet(SnippetViewSet(ST.RevisableModel))
register_snippet(SnippetViewSet(ST.RevisableChildModel;
                                edit_handler = TabbedInterface([ObjectList([FieldPanel(:text)]; heading = "Main"),
                                                                ObjectList([FieldPanel(:secret_text; permission = "superuser")]; heading = "Other", help_text = "Other panels help text")];
                                                               help_text = "Top-level help text")))
register_snippet(SnippetViewSet(ST.SnippetChooserModel; list_display = Any["__str__", "full_featured__text", "full_featured__country_code",
                                                                           "full_featured__latest_revision__created_at"]))

Juango.update_permissions!(SN_MODELS)
create_snippet_permissions!()
push!(AFTER_DB_RESET, create_snippet_permissions!)      # (after db.jl's flush)

# --- helpers --------------------------------------------------------------------------------------------------------------

"Wagtail's test.json rows of the snippet models (the cms fixture has the Advert)."
function sn_fixture!()
    create(ST.AdvertWithTabbedInterface; id = 1, text = "test_advert", url = "http://www.example.com", something_else = "Model with tabbed interface")
    create(ST.AdvertWithCustomPrimaryKey; advert_id = "advert/01", text = "test_advert", url = "http://www.example.com")
    create(ST.AdvertWithCustomUUIDPrimaryKey; id = Juango.UUID("2dbe9aa7-1f4a-428a-8cca-b929ee5bff5b"), text = "test_advert", url = "http://www.example.com")
    nothing
end
"A block of Wagtail's snippet TestCase: `fixture` loads test.json (the cms fixture and the snippets' rows)."
function sn_block(f; fixture::Bool = false, kw...)
    cms_block(; fixture = fixture, kw...) do
        foreach(get_for_model, SN_MODELS)
        # (the snippet models' permissions, as migrate makes them: another test file's flush in this process can drop them)
        # (both only add the missing ones)
        Juango.update_permissions!(SN_MODELS)
        create_snippet_permissions!()
        fixture && sn_fixture!()
        f()
    end
end
"Wagtail's `self.login()`: a client with a superuser."
sn_login() = (c = Client(); u = cms_login(c); (c, u))
"A snippet view's URL: `sn_url(Model, \"edit\", obj)` (Wagtail's `reverse(Model.snippet_viewset.get_url_name(...))`)."
sn_url(@nospecialize(T), view; kw...) = viewset_url(snippet_viewset(T), view; kw...)
sn_url(@nospecialize(T), view, @nospecialize(obj); kw...) = viewset_url(snippet_viewset(T), view, obj; kw...)
"A URL by Wagtail's name: `sn_rev(\"wagtailsnippets_tests_advert:list\")` is cmsadmin's (tests is cmstests)."
sn_rev(name; kw...) = reverse_url("cmsadmin:" * replace(name, "_tests_" => "_cmstests_"); kw...)
"Django's assertRedirects(..., fetch_redirect_response=False)."
sn_redirects(r, url; status = 302) = r.status == status && Juango.getheader(r, "Location") == url
"A permission by codename (`access_admin`, or a model's `change_advert`)."
sn_perm(code) = get(objects(Juango.Permission); codename = code)
sn_perm(@nospecialize(T), code) = get(objects(Juango.Permission); content_type = get_for_model(T), codename = code)
"Wagtail's `user.is_superuser = False` and `user_permissions.add(access_admin, ...)`."
function sn_demote!(u, perms...)
    u.is_superuser = false
    save!(u)
    Juango.add!(u.user_permissions, sn_perm("access_admin"))
    for p in perms
        Juango.add!(u.user_permissions, p isa AbstractString ? sn_perm(p) : sn_perm(p...))
    end
    reload_user(u)
end
sn_html(r) = text(r)
sn_json(r) = Juango.JSON.parse(text(r))
sn_reload(o) = get(objects(typeof(o)); pk = o.pk)
"An object's revisions, newest first (Wagtail's `obj.revisions`)."
sn_revisions(o) = order_by(object_revisions(o), "-created_at", "-id")
"Juango's quote of a key (Wagtail's `quote(pk)`)."
sn_quote(o) = Juango.Admin.admin_pk(o)

const SN_JSON = Dict("Accept" => "application/json")
"Whether `t` is within the request that ran from `t0` to `t1` (Wagtail's freeze_time; databases round to the second)."
sn_during(t, t0, t1) = t !== nothing && t0 - Dates.Second(1) <= t <= t1 + Dates.Second(1)
"A response's JSON content type (Django's `response[\"Content-Type\"] == \"application/json\"`)."
sn_is_json(r) = startswith(something(Juango.getheader(r, "Content-Type"), ""), "application/json")
"Count a signal's sends during `f()`: `(sender, instance)` pairs (Wagtail's mock handler)."
function sn_signal_calls(f, sig)
    calls = Any[]
    rec = (sender; kw...) -> (push!(calls, (sender, get(kw, :instance, nothing))); nothing)
    Juango.connect!(sig, rec)
    try
        f()
    finally
        Juango.disconnect!(sig, rec)
    end
    calls
end

const SN_SETUP_DONE = true
