# Custom admin views as viewsets and a chooser for any model (#551), with Wagtail's tests ported
# (wagtail/admin/tests/viewsets/test_base_viewset.py, test_chooser_viewset.py, on the viewsets of wagtail.test.testapp:
# CalendarViewSet, GreetingsViewSet, MiscellaneousViewSetGroup, SubmenuHookGreetingsViewSet, PlayViewSet/OperaViewSet,
# AnimatedAdvertChooserViewSet and AdvertChooserViewSet).
# julia --project=test lib/JuangoCMS/test/cms_admin_viewsets.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsAdminViewSetsTests
using Juango, JuangoCMS, Dates
@model struct AvAdvert
    url = URLField(null = true, blank = true)
    text = CharField(max_length = 255)
    animated = BooleanField(default = false)
    Meta(app_label = "cmstests", table = "cmstests_avadvert")
end
Base.show(io::IO, a::AvAdvert) = print(io, a.text)
@model struct AvHolder
    advert = ForeignKey(AvAdvert; null = true, blank = true, on_delete = :SET_NULL)
    Meta(app_label = "cmstests", table = "cmstests_avholder")
end

# (CalendarViewSet: views of its own, the menu order 9999)
calendar_index(req) = HttpResponse("<h1>$(year(now())) calendar</h1>")
calendar_month(req) = HttpResponse("<h1>$(year(now()))/$(month(now())) calendar</h1>")
const CALENDAR = AdminViewSet("calendar"; menu_label = "The Calendar", icon = "date", menu_order = 9999,
                              urlpatterns = [Juango.path("", calendar_index; name = "index"), Juango.path("month/", calendar_month; name = "month")])
greeting(title) = req -> HttpResponse("<h1>$title</h1><p>Welcome to this greetings page, $(req.user.first_name) $(req.user.last_name)!</p>")
const GREETINGS = AdminViewSet("greetings"; menu_label = "The Greetings", icon = "user", url_namespace = "greetings", url_prefix = "greetingz",
                               urlpatterns = vs -> [Juango.path("", greeting("Greetings"); name = "index")])
const MISC_GROUP = ViewSetGroup([CALENDAR, GREETINGS]; menu_label = "Miscellaneous", submenu_hook = "register_submenu_greetings",
                                add_to_admin_menu = false, add_to_settings_menu = true)
const SUBMENU_GREETINGS = AdminViewSet("submenu_hook_greetings"; menu_label = "Submenu Hook Greetings", icon = "user",
                                       url_prefix = "submenu_hook_greetingz", menu_hook = "register_submenu_greetings",
                                       urlpatterns = [Juango.path("", greeting("Submenu Hook Greetings"); name = "index")])
planner_item(req) = MenuItem("Submenu Hook Planner", "/admin/planner/"; name = "submenu-hook-planner")

# (PlayViewSet and OperaViewSet: a viewset type's views changed by a method for a type of its own)
abstract type AbstractPlayViewSet <: BaseAdminViewSet end
struct AvPlayViewSet <: AbstractPlayViewSet
    name::String
end
struct AvOperaViewSet <: AbstractPlayViewSet
    name::String
end
hero(::AbstractPlayViewSet) = "Romeo"
heroine(::AbstractPlayViewSet) = "Juliet"
hero(::AvOperaViewSet) = "Porgy"
heroine(::AvOperaViewSet) = "Bess"
JuangoCMS.get_urlpatterns(vs::AbstractPlayViewSet) = Any[Juango.path("", req -> HttpResponse("$(hero(vs)) and $(heroine(vs))"); name = "index")]

# (AnimatedAdvertChooserViewSet and AdvertChooserViewSet)
const ANIMATED_CHOOSER = ChooserViewSet(AvAdvert; name = "animated_advert_chooser", register_widget = false, url_filter_parameters = ["url"],
                                        preserve_url_parameters = ["multiple", "url"], get_object_list = () -> filter(objects(AvAdvert); animated = true))
const AdvertChooserWidget = widget_class(ANIMATED_CHOOSER)
advert_model_form(; data = nothing, files = nothing) = Juango.ModelForm(AvAdvert; data, fields = [:text, :url])
const ADVERT_CHOOSER = ChooserViewSet(AvAdvert; name = "advert_chooser", creation_form_class = advert_model_form, search_fields = [:text],
                                      per_page = 2, choose_one_text = "Choose an advert", choose_another_text = "Choose another advert")
