# What the translation test files share (cms_locales.jl, cms_translations*.jl): Wagtail's i18n test models
# (wagtail/test/i18n/models.py, under the app label "i18n"), the translatable snippet of wagtail/test/snippets/models.py,
# their tables, and the helpers (all named tr_: test files share one process). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module TrTests
using Juango, JuangoCMS

# --- wagtail/test/i18n/models.py -------------------------------------------------------------------------------------
@model struct TestPage <: Page
    Meta(app_label = "i18n", table = "i18n_testpage")
end
@model struct TestModel <: TranslatableMixin
    title = CharField(max_length = 255)
    Meta(app_label = "i18n", table = "i18n_testmodel")
end
@model struct InheritedTestModel <: TestModel
    Meta(app_label = "i18n", table = "i18n_inheritedtestmodel", unique_together = [])
end
# (TranslatableMixin and Orderable: one supertype, so the translatable fields are declared here, as the mixin's)
@model struct TestChildObject <: Orderable
    translation_key = Juango.UUIDField(default = Juango.uuid4, editable = false)
    locale = ForeignKey(Locale; on_delete = :PROTECT, related_name = Symbol("+"), editable = false)
    page = ParentalKey(TestPage; related_name = :test_childobjects, on_delete = :CASCADE)
    field = TextField()
    Meta(app_label = "i18n", table = "i18n_testchildobject", unique_together = [(:translation_key, :locale)])
end
@model struct TestNonParentalChildObject <: Orderable
    translation_key = Juango.UUIDField(default = Juango.uuid4, editable = false)
    locale = ForeignKey(Locale; on_delete = :PROTECT, related_name = Symbol("+"), editable = false)
    page = ForeignKey(TestPage; related_name = :test_nonparentalchildobjects, on_delete = :CASCADE)
    field = TextField()
    Meta(app_label = "i18n", table = "i18n_testnonparentalchildobject", unique_together = [(:translation_key, :locale)])
end
@model struct ClusterableTestModel <: TranslatableMixin
    title = CharField(max_length = 255)
    Meta(app_label = "i18n", table = "i18n_clusterabletestmodel")
end
@model struct ClusterableTestModelChild <: Orderable
    parent = ParentalKey(ClusterableTestModel; related_name = :children, on_delete = :CASCADE)
    field = TextField()
    Meta(app_label = "i18n", table = "i18n_clusterabletestmodelchild")
end
@model struct ClusterableTestModelTranslatableChild <: Orderable
    translation_key = Juango.UUIDField(default = Juango.uuid4, editable = false)
    locale = ForeignKey(Locale; on_delete = :PROTECT, related_name = Symbol("+"), editable = false)
    parent = ParentalKey(ClusterableTestModel; related_name = :translatable_children, on_delete = :CASCADE)
    field = TextField()
    Meta(app_label = "i18n", table = "i18n_clusterabletestmodeltranslatablechild", unique_together = [(:translation_key, :locale)])
end

# --- wagtail/test/snippets/models.py: TranslatableSnippet --------------------------------------------------------------
@model struct TranslatableSnippet <: TranslatableMixin
    text = CharField(max_length = 255)
    Meta(app_label = "snippetstests", table = "snippetstests_translatablesnippet", verbose_name = "translatable snippet")
end
JuangoCMS.model_panels(::Type{TranslatableSnippet}) = Any[:text]
end # module TrTests

const TR = TrTests
const TR_MODELS = Any[TR.TestPage, TR.TestModel, TR.InheritedTestModel, TR.TestChildObject, TR.TestNonParentalChildObject,
                      TR.ClusterableTestModel, TR.ClusterableTestModelChild, TR.ClusterableTestModelTranslatableChild,
                      TR.TranslatableSnippet]
redirect_stdout(devnull) do
    Juango.sync_models!(TR_MODELS); append!(PORT_MODELS, TR_MODELS)
end
push!(CMS_EXTRA_TYPES, TR.TestPage)
# (simple translation's permission table, for the submit_translation permission)
redirect_stdout(devnull) do
    Juango.sync_models!(Any[SimpleTranslation]); push!(PORT_MODELS, SimpleTranslation)
end
Juango.update_permissions!(Any[TR.TranslatableSnippet])
override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmslocales", "cmssimpletranslation"])) do
    redirect_stdout(devnull) do
        call_command("migrate", "cmssimpletranslation", "--fake")
    end
    Juango.update_permissions!(Any[SimpleTranslation])     # (the app's model counts while it's installed)
end
"submit_translation again, after db.jl's flush (made only while cmssimpletranslation is installed)."
tr_submit_permission!() = override_settings(() -> redirect_stdout(() -> Juango.update_permissions!(Any[SimpleTranslation]), devnull);
                                            INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmslocales", "cmssimpletranslation"]))
push!(AFTER_DB_RESET, tr_submit_permission!)
register_snippet(TR.TranslatableSnippet)

"Wagtail's test settings for translations: LANGUAGES (Juango's), WAGTAIL_CONTENT_LANGUAGES English and French."
const TR_SETTINGS = (; WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")])

"A block of Wagtail's i18n tests: `cms_block` with its test settings (`WAGTAIL_I18N_ENABLED` and others as given)."
tr_block(f; fixture::Bool = true, kw...) = cms_block(f; fixture = fixture, TR_SETTINGS..., kw...)

"Wagtail's `make_test_page`: a TestPage under the root."
tr_make_page(; title = "Test page", kw...) = add_child!(get(objects(Page); id = first(values_list(filter(objects(Page); depth = 1), :id; flat = true))),
                                                       TR.TestPage(; title = title, kw...))

"A locale, made if it isn't there (Wagtail's `Locale.objects.get_or_create`)."
tr_locale(code) = (l = first(filter(objects(Locale); language_code = code)); l === nothing ? create(Locale; language_code = code) : l)

"What the cms migrations make (Wagtail's TestCase without a fixture): the root and home pages and the default site."
function tr_initial_pages()
    en = get(objects(Locale); language_code = "en")      # (the migrations' locale: the pages are in it, whatever LANGUAGE_CODE is)
    root = create(Page; title = "Root", draft_title = "Root", slug = "root", content_type_id = get_for_model(Page).id, path = "0001",
                  depth = 1, numchild = 0, url_path = "/", locale_id = en.id)
    home = add_child!(root, Page(; title = "Welcome to your new JuangoCMS site!", slug = "home", locale_id = en.id))
    create(JuangoCMS.Site; hostname = "localhost", root_page_id = home.id, is_default_site = true)
    JuangoCMS.clear_site_root_paths_cache!()
    nothing
end
"`tr_block` with the locales and simple translation apps installed too."
tr_apps_block(f; kw...) = tr_block(; kw...) do
    override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmslocales", "cmssimpletranslation"])) do
        f()
    end
end

"Django's assertRedirects(..., fetch_redirect_response=False)."
tr_redirects(r, url) = r.status == 302 && Juango.getheader(r, "Location") == url

const TR_SETUP_DONE = true
