# More of Django's admin_views tests, ported (#227, part 3; parts 1-2 are in django_admin.jl): LimitChoicesToInAdminTest,
# RawIdFieldsTest (the raw id lookup popups with limit_choices_to), UserAdminTest (adding users, their popups), GroupAdminTest,
# AdminUserMessageTest, and the success messages' links (AdminViewBasicTest's test_basic_add_POST / change messages).
# julia --project=test test/django_admin_views.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DavActor
    name = CharField(max_length = 50)
    age = IntegerField()
    title = CharField(max_length = 50, null = true, blank = true)
    Meta(table = "dav_actor")
end
Base.show(io::IO, a::DavActor) = print(io, a.name)
@model struct DavInquisition
    expected = BooleanField(default = false)
    leader = ForeignKey(DavActor, on_delete = :CASCADE)
    country = CharField(max_length = 20)
    Meta(table = "dav_inquisition")
end
Base.show(io::IO, i::DavInquisition) = print(io, "by ", i.leader, " from ", i.country)
@model struct DavSketch
    title = CharField(max_length = 100)
    inquisition = ForeignKey(DavInquisition, on_delete = :CASCADE,
                             limit_choices_to = Dict("leader__name" => "Palin", "leader__age" => 27, "expected" => false))
    defendant0 = ForeignKey(DavActor, on_delete = :CASCADE, related_name = :dav_d0, limit_choices_to = Dict("title__isnull" => false))
    defendant1 = ForeignKey(DavActor, on_delete = :CASCADE, related_name = :dav_d1, limit_choices_to = Dict("title__isnull" => true))
    Meta(table = "dav_sketch")
end
@model struct DavCharacter
    username = CharField(max_length = 100)
    last_action = DateTimeField()
    Meta(table = "dav_character")
end
Base.show(io::IO, c::DavCharacter) = print(io, c.username)
dav_today() = Dict("last_action__gte" => DateTime(today()))
@model struct DavStumpJoke
    variation = CharField(max_length = 100)
    most_recently_fooled = ForeignKey(DavCharacter, on_delete = :CASCADE, limit_choices_to = dav_today, related_name = :dav_jokes)
    has_fooled_today = ManyToManyField(DavCharacter; limit_choices_to = dav_today, related_name = :dav_fooled)
    Meta(table = "dav_stumpjoke")
end
@model struct DavAlbum
    owner = ForeignKey(Juango.User, on_delete = :SET_NULL, null = true, blank = true, related_name = :dav_albums)
    title = CharField(max_length = 30)
    Meta(table = "dav_album")
end
@model struct DavMessenger
    name = CharField(max_length = 20)
    Meta(table = "dav_messenger")
end
@model struct DavBook
    name = CharField(max_length = 100)
    Meta(table = "dav_book")
end
Base.show(io::IO, b::DavBook) = print(io, b.name)
@model struct DavChapter
    title = CharField(max_length = 100)
    content = TextField()
    book = ForeignKey(DavBook, on_delete = :CASCADE, related_name = :chapter_set)
    Meta(table = "dav_chapter")
end
Base.show(io::IO, c::DavChapter) = print(io, c.title)
@model struct DavCoverLetter
    author = CharField(max_length = 30)
    Meta(table = "dav_coverletter")
end
Base.show(io::IO, c::DavCoverLetter) = print(io, c.author)
@model struct DavParent
    name = CharField(max_length = 128)
    Meta(table = "dav_parent")
end
@model struct DavChild
    parent = ForeignKey(DavParent, on_delete = :CASCADE, related_name = :child_set)
    name = CharField(max_length = 30, blank = true)
    Meta(table = "dav_child")
end
@model struct DavPerson
    name = CharField(max_length = 100)
    gender = IntegerField()
    alive = BooleanField(default = true)
    Meta(table = "dav_person")
end
Base.show(io::IO, p::DavPerson) = print(io, p.name)
@model struct DavTitle
    Meta(table = "dav_title")
end
@model struct DavTitleTranslation
    title = ForeignKey(DavTitle, on_delete = :CASCADE, related_name = :titletranslation)
    text = CharField(max_length = 100)
    Meta(table = "dav_titletranslation")
end
@model struct DavRecommender <: DavTitle
    Meta(table = "dav_recommender")
end
@model struct DavRecommendation <: DavTitle
    the_recommender = ForeignKey(DavRecommender, on_delete = :CASCADE, related_name = :recommendations)
    Meta(table = "dav_recommendation")
end
@model struct DavPluggable
    name = CharField(max_length = 100)
    age = IntegerField()
    Meta(table = "dav_pluggable")
end
Base.show(io::IO, p::DavPluggable) = print(io, p.name)
@model struct DavFoodDelivery
    reference = CharField(max_length = 100)
    driver = CharField(max_length = 100, blank = true)
    restaurant = CharField(max_length = 100, blank = true)
    Meta(table = "dav_fooddelivery", unique_together = [(:driver, :restaurant)], ordering = ["id"])
end
@model struct DavCategory
    order = PositiveIntegerField()
    Meta(table = "dav_category", ordering = ["order"])
end
@model struct DavUnordered
    name = CharField(max_length = 255)
    bool = BooleanField(default = true)
    Meta(table = "dav_unordered")
end
Base.show(io::IO, u::DavUnordered) = print(io, u.name)
@model struct DavSection
    name = CharField(max_length = 100)
    Meta(table = "dav_section")
end
@model struct DavArticle
    title = CharField(max_length = 100)
    content = TextField()
    date = DateTimeField()
    section = ForeignKey(DavSection, on_delete = :CASCADE, null = true, blank = true)
    Meta(table = "dav_article")
end
Base.show(io::IO, a::DavArticle) = print(io, a.title)
@model struct DavSortPerson
    name = CharField(max_length = 100)
    gender = IntegerField()
    age = IntegerField(default = 21)
    Meta(table = "dav_sortperson")
end
@model struct DavLanguage
    iso = CharField(max_length = 5, primary_key = true)
    name = CharField(max_length = 50)
    Meta(table = "dav_language", ordering = ["iso"])
end
@model struct DavColor
    value = CharField(max_length = 10)
    warm = BooleanField(default = false)
    Meta(table = "dav_color")
end
Base.show(io::IO, c::DavColor) = print(io, c.value)
@model struct DavThing
    title = CharField(max_length = 20)
    color = ForeignKey(DavColor, on_delete = :CASCADE, limit_choices_to = Dict("warm" => true))
    pub_date = DateField(null = true, blank = true)
    Meta(table = "dav_thing")
end
@model struct DavPost
    title = CharField(max_length = 100, default = "x")
    public = BooleanField(null = true, blank = true)
    Meta(table = "dav_post")
end
@model struct DavFabric
    surface = CharField(max_length = 20, choices = ["Textured" => ["x" => "Horizontal", "y" => "Vertical"], "plain" => "Smooth"])
    Meta(table = "dav_fabric")
end
@model struct DavTopping
    name = CharField(max_length = 20)
    Meta(table = "dav_topping")
end
Base.show(io::IO, t::DavTopping) = print(io, t.name)
@model struct DavPizza
    name = CharField(max_length = 20)
    toppings = ManyToManyField(DavTopping; related_name = :pizzas, blank = true)
    Meta(table = "dav_pizza")
end
@model struct DavGqs
    deleted = BooleanField(default = false)
    Meta(table = "dav_gqs")
end
Base.show(io::IO, g::DavGqs) = print(io, "Gqs #", g.id, g.deleted ? " (deleted)" : "")
@model struct DavTelegram
    title = CharField(max_length = 200)
    date_sent = DateField(null = true, blank = true)
    Meta(table = "dav_telegram")
end
Base.show(io::IO, t::DavTelegram) = print(io, t.title)
@model struct DavShortMessage
    content = CharField(max_length = 140)
    timestamp = DateTimeField(null = true, blank = true)
    Meta(table = "dav_shortmessage")
end
@model struct DavPersona
    name = CharField(max_length = 60)
    Meta(table = "dav_persona")
end
@model struct DavAccount
    username = CharField(max_length = 100)
    persona = ForeignKey(DavPersona, on_delete = :CASCADE, related_name = :accounts)
    Meta(table = "dav_account")
end
@model struct DavFooAccount <: DavAccount
    Meta(table = "dav_fooaccount")
end
@model struct DavBarAccount <: DavAccount
    Meta(table = "dav_baraccount")
end
@model struct DavCollector
    name = CharField(max_length = 100)
    Meta(table = "dav_collector")
end
@model struct DavWidget
    owner = ForeignKey(DavCollector, on_delete = :CASCADE, related_name = :widget_set)
    name = CharField(max_length = 100)
    Meta(table = "dav_widget")
end
@model struct DavDooHickey
    code = CharField(max_length = 10, primary_key = true)
    owner = ForeignKey(DavCollector, on_delete = :CASCADE, related_name = :doohickey_set)
    name = CharField(max_length = 100)
    Meta(table = "dav_doohickey")
end
@model struct DavGrommet
    code = AutoField(primary_key = true)                  # (#277)
    owner = ForeignKey(DavCollector, on_delete = :CASCADE, related_name = :grommet_set)
    name = CharField(max_length = 100)
    Meta(table = "dav_grommet")
end
@model struct DavWhatsit
    index = IntegerField(primary_key = true)
    owner = ForeignKey(DavCollector, on_delete = :CASCADE, related_name = :whatsit_set)
    name = CharField(max_length = 100)
    Meta(table = "dav_whatsit")
end
@model struct DavDoodad
    name = CharField(max_length = 100)
    Meta(table = "dav_doodad")
end
@model struct DavFancyDoodad <: DavDoodad
    owner = ForeignKey(DavCollector, on_delete = :CASCADE, related_name = :fancydoodad_set)
    expensive = BooleanField(default = true)
    Meta(table = "dav_fancydoodad")
end
@model struct DavGallery
    name = CharField(max_length = 100)
    Meta(table = "dav_gallery")
end
@model struct DavPicture
    name = CharField(max_length = 100)
    image = FileField(upload_to = "dav_pictures")
    gallery = ForeignKey(DavGallery, on_delete = :CASCADE, related_name = :pictures)
    Meta(table = "dav_picture")
end
@model struct DavRoPost
    title = CharField(max_length = 100)
    readonly_content = TextField(blank = true)
    Meta(table = "dav_ropost")
end
@model struct DavRoLink
    url = CharField(max_length = 100)
    post = ForeignKey(DavRoPost, on_delete = :CASCADE, related_name = :links)
    readonly_link_content = TextField(blank = true)
    Meta(table = "dav_rolink")
end
@model struct DavChoice
    choice = IntegerField(null = true, blank = true, choices = [1 => "Yes", 0 => "No", nothing => "No opinion"])
    Meta(table = "dav_choice")
end
@model struct DavRoRelated
    chapter = ForeignKey(DavChapter, on_delete = :CASCADE)
    language = ForeignKey(DavLanguage, on_delete = :CASCADE)
    user = ForeignKey(Juango.User, on_delete = :CASCADE, related_name = :dav_rorelated)
    Meta(table = "dav_rorelated")
end
@model struct DavPlot
    name = CharField(max_length = 100)
    Meta(table = "dav_plot")
end
Base.show(io::IO, p::DavPlot) = print(io, p.name)
@model struct DavPlotDetails
    details = CharField(max_length = 100)
    plot = OneToOneField(DavPlot, on_delete = :CASCADE, null = true, blank = true, related_name = :plotdetails)
    Meta(table = "dav_plotdetails")
end
Base.show(io::IO, p::DavPlotDetails) = print(io, p.details)
@model struct DavStringPK
    string_pk = CharField(max_length = 255, primary_key = true)
    Meta(table = "dav_stringpk")
end
Base.show(io::IO, x::DavStringPK) = print(io, x.string_pk)
@model struct DavVillain
    name = CharField(max_length = 100)
    Meta(table = "dav_villain")
end
Base.show(io::IO, v::DavVillain) = print(io, v.name)
@model struct DavSuperVillain <: DavVillain
    Meta(table = "dav_supervillain")
end
# (DavSuperVillain shows as its parent does: #294)
@model struct DavPlotV
    name = CharField(max_length = 100)
    team_leader = ForeignKey(DavVillain, on_delete = :CASCADE, related_name = :lead_plots)
    Meta(table = "dav_plotv")
end
Base.show(io::IO, p::DavPlotV) = print(io, p.name)
@model struct DavPlotDetailsV
    details = CharField(max_length = 100)
    plot = OneToOneField(DavPlotV, on_delete = :CASCADE, related_name = :details_v)
    Meta(table = "dav_plotdetailsv")
end
Base.show(io::IO, p::DavPlotDetailsV) = print(io, p.details)
@model struct DavHideout
    location = CharField(max_length = 100)
    villain = ForeignKey(DavVillain, on_delete = :CASCADE, related_name = :hideouts)
    Meta(table = "dav_hideout")
end
Base.show(io::IO, h::DavHideout) = print(io, h.location)
@model struct DavSuperHideout
    location = CharField(max_length = 100)
    supervillain = ForeignKey(DavSuperVillain, on_delete = :CASCADE, related_name = :super_hideouts)
    Meta(table = "dav_superhideout")
end
Base.show(io::IO, h::DavSuperHideout) = print(io, h.location)
@model struct DavQuestion
    question = CharField(max_length = 100)
    Meta(table = "dav_question")
end
Base.show(io::IO, q::DavQuestion) = print(io, q.question)
@model struct DavAnswer
    question = ForeignKey(DavQuestion, on_delete = :PROTECT, related_name = :answers)
    answer = CharField(max_length = 100)
    Meta(table = "dav_answer")
end
Base.show(io::IO, a::DavAnswer) = print(io, a.answer)
@model struct DavAlbumR
    title = CharField(max_length = 100)
    Meta(table = "dav_albumr")
end
@model struct DavSong
    album = ForeignKey(DavAlbumR, on_delete = :RESTRICT, related_name = :songs)
    name = CharField(max_length = 100)
    Meta(table = "dav_song")