end # module CmsAdminViewSetsTests
const AV = CmsAdminViewSetsTests

redirect_stdout(devnull) do
    ms = Any[AV.AvAdvert, AV.AvHolder]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
register_hook!(() -> Any[AV.MISC_GROUP, AV.SUBMENU_GREETINGS], "register_admin_viewset")
register_hook!(AV.planner_item, "register_submenu_greetings")
register_hook!(() -> AV.AvOperaViewSet("opera"), "register_admin_viewset")
register_hook!(() -> Any[AV.ANIMATED_CHOOSER, AV.ADVERT_CHOOSER], "register_admin_viewset")
"The CMS tests' URLs, built again so that the register_admin_viewset hooks are called."
const AV_URLCONF = Any[Juango.path("admin/", cms_admin_urls()), image_serve_urls()..., document_serve_urls()..., cms_urls()...]
av_block(f) = cms_block(f; ROOT_URLCONF = AV_URLCONF)
av_json(r) = Juango.JSON.parse(String(copy(r.body)))
av_body(r) = String(copy(r.body))

@testset "cms admin viewsets: TestBaseViewSet" begin
    av_block() do
        c = Client(); u = cms_login(c)
        r = get(c, reverse_url("cmsadmin:home"))
        @test r.status == 200
        # test_menu_items: the Miscellaneous group in the Settings menu, its viewsets' items and the submenu hook's
        req = (q = get(RequestFactory(), "/admin/"); q.user = u; q)
        settings = only(d for d in menu_items_for_request(JuangoCMS.ADMIN_MENU, req) if d["name"] == "settings")
        # (cms_viewset_features.jl adds a Miscellaneous group of its own to the shared menu: this file's is the one with its viewsets)
        misc = only(d for d in settings["children"] if d["name"] == "miscellaneous" && any(x -> x["name"] == "the-greetings", d["children"]))
        @test [(d["name"], d["url"]) for d in misc["children"]] ==
              [("the-greetings", "/admin/greetingz/"), ("submenu-hook-planner", "/admin/planner/"),
               ("submenu-hook-greetings", "/admin/submenu_hook_greetingz/"), ("the-calendar", "/admin/calendar/")]
        @test !any(d -> d["name"] == "the-calendar", menu_items_for_request(JuangoCMS.ADMIN_MENU, req))   # (none of its own)
        # test_calendar_index_view, test_calendar_month_view
        @test reverse_url("cmsadmin:calendar:index") == "/admin/calendar/"
        @test occursin("$(year(now())) calendar", av_body(get(c, "/admin/calendar/")))
        @test reverse_url("cmsadmin:calendar:month") == "/admin/calendar/month/"
        @test occursin("$(year(now()))/$(month(now())) calendar", av_body(get(c, "/admin/calendar/month/")))
        # test_greetings_view, test_submenu_hook_greetings_view
        u.first_name = "Gordon"; u.last_name = "Freeman"; save!(u)
        @test reverse_url("cmsadmin:greetings:index") == "/admin/greetingz/"
        b = av_body(get(c, "/admin/greetingz/"))
        @test occursin("Greetings", b) && occursin("Welcome to this greetings page, Gordon Freeman!", b)
        @test reverse_url("cmsadmin:submenu_hook_greetings:index") == "/admin/submenu_hook_greetingz/"
        @test occursin("Submenu Hook Greetings", av_body(get(c, "/admin/submenu_hook_greetingz/")))
        # test_method_injection
        r = get(c, reverse_url("cmsadmin:opera:index"))
        @test r.status == 200 && occursin("Porgy and Bess", av_body(r))
        # (the views are the editor's: a user who isn't logged in goes to the login page)
        @test get(Client(), "/admin/calendar/").status == 302
        # (registering twice adds nothing; a viewset without a name is an error)
        n = length(JuangoCMS.VIEWSET_PATTERNS)
        register_admin_viewset!(AV.CALENDAR); JuangoCMS.register_hook_admin_viewsets!()
        @test length(JuangoCMS.VIEWSET_PATTERNS) == n
        @test_throws Juango.ImproperlyConfigured AdminViewSet("")
        @test_throws Juango.ImproperlyConfigured JuangoCMS.viewset_name(AV.AvPlayViewSet(""))
        # (an AdminViewSet in the main menu, with its first view's URL)
        vs = register_admin_viewset!(AdminViewSet("av_reports"; add_to_admin_menu = true, icon = "site",
                                                  urlpatterns = [Juango.path("", req -> HttpResponse("ok"); name = "index")]))
        d = only(x for x in menu_items_for_request(JuangoCMS.ADMIN_MENU, req) if x["name"] == "av-reports")
        @test d["label"] == "Av Reports" && d["url"] == "/admin/av_reports/" && d["icon_name"] == "site"
    end