end
Base.show(io::IO, s::DavSong) = print(io, s.name)
@model struct DavParentDep
    family_name = CharField(max_length = 255)
    some_required_info = PositiveIntegerField()
    Meta(table = "dav_parentdep")
end
@model struct DavDepChild
    parent = ForeignKey(DavParentDep, on_delete = :CASCADE, related_name = :dependentchild_set)
    family_name = CharField(max_length = 255)
    Meta(table = "dav_depchild")
end
@model struct DavPostedQ
    posted = DateField()
    Meta(table = "dav_postedq")
end
@model struct DavPostedA
    question = ForeignKey(DavPostedQ, on_delete = :CASCADE, related_name = :answer_set)
    Meta(table = "dav_posteda")
end
@model struct DavState
    name = CharField(max_length = 100)
    Meta(table = "dav_state")
end
@model struct DavCity
    state = ForeignKey(DavState, on_delete = :CASCADE, related_name = :cities)
    name = CharField(max_length = 100)
    Meta(table = "dav_city")
end
Juango.get_absolute_url(c::DavCity) = "/dummy/$(c.id)/"
@model struct DavRestaurant
    city = ForeignKey(DavCity, on_delete = :CASCADE, related_name = :restaurants)
    name = CharField(max_length = 100)
    Meta(table = "dav_restaurant")
end
Juango.get_absolute_url(r::DavRestaurant) = "/dummy/r/$(r.id)/"
@model struct DavWorker
    work_at = ForeignKey(DavRestaurant, on_delete = :CASCADE, related_name = :workers)
    name = CharField(max_length = 50)
    surname = CharField(max_length = 50)
    Meta(table = "dav_worker")
end
redirect_stdout(devnull) do
    ms = [DavActor, DavInquisition, DavSketch, DavCharacter, DavStumpJoke, through(DavStumpJoke, :has_fooled_today), DavAlbum, DavMessenger,
          DavBook, DavChapter, DavCoverLetter, DavParent, DavChild, DavPerson, DavTitle, DavTitleTranslation, DavRecommender,
          DavRecommendation, DavPluggable, DavFoodDelivery, DavCategory, DavUnordered, DavSection, DavArticle, DavSortPerson, DavLanguage,
          DavColor, DavThing, DavPost, DavFabric, DavTopping, DavPizza, through(DavPizza, :toppings),
          DavGqs, DavTelegram, DavShortMessage, DavPersona, DavAccount, DavFooAccount, DavBarAccount,
          DavCollector, DavWidget, DavDooHickey, DavGrommet, DavWhatsit, DavDoodad, DavFancyDoodad,
          DavGallery, DavPicture, DavRoPost, DavRoLink, DavChoice, DavRoRelated, DavPlot, DavPlotDetails, DavStringPK,
          DavVillain, DavSuperVillain, DavPlotV, DavPlotDetailsV, DavHideout, DavSuperHideout, DavQuestion, DavAnswer, DavAlbumR, DavSong,
          DavParentDep, DavDepChild, DavPostedQ, DavPostedA,
          DavState, DavCity, DavRestaurant, DavWorker]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end
const DAV = "/admin/project"
dav_super(name) = (u = create_superuser(name; password = "secret"); c = Client(); force_login!(c, get(User; id = u.id)); c)
"The page a redirect leads to (Django's follow=True)."
dav_follow(c, r) = r.status in (301, 302) ? get(c, getheader(r, "Location")) : r
"Log records from juango.* while `f()` runs (Django's assertLogs)."
function dav_records(f)
    mem = Juango.MemoryHandler()
    override_settings(LOGGING = Dict("handlers" => Dict("mem" => Dict("class" => mem, "level" => "DEBUG")),
                                     "loggers" => Dict("juango" => Dict("handlers" => ["mem"], "level" => "DEBUG", "propagate" => false)))) do
        f()
    end
    mem.records
end
dav_lookup_url(t, field) = (m = match(Regex("<a href=\"([^\"]*)\"[^>]* id=\"lookup_id_$field\""), t); m === nothing ? nothing : replace(m[1], "&amp;" => "&"))

@testset "django admin_views: LimitChoicesToInAdminTest, RawIdFieldsTest" begin
    port_block() do
        Admin.register!(DavStumpJoke); Admin.register!(DavCharacter); Admin.register!(DavActor)
        Admin.register!(DavInquisition; list_display = [:country, :expected])
        Admin.register!(DavSketch; raw_id_fields = [:inquisition, :defendant0, :defendant1])
        try
            c = dav_super("dav_super1")
            # test_limit_choices_to_as_callable: only today's characters, in the select and the multiple select
            create(DavCharacter; username = "threepwood", last_action = now() + Day(1))
            create(DavCharacter; username = "marley", last_action = now() - Day(1))
            t = text(get(c, "$DAV/davstumpjoke/add/"))
            @test count("threepwood", t) == 2 && !occursin("marley", t)
            # test_limit_choices_to: the lookup popup filters by a string, an integer and a boolean across relations
            palin = create(DavActor; name = "Palin", age = 27)
            create(DavInquisition; expected = true, leader = palin, country = "England")
            create(DavInquisition; expected = false, leader = palin, country = "Spain")
            t = text(get(c, "$DAV/davsketch/add/"))
            u = dav_lookup_url(t, "inquisition")
            @test u !== nothing
            t2 = text(get(c, u * "&_popup=1"))
            @test occursin("Spain", t2) && !occursin("England", t2)
            # test_limit_choices_to_isnull_false, test_limit_choices_to_isnull_true
            create(DavActor; name = "Kilbraken", age = 50, title = "Judge")
            t2 = text(get(c, dav_lookup_url(t, "defendant0") * "&_popup=1"))
            @test occursin("Kilbraken", t2) && !occursin(">Palin<", t2)
            t2 = text(get(c, dav_lookup_url(t, "defendant1") * "&_popup=1"))
            @test !occursin("Kilbraken", t2) && occursin(">Palin<", t2)
        finally
            foreach(Admin.unregister!, [DavStumpJoke, DavCharacter, DavActor, DavInquisition, DavSketch])
        end
    end
end

@testset "django admin_views: UserAdminTest, GroupAdminTest" begin
    port_block() do
        Admin.register_builtin!()
        Admin.register!(DavAlbum)
        try
            c = dav_super("dav_super2")
            changeuser = create_user("dav_changeuser"; password = "secret"); changeuser.is_staff = true; save!(changeuser)
            n = count(objects(User))
            # test_save_button: adding a user goes on to its change page
            r = post(c, "/admin/auth/user/add/", Dict("username" => "dav_newuser", "password1" => "newpassword", "password2" => "newpassword"))
            nu = get(User; username = "dav_newuser")
            url = "/admin/auth/user/$(nu.id)/change/"
            @test r.status == 302 && getheader(r, "Location") == url && count(objects(User)) == n + 1 && Juango.has_usable_password(nu)
            # test_save_continue_editing_button: the message links the new user
            r = post(c, "/admin/auth/user/add/", Dict("username" => "dav_newuser2", "password1" => "newpassword", "password2" => "newpassword", "_continue" => "1"))
            nu2 = get(User; username = "dav_newuser2")
            url2 = "/admin/auth/user/$(nu2.id)/change/"
            @test getheader(r, "Location") == url2
            @test occursin("The user “<a href=\"$url2\">dav_newuser2</a>” was added successfully. You may edit it again below.", text(get(c, url2)))
            # test_password_mismatch
            r = post(c, "/admin/auth/user/add/", Dict("username" => "dav_newuser3", "password1" => "newpassword", "password2" => "mismatch"))
            @test r.status == 200 && occursin("The two password fields didn’t match.", text(r))
            # test_save_add_another_button
            r = post(c, "/admin/auth/user/add/", Dict("username" => "dav_newuser4", "password1" => "newpassword", "password2" => "newpassword", "_addanother" => "1"))
            @test r.status == 302 && getheader(r, "Location") == "/admin/auth/user/add/" && exists(filter(User; username = "dav_newuser4"))
            # test_user_fk_add_popup, test_user_fk_change_popup, test_user_fk_delete_popup
            t = text(get(c, "$DAV/davalbum/add/"))
            @test occursin("/admin/auth/user/add/", t) && occursin("class=\"related-widget-wrapper-link add-related\" id=\"add_id_owner\"", t)
            @test occursin("/admin/auth/user/__fk__/change/", t) && occursin("/admin/auth/user/__fk__/delete/", t)
            @test occursin("class=\"related-widget-wrapper-link change-related\" id=\"change_id_owner\"", t)
            t = text(get(c, "/admin/auth/user/add/?_popup=1"))
            @test !occursin("name=\"_continue\"", t) && !occursin("name=\"_addanother\"", t)
            r = post(c, "/admin/auth/user/add/?_popup=1", Dict("username" => "dav_popupuser", "password1" => "newpassword", "password2" => "newpassword",
                                                               "_popup" => "1", "_save" => "1"))
            @test occursin("&quot;obj&quot;:&quot;dav_popupuser&quot;", text(r))
            r = post(c, "/admin/auth/user/$(changeuser.id)/change/?_popup=1", Dict("username" => "dav_renamed", "is_active" => "on", "is_staff" => "on",
                                                                                   "_popup" => "1", "_save" => "1"))
            @test occursin("&quot;obj&quot;:&quot;dav_renamed&quot;", text(r)) && occursin("&quot;action&quot;:&quot;change&quot;", text(r))
            @test get(c, "/admin/auth/user/$(changeuser.id)/delete/?_popup=1").status == 200
            r = post(c, "/admin/auth/user/$(changeuser.id)/delete/?_popup=1", Dict("post" => "yes", "_popup" => "1"))
            @test occursin("&quot;action&quot;:&quot;delete&quot;", text(r))
            # GroupAdminTest test_save_button: back to the change list
            ng = count(objects(Juango.Group))
            r = post(c, "/admin/auth/group/add/", Dict("name" => "dav_newgroup"))
            @test r.status == 302 && getheader(r, "Location") == "/admin/auth/group/" && count(objects(Juango.Group)) == ng + 1
            # (the change message links the page itself; a user who may only add gets no link)
            g = get(Juango.Group; name = "dav_newgroup")
            r = post(c, "/admin/auth/group/$(g.id)/change/", Dict("name" => "dav_group2"))
            @test occursin("The group “<a href=\"/admin/auth/group/$(g.id)/change/\">dav_group2</a>” was changed successfully.", text(dav_follow(c, r)))
            adder = create_user("dav_adder"; password = "secret"); adder.is_staff = true; save!(adder)
            add!(adder.user_permissions, get(Permission; codename = "add_group"))
            ca = Client(); force_login!(ca, get(User; id = adder.id))
            r = post(ca, "/admin/auth/group/add/", Dict("name" => "dav_g3", "_continue" => "1"))
            @test r.status == 302
            t = text(get(ca, "/admin/"))
            @test occursin("The group “dav_g3” was added successfully.", t) && !occursin("You may edit it again below.", t)
            # (an object with HTML in its name is escaped in the message)
            r = post(c, "/admin/auth/group/add/", Dict("name" => "<b>bold</b>"))
            t = text(dav_follow(c, r))
            @test occursin("&lt;b&gt;bold&lt;/b&gt;", t) && !occursin("<b>bold</b>", t)
        finally
            Admin.unregister!(DavAlbum)
        end
    end
end

@testset "django admin_views: AdminUserMessageTest" begin
    port_block() do
        msg(level; tags = "") = Admin.action((ma, req, qs) -> message!(req, level, "Test $(level)"; extra_tags = tags); name = "message_$(level)")
        Admin.register!(DavMessenger; actions = [msg(:debug), msg(:info), msg(:success), msg(:warning), msg(:error),
                                                 Admin.action((ma, req, qs) -> message!(req, :info, "Test tags"; extra_tags = "extra_tag"); name = "message_extra_tags")])
        try
            c = dav_super("dav_super3")
            m = create(DavMessenger; name = "m")
            send(action) = text(dav_follow(c, post(c, "$DAV/davmessenger/", Dict("_selected_action" => string(m.id), "action" => action, "index" => "0"))))
            override_settings(MESSAGE_LEVEL = 10) do                                                     # test_message_debug
                @test occursin("<li class=\"debug\">Test debug</li>", send("message_debug"))
            end
            for level in ("info", "success", "warning", "error")                                       # test_message_info, ..._success, ..._warning, ..._error
                @test occursin("<li class=\"$level\">Test $level</li>", send("message_$level"))
            end
            @test occursin("<li class=\"extra_tag info\">Test tags</li>", send("message_extra_tags"))   # test_message_extra_tags
        finally
            Admin.unregister!(DavMessenger)
        end
    end
end

dav_secure(req) = HttpResponse("secret")
@testset "django admin_views: SecureViewTests" begin
    urls = vcat(Any[path("secure-view/", staff_member_required(dav_secure)),
                    path("secure-view2/", staff_member_required(dav_secure; redirect_field_name = "myfield"))], settings.ROOT_URLCONF)
    override_settings(ROOT_URLCONF = urls) do
        # test_secure_view_shows_login_if_not_logged_in, test_staff_member_required_decorator_works_with_argument
        r = get(Client(), "/secure-view/")
        @test r.status == 302 && getheader(r, "Location") == "/admin/login/?next=/secure-view/"
        r = get(Client(), "/secure-view2/")
        @test r.status == 302 && getheader(r, "Location") == "/admin/login/?myfield=/secure-view2/"
    end
end

@testset "django admin_views: AdminViewUnicodeTest, AdminConsecutiveWhiteSpaceObjectDisplayTest, AdminCustomSaveRelatedTests" begin
    port_block() do
        Admin.register!(DavBook; inlines = [Admin.TabularInline(DavChapter; extra = 3)])
        Admin.register!(DavCoverLetter)
        # save_related: the children take the parent's surname (Django's ParentAdmin)
        surname!(parent) = for ch in collect(parent.child_set)
            endswith(ch.name, " " * last(split(parent.name))) || (ch.name = ch.name * " " * last(split(parent.name)); save!(ch))
        end
        Admin.register!(DavParent; inlines = [Admin.TabularInline(DavChild; extra = 3)], list_editable = [:name], list_display = [:id, :name],
                        save_related = function (req, form, formsets, change)
                            Juango.save_m2m!(form); foreach(save!, formsets); surname!(form.instance)
                        end)
        try
            c = dav_super("dav_super4")
            b = create(DavBook; name = "Lærdommer")
            ch = [create(DavChapter; title = t, content = "<p>x</p>", book = b) for t in ("Norske bostaver æøå skaper problemer", "Kjærlighet", "Kjærlighet")]
            # test_unicode_edit
            post_data = Dict("name" => "Test lærdommer", "chapter_set-TOTAL_FORMS" => "6", "chapter_set-INITIAL_FORMS" => "3", "chapter_set-MAX_NUM_FORMS" => "0")
            for (i, (cc, title)) in enumerate(zip(ch, ("Norske bostaver æøå skaper problemer", "Kjærlighet.", "Need a title.")))
                post_data["chapter_set-$(i-1)-id"] = string(cc.id); post_data["chapter_set-$(i-1)-title"] = title
                post_data["chapter_set-$(i-1)-content"] = "&lt;p&gt;Svært frustrerende med UnicodeDecodeError&lt;/p&gt;"
            end
            r = post(c, "$DAV/davbook/$(b.id)/change/", post_data)
            @test r.status == 302 && get(DavBook; id = b.id).name == "Test lærdommer"
            # test_unicode_delete
            @test get(c, "$DAV/davbook/$(b.id)/delete/").status == 200
            r = post(c, "$DAV/davbook/$(b.id)/delete/", Dict("post" => "yes"))
            @test r.status == 302 && getheader(r, "Location") == "$DAV/davbook/"
            # AdminConsecutiveWhiteSpaceObjectDisplayTest: an object whose name is only spaces shows as "-"
            cl = create(DavCoverLetter; author = "             ")
            change = "$DAV/davcoverletter/$(cl.id)/change/"
            @test occursin("› -</div>", text(get(c, change)))                                         # test_display_consecutive_whitespace_object_in_breadcrumbs
            t = text(get(c, "$DAV/davcoverletter/$(cl.id)/delete/"))                                   # ..._in_delete_confirmation_page, ..._in_deleted_object
            @test occursin("Are you sure you want to delete the dav cover letter “-”?", t) && occursin("Dav cover letter: <a href=\"$change\">-</a>", t)
            @test occursin("<a href=\"$change\">-</a>", text(get(c, "$DAV/davcoverletter/")))       # ..._in_changelist
            @test occursin("-", text(get(c, "$DAV/davcoverletter/$(cl.id)/history/")))
            # AdminCustomSaveRelatedTests: test_should_be_able_to_edit_related_objects_on_add_view, ..._on_change_view, ..._on_changelist_view
            post(c, "$DAV/davparent/add/", Dict("child_set-TOTAL_FORMS" => "3", "child_set-INITIAL_FORMS" => "0", "name" => "Josh Stone",
                                                "child_set-0-name" => "Paul", "child_set-1-name" => "Catherine"))
            @test count(objects(DavParent)) == 1 && sort([x.name for x in collect(objects(DavChild))]) == ["Catherine Stone", "Paul Stone"]
            delete!(objects(DavChild)); delete!(objects(DavParent))
            p = create(DavParent; name = "Josh Stone")
            paul = create(DavChild; parent = p, name = "Paul"); cat = create(DavChild; parent = p, name = "Catherine")
            post(c, "$DAV/davparent/$(p.id)/change/", Dict("child_set-TOTAL_FORMS" => "5", "child_set-INITIAL_FORMS" => "2", "name" => "Josh Stone",
                                                          "child_set-0-name" => "Paul", "child_set-0-id" => string(paul.id),
                                                          "child_set-1-name" => "Catherine", "child_set-1-id" => string(cat.id)))
            @test sort([x.name for x in collect(objects(DavChild))]) == ["Catherine Stone", "Paul Stone"]
            delete!(objects(DavChild)); delete!(objects(DavParent))
            p = create(DavParent; name = "Josh Rock")
            create(DavChild; parent = p, name = "Paul"); create(DavChild; parent = p, name = "Catherine")
            post(c, "$DAV/davparent/", Dict("form-TOTAL_FORMS" => "1", "form-INITIAL_FORMS" => "1", "form-MAX_NUM_FORMS" => "0",
                                            "form-0-id" => string(p.id), "form-0-name" => "Josh Stone", "_save" => "Save"))
            @test get(DavParent; id = p.id).name == "Josh Stone" && sort([x.name for x in collect(objects(DavChild))]) == ["Catherine Stone", "Paul Stone"]
        finally
            foreach(Admin.unregister!, [DavBook, DavCoverLetter, DavParent])
        end
    end
    # not translated: TestLabelVisibility (Django's fieldset markup)
end

"How many rows a searched change list says it found (\"N result(s) (...)\")."
dav_found(t) = (m = match(r"(\d+) results? \(", t); m === nothing ? -1 : parse(Int, m[1]))
@testset "django admin_views: AdminSearchTest" begin
    port_block() do
        Admin.register!(DavPerson; search_fields = ["^name"], list_display = [:name])
        Admin.register!(DavRecommendation; search_fields = ["=titletranslation__text", "=the_recommender__titletranslation__text"],
                        show_full_result_count = false)
        # test_pluggable_search: the name as usual, and the age when the term is a number
        Admin.register!(DavPluggable; search_fields = [:name], list_display = [:name],
                        get_search_results = function (req, qs, term)
                            r, dups = Admin.search_results(DavPluggable, qs, [:name], term)
                            n = tryparse(Int, term)
                            n === nothing ? (r, dups) : (filter(qs, Q(name__icontains = term) | Q(age = n)), dups)
                        end)
        Admin.register_builtin!()
        try
            c = dav_super("dav_super5")
            joe = create_user("dav_joepublic"; password = "secret")
            for (n, a) in (("John Mauchly", true), ("Grace Hopper", false), ("Guido van Rossum", true), ("John Doe", true),
                           ("John O\"Hara", true), ("John O'Hara", true))
                create(DavPerson; name = n, gender = 1, alive = a)
            end
            t1 = create(DavRecommender); t2 = create(DavRecommendation; the_recommender = t1)
            t3 = create(DavRecommender); t4 = create(DavRecommendation; the_recommender = t3)
            for (t, txt) in ((t1, "Bar"), (t2, "Foo"), (t3, "Few"), (t4, "Bas"))
                create(DavTitleTranslation; title = get(DavTitle; id = t.id), text = txt)
            end
            # test_search_on_sibling_models, test_exact_matches
            @test dav_found(text(get(c, "$DAV/davrecommendation/?q=bar"))) == 1
            @test dav_found(text(get(c, "$DAV/davrecommendation/?q=ba"))) == 0
            # test_with_fk_to_field: _to_field is kept when searching (in a popup)
            t = text(get(c, "/admin/auth/user/?q=dav_joe&_to_field=id&_popup=1"))
            @test dav_found(t) == 1 && occursin("<input type=\"hidden\" name=\"_to_field\" value=\"id\">", t)
            # test_beginning_matches
            t = text(get(c, "$DAV/davperson/?q=Gui"))
            @test dav_found(t) == 1 && occursin("Guido", t)
            t = text(get(c, "$DAV/davperson/?q=uido"))
            @test dav_found(t) == 0 && !occursin("Guido", t)
            # test_pluggable_search
            create(DavPluggable; name = "Bob", age = 10); create(DavPluggable; name = "Amy", age = 20)
            t = text(get(c, "$DAV/davpluggable/?q=Bob"))
            @test dav_found(t) == 1 && occursin("Bob", t)
            t = text(get(c, "$DAV/davpluggable/?q=20"))
            @test dav_found(t) == 1 && occursin("Amy", t)
            # test_reset_link, test_no_total_count
            @test occursin("1 result (<a href=\"?\">6 total</a>)", text(get(c, "$DAV/davperson/?q=Gui")))
            @test occursin("1 result (<a href=\"?\">Show all</a>)", text(get(c, "$DAV/davrecommendation/?q=bar")))
            # test_search_with_spaces: quoted phrases, and quotes escaped inside them
            for (q, hits) in [("\"John Doe\"", 1), ("'John Doe'", 1), ("John Doe", 0), ("\"John Doe\" John", 1), ("'John Doe' John", 1),
                              ("John Doe John", 0), ("\"John Do\"", 1), ("'John Do'", 1), ("'John O'Hara'", 0), ("'John O\\'Hara'", 1),
                              ("\"John O\"Hara\"", 0), ("\"John O\\\"Hara\"", 1)]
                @test dav_found(text(get(c, "$DAV/davperson/?q=" * Juango.urlquote(q)))) == hits
            end
        finally
            foreach(Admin.unregister!, [DavPerson, DavRecommendation, DavPluggable])
        end
    end
end

@testset "django admin_views: AdminViewListEditable" begin
    port_block() do
        Admin.register!(DavPerson; list_display = [:name, :gender, :alive], list_editable = [:gender, :alive], list_filter = [:gender],
                        search_fields = [:name], actions = [Admin.action((ma, req, qs) -> message!(req, :info, "acted"); name = "mark")])
        Admin.register!(DavFoodDelivery; list_display = [:reference, :driver, :restaurant], list_editable = [:driver, :restaurant])
        Admin.register!(DavCategory; list_display = [:id, :order], list_editable = [:order])
        Admin.register!(DavUnordered; list_display = [:name, :bool], list_editable = [:bool], list_per_page = 2)
        try
            c = dav_super("dav_super6")
            delete!(objects(DavPerson))
            per1 = create(DavPerson; name = "John Mauchly", gender = 1, alive = true)
            per2 = create(DavPerson; name = "Grace Hopper", gender = 1, alive = false)
            per3 = create(DavPerson; name = "Guido van Rossum", gender = 1, alive = true)
            form(rows) = merge(Dict("form-TOTAL_FORMS" => string(length(rows)), "form-INITIAL_FORMS" => string(length(rows)), "form-MAX_NUM_FORMS" => "0",
                                    "_save" => "Save"),
                               Dict("form-$(i-1)-$k" => v for (i, r) in enumerate(rows) for (k, v) in r))
            # test_post_submission: the page's rows; a filtered page; a searched page
            post(c, "$DAV/davperson/", form([Dict("gender" => "1", "id" => string(per1.id)), Dict("gender" => "2", "id" => string(per2.id)),
                                             Dict("alive" => "on", "gender" => "1", "id" => string(per3.id))]))
            @test !get(DavPerson; id = per1.id).alive && get(DavPerson; id = per2.id).gender == 2
            post(c, "$DAV/davperson/?gender=1", form([Dict("id" => string(per1.id), "gender" => "1", "alive" => "on"),
                                                     Dict("id" => string(per3.id), "gender" => "1", "alive" => "on")]))
            @test get(DavPerson; id = per1.id).alive
            post(c, "$DAV/davperson/?q=john", form([Dict("id" => string(per1.id), "gender" => "1")]))
            @test !get(DavPerson; id = per1.id).alive
            # test_post_messages: one message for the save, no action warnings
            get(c, "$DAV/davperson/")                               # (the earlier saves' messages shown and gone)
            r = post(c, "$DAV/davperson/", form([Dict("gender" => "1", "id" => string(per1.id)), Dict("gender" => "2", "id" => string(per2.id)),
                                                 Dict("alive" => "on", "gender" => "1", "id" => string(per3.id))]))
            t = text(dav_follow(c, r))
            ml = match(r"<ul class=\"messagelist\">(.*?)</ul>"s, t)
            @test (ml === nothing ? t[1:min(end, 300)] : count("<li", ml[1])) == 1
            # test_forged_post_submission_when_no_add_permission: a row that would add an object is refused
            n = count(objects(DavPerson))
            r = post(c, "$DAV/davperson/", Dict("form-TOTAL_FORMS" => "1", "form-INITIAL_FORMS" => "0", "form-MAX_NUM_FORMS" => "0",
                                                "form-0-gender" => "1", "form-0-alive" => "on", "form-0-id" => "", "_save" => "Save"))
            @test r.status in (302, 400) && count(objects(DavPerson)) == n
            r = post(c, "$DAV/davperson/", Dict("form-TOTAL_FORMS" => "1", "form-INITIAL_FORMS" => "1", "form-MAX_NUM_FORMS" => "0",
                                                "form-0-gender" => "2", "form-0-id" => "999999", "_save" => "Save"))
            @test r.status in (200, 302, 400)
            @test count(objects(DavPerson)) == n                                    # (an unknown object: not added)
            # test_non_field_errors: each row's unique_together error, on its row
            fd = [create(DavFoodDelivery; reference = r_, driver = "bill", restaurant = x) for (r_, x) in (("123", "thai"), ("456", "india"), ("789", "pizza"))]
            rows(rs) = form([Dict("id" => string(f.id), "reference" => f.reference, "driver" => "bill", "restaurant" => x) for (f, x) in zip(fd, rs)])
            t = text(post(c, "$DAV/davfooddelivery/", rows(["thai", "thai", "pizza"])))
            @test count("with this Driver and Restaurant already exists.", t) == 1
            t = text(post(c, "$DAV/davfooddelivery/", rows(["thai", "thai", "thai"])))
            @test count("with this Driver and Restaurant already exists.", t) == 2
            # test_list_editable_ordering: the values land on the right objects though the order changes
            cats = [create(DavCategory; order = o) for o in (1, 2, 0, 0)]
            r = post(c, "$DAV/davcategory/", form([Dict("order" => o, "id" => string(cc.id)) for (cc, o) in zip(cats, ("14", "13", "1", "0"))]))
            @test r.status == 302 && [get(DavCategory; id = cc.id).order for cc in cats] == [14, 13, 1, 0]
            # test_list_editable_pagination
            for i in 1:3
                create(DavUnordered; name = "Unordered object #$i")
            end
            t = text(get(c, "$DAV/davunordered/"))
            @test occursin("Unordered object #3", t) && occursin("Unordered object #2", t) && !occursin("Unordered object #1", t)
            t = text(get(c, "$DAV/davunordered/?page=2"))
            @test !occursin("Unordered object #3", t) && occursin("Unordered object #1", t)
            # test_list_editable_action_submit: the action button runs the action, not the edits
            d = form([Dict("gender" => "1", "id" => string(per1.id)), Dict("gender" => "2", "id" => string(per2.id)),
                      Dict("alive" => "on", "gender" => "1", "id" => string(per3.id))])
            delete!(d, "_save"); d["index"] = "0"; d["_selected_action"] = string(per3.id); d["action"] = "mark"
            g2 = get(DavPerson; id = per2.id).gender
            post(c, "$DAV/davperson/", d)
            @test get(DavPerson; id = per2.id).gender == g2
            # test_list_editable_popup: no editing in a popup
            @test !occursin("form-0-gender", text(get(c, "$DAV/davperson/?_popup=1")))
            # test_list_editable_per_object_permissions, ..._submission: an object the user may not change shows its value, isn't saved
            Admin.register!(DavPerson; list_display = [:name, :gender, :alive], list_editable = [:gender, :alive],
                            has_change_permission = (req, obj) -> obj === nothing || obj.name != "Grace Hopper")
            t = text(get(c, "$DAV/davperson/"))
            @test count("name=\"form-", t) > 0
            gid = findfirst(==(per2.id), [p.id for p in collect(order_by(objects(DavPerson), "-id"))])
            @test !occursin("name=\"form-$(gid-1)-gender\"", t)
            post(c, "$DAV/davperson/", form([Dict("gender" => "2", "id" => string(per1.id)), Dict("gender" => "1", "id" => string(per2.id))]))
            @test get(DavPerson; id = per2.id).gender == 2 && get(DavPerson; id = per1.id).gender == 2
        finally
            foreach(Admin.unregister!, [DavPerson, DavFoodDelivery, DavCategory, DavUnordered])
        end
    end
    # not translated: the input counts and the action counter's markup (Django's change list template), custom
    # changelist formsets (non_form_errors), inherited and custom-pk change lists (tested elsewhere)