end

@testset "cms admin viewsets: TestChooserViewSetWithFilteredObjects" begin
    av_block() do
        c = Client(); cms_login(c)
        create(AV.AvAdvert; text = "Head On, apply directly to the forehead")
        create(AV.AvAdvert; url = "https://quiznos.com", text = "We like the subs", animated = true)
        # test_get
        html = av_json(get(c, "/admin/animated_advert_chooser/"))["html"]
        @test occursin("We like the subs", html) && !occursin("Head On, apply directly to the forehead", html)
        @test av_json(get(c, "/admin/animated_advert_chooser/"))["step"] == "choose"
        # test_filter_by_url
        @test occursin("We like the subs", av_json(get(c, "/admin/animated_advert_chooser/"; query_params = Dict("url" => "https://quiznos.com")))["html"])
        html = av_json(get(c, "/admin/animated_advert_chooser/"; query_params = Dict("url" => "https://subway.com")))["html"]
        @test !occursin("We like the subs", html)
        # (the url parameter is kept on the links: Wagtail's preserve_url_parameters)
        html = av_json(get(c, "/admin/animated_advert_chooser/"; query_params = Dict("url" => "https://quiznos.com")))["html"]
        @test occursin(r"/admin/animated_advert_chooser/chosen/\d+/\?url=https%3A(%2F%2F|//)quiznos\.com", html)
        # test_adapt_widget_with_linked_fields
        w = AV.AdvertChooserWidget(; linked_fields = Dict("url" => "#id_cool_url"))
        h = string(Juango.render(w, "advert", nothing))
        @test occursin("<input type=\"hidden\" name=\"advert\" id=\"advert\" value=\"\">", h) && occursin("Choose", h)
        @test occursin("data-chooser-url=\"/admin/animated_advert_chooser/\"", h)
        @test occursin("data-linked-fields=\"{&quot;url&quot;:&quot;#id_cool_url&quot;}\"", h)
        # (the chosen and chosen-multiple steps)
        a = get(objects(AV.AvAdvert); text = "We like the subs")
        d = av_json(get(c, "/admin/animated_advert_chooser/chosen/$(a.id)/"))
        @test d["step"] == "chosen" && d["result"]["id"] == string(a.id) && d["result"]["title"] == "We like the subs"
        @test av_json(get(c, "/admin/animated_advert_chooser/chosen/$(a.id)/"; query_params = Dict("multiple" => "1")))["result"][1]["id"] == string(a.id)
        @test get(c, "/admin/animated_advert_chooser/chosen/999999/").status == 404
        ids = [string(x.id) for x in objects(AV.AvAdvert)]
        d = av_json(get(c, "/admin/animated_advert_chooser/chosen-multiple/?id=$(ids[1])&id=$(ids[2])"))
        @test d["step"] == "chosen" && sort([x["id"] for x in d["result"]]) == sort(ids)
        html = av_json(get(c, "/admin/animated_advert_chooser/"; query_params = Dict("multiple" => "1")))["html"]
        @test occursin("type=\"checkbox\" name=\"id\" value=\"$(a.id)\"", html) && occursin("/admin/animated_advert_chooser/chosen-multiple/?multiple=1", html)
        # (no "Create" tab without a creation form)
        @test !occursin("data-chooser-modal-creation-form", av_json(get(c, "/admin/animated_advert_chooser/"))["html"])
        @test get(c, "/admin/animated_advert_chooser/create/").status == 302             # (PermissionDenied: to the dashboard)
    end
end