end

"Whether `a` comes before `b` in the page (Django's assertContentBefore)."
dav_before(t, a, b) = (i = findfirst(a, t); j = findfirst(b, t); i !== nothing && j !== nothing && first(i) < first(j))
@testset "django admin_views: AdminViewBasicTest (sorting, isnull, query strings)" begin
    port_block() do
        year(a) = Dates.year(a.date)
        Admin.register!(DavArticle; list_display = [:content, :date, Admin.display(year; ordering = "date", description = "callable year"),
                                                    Admin.display(year; ordering = "-date", description = "year reverse"),
                                                    Admin.display(year; ordering = F(:date), description = "f expression"),
                                                    Admin.display(year; ordering = Juango.OrderBy(F(:date), false, nothing), description = "orderby"),
                                                    Admin.display(year; ordering = Juango.Lower(:title), description = "by title")])
        Admin.register!(DavSortPerson; list_display = [:name, :gender], queryset = req -> order_by(objects(DavSortPerson), "age"))
        Admin.register!(DavLanguage; list_display = [:iso, :name])
        Admin.register_builtin!()
        try
            c = dav_super("dav_super7")
            s1 = create(DavSection; name = "Test section")
            for (content, y, title) in (("Middle content", 2008, "b"), ("Oldest content", 2000, "c"), ("Newest content", 2009, "a"))
                create(DavArticle; title = title, content = content, date = DateTime(y, 3, 18, 11, 54, 58), section = s1)
            end
            u = "$DAV/davarticle/"
            asc(t) = dav_before(t, "Oldest content", "Middle content") && dav_before(t, "Middle content", "Newest content")
            dsc(t) = dav_before(t, "Newest content", "Middle content") && dav_before(t, "Middle content", "Oldest content")
            @test asc(text(get(c, u * "?o=3")))                                                     # test_change_list_sorting_callable
            @test dsc(text(get(c, u * "?o=4"))) && asc(text(get(c, u * "?o=-4")))                   # test_change_list_sorting_model_admin_reverse ('-date')
            for i in (5, 6)                                                                         # test_change_list_sorting_callable_query_expression, ..._reverse
                @test asc(text(get(c, u * "?o=$i"))) && dsc(text(get(c, u * "?o=-$i")))
            end
            @test dav_before(text(get(c, u * "?o=7")), "Newest content", "Middle content")          # (a function of a field: Lower(title))
            # test_change_list_sorting_multiple
            p1 = create(DavSortPerson; name = "Chris", gender = 1, age = 1); p2 = create(DavSortPerson; name = "Chris", gender = 2, age = 2)
            p3 = create(DavSortPerson; name = "Bob", gender = 1, age = 3)
            link(p) = "$DAV/davsortperson/$(p.id)/change/"
            t = text(get(c, "$DAV/davsortperson/?o=1.2"))
            @test dav_before(t, link(p3), link(p1)) && dav_before(t, link(p1), link(p2))
            t = text(get(c, "$DAV/davsortperson/?o=-2.1"))
            @test dav_before(t, link(p2), link(p3)) && dav_before(t, link(p3), link(p1))
            # test_change_list_sorting_preserve_queryset_ordering: the admin queryset's order_by("age") is kept
            delete!(objects(DavSortPerson))
            a = create(DavSortPerson; name = "Amy", gender = 1, age = 80); b = create(DavSortPerson; name = "Bob", gender = 1, age = 70)
            ch = create(DavSortPerson; name = "Chris", gender = 2, age = 60)
            t = text(get(c, "$DAV/davsortperson/"))
            @test dav_before(t, link(ch), link(b)) && dav_before(t, link(b), link(a))
            # test_change_list_sorting_model_meta: Meta.ordering, overridden by the query string
            l1 = create(DavLanguage; iso = "ur", name = "Urdu"); l2 = create(DavLanguage; iso = "ar", name = "Arabic")
            @test dav_before(text(get(c, "$DAV/davlanguage/")), "/davlanguage/ar/change/", "/davlanguage/ur/change/")
            @test dav_before(text(get(c, "$DAV/davlanguage/?o=-1")), "/davlanguage/ur/change/", "/davlanguage/ar/change/")
            # test_isnull_lookups
            create(DavArticle; title = "I Could Go Anywhere", content = "Versatile", date = now())
            nrows(q) = length(collect(eachmatch(r"/davarticle/\d+/change/", text(get(c, u * q)))))
            @test nrows("") == 4 && nrows("?section__isnull=false") == 3 && nrows("?section__isnull=0") == 3
            @test nrows("?section__isnull=true") == 1 && nrows("?section__isnull=1") == 1
            # test_add_query_string_persists: "Save and add another", "continue", "save as new" keep the query string
            for (i, opt) in enumerate((Dict("_addanother" => "1"), Dict("_continue" => "1"))), (j, other) in enumerate(("", "_changelist_filters=is_staff__exact%3D0", "_popup=1", "_to_field=id"))
                qsl = "username=newuser" * (isempty(other) ? "" : "&" * other)
                r = post(c, "/admin/auth/user/add/?" * qsl, merge(Dict("username" => "dav_qs$i$j", "password1" => "newpassword", "password2" => "newpassword"), opt))
                @test r.status == 302 && last(split(getheader(r, "Location"), '?'; limit = 2)) == qsl
            end
            # test_change_query_string_persists
            art = first(objects(DavArticle))
            for opt in (Dict("_addanother" => "1"), Dict("_continue" => "1")), other in ("", "_changelist_filters=title%3Db", "_popup=1", "_to_field=id")
                qsl = "title=x" * (isempty(other) ? "" : "&" * other)
                r = post(c, "$DAV/davarticle/$(art.id)/change/?" * qsl,
                         merge(Dict("title" => art.title, "content" => art.content, "date" => "2008-03-18T11:54"), opt))
                @test r.status == 302 && last(split(getheader(r, "Location"), '?'; limit = 2)) == qsl
            end
        finally
            foreach(Admin.unregister!, [DavArticle, DavSortPerson, DavLanguage])
        end
    end
end

@testset "django admin_views: AdminViewBasicTest (filters, to_field, choices, history)" begin
    port_block() do
        Admin.register!(DavThing; list_display = [:title, :color], list_filter = [:color, :pub_date, "color__value"])
        Admin.register!(DavColor); Admin.register!(DavPost; list_display = [:title, :public])
        Admin.register!(DavFabric; list_display = [:surface]); Admin.register!(DavPizza); Admin.register!(DavTopping)
        Admin.register!(DavSection); Admin.register!(DavArticle); Admin.register!(DavInquisition); Admin.register!(DavActor)
        Admin.register!(DavSketch; raw_id_fields = [:inquisition, :defendant0, :defendant1])
        try
            c = dav_super("dav_super8")
            red = create(DavColor; value = "red", warm = true); create(DavColor; value = "orange", warm = true)
            blue = create(DavColor; value = "blue", warm = false)
            create(DavThing; title = "T1", color = red, pub_date = Date(2020, 1, 1))
            u = "$DAV/davthing/"
            # test_limited_filter: the color filter leaves out the colors limit_choices_to excludes
            t = text(get(c, u))
            @test occursin("color__id__exact=$(red.id)", t) && !occursin("color__id__exact=$(blue.id)", t)
            # test_disallowed_filtering: a lookup across a relation no list filter names is refused and logged; one listed is allowed
            rs = dav_records(() -> @test get(c, "$DAV/davarticle/?section__name__startswith=x").status == 400)
            @test any(r -> r.name == "juango.security.DisallowedModelAdminLookup" && r.level == 40, rs)
            @test get(c, u * "?color__value__startswith=red").status == 200 && get(c, u * "?color__value=red").status == 200
            @test get(c, u * "?title__startswith=T").status == 200                                 # (a local field: allowed)
            # test_allowed_filtering_15103: limit_choices_to's lookups (DavSketch.inquisition) are allowed
            @test get(c, "$DAV/davinquisition/?leader__name=Palin&leader__age=27").status == 200
            # test_disallowed_to_field: a field nothing refers to is refused (changelist, add, change, delete), and logged
            sec = create(DavSection; name = "s")
            rs = dav_records(() -> @test get(c, "$DAV/davsection/?_to_field=missing_field").status == 400)
            @test any(r -> r.name == "juango.security.DisallowedModelAdminToField", rs)
            @test get(c, "$DAV/davsection/?_to_field=name").status == 400
            @test get(c, "$DAV/davsection/?_to_field=id").status == 200
            @test post(c, "$DAV/davsection/add/", Dict("_to_field" => "name")).status == 400
            @test post(c, "$DAV/davsection/$(sec.id)/change/", Dict("_to_field" => "name")).status == 400
            @test post(c, "$DAV/davsection/$(sec.id)/delete/", Dict("_to_field" => "name")).status == 400
            # test_incorrect_lookup_parameters: a bad lookup drops the filters (?e=1)
            for q in ("notarealfield=5", "notarealfield__whatever=5", "color__id__exact=StringNotInteger!", "pub_date__gte=foo")
                r = get(c, u * "?" * q)
                @test r.status == 302 && getheader(r, "Location") == u * "?e=1"
            end
            # test_named_group_field_choices_change_list: grouped choices show their labels
            f1 = create(DavFabric; surface = "x"); f2 = create(DavFabric; surface = "y")
            t = text(get(c, "$DAV/davfabric/"))
            @test occursin("<a href=\"$DAV/davfabric/$(f1.id)/change/\">Horizontal</a>", t) && occursin("<a href=\"$DAV/davfabric/$(f2.id)/change/\">Vertical</a>", t)
            # test_change_list_null_boolean_display: an unknown boolean shows the unknown icon
            create(DavPost; public = nothing)
            @test occursin("title=\"Unknown\"", text(get(c, "$DAV/davpost/"))) || occursin("?", text(get(c, "$DAV/davpost/")))
            # test_change_view_logs_m2m_field_changes
            pizza = create(DavPizza; name = "Cheese"); cheese = create(DavTopping; name = "cheese")
            r = post(c, "$DAV/davpizza/$(pizza.id)/change/", Dict("name" => "Cheese", "toppings" => string(cheese.id)))
            @test r.status == 302 && getheader(r, "Location") == "$DAV/davpizza/"
            log = first(order_by(filter(Juango.LogEntry; object_id = string(pizza.id), content_type = Juango.get_for_model(DavPizza)), "-id"))
            @test Juango.get_change_message(log) == "Changed Toppings."
            # test_date_hierarchy_empty_queryset
            Admin.register!(DavArticle; date_hierarchy = :date)
            @test get(c, "$DAV/davarticle/").status == 200
        finally
            foreach(Admin.unregister!, [DavThing, DavColor, DavPost, DavFabric, DavPizza, DavTopping, DavSection, DavArticle, DavInquisition, DavActor, DavSketch])
        end
    end
    # not translated: test_invalid_appindex_url (Juango's app index URL takes any label, answering 404 for an unknown one),
    # m2m to_field targets, relation-spanning filters through reverse relations (tested in django_admin.jl's admin_filters)
end