@testset "cms admin viewsets: TestChooserViewSetWithDottedStringFormClass, searching and paging" begin
    av_block() do
        c = Client(); cms_login(c)
        # test_chooser_create_view_loads
        r = get(c, "/admin/advert_chooser/create/")
        @test r.status == 200
        d = av_json(r)
        @test d["step"] == "reshow_creation_form" && occursin("data-chooser-modal-creation-form", d["htmlFragment"]) && occursin("name=\"text\"", d["htmlFragment"])
        @test occursin("data-chooser-modal-creation-form", av_json(get(c, "/admin/advert_chooser/"))["html"])
        # (a valid form makes the object and chooses it; an invalid one is shown again)
        d = av_json(post(c, "/admin/advert_chooser/create/", Dict("text" => "Made in the chooser", "url" => "")))
        @test d["step"] == "chosen" && d["result"]["title"] == "Made in the chooser" && exists(filter(objects(AV.AvAdvert); text = "Made in the chooser"))
        @test av_json(post(c, "/admin/advert_chooser/create/", Dict("text" => "")))["step"] == "reshow_creation_form"
        # (search_fields and per_page)
        for t in ["alpha", "beta", "gamma"]
            create(AV.AvAdvert; text = "Advert $t")
        end
        d = av_json(get(c, "/admin/advert_chooser/"; query_params = Dict("q" => "beta")))
        @test occursin("Advert beta", d["html"]) && !occursin("Advert alpha", d["html"])
        @test occursin("Sorry, there are no matches", av_body(get(c, "/admin/advert_chooser/results/"; query_params = Dict("q" => "zzz"))))
        r = get(c, "/admin/advert_chooser/results/"; query_params = Dict("p" => "2"))
        @test r.status == 200 && occursin("Page 2 of 2", av_body(r))
        @test get(c, "/admin/advert_chooser/results/"; query_params = Dict("p" => "9")).status == 404
        # (creating needs the model's add permission)
        c2 = Client(); force_login!(c2, cms_user("cmstest-editor"; access_admin = true))
        @test get(c2, "/admin/advert_chooser/").status == 200
        @test !occursin("data-chooser-modal-creation-form", av_json(get(c2, "/admin/advert_chooser/"))["html"])
        @test post(c2, "/admin/advert_chooser/create/", Dict("text" => "nope")).status == 302 && !exists(filter(objects(AV.AvAdvert); text = "nope"))
    end
end

@testset "cms admin viewsets: the chooser's widget for foreign keys and its block" begin
    av_block() do
        # (register_widget: ADVERT_CHOOSER's widget is the editor's for a key to the model; ANIMATED_CHOOSER's isn't)
        o = JuangoCMS.form_field_override_for(Juango.getfield_meta(AV.AvHolder, :advert))
        w = o[:widget]()
        @test w isa AdminChooserWidget && w.viewset === AV.ADVERT_CHOOSER
        a = create(AV.AvAdvert; text = "Chosen one")
        h = string(Juango.render(w, "advert", a.id))
        @test occursin("value=\"$(a.id)\"", h) && occursin("Chosen one", h) && occursin("Choose another advert", h)
        @test occursin("Choose an advert", string(Juango.render(w, "advert", nothing)))
        # (ChooserBlock: Wagtail's get_block_class)
        b = get_block_class(AV.ADVERT_CHOOSER)(; required = false)
        @test b isa ChooserBlock && block_option(b, :icon) == "snippet"
        @test to_python(b, a.id) == a && get_prep_value(b, a) == a.id && to_python(b, nothing) === nothing
        @test bulk_to_python(b, Any[a.id, 999999, nothing]) == Any[a, nothing, nothing]
        @test clean(b, nothing) === nothing
        @test_throws ValidationError clean(ChooserBlock(AV.ADVERT_CHOOSER), nothing)
        @test occursin("data-chooser-url=\"/admin/advert_chooser/\"", Juango.render_form(b, a, "body-0-value"))
        sb = StreamBlock([:advert => ChooserBlock(AV.ADVERT_CHOOSER)])
        sv = to_python(sb, [Dict("type" => "advert", "value" => a.id, "id" => "x1")])
        @test sv[1].value == a && get_prep_value(sb, sv)[1]["value"] == a.id
        @test render_basic(b, a) == "Chosen one"
    end
end

# (take the Miscellaneous group out of the Settings menu again: it has no permission policy, so every editor sees it,
#  and a later file in this process checks which Settings items an editor without permissions gets)
let v = get(JuangoCMS.HOOKS, "register_settings_menu_item", nothing)
    v === nothing || filter!(v) do (_, f)
        m = try f(nothing) catch; nothing end
        !(m isa JuangoCMS.SubmenuMenuItem && m.label == "Miscellaneous")
    end
end