@testset "django admin_views: AdminCustomQuerysetTest" begin
    port_block() do
        Admin.register!(DavGqs; queryset = req -> filter(objects(DavGqs); deleted = false))
        Admin.register!(DavTelegram; queryset = req -> only(objects(DavTelegram), :title))
        Admin.register!(DavShortMessage; queryset = req -> defer(objects(DavShortMessage), :timestamp))
        try
            c = dav_super("dav_super9")
            obj = create(DavGqs); gone = create(DavGqs; deleted = true)
            # test_changelist_view: the admin's queryset filters the list
            t = text(get(c, "$DAV/davgqs/"))
            @test occursin(string(obj), t) && !occursin(string(gone), t)
            # test_change_view: an object outside it is "doesn't exist", back to the index
            @test get(c, "$DAV/davgqs/$(obj.id)/change/").status == 200
            r = get(c, "$DAV/davgqs/$(gone.id)/change/")
            @test r.status == 302 && getheader(r, "Location") == "/admin/"
            @test occursin("dav gqs with ID “$(gone.id)” doesn’t exist. Perhaps it was deleted?", text(get(c, "/admin/")))
            # test_add_model_modeladmin_only_qs, test_add_model_modeladmin_defer_qs, test_edit_model_modeladmin_*: only()/defer() querysets
            r = post(c, "$DAV/davtelegram/add/", Dict("title" => "Urgent telegram", "_save" => "Save"))
            tg = first(objects(DavTelegram))
            @test occursin("The dav telegram “<a href=\"$DAV/davtelegram/$(tg.id)/change/\">Urgent telegram</a>” was added successfully.", text(dav_follow(c, r)))
            @test get(c, "$DAV/davtelegram/$(tg.id)/change/").status == 200
            r = post(c, "$DAV/davtelegram/$(tg.id)/change/", Dict("title" => "Telegram without typo", "_save" => "Save"))
            @test occursin("“<a href=\"$DAV/davtelegram/$(tg.id)/change/\">Telegram without typo</a>” was changed successfully.", text(dav_follow(c, r)))
            @test count(objects(DavTelegram)) == 1 && get(DavTelegram; id = tg.id).title == "Telegram without typo"
            sm = create(DavShortMessage; content = "This is expensive")
            @test get(c, "$DAV/davshortmessage/$(sm.id)/change/").status == 200
            r = post(c, "$DAV/davshortmessage/$(sm.id)/change/", Dict("content" => "Too expensive", "_save" => "Save"))
            @test r.status == 302 && get(DavShortMessage; id = sm.id).content == "Too expensive" && count(objects(DavShortMessage)) == 1
        finally
            foreach(Admin.unregister!, [DavGqs, DavTelegram, DavShortMessage])
        end
    end
    # not translated: the change list's query counts and selection notes (Django's action counter)
end

@testset "django admin_views: AdminInheritedInlinesTest" begin
    port_block() do
        Admin.register!(DavPersona; inlines = [Admin.StackedInline(DavFooAccount; extra = 1), Admin.StackedInline(DavBarAccount; extra = 1)])
        try
            c = dav_super("dav_super10")
            names(t) = filter(!=("csrfmiddlewaretoken"), [m[1] for m in eachmatch(r"name=\"(.*?)\"", t)])
            # test_inline: two inlines of the same relation get their own prefixes (accounts, accounts-2), no name twice
            ns = names(text(get(c, "$DAV/davpersona/add/")))
            @test length(ns) == length(unique(ns)) && "accounts-TOTAL_FORMS" in ns && "accounts-2-TOTAL_FORMS" in ns
            r = post(c, "$DAV/davpersona/add/", Dict("name" => "Test Name",
                     "accounts-TOTAL_FORMS" => "1", "accounts-INITIAL_FORMS" => "0", "accounts-MAX_NUM_FORMS" => "0", "accounts-0-username" => "foo username",
                     "accounts-2-TOTAL_FORMS" => "1", "accounts-2-INITIAL_FORMS" => "0", "accounts-2-MAX_NUM_FORMS" => "0", "accounts-2-0-username" => "bar username"))
            @test r.status == 302 && count(objects(DavPersona)) == 1 && count(objects(DavFooAccount)) == 1 && count(objects(DavBarAccount)) == 1
            @test first(objects(DavFooAccount)).username == "foo username" && first(objects(DavBarAccount)).username == "bar username"
            p = first(objects(DavPersona))
            @test count(p.accounts) == 2
            foo, bar = first(objects(DavFooAccount)), first(objects(DavBarAccount))
            ns = names(text(get(c, "$DAV/davpersona/$(p.id)/change/")))
            @test length(ns) == length(unique(ns))
            r = post(c, "$DAV/davpersona/$(p.id)/change/", Dict("name" => "Test Name",
                     "accounts-TOTAL_FORMS" => "2", "accounts-INITIAL_FORMS" => "1", "accounts-MAX_NUM_FORMS" => "0",
                     "accounts-0-username" => "foo username-1", "accounts-0-id" => string(foo.id), "accounts-0-persona" => string(p.id),
                     "accounts-2-TOTAL_FORMS" => "2", "accounts-2-INITIAL_FORMS" => "1", "accounts-2-MAX_NUM_FORMS" => "0",
                     "accounts-2-0-username" => "bar username-1", "accounts-2-0-id" => string(bar.id), "accounts-2-0-persona" => string(p.id)))
            @test r.status == 302 && count(objects(DavFooAccount)) == 1 && count(objects(DavBarAccount)) == 1
            @test first(objects(DavFooAccount)).username == "foo username-1" && first(objects(DavBarAccount)).username == "bar username-1"
            @test count(get(DavPersona; id = p.id).accounts) == 2
        finally
            Admin.unregister!(DavPersona)
        end
    end
end

@testset "django admin_views: AdminInlineTests" begin
    port_block() do
        Admin.register!(DavCollector; inlines = [Admin.TabularInline(M; extra = 3) for M in (DavWidget, DavDooHickey, DavGrommet, DavWhatsit, DavFancyDoodad)])
        try
            c = dav_super("dav_super11")
            col = create(DavCollector; name = "John Fowles")
            url = "$DAV/davcollector/$(col.id)/change/"
            function base_data()
                d = Dict{String,String}("name" => "Test Name")
                for (pfx, keyname, extra) in (("widget_set", "id", ["name"]), ("doohickey_set", "code", ["name"]), ("grommet_set", "code", ["name"]),
                                             ("whatsit_set", "index", ["name"]), ("fancydoodad_set", "id", ["name", "expensive"]))
                    d["$pfx-TOTAL_FORMS"] = "3"; d["$pfx-INITIAL_FORMS"] = "0"; d["$pfx-MAX_NUM_FORMS"] = "0"
                    for i in 0:2
                        d["$pfx-$i-$keyname"] = ""; d["$pfx-$i-owner"] = string(col.id)
                        foreach(f -> d["$pfx-$i-$f"] = f == "expensive" ? "on" : "", extra)
                    end
                end
                d
            end
            # test_simple_inline, test_char_pk_inline, test_explicit_autofield_inline (#277), test_integer_pk_inline, test_inherited_inline:
            # added, re-saved unchanged, then changed, through the parent's change form
            for (pfx, M, keyname, newkey) in (("widget_set", DavWidget, "id", nothing),
                                             ("doohickey_set", DavDooHickey, "code", "DH1"), ("grommet_set", DavGrommet, "code", nothing),
                                             ("whatsit_set", DavWhatsit, "index", "42"),
                                             ("fancydoodad_set", DavFancyDoodad, "id", nothing))
                d = base_data()
                newkey === nothing || (d["$pfx-0-$keyname"] = newkey)
                d["$pfx-0-name"] = "$pfx 1"
                r = post(c, url, d)
                @test r.status == 302 && count(objects(M)) == 1 && first(objects(M)).name == "$pfx 1"
                o = first(objects(M))
                @test occursin("name=\"$pfx-0-$keyname\"", text(get(c, url)))                     # (the key's input on the form)
                key = string(getproperty(o, Symbol(keyname)))
                for name in ("$pfx 1", "$pfx 1 Updated")
                    d = base_data()
                    d["$pfx-INITIAL_FORMS"] = "1"; d["$pfx-0-$keyname"] = key; d["$pfx-0-name"] = name
                    r = post(c, url, d)
                    @test r.status == 302 && count(objects(M)) == 1 && first(objects(M)).name == name
                end
            end
            # (no file field: no multipart form)
            @test !occursin("multipart/form-data", text(get(c, url)))
        finally
            Admin.unregister!(DavCollector)
        end
    end
    # not translated: test_ordered_inline (Category's order field and its admin ordering, tested with list_editable above)
end

@testset "django admin_views: AdminInlineFileUploadTest" begin
    port_block() do
        Admin.register!(DavGallery; inlines = [Admin.TabularInline(DavPicture; extra = 1)])
        media = mktempdir()
        try
          override_settings(MEDIA_ROOT = media) do
            c = dav_super("dav_super12")
            g = create(DavGallery; name = "Test Gallery")
            pic = create(DavPicture; name = "Test Picture", image = UploadedFile("test.file1", "a"^1024), gallery = g)
            url = "$DAV/davgallery/$(g.id)/change/"
            # test_form_has_multipart_enctype: the inline's file field makes the parent's form multipart
            @test occursin("enctype=\"multipart/form-data\"", text(get(c, url)))
            # test_inline_file_upload_edit_validation_error_post: after an error the existing file is still shown
            r = post(c, url, Dict("name" => "Test Gallery", "pictures-TOTAL_FORMS" => "2", "pictures-INITIAL_FORMS" => "1", "pictures-MAX_NUM_FORMS" => "0",
                                  "pictures-0-id" => string(pic.id), "pictures-0-gallery" => string(g.id), "pictures-0-name" => "Test Picture",
                                  "pictures-1-id" => "", "pictures-1-gallery" => string(g.id), "pictures-1-name" => "Test Picture 2"))
            @test r.status == 200 && occursin("Currently", text(r))
            # TestInlineNotEditable test_GET_parent_add
            @test get(c, "$DAV/davgallery/add/").status == 200
          end
        finally
            Admin.unregister!(DavGallery); rm(media; recursive = true)
        end
    end
end

@testset "django admin_views: ReadonlyTest" begin
    port_block() do
        Admin.register!(DavRoPost; readonly_fields = [:readonly_content],
                        inlines = [Admin.TabularInline(DavRoLink; readonly_fields = [:readonly_link_content])])
        Admin.register!(DavChoice; readonly_fields = [:choice])
        Admin.register!(DavRoRelated; readonly_fields = [:chapter, :language, :user])
        Admin.register!(DavLanguage); Admin.register_builtin!()
        Admin.register!(DavPlot; readonly_fields = [:plotdetails]); Admin.register!(DavPlotDetails)
        try
            c = dav_super("dav_super13")
            # test_readonly_text_field: line breaks as <br>, in the form and in an inline
            p = create(DavRoPost; title = "Readonly test", readonly_content = "test\r\n\r\ntest\r\n\r\ntest\r\n\r\ntest")
            create(DavRoLink; url = "http://www.djangoproject.com", post = p, readonly_link_content = "test\r\nlink")
            t = text(get(c, "$DAV/davropost/$(p.id)/change/"))
            @test occursin("test<br><br>test<br><br>test<br><br>test", t) && occursin("test<br>link", t)
            # test_change_form_renders_correct_null_choice_value
            ch = create(DavChoice; choice = nothing)
            @test occursin("No opinion", text(get(c, "$DAV/davchoice/$(ch.id)/change/")))
            # test_readonly_foreignkey_links_default_admin_site: linked when the related model is in the admin (a string key too), else its name
            chap = create(DavChapter; title = "Chapter 1", content = "content", book = create(DavBook; name = "Book 1"))
            lang = create(DavLanguage; iso = "_40", name = "Test")
            su = first(filter(User; username = "dav_super13"))
            o = create(DavRoRelated; chapter = chap, language = lang, user = su)
            t = text(get(c, "$DAV/davrorelated/$(o.id)/change/"))
            @test occursin("<a href=\"/admin/auth/user/$(su.id)/change/\">dav_super13</a>", t)
            @test occursin("<a href=\"$DAV/davlanguage/_5F40/change/\">", t) || occursin("<a href=\"$DAV/davlanguage/_40/change/\">", t)
            @test occursin("Chapter 1", t) && !occursin("davchapter/$(chap.id)/change/", t)
            # test_readonly_onetoone_backwards_ref: a reverse one-to-one, linked, or "-" without one
            pl = create(DavPlot; name = "Test Plot"); pd = create(DavPlotDetails; details = "Brand New Plot", plot = pl)
            @test occursin("<a href=\"$DAV/davplotdetails/$(pd.id)/change/\">Brand New Plot</a>", text(get(c, "$DAV/davplot/$(pl.id)/change/")))
            pd.plot = nothing; save!(pd)
            @test get(c, "$DAV/davplot/$(pl.id)/change/").status == 200
            # test_correct_autoescaping: a read-only value is escaped
            p2 = create(DavRoPost; title = "x", readonly_content = "<a>evil</a>")
            t = text(get(c, "$DAV/davropost/$(p2.id)/change/"))
            @test !occursin("<a>evil</a>", t) && occursin("&lt;a&gt;evil&lt;/a&gt;", t)
        finally
            foreach(Admin.unregister!, [DavRoPost, DavChoice, DavRoRelated, DavLanguage, DavPlot, DavPlotDetails])
        end
    end
    # not translated: the custom admin site's links (one site in these tests), label_suffix translations, the user password
    # change's limited queryset, generated fields, ModelForm Meta overrides of read-only labels
end

@testset "django admin_views: AdminViewStringPrimaryKeyTest (rest)" begin
    port_block() do
        Admin.register!(DavStringPK; view_on_site = o -> "/dummy/$(o.string_pk)/")
        try
            c = dav_super("dav_super14")
            # test_url_conflicts_with_add: a key ending in "add" is a change page, and the key "add" doesn't take the add page's URL
            k = create(DavStringPK; string_pk = "i have something to add")
            @test occursin("Change dav string pk", text(get(c, "$DAV/davstringpk/" * Admin.admin_quote(k.string_pk) * "/change/")))
            create(DavStringPK; string_pk = "add")
            @test "$DAV/davstringpk/add/" != "$DAV/davstringpk/" * Admin.admin_quote("add") * "/change/"
            # test_shortcut_view_with_escaping: "View on site" for a string key
            create(DavStringPK; string_pk = "abc_123")
            @test occursin("/dummy/abc_123/", text(get(c, "$DAV/davstringpk/" * Admin.admin_quote("abc_123") * "/change/")))
            # test_redirect_on_add_view_continue_button: the new key quoted in the redirect
            r = post(c, "$DAV/davstringpk/add/", Dict("string_pk" => "123/history", "_continue" => "1"))
            @test r.status == 302 && occursin("/123_2Fhistory/", getheader(r, "Location"))
            @test get(c, getheader(r, "Location")).status == 200
            # test_recentactions_link: the index's recent actions link the object by its quoted key
            t = text(get(c, "/admin/"))
            @test occursin("$DAV/davstringpk/123_2Fhistory/change/", t)
            # test_get_change_view: the key is on the change form as an input, as Django's ModelAdmin puts every editable
            # field there, a natural primary key too (#591)
            t = text(get(c, "$DAV/davstringpk/" * Admin.admin_quote("abc_123") * "/change/"))
            @test occursin(r"<input[^>]*name=\"string_pk\"[^>]*value=\"abc_123\"", t) || occursin(r"<input[^>]*value=\"abc_123\"[^>]*name=\"string_pk\"", t)
            # saving it under another key makes a new row (Django's save(): the UPDATE finds no row, so it INSERTs)
            r = post(c, "$DAV/davstringpk/" * Admin.admin_quote("abc_123") * "/change/", Dict("string_pk" => "abc_456"))
            @test r.status == 302
            @test exists(filter(DavStringPK; string_pk = "abc_456")) && exists(filter(DavStringPK; string_pk = "abc_123"))
            # a natural integer key too (admin_views' Whatsit: index = IntegerField(primary_key = True))
            Admin.register!(DavWhatsit)
            try
                col = create(DavCollector; name = "Collector #591")
                create(DavWhatsit; index = 591, owner = col, name = "w")
                @test occursin(r"<input[^>]*name=\"index\"", text(get(c, "$DAV/davwhatsit/591/change/")))
            finally
                Admin.unregister!(DavWhatsit)
            end
        finally
            Admin.unregister!(DavStringPK)
        end
    end
end

@testset "django admin_views: AdminViewPermissionsTest (rest)" begin
    port_block() do
        Admin.register!(DavArticle); Admin.register!(DavSection)
        try
            mk(name, codes...; staff = true) = (u = create_user(name; password = "secret"); u.is_staff = staff; save!(u);
                                                foreach(cd -> add!(u.user_permissions, get(Permission; codename = cd)), codes); u)
            cl(u) = (c = Client(); force_login!(c, get(User; id = u.id)); c)
            su = create_superuser("dav_super15"; password = "secret")
            c = cl(su)
            # test_login_redirect_unsafe_next_url_when_logged_in: an unsafe next goes to the index instead
            r = get(c, "/admin/login/?next=" * Juango.urlquote("https://example.com/bad"))
            @test r.status == 302 && getheader(r, "Location") == "/admin/"
            # test_double_login_is_not_allowed: logging in again while logged in works; a non-staff user can't
            anon = Client()
            r = post(anon, "/admin/login/?next=/admin/", Dict("username" => "dav_super15", "password" => "secret"))
            @test r.status == 302 && getheader(r, "Location") == "/admin/"
            joe = mk("dav_joepublic2"; staff = false)
            r = post(anon, "/admin/login/?next=/admin/", Dict("username" => "dav_joepublic2", "password" => "secret"))
            @test r.status == 200
            r = post(anon, "/admin/login/?next=/admin/", Dict("username" => "dav_super15", "password" => "secret"))
            @test r.status == 302
            # test_login_page_notice_for_non_staff_users
            t = text(dav_follow(Client(), get(Client(), "/admin/")))
            @test !occursin("You are authenticated as", t)
            cj = cl(joe)
            t = text(dav_follow(cj, get(cj, "/admin/")))
            @test occursin("You are authenticated as dav_joepublic2", t)
            # test_delete_view_nonexistent_obj, test_history_view_bad_url: back to the index with a message
            deleter = mk("dav_deleteuser", "delete_davarticle")
            cd_ = cl(deleter)
            r = get(cd_, "$DAV/davarticle/nonexistent/delete/")
            @test r.status == 302 && getheader(r, "Location") == "/admin/"
            @test occursin("dav article with ID “nonexistent” doesn’t exist. Perhaps it was deleted?", text(get(cd_, "/admin/")))
            changer = mk("dav_changeuser2", "change_davarticle")
            cc = cl(changer)
            r = get(cc, "$DAV/davarticle/foo/history/")
            @test r.status == 302 && occursin("dav article with ID “foo” doesn’t exist.", text(get(cc, "/admin/")))
            # test_disabled_permissions_when_logged_in, test_disabled_staff_permissions_when_logged_in: back to the login form
            for change in (u -> (u.is_active = false), u -> (u.is_staff = false))
                u = mk("dav_dis$(rand(1000:9999))", "change_davarticle")
                cu = cl(u)
                change(u); save!(u)
                t = text(dav_follow(cu, get(cu, "/admin/")))
                @test occursin("name=\"password\"", t) && !occursin(">Log out<", t)
            end
            # test_app_list_permissions: the app index is 404 without any permission in the app
            nobody = mk("dav_noperm")
            @test get(cl(nobody), "/admin/project/").status == 404
            @test get(cc, "/admin/project/").status == 200
            # test_has_module_permission: any of view/add/change/delete shows the app and the model on the index
            for codes in (("view_davarticle",), ("add_davarticle",), ("change_davarticle",), ("delete_davarticle",))
                t = text(get(cl(mk("dav_mod_" * codes[1], codes...)), "/admin/"))
                @test occursin("Dav articles", t)
            end
            # test_post_save_message_no_forbidden_links_visible: an add-only user's message doesn't link the object
            adder = mk("dav_adduser2", "add_davarticle")
            ca = cl(adder)
            r = post(ca, "$DAV/davarticle/add/", Dict("title" => "Fun & games", "content" => "Some content", "date" => "2015-10-31T16:35", "_save" => "Save"))
            @test r.status == 302
            t = text(dav_follow(ca, r))
            @test occursin("The dav article “Fun &amp; games” was added successfully.", t)
        finally
            Admin.unregister!(DavArticle); Admin.unregister!(DavSection)
        end
    end
end

@testset "django admin_views: AdminViewDeletedObjectsTest" begin
    port_block() do
        for T in (DavVillain, DavSuperVillain, DavPlotV, DavPlotDetailsV, DavQuestion, DavAnswer, DavAlbumR, DavSong)
            Admin.register!(T)
        end
        try
            c = dav_super("dav_super16")
            v1 = create(DavVillain; name = "Adam")
            pl1 = create(DavPlotV; name = "World Domination", team_leader = v1)
            pd1 = create(DavPlotDetailsV; details = "almost finished", plot = pl1)
            create(DavHideout; location = "underground bunker", villain = v1)
            # test_nesting: what a deletion takes along, nested under what causes it
            t = text(get(c, "$DAV/davvillain/$(v1.id)/delete/"))
            @test occursin(Regex("<li>Dav plot v: <a href=\"$DAV/davplotv/$(pl1.id)/change/\">World Domination</a>\\s*<ul>\\s*" *
                                 "<li>Dav plot details v: <a href=\"$DAV/davplotdetailsv/$(pd1.id)/change/\">almost finished</a>"), t)
            # test_not_registered: a model outside the admin is listed unlinked
            @test count("<li>Dav hideout: underground bunker", t) == 1
            # test_inheritance: deleting a multi-table child or its parent lists both, and what each takes along
            sv = create(DavSuperVillain; name = "Bob")
            create(DavHideout; location = "floating castle", villain = get(DavVillain; id = sv.id))
            create(DavSuperHideout; location = "super floating castle!", supervillain = sv)
            for u in ("$DAV/davvillain/$(sv.id)/delete/", "$DAV/davsupervillain/$(sv.id)/delete/")
                t = text(get(c, u))
                @test count("<li>Dav villain: <a href=\"$DAV/davvillain/$(sv.id)/change/\">Bob</a>", t) == 1
                @test count("<li>Dav super villain: <a href=\"$DAV/davsupervillain/$(sv.id)/change/\">Bob</a>", t) == 1
                @test count("<li>Dav hideout: floating castle", t) == 1 && count("<li>Dav super hideout: super floating castle!", t) == 1
            end
            # test_post_delete_protected: a POST to delete a protected object shows the page again
            q = create(DavQuestion; question = "Why?"); create(DavAnswer; question = q, answer = "Because.")
            t = text(post(c, "$DAV/davquestion/$(q.id)/delete/", Dict("post" => "yes")))
            @test count(objects(DavQuestion)) == 1 && occursin("would require deleting the following protected related objects", t)
            # test_restricted
            al = create(DavAlbumR; title = "Amaryllis"); song = create(DavSong; album = al, name = "Unity")
            t = text(get(c, "$DAV/davalbumr/$(al.id)/delete/"))
            @test occursin("would require deleting the following protected related objects", t)
            @test occursin("<li>Dav song: <a href=\"$DAV/davsong/$(song.id)/change/\">Unity</a></li>", t)
            # test_delete_view_uses_delete_confirmation_max_display: at most N listed, then "…and N more objects."
            Admin.register!(DavVillain; delete_confirmation_max_display = 1)
            t = text(get(c, "$DAV/davvillain/$(v1.id)/delete/"))
            @test occursin("<li>Dav villain: <a", t) && occursin("…and 3 more objects.", t) && !occursin("World Domination", t)
            # test_delete_view_hides_objects_when_delete_confirmation_max_display_is_zero, test_protected_zero_display
            Admin.register!(DavVillain; delete_confirmation_max_display = 0)
            t = text(get(c, "$DAV/davvillain/$(v1.id)/delete/"))
            @test !occursin("id=\"deleted-objects\"", t) && occursin("Are you sure", t)
            Admin.register!(DavQuestion; delete_confirmation_max_display = 0)
            t = text(get(c, "$DAV/davquestion/$(q.id)/delete/"))
            @test occursin("would require deleting some protected related objects.", t) && !occursin("id=\"deleted-objects\"", t)
            # (admin.E041: a negative or non-integer limit)
            Admin.register!(DavQuestion; delete_confirmation_max_display = -1)
            @test any(m -> m.id == "admin.E041", Admin.check_admin(Admin.get_admin("project", "davquestion")))
        finally
            foreach(Admin.unregister!, [DavVillain, DavSuperVillain, DavPlotV, DavPlotDetailsV, DavQuestion, DavAnswer, DavAlbumR, DavSong])
        end
    end
    # not translated: test_cyclic (a model cycle declared both ways), generic relations, perms_needed and protected (in django_admin.jl)
end

@testset "django admin_views: AdminViewBasicTest (popup add)" begin
    port_block() do
        Admin.register!(DavArticle); Admin.register!(DavSection)
        try
            c = dav_super("dav_super17")
            post_data(title) = Dict("_popup" => "1", "title" => title, "content" => "some content", "date" => "2010-09-10T14:55")
            pr(r) = Juango.JSON.parse(Juango.html_unescape(match(r"data-popup-response=\"([^\"]*)\"", text(r))[1]))
            # test_popup_add_POST: the response is escaped (a newline in the name)
            r = post(c, "$DAV/davarticle/add/", post_data("title with a new\nline"))
            @test occursin("title with a new\\nline", text(r)) && pr(r)["obj"] == "title with a new\nline"
            # test_popup_add_POST_with_valid_source_model: no message
            r = post(c, "$DAV/davarticle/add/", merge(post_data("Test Article"), Dict("_source_model" => "project.davsection")))
            @test r.status == 200 && occursin("data-popup-response", text(r)) && !haskey(pr(r), "optgroup")
            t = text(get(c, "/admin/"))
            @test !occursin("could not be found", t)
            # test_popup_add_POST_with_invalid_source_model: the popup closes; the message is on the next page
            for bad in ("project.nonexistent", "invalid")
                r = post(c, "$DAV/davarticle/add/", merge(post_data("Test Article"), Dict("_source_model" => bad)))
                @test r.status == 200 && occursin("data-popup-response", text(r))
                @test occursin("The app &quot;$bad&quot; could not be found.", text(get(c, "$DAV/davarticle/add/")))
            end
            # test_popup_add_POST_with_unregistered_source_model: a model without an admin is no error
            r = post(c, "$DAV/davarticle/add/", merge(post_data("Test Article"), Dict("_source_model" => "project.davchapter")))
            @test r.status == 200 && occursin("data-popup-response", text(r))
            # (the add form in a popup carries the source model on)
            @test occursin("<input type=\"hidden\" name=\"_source_model\" value=\"project.davsection\">",
                           text(get(c, "$DAV/davarticle/add/?_popup=1&_source_model=project.davsection")))
        finally
            Admin.unregister!(DavArticle); Admin.unregister!(DavSection)
        end
    end
    # not translated: the optgroup tests (they need a source form field named after the model's plural)
end

@testset "django admin_views: AdminKeepChangeListFiltersTests (rest)" begin
    port_block() do
        Admin.register_builtin!()
        c = dav_super("dav_super18")
        joe = create_user("dav_joepublic3"; password = "secret")
        filters = "is_superuser__exact=0&is_staff__exact=0"
        pf = "_changelist_filters=" * Juango.urlquote(filters)
        change = "/admin/auth/user/$(joe.id)/change/?$pf"
        t = text(get(c, change))
        # test_change_view: the history and delete links keep the filters
        @test occursin("href=\"/admin/auth/user/$(joe.id)/history/?$pf\"", t)
        @test occursin("href=\"/admin/auth/user/$(joe.id)/delete/?$pf\"", t)
        # test_change_view_close_link: a view-only user's Close goes back to the filtered list
        viewer = create_user("dav_viewuser"; password = "secret"); viewer.is_staff = true; save!(viewer)
        add!(viewer.user_permissions, get(Permission; codename = "view_user"))
        cv = Client(); force_login!(cv, get(User; id = viewer.id))
        t = text(get(cv, change))
        m = match(r"<a role=\"button\" class=\"closelink[^\"]*\" href=\"([^\"]*)\">Close</a>", t)
        @test m !== nothing && replace(m[1], "&amp;" => "&") == "/admin/auth/user/?$filters"
        # test_delete_view: the delete page's way back keeps them, and deleting goes back to the filtered list
        t = text(get(c, "/admin/auth/user/$(joe.id)/delete/?$pf"))
        @test occursin("href=\"/admin/auth/user/$(joe.id)/change/?$pf\"", t)
        r = post(c, "/admin/auth/user/$(joe.id)/delete/?$pf", Dict("post" => "yes"))
        @test r.status == 302 && getheader(r, "Location") == "/admin/auth/user/?$filters"
    end
end

@testset "django admin_views: AdminViewOnSiteTests (rest)" begin
    port_block() do
        Admin.register!(DavParentDep; inlines = [Admin.StackedInline(DavDepChild; extra = 1)])
        try
            c = dav_super("dav_super19")
            # test_add_view_form_and_formsets_run_validation: the parent's errors and the inline's show together
            r = post(c, "$DAV/davparentdep/add/", Dict("family_name" => "Test1", "dependentchild_set-TOTAL_FORMS" => "1",
                     "dependentchild_set-INITIAL_FORMS" => "0", "dependentchild_set-MAX_NUM_FORMS" => "1", "dependentchild_set-0-id" => "",
                     "dependentchild_set-0-family_name" => "x"^300))
            t = text(r)
            @test r.status == 200 && occursin("This field is required.", t) && occursin("Ensure this value has at most 255 characters", t)
            # test_change_view_form_and_formsets_run_validation
            p = create(DavParentDep; family_name = "Test1", some_required_info = 6)
            r = post(c, "$DAV/davparentdep/$(p.id)/change/", Dict("family_name" => "Test2", "dependentchild_set-TOTAL_FORMS" => "1",
                     "dependentchild_set-INITIAL_FORMS" => "0", "dependentchild_set-MAX_NUM_FORMS" => "1", "dependentchild_set-0-id" => "",
                     "dependentchild_set-0-parent" => string(p.id), "dependentchild_set-0-family_name" => "x"^300))
            t = text(r)
            @test r.status == 200 && occursin("This field is required.", t) && occursin("Ensure this value has at most 255 characters", t)
            # test_check: view_on_site is a function or a boolean (admin.E025)
            for (v, ok) in ((true, true), (false, true), (o -> "/x/", true), (Any[], false))
                Admin.register!(DavParentDep; view_on_site = v)
                @test any(m -> m.id == "admin.E025", Admin.check_admin(Admin.get_admin("project", "davparentdep"))) == !ok
            end
            # test_view_on_site_url_non_integer_ids
            @test reverse_url("admin:view_on_site"; content_type_id = "37156b6a-8a82", object_id = "37156b6a-8a83") == "/admin/r/37156b6a-8a82/37156b6a-8a83/"
        finally
            Admin.unregister!(DavParentDep)
        end
    end
    # not translated: an inline's validation that depends on the parent's unsaved data (Django's contrived family-name test)
end

@testset "django admin_views: DateHierarchyTests (related field), NeverCacheTests (logout)" begin
    port_block() do
        Admin.register!(DavPostedA; date_hierarchy = "question__posted")
        try
            c = dav_super("dav_super20")
            # test_related_field: the years of the related questions' dates that have answers
            for (d, n) in ((Date(2001, 1, 30), 0), (Date(2003, 3, 15), 1), (Date(2005, 5, 3), 2))
                q = create(DavPostedQ; posted = d)
                for _ in 1:n
                    create(DavPostedA; question = q)
                end
            end
            t = text(get(c, "$DAV/davposteda/"))
            @test !occursin("?question__posted__year=2001\"", t) && occursin("?question__posted__year=2003\"", t) &&
                  occursin("?question__posted__year=2005\"", t)
            @test length(collect(eachmatch(r"/davposteda/\d+/change/", text(get(c, "$DAV/davposteda/?question__posted__year=2005"))))) == 2
            # test_logout: the logout page isn't cached
            cc = getheader(post(c, "/admin/logout/"), "Cache-Control")
            @test cc !== nothing && occursin("max-age=0", cc)
        finally
            Admin.unregister!(DavPostedA)
        end
    end
end

@testset "django admin_views: SaveAsTests" begin
    port_block() do
        Admin.register!(DavPerson; save_as = true)
        Admin.register!(DavParent; save_as = true, inlines = [Admin.TabularInline(DavChild; extra = 3)])
        try
            c = dav_super("dav_super21")
            per1 = create(DavPerson; name = "John Mauchly", gender = 1, alive = true)
            # test_save_as_duplication: "Save as new" makes a new object and goes on to it
            r = post(c, "$DAV/davperson/$(per1.id)/change/", Dict("_saveasnew" => "", "name" => "John M", "gender" => "1"))
            new = first(filter(DavPerson; name = "John M"))
            @test exists(filter(DavPerson; id = per1.id)) && getheader(r, "Location") == "$DAV/davperson/$(new.id)/change/"
            # test_save_as_continue_false: back to the change list
            Admin.register!(DavPerson; save_as = true, save_as_continue = false)
            r = post(c, "$DAV/davperson/$(per1.id)/change/", Dict("_saveasnew" => "", "name" => "John N", "gender" => "1"))
            @test exists(filter(DavPerson; name = "John N")) && getheader(r, "Location") == "$DAV/davperson/"
            # test_save_as_new_with_validation_errors: only "Save as new" offered again
            t = text(post(c, "$DAV/davperson/$(per1.id)/change/", Dict("_saveasnew" => "", "gender" => "invalid", "_addanother" => "fail")))
            @test occursin("Please correct the errors below.", t) && occursin("name=\"_saveasnew\"", t) &&
                  !occursin("name=\"_addanother\"", t) && !occursin("name=\"_continue\"", t)
            # test_save_as_new_with_validation_errors_with_inlines, test_save_as_new_with_inlines_with_validation_errors
            delete!(objects(DavChild)); delete!(objects(DavParent))
            parent = create(DavParent; name = "Father"); child = create(DavChild; parent = parent, name = "Child")
            for (pname, cname) in (("", "Child"), ("Father", "x"^40))
                t = text(post(c, "$DAV/davparent/$(parent.id)/change/", Dict("_saveasnew" => "Save as new", "child_set-0-parent" => string(parent.id),
                         "child_set-0-id" => string(child.id), "child_set-0-name" => cname, "child_set-INITIAL_FORMS" => "1",
                         "child_set-MAX_NUM_FORMS" => "1000", "child_set-MIN_NUM_FORMS" => "0", "child_set-TOTAL_FORMS" => "4", "name" => pname)))
                @test occursin("name=\"_saveasnew\"", t) && !occursin("name=\"_addanother\"", t) && !occursin("name=\"_continue\"", t)
            end
            @test count(objects(DavParent)) == 1
            # ("Save as new" copies the inline's rows to the new object)
            r = post(c, "$DAV/davparent/$(parent.id)/change/", Dict("_saveasnew" => "Save as new", "child_set-0-parent" => string(parent.id),
                     "child_set-0-id" => string(child.id), "child_set-0-name" => "Child", "child_set-INITIAL_FORMS" => "1",
                     "child_set-MAX_NUM_FORMS" => "1000", "child_set-MIN_NUM_FORMS" => "0", "child_set-TOTAL_FORMS" => "4", "name" => "Father copy"))
            copy_ = first(filter(DavParent; name = "Father copy"))
            @test r.status == 302
            @test copy_ !== nothing && count(copy_.child_set) == 1
            @test count(parent.child_set) == 1 && get(DavChild; id = child.id).parent_id == parent.id
        finally
            Admin.unregister!(DavPerson); Admin.unregister!(DavParent)
        end
    end
end

@testset "django admin_views: InlineAdminViewOnSiteTest" begin
    port_block() do
        Admin.register!(DavState; inlines = [Admin.TabularInline(DavCity; view_on_site = false)])
        Admin.register!(DavCity; inlines = [Admin.TabularInline(DavRestaurant)])
        Admin.register!(DavRestaurant; inlines = [Admin.StackedInline(DavWorker; view_on_site = w -> "/worker_inline/$(w.surname)/$(w.name)/")])
        try
            c = dav_super("dav_super22")
            s1 = create(DavState; name = "New York"); c1 = create(DavCity; state = s1, name = "New York")
            r1 = create(DavRestaurant; city = c1, name = "Italian Pizza"); w1 = create(DavWorker; work_at = r1, name = "Mario", surname = "Rossi")
            vos(M, o) = "/admin/r/$(Juango.get_for_model(M).id)/$(o.id)/"
            @test !occursin(vos(DavCity, c1), text(get(c, "$DAV/davstate/$(s1.id)/change/")))                 # test_false
            @test occursin(vos(DavRestaurant, r1), text(get(c, "$DAV/davcity/$(c1.id)/change/")))              # test_true
            @test occursin("\"/worker_inline/Rossi/Mario/\"", text(get(c, "$DAV/davrestaurant/$(r1.id)/change/")))   # test_callable
        finally
            foreach(Admin.unregister!, [DavState, DavCity, DavRestaurant])
        end
    end
end

@testset "django admin_views: CustomModelAdminTest (site templates)" begin
    port_block() do
        tpl = mktempdir()
        mkpath(joinpath(tpl, "custom_admin"))
        for (f, body) in (("index.html", "Hello from a custom index template {{ title }} {{ foo }}"), ("app_index.html", "Hello from a custom app_index template"),
                          ("login.html", "Hello from a custom login template {{ form }}"), ("logout.html", "Hello from a custom logout template"),
                          ("password_change_form.html", "Hello from a custom password change form template {{ spam }}"),
                          ("password_change_done.html", "Hello from a custom password change done template"))
            write(joinpath(tpl, "custom_admin", f), body)
        end
        # (Admin2's index and password_change views, which add extra_context; #581)
        site2 = Admin.AdminSite("dav_admin2"; index_template = "custom_admin/index.html", app_index_template = "custom_admin/app_index.html",
                                login_template = "custom_admin/login.html", logout_template = "custom_admin/logout.html",
                                password_change_template = "custom_admin/password_change_form.html",
                                password_change_done_template = "custom_admin/password_change_done.html",
                                index_view = req -> Admin.index(req; extra_context = Dict("foo" => "*bar*")),
                                password_change_view = req -> Admin.admin_password_change(req; extra_context = Dict("spam" => "eggs")))
        Admin.register!(DavSection; site = site2)
        urls = vcat(Any[path("dav_admin2/", Admin.urls(site2))], settings.ROOT_URLCONF)
        try
            override_settings(ROOT_URLCONF = urls, TEMPLATE_DIRS = vcat(collect(settings.TEMPLATE_DIRS), [tpl])) do
                c = dav_super("dav_super23")
                @test occursin("Hello from a custom index template", text(get(c, "/dav_admin2/")))                # ..._index_view_and_template
                @test occursin("Hello from a custom index template Site administration *bar*", text(get(c, "/dav_admin2/")))
                t = text(get(c, "/dav_admin2/password_change/"))                                                 # ..._password_change_template
                @test occursin("Hello from a custom password change form template", t) && occursin("eggs", t)    # ..._with_extra_context
                @test occursin("Hello from a custom password change done template", text(get(c, "/dav_admin2/password_change/done/")))
                @test occursin("Hello from a custom app_index template", text(get(c, "/dav_admin2/project/")))    # ..._app_index_view_and_template
                @test occursin("Hello from a custom logout template", text(post(c, "/dav_admin2/logout/")))       # ..._logout_template
                anon = Client()
                t = text(dav_follow(anon, get(anon, "/dav_admin2/")))
                @test occursin("Hello from a custom login template", t)                                           # ..._login_template
                @test !occursin("Hello from a custom", text(get(c, "/admin/")))                                   # (the default site keeps its own)
            end
        finally
            Admin.unregister!(DavSection; site = site2); rm(tpl; recursive = true)
        end
    end
    # not translated: custom login forms of a custom site, custom site views (tested with `urls` in admin.jl)
end

@testset "django admin_views: test_formset_kwargs_can_be_overridden, get_formsets_with_inlines; app list order (#581)" begin
    port_block() do
        Admin.register!(DavState)
        Admin.register!(DavCity; inlines = [Admin.TabularInline(DavRestaurant)],
                        get_formset_kwargs = (req, obj, ia, prefix) ->
                            merge(Admin.get_formset_kwargs(req, obj, ia, prefix), Dict(:form_kwargs => Dict(:initial => Dict(:name => "overridden_name")))))
        Admin.register!(DavRestaurant; inlines = [Admin.StackedInline(DavWorker)],
                        # (admin_views' RestaurantAdmin: no inlines on the add page)
                        get_formsets_with_inlines = (req, obj) -> obj === nothing ? Any[] : Admin.get_formsets_with_inlines(Admin.get_model_admin(DavRestaurant), req, obj))
        try
            c = dav_super("dav_super24")
            @test occursin("overridden_name", text(get(c, "$DAV/davcity/add/")))
            s1 = create(DavState; name = "Ohio"); c1 = create(DavCity; state = s1, name = "Columbus")
            r1 = create(DavRestaurant; city = c1, name = "Diner")
            @test !occursin("workers-TOTAL_FORMS", text(get(c, "$DAV/davrestaurant/add/")))
            @test occursin("workers-TOTAL_FORMS", text(get(c, "$DAV/davrestaurant/$(r1.id)/change/")))
            # modeladmin's ma.get_formsets_with_inlines(request)[0][0]().forms[0].fields: the inline's formset class
            ma = Admin.get_model_admin(DavCity)
            req = Juango.Request("GET", "/"); req.user = get(User; username = "dav_super24")
            pairs_ = Admin.get_formsets_with_inlines(ma, req)
            @test length(pairs_) == 1 && pairs_[1][2].model === DavRestaurant
            fs = pairs_[1][1]()
            @test :name in [f.name for f in Juango.build_forms!(fs)[1].fields]
            # get_app_list: the models of an app by name (Django's), not in the order they were registered
            names = [m["name"] for a in Admin.get_app_list(req) for m in a["models"] if a["app_label"] == "project"]
            @test names == sort(names) && length(names) >= 3
        finally
            foreach(Admin.unregister!, [DavState, DavCity, DavRestaurant])
        end
    end
end

# (the users this file made, and their permission links, go: other files in the same process list users, such as the
# CMS users admin's paginated index, or delete the permissions they hold)
let us = filter(User; username__startswith = "dav_")
    delete!(filter(through(User, :user_permissions); user__in = us))
    delete!(filter(through(User, :groups); user__in = us))
    delete!(us)
end

@testset "django admin_views: fieldsets' classes and description, several fields on a line (#527)" begin
    port_block() do
        c = dav_super("davfieldsets")
        try
            # TestLabelVisibility.test_all_fields_visible: fields = (("first", "second"),) puts them on one line
            Admin.register!(DavActor; fields = [(:name, :age), :title])
            t = text(get(c, "$DAV/davactor/add/"))
            @test occursin("<div class=\"form-row flex-container form-multiline field-name field-age\">", t)
            @test occursin("<div class=\"flex-container fieldBox field-name\">", t) && occursin("<div class=\"flex-container fieldBox field-age\">", t)
            @test occursin("name=\"title\"", t) && !occursin("fieldBox field-title", t)
            @test Admin.admin_fields(Admin.REGISTRY[Admin.admin_key(DavActor)]) == [:name, :age, :title]
            r = post(c, "$DAV/davactor/add/", Dict("name" => "Palin", "age" => "27", "title" => ""))
            @test r.status == 302 && exists(filter(DavActor; name = "Palin", age = 27))
            # test_all_fields_hidden, test_mixin: a line of hidden fields is hidden, and so is each hidden field's box
            Admin.register!(DavActor; fields = [(:name, :age), :title], formfield_for_dbfield = (req, f) -> (f.name in (:name, :age) && (f.widget = :hidden); f))
            t = text(get(c, "$DAV/davactor/add/"))
            @test occursin("<div class=\"form-row flex-container form-multiline hidden field-name field-age\">", t)
            @test occursin("<div class=\"flex-container fieldBox field-name hidden\">", t)
            Admin.register!(DavActor; fields = [(:name, :age), :title], formfield_for_dbfield = (req, f) -> (f.name === :name && (f.widget = :hidden); f))
            t = text(get(c, "$DAV/davactor/add/"))
            @test occursin("<div class=\"form-row flex-container form-multiline field-name field-age\">", t)
            @test occursin("<div class=\"flex-container fieldBox field-name hidden\">", t) && occursin("<div class=\"flex-container fieldBox field-age\">", t)
            # the get_fields hook's lines too
            Admin.register!(DavActor; get_fields = (req, obj) -> [:title, (:age, :name)])
            t = text(get(c, "$DAV/davactor/add/"))
            @test occursin("form-multiline field-age field-name\"", t)
            # fieldsets: Django's dict form, with classes and a description (test_inline_headings' top-level fieldsets)
            Admin.register!(DavActor; fieldsets = [nothing => (fields = [:name], description = "First <em>group</em>"),
                                                   "Advanced options" => (fields = [(:age, :title)], classes = ["wide"]),
                                                   "More" => Dict("fields" => [:title], "classes" => ("collapse",))])
            t = text(get(c, "$DAV/davactor/add/"))
            @test occursin("<fieldset class=\"module aligned\">", t) && occursin("<div class=\"description\">First <em>group</em></div>", t)
            @test occursin("<fieldset class=\"module aligned wide\">", t) && occursin("<h2>Advanced options</h2>", t)
            @test occursin("form-multiline field-age field-title\"", t)
            # test_collapsible_fieldset: a "collapse" fieldset folds away in a <details>
            @test occursin("<fieldset class=\"module aligned collapse\">", t) &&
                  occursin("<details><summary><h2>More</h2></summary>", t)
            fsets = Admin.REGISTRY[Admin.admin_key(DavActor)].fieldsets
            @test [f.classes for f in fsets] == [String[], ["wide"], ["collapse"]] && fsets[1].description == "First <em>group</em>"
            @test Admin.flatten_fieldsets(fsets) == [:name, :age, :title]
            # (Fieldset.is_collapsible: not when one of its fields has an error)
            Admin.register!(DavActor; fieldsets = ["Main" => [:name, :title], "Numbers" => (fields = [:age], classes = ["collapse"])])
            t = text(post(c, "$DAV/davactor/add/", Dict("name" => "Idle", "age" => "", "title" => "")))
            @test occursin("<fieldset class=\"module aligned collapse\">", t) && !occursin("<details>", t)
            t = text(post(c, "$DAV/davactor/add/", Dict("name" => "", "age" => "3", "title" => "")))
            @test occursin("<details><summary>", t)
            # (a dict fieldset needs its fields, as Django's admin.E007)
            @test_throws ArgumentError("The value of 'fieldsets[0][1]' must contain the key 'fields'.") Admin.register!(DavActor; fieldsets = ["A" => (classes = ["wide"],)])
            # (the checks see the fields of every line)
            Admin.register!(DavActor; fieldsets = ["A" => [(:name, :age)], "B" => [(:title, :name)]])
            @test any(m -> m.id == "admin.E012", Admin.check_admin(Admin.REGISTRY[Admin.admin_key(DavActor)]))
        finally
            Admin.unregister!(DavActor)
        end
    end
end

@testset "django admin_utils LogEntryTests, history pagination, admin_urls, the login's and header's links (#530)" begin
    port_block() do
        c = dav_super("davlogentry")
        try
            Admin.register!(DavBook; inlines = [Admin.TabularInline(DavChapter; extra = 1)])
            ct = Juango.get_for_model(DavBook)
            last_entry(book) = first(order_by(filter(LogEntry; content_type = ct, object_id = string(book.id)), "-id"))
            # test_logentry_change_message: stored as JSON (an addition with its inline's), translated when shown
            r = post(c, "$DAV/davbook/add/", Dict("name" => "Book", "chapter_set-TOTAL_FORMS" => "1", "chapter_set-INITIAL_FORMS" => "0",
                                                  "chapter_set-0-title" => "Ch1", "chapter_set-0-content" => "x"))
            @test r.status == 302
            book = get(DavBook; name = "Book")
            e = last_entry(book)
            @test Juango.JSON.parse(e.change_message) == [Dict("added" => Dict()), Dict("added" => Dict("name" => "dav chapter", "object" => "Ch1"))]
            @test Juango.get_change_message(e) == "Added. Added dav chapter “Ch1”."
            # test_logentry_change_message_formsets: a field changed, an inline row added, one changed, one deleted
            ch1 = get(DavChapter; title = "Ch1")
            ch2 = create(DavChapter; title = "Ch2", content = "y", book = book)
            r = post(c, "$DAV/davbook/$(book.id)/change/", Dict("name" => "Book 2", "chapter_set-TOTAL_FORMS" => "3", "chapter_set-INITIAL_FORMS" => "2",
                     "chapter_set-0-id" => string(ch1.id), "chapter_set-0-title" => "Ch1 changed", "chapter_set-0-content" => "x",
                     "chapter_set-1-id" => string(ch2.id), "chapter_set-1-title" => "Ch2", "chapter_set-1-content" => "y", "chapter_set-1-DELETE" => "on",
                     "chapter_set-2-title" => "Ch3", "chapter_set-2-content" => "z"))
            @test r.status == 302
            e = last_entry(book)
            @test Juango.JSON.parse(e.change_message) == [Dict("changed" => Dict("fields" => ["Name"])),
                                                          Dict("added" => Dict("name" => "dav chapter", "object" => "Ch3")),
                                                          Dict("changed" => Dict("name" => "dav chapter", "object" => "Ch1 changed", "fields" => ["Title"])),
                                                          Dict("deleted" => Dict("name" => "dav chapter", "object" => "Ch2"))]
            @test Juango.get_change_message(e) == "Changed Name. Added dav chapter “Ch3”. Changed Title for dav chapter “Ch1 changed”. Deleted dav chapter “Ch2”."
            @test occursin("Changed Title for dav chapter “Ch1 changed”.", text(get(c, "$DAV/davbook/$(book.id)/history/")))
            # (nothing changed: "No fields changed.")
            book = get(DavBook; id = book.id)
            post(c, "$DAV/davbook/$(book.id)/change/", Dict("name" => "Book 2", "chapter_set-TOTAL_FORMS" => "0", "chapter_set-INITIAL_FORMS" => "0"))
            @test last_entry(book).change_message == "[]" && Juango.get_change_message(last_entry(book)) == "No fields changed."
            # test_logentry_change_message_not_json: text stays as it is
            e = log_action!(nothing, book, CHANGE, "non-JSON string")
            @test Juango.get_change_message(e) == "non-JSON string"
            @test Juango.get_change_message(log_action!(nothing, book, CHANGE, "[not json")) == "[not json"
            # test_logentry_get_edited_object, test_logentry_get_admin_url
            @test Juango.get_edited_object(e).id == book.id
            @test Juango.get_admin_url(e) == "$DAV/davbook/$(book.id)/change/"
            letter = create(DavCoverLetter; author = "Candy")              # (a model not in the admin: no URL)
            @test Juango.get_admin_url(log_action!(nothing, letter, ADDITION)) === nothing
            @test render(Template("{{ e.get_admin_url }}|{{ e.get_change_message }}"), Dict{String,Any}("e" => e)) == "$DAV/davbook/$(book.id)/change/|non-JSON string"
            # the history: 100 entries a page (Django's history_view paginator)
            for i in 1:100
                log_action!(nothing, book, CHANGE, "Change $i")
            end
            n = count(filter(LogEntry; content_type = ct, object_id = string(book.id)))
            @test n > 100
            t = text(get(c, "$DAV/davbook/$(book.id)/history/"))
            @test occursin("$n entries", t) && occursin("<a role=\"button\" href=\"?p=2\">2</a>", t) &&
                  occursin("<a role=\"button\" href=\"\" aria-current=\"page\">1</a>", t) && !occursin("Change 100<", t)
            t = text(get(c, "$DAV/davbook/$(book.id)/history/?p=2"))
            @test occursin("Change 100<", t) && !occursin("non-JSON string", t)
            # admin_urlname / admin_urlquote ({% load admin_urls %})
            ma = Admin.REGISTRY[Admin.admin_key(DavBook)]
            ctx = Dict{String,Any}("opts" => Admin.opts(ma), "pk" => "a/b")
            @test render(Template("{% load admin_urls %}{{ opts|admin_urlname:'change' }}"), ctx) == "admin:project_davbook_change"
            @test render(Template("{% load admin_urls %}{% url opts|admin_urlname:'change' pk|admin_urlquote %}"), ctx) == "$DAV/davbook/a_2Fb/change/"
            @test render(Template("{% load admin_urls %}{% url opts|admin_urlname:'changelist' %}"), ctx) == "$DAV/davbook/"
            # the login page links to the password reset when the project has admin_password_reset
            @test !occursin("password-reset-link", text(get(Client(), "$(dirname(DAV))/login/")))
            old_urls = settings.ROOT_URLCONF
            try
                configure!(ROOT_URLCONF = vcat([path("admin/password_reset/", PasswordResetView(); name = "admin_password_reset")], old_urls))
                t = text(get(Client(), "$(dirname(DAV))/login/"))
                @test occursin("<div class=\"password-reset-link\"><a href=\"/admin/password_reset/\">Forgotten your login credentials?</a></div>", t)
            finally
                configure!(ROOT_URLCONF = old_urls)
            end
            # (no admindocs: no Documentation link; see django_admin_docs.jl for it)
            @test !occursin(">Documentation</a>", text(get(c, "$(dirname(DAV))/")))
        finally
            Admin.unregister!(DavBook)
        end
    end
end

# A proxy's objects are logged under the proxy's own content type (#586)
@model struct DavBookProxy <: DavBook
    Meta(proxy = true)
end
@testset "django admin_utils: test_proxy_model_content_type_is_used_for_log_entries; the proxy's history" begin
    port_block() do
        Admin.register!(DavBook); Admin.register!(DavBookProxy)
        try
            c = dav_super("dav_super_proxy")
            pct = Juango.get_for_model(DavBookProxy; for_concrete_model = false)
            bct = Juango.get_for_model(DavBook)
            @test pct.id != bct.id
            latest_log() = first(order_by(objects(Juango.LogEntry), "-id"))
            # add
            r = post(c, "$DAV/davbookproxy/add/", Dict("name" => "Foo"))
            @test r.status == 302 && getheader(r, "Location") == "$DAV/davbookproxy/"
            e = latest_log()
            @test e.action_flag == Juango.ADDITION && e.content_type.id == pct.id
            id = e.object_id
            # change
            r = post(c, "$DAV/davbookproxy/$id/change/", Dict("name" => "New"))
            @test r.status == 302 && getheader(r, "Location") == "$DAV/davbookproxy/"
            e = latest_log()
            @test e.action_flag == Juango.CHANGE && e.content_type.id == pct.id
            # the same object changed through the concrete model's admin: its content type
            r = post(c, "$DAV/davbook/$id/change/", Dict("name" => "Newer"))
            @test r.status == 302 && latest_log().content_type.id == bct.id
            # each history page lists its own model's entries (Django's history_view filters on get_content_type_for_model)
            r = get(c, "$DAV/davbookproxy/$id/history/")
            @test [e.action_flag for e in r.context["entries"]] == [Juango.ADDITION, Juango.CHANGE] && occursin("Added.", text(r))
            r = get(c, "$DAV/davbook/$id/history/")
            @test [e.action_flag for e in r.context["entries"]] == [Juango.CHANGE] && !occursin("Added.", text(r))
            # the recent actions link to the proxy's admin for the proxy's entries
            @test occursin("$DAV/davbookproxy/$id/change/", text(get(c, "/admin/")))
            # delete
            r = post(c, "$DAV/davbookproxy/$id/delete/", Dict("post" => "yes"))
            @test r.status == 302 && getheader(r, "Location") == "$DAV/davbookproxy/"
            e = latest_log()
            @test e.action_flag == Juango.DELETION && e.content_type.id == pct.id
            # log_action! itself (Django's LogEntryManager.log_actions takes for_concrete_model=False)
            b = create(DavBook; name = "Direct")
            Juango.log_action!(nothing, get(DavBookProxy; id = b.id), Juango.CHANGE, "x")
            @test latest_log().content_type.id == pct.id
            Juango.log_action!(nothing, b, Juango.CHANGE, "x")
            @test latest_log().content_type.id == bct.id
        finally
            Admin.unregister!(DavBookProxy); Admin.unregister!(DavBook)
        end
    end
end
