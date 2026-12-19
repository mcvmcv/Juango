# Django's ModelAdmin system checks, ported (#227): tests/modeladmin/test_checks.py (the checks of names and
# kinds of fields; Juango's options are typed, so Django's "must be a list or tuple / a boolean / an integer"
# checks have nothing to find).
# julia --project=test test/django_admin_checks.jl   (see setup.jl)
#
# `Admin.check_admin(ma)` gives a ModelAdmin's problems with Django's ids and messages; `manage.jl check`
# runs it for every mounted admin site. Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DacBand
    name = CharField(max_length = 100)
    sign_date = DateField()
    Meta(table = "dac_band")
end
@model struct DacSong
    title = CharField(max_length = 100)
    Meta(table = "dac_song")
end
@model struct DacBandMember
    band = ForeignKey(DacBand, on_delete = :CASCADE)
    song = ForeignKey(DacSong, on_delete = :CASCADE)
    Meta(table = "dac_band_member")
end
@model struct DacValidation
    name = CharField(max_length = 100)
    slug = SlugField()
    users = ManyToManyField(DacSong; related_name = :validations)
    members = ManyToManyField(DacBand; through = DacBandMember, related_name = :validations)
    state = CharField(max_length = 2, choices = ["CO" => "Colorado", "WA" => "Washington"])
    is_active = BooleanField(default = false)
    pub_date = DateTimeField()
    band = ForeignKey(DacBand, on_delete = :CASCADE)
    best_friend = OneToOneField(DacSong, on_delete = :CASCADE, related_name = :best_friend)
    no = IntegerField(verbose_name = "Number", null = true, blank = true)
    Meta(table = "dac_validation")
end
@model struct DacInline
    parent = ForeignKey(DacValidation, on_delete = :CASCADE)
    Meta(table = "dac_inline")
end
@model struct DacTwoKeys
    one = ForeignKey(DacValidation, on_delete = :CASCADE, related_name = :ones)
    two = ForeignKey(DacValidation, on_delete = :CASCADE, related_name = :twos)
    Meta(table = "dac_two_keys")
end

redirect_stdout(devnull) do
    ms = [DacBand, DacSong, DacBandMember, DacValidation, through(DacValidation, :users), DacInline, DacTwoKeys]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

const DAC_SITE = Admin.AdminSite("dac_site")
"The problems of a ModelAdmin for `T` with these options: (id, message) pairs."
function dac(T = DacValidation; kw...)
    Admin.register!(T; site = DAC_SITE, kw...)
    [(m.id, replace(m.msg, r"^<ModelAdmin [^>]*>: " => "")) for m in Admin.check_admin(DAC_SITE.registry[Admin.admin_key(T)])]
end
dac_valid(T = DacValidation; kw...) = isempty(dac(T; kw...))
dac_invalid(msg, id, T = DacValidation; kw...) = (r = dac(T; kw...); r == [(id, msg)] ? true : (println(r); false))
const DAC = "project.DacValidation"

@testset "django modeladmin checks" begin
    # RawIdCheckTests
    @test dac_invalid("The value of 'raw_id_fields[0]' refers to 'non_existent_field', which is not a field of '$DAC'.", "admin.E002";
                      raw_id_fields = [:non_existent_field])
    @test dac_invalid("The value of 'raw_id_fields[0]' must be a foreign key or a many-to-many field.", "admin.E003"; raw_id_fields = (:name,))
    @test dac_valid(; raw_id_fields = (:users,))
    @test dac_invalid("The value of 'raw_id_fields[0]' refers to 'band_id', which is not a field of '$DAC'.", "admin.E002";
                      raw_id_fields = [:band_id])                                                       # test_field_attname
    # FieldsetsCheckTests
    @test dac_valid(; fieldsets = ["General" => [:name]])
    @test dac_invalid("Both 'fieldsets' and 'fields' are specified.", "admin.E005"; fieldsets = ["General" => [:name]], fields = [:name])
    @test dac_invalid("There are duplicate field(s) in 'fieldsets[0][1]'.", "admin.E012"; fieldsets = ["General" => [:name, :name]])
    @test dac_invalid("There are duplicate field(s) in 'fieldsets[1][1]'.", "admin.E012";                # test_duplicate_fields_in_fieldsets
                      fieldsets = ["Header 1" => [:name], "Header 2" => [:name]])
    # FieldsCheckTests
    @test dac_invalid("The value of 'fields' contains duplicate field(s).", "admin.E006"; fields = [:name, :name])
    @test dac_invalid("The value of 'fields' cannot include the ManyToManyField 'members', because that field manually specifies a relationship model.",
                      "admin.E013"; fields = [:name, :members])
    # (ExcludeCheckTests)
    @test dac_invalid("The value of 'exclude' contains duplicate field(s).", "admin.E015"; exclude = [:name, :name])
    # FilterVerticalCheckTests, FilterHorizontalCheckTests
    for opt in (:filter_vertical, :filter_horizontal)
        @test dac_invalid("The value of '$opt[0]' refers to 'non_existent_field', which is not a field of '$DAC'.", "admin.E019";
                          (opt => [:non_existent_field],)...)
        @test dac_invalid("The value of '$opt[0]' must be a many-to-many field.", "admin.E020"; (opt => [:name],)...)
        @test dac_valid(; (opt => [:users],)...)
    end
    # RadioFieldsCheckTests
    @test dac_invalid("The value of 'radio_fields' refers to 'non_existent_field', which is not a field of '$DAC'.", "admin.E022";
                      radio_fields = [:non_existent_field])
    @test dac_invalid("The value of 'radio_fields' refers to 'name', which is not an instance of ForeignKey, and does not have a 'choices' definition.",
                      "admin.E023"; radio_fields = [:name])
    @test dac_valid(; radio_fields = [:state, :band])
    # PrepopulatedFieldsCheckTests
    @test dac_invalid("The value of 'prepopulated_fields' refers to 'non_existent_field', which is not a field of '$DAC'.", "admin.E027";
                      prepopulated_fields = Dict(:non_existent_field => [:slug]))
    @test dac_invalid("The value of 'prepopulated_fields[\"slug\"][0]' refers to 'non_existent_field', which is not a field of '$DAC'.",
                      "admin.E030"; prepopulated_fields = Dict(:slug => [:non_existent_field]))
    @test dac_invalid("The value of 'prepopulated_fields' refers to 'users', which must not be a DateTimeField, a ForeignKey, a OneToOneField, or a ManyToManyField.",
                      "admin.E028"; prepopulated_fields = Dict(:users => [:name]))
    @test dac_invalid("The value of 'prepopulated_fields' refers to 'best_friend', which must not be a DateTimeField, a ForeignKey, a OneToOneField, or a ManyToManyField.",
                      "admin.E028"; prepopulated_fields = Dict(:best_friend => [:name]))
    @test dac_valid(; prepopulated_fields = Dict(:slug => [:name]))
    # ListDisplayTests (E109)
    @test dac_invalid("The value of 'list_display[0]' must not be a many-to-many field or a reverse foreign key.", "admin.E109"; list_display = [:users])
    @test dac_valid(; list_display = [:name, :band, Admin.display(o -> 1; description = "x")])
    # ListDisplayLinksCheckTests
    @test dac_invalid("The value of 'list_display_links[0]' refers to 'non_existent_field', which is not defined in 'list_display'.", "admin.E111";
                      list_display_links = [:non_existent_field])
    @test dac_invalid("The value of 'list_display_links[0]' refers to 'name', which is not defined in 'list_display'.", "admin.E111";
                      list_display = [:band], list_display_links = [:name])
    @test dac_valid(; list_display = [:name, :band], list_display_links = [:name])
    # ListFilterTests (E116)
    @test dac_invalid("The value of 'list_filter[0]' refers to 'non_existent_field', which does not refer to a Field.", "admin.E116";
                      list_filter = [:non_existent_field])
    @test dac_invalid("The value of 'list_filter[0]' refers to 'band__nope', which does not refer to a Field.", "admin.E116";
                      list_filter = ["band__nope"])
    @test dac_valid(; list_filter = [:is_active, "band__name", :band => :related_only])
    # DateHierarchyCheckTests
    @test dac_invalid("The value of 'date_hierarchy' refers to 'non_existent_field', which does not refer to a Field.", "admin.E127";
                      date_hierarchy = :non_existent_field)
    @test dac_invalid("The value of 'date_hierarchy' must be a DateField or DateTimeField.", "admin.E128"; date_hierarchy = :name)
    @test dac_valid(; date_hierarchy = :pub_date) && dac_valid(; date_hierarchy = "band__sign_date")
    @test dac_invalid("The value of 'date_hierarchy' must be a DateField or DateTimeField.", "admin.E128"; date_hierarchy = "band__name")
    # OrderingCheckTests
    @test dac_invalid("The value of 'ordering[0]' refers to 'non_existent_field', which is not a field of '$DAC'.", "admin.E033";
                      ordering = ["non_existent_field"])
    @test dac_invalid("The value of 'ordering' has the random ordering marker '?', but contains other fields as well.", "admin.E032";
                      ordering = ["?", "name"])
    @test dac_valid(; ordering = ["?"]) && dac_valid(; ordering = ["band__name"]) && dac_valid(; ordering = ["-name", "pk"])
    @test dac_invalid("The value of 'ordering[1]' refers to 'nope', which is not a field of '$DAC'.", "admin.E033"; ordering = ["name", "-nope"])
    # ListDisplayEditableTests (Juango refuses a list_editable field missing from list_display when registering)
    @test dac_invalid("The value of 'list_editable[0]' refers to the first field in 'list_display' ('name'), which cannot be used unless 'list_display_links' is set.",
                      "admin.E124"; list_display = [:name, :slug], list_editable = [:name])
    @test dac_valid(; list_display = [:name, :slug], list_display_links = [:name], list_editable = [:slug])
    @test dac_invalid("The value of 'list_editable[0]' cannot be in both 'list_editable' and 'list_display_links'.", "admin.E123";
                      list_display = [:name, :slug], list_display_links = [:slug], list_editable = [:slug])
    @test_throws ArgumentError dac(; list_display = [:name], list_editable = [:slug])
    # AutocompleteFieldsTests
    @test dac_invalid("The value of 'autocomplete_fields[0]' refers to 'nonexistent', which is not a field of '$DAC'.", "admin.E037";
                      autocomplete_fields = [:nonexistent])
    @test dac_invalid("The value of 'autocomplete_fields[0]' must be a foreign key or a many-to-many field.", "admin.E038"; autocomplete_fields = [:name])
    @test dac_invalid("An admin for model \"DacBand\" has to be registered to be referenced by <ModelAdmin project.dacvalidation>.autocomplete_fields.",
                      "admin.E039"; autocomplete_fields = [:band])
    Admin.register!(DacBand; site = DAC_SITE)
    @test dac_invalid("<ModelAdmin project.dacband> must define \"search_fields\", because it's referenced by <ModelAdmin project.dacvalidation>.autocomplete_fields.",
                      "admin.E040"; autocomplete_fields = [:band])
    Admin.register!(DacBand; site = DAC_SITE, search_fields = [:name])
    @test dac_valid(; autocomplete_fields = [:band])
    # ActionsCheckTests
    dac_action(admin, req, qs) = nothing
    @test dac_invalid("__name__ attributes of actions defined in <ModelAdmin project.dacvalidation> must be unique. Name 'dac_action' is not unique.",
                      "admin.E130"; actions = [dac_action, Admin.action((a, r, q) -> nothing; name = "dac_action")])
    # FkNameCheckTests, InlinesCheckTests
    @test dac_valid(; inlines = [Admin.TabularInline(DacInline)])
    @test dac(; inlines = [Admin.TabularInline(DacTwoKeys)]) == [("admin.E202",
          "<TabularInline project.dactwokeys>: 'project.DacTwoKeys' has more than one ForeignKey to 'project.DacValidation'. You must specify a 'fk_name' attribute.")]
    @test dac(; inlines = [Admin.TabularInline(DacInline; fk = :nope)]) ==
          [("admin.E202", "<TabularInline project.dacinline>: 'project.DacInline' has no field named 'nope'.")]
    @test dac_valid(; inlines = [Admin.TabularInline(DacTwoKeys; fk = :one)])
    @test dac(; inlines = [Admin.TabularInline(DacInline; exclude = [:parent])]) ==                     # (ExcludeCheckTests, admin.E201)
          [("admin.E201", "<TabularInline project.dacinline>: Cannot exclude the field 'parent', because it is the foreign key to the parent model '$DAC'.")]

    # manage.jl check reports a mounted site's problems
    Admin.register!(DacValidation; site = DAC_SITE, raw_id_fields = [:name])
    @test !any(m -> m.id == "admin.E003", Admin.admin_check_issues())                                  # (not mounted: not checked)
    push!(Admin.CHECKED_SITES, DAC_SITE)
    try
        @test any(m -> m.id == "admin.E003" && occursin("project.dacvalidation", m.msg), Juango.run_checks(; tags = [:admin]))
    finally
        filter!(s -> s !== DAC_SITE, Admin.CHECKED_SITES)
    end
    # not translated: the type checks (E001, E004, E007-E011, E014, E016-E018, E021, E024-E026, E029, E031, E034, E101-E107,
    # E110, E112-E115, E117-E120, E126, E203-E206: Juango's options are typed), the delete_confirmation_max_display and
    # formset checks. (E035 and E108 are in admin_checks' tests below.)
end

# --- tests/admin_checks/tests.py: the admin's dependencies on the settings, and more ModelAdmin and inline checks -------

@model struct DckAlbum
    title = CharField(max_length = 150)
    Meta(table = "dck_album")
end
@model struct DckSong
    title = CharField(max_length = 150)
    album = ForeignKey(DckAlbum; on_delete = :CASCADE)
    original_release = DateField(editable = false)
    Meta(table = "dck_song", ordering = ["title"])
end
Juango.tattr(::DckSong, ::Val{:readonly_method_on_model}) = nothing      # (a computed attribute: Django's model method)
@model struct DckTwoAlbumFKAndAnE
    album1 = ForeignKey(DckAlbum; on_delete = :CASCADE, related_name = :album1_set)
    album2 = ForeignKey(DckAlbum; on_delete = :CASCADE, related_name = :album2_set)
    e = CharField(max_length = 1)
    Meta(table = "dck_two_album_fk_and_an_e")
end
@model struct DckAuthor
    name = CharField(max_length = 100)
    Meta(table = "dck_author")
end
@model struct DckBook
    name = CharField(max_length = 100)
    subtitle = CharField(max_length = 100)
    price = FloatField()
    authors = ManyToManyField(:DckAuthor; through = :DckAuthorsBooks)
    Meta(table = "dck_book")
end
@model struct DckAuthorsBooks
    author = ForeignKey(DckAuthor; on_delete = :CASCADE)
    book = ForeignKey(DckBook; on_delete = :CASCADE)
    featured = BooleanField()
    Meta(table = "dck_authors_books")
end
@model struct DckState
    name = CharField(max_length = 15)
    Meta(table = "dck_state")
end
@model struct DckCity
    state = ForeignKey(DckState; on_delete = :CASCADE)
    Meta(table = "dck_city")
end
@model struct DckInfluence
    name = TextField()
    content_type = ForeignKey(ContentType; on_delete = :CASCADE)
    object_id = PositiveIntegerField()
    content_object = GenericForeignKey()
    Meta(table = "dck_influence")
end
# (its table made: deleting a content type in a later test file in this process looks for its rows)
redirect_stdout(devnull) do
    Juango.sync_models!(Any[DckInfluence]); push!(PORT_MODELS, DckInfluence)
end

"A ModelAdmin's (or its inlines') problems as (id, message, hint), the `<ModelAdmin ...>: ` / `<TabularInline ...>: ` taken off."
function dck(T; kw...)
    Admin.register!(T; site = DAC_SITE, kw...)
    [(m.id, replace(m.msg, r"^<[^>]*>: " => ""), m.hint) for m in Admin.check_admin(DAC_SITE.registry[Admin.admin_key(T)])]
end
dck_valid(T; kw...) = (r = dck(T; kw...); isempty(r) ? true : (println(r); false))
dck_invalid(msg, id, T; hint = nothing, kw...) = (r = dck(T; kw...); r == [(id, msg, hint)] ? true : (println(r); false))
dep_ids() = [m.id for m in Admin.check_dependencies()]

@testset "django admin_checks" begin
    # SystemChecksTestCase. (test_checks_are_performed, test_custom_adminsite, test_allows_checks_relying_on_other_modeladmins:
    # a ModelAdmin subclass's own check(); Juango's are functions given to register_check!.)
    @test isempty(Admin.check_dependencies())                                     # (the test project's settings)
    override_settings(INSTALLED_APPS = Any["juango.admin"]) do                    # test_apps_dependencies
        @test dep_ids() == ["admin.E401", "admin.E405", "admin.E406"]
        @test Admin.check_dependencies()[1].msg == "'juango.contenttypes' must be in INSTALLED_APPS in order to use the admin application."
    end
    override_settings(TEMPLATES = Any[]) do                                       # test_no_template_engines
        @test dep_ids() == ["admin.E403"]
    end
    override_settings(TEMPLATES = Any[Juango.JuangoTemplates(context_processors = Any[])]) do    # test_context_processor_dependencies
        # (Django's W411 too: 'request' for the navigation sidebar, which Juango's admin doesn't have)
        @test dep_ids() == ["admin.E402", "admin.E404"]
        override_settings(AUTHENTICATION_BACKENDS = Any[]) do                     # (only with ModelBackend)
            @test dep_ids() == ["admin.E404"]
        end
    end
    # test_several_templates_backends: another engine first is passed over
    override_settings(TEMPLATES = Any[(backend = :strings,), Juango.JuangoTemplates(context_processors = Any[Juango.cp_request, Juango.cp_auth, Juango.cp_messages])]) do
        @test isempty(Admin.check_dependencies())
    end
    override_settings(MIDDLEWARE = Any[]) do                                      # test_middleware_dependencies
        ms = Admin.check_dependencies()
        @test [m.id for m in ms] == ["admin.E408", "admin.E410"]                  # (E409 only for the cookie message storages)
        @test ms[2].hint == "Insert 'SessionMiddleware' before 'AuthenticationMiddleware'."
        override_settings(MESSAGE_STORAGE = :cookie) do
            @test dep_ids() == ["admin.E408", "admin.E409", "admin.E410"]
        end
    end
    # (test_middleware_subclasses, test_admin_check_ignores_import_error_in_middleware: Python's classes and imports)
    SONG, ALBUM, BOOK, INFL = "project.DckSong", "project.DckAlbum", "project.DckBook", "project.DckInfluence"
    # test_field_name_not_in_list_display, test_list_editable_missing_field: register! refuses a list_editable name that isn't
    # in list_display at once (Django's E122 at the next check; E121 then comes with E122, as list_display has it or not)
    @test_throws "list_editable field 'original_release' must also be in list_display" dck(DckSong; list_editable = [:original_release])
    @test dck(DckSong; list_display = [:title, :test], list_editable = (:test,)) ==
          [("admin.E108", "The value of 'list_display[1]' refers to 'test', which is not a callable or attribute of 'ModelAdmin', or an attribute, method, or field on '$SONG'.", nothing),
           ("admin.E121", "The value of 'list_editable[0]' refers to 'test', which is not a field of '$SONG'.", nothing)]
    @test dck_invalid("The value of 'list_editable[0]' refers to 'original_release', which is not editable through the admin.",
                      "admin.E125", DckSong; readonly_fields = [:original_release], list_display = [:pk, :original_release],
                      list_editable = [:original_release], fieldsets = ["" => [:title, :original_release]])  # test_readonly_and_editable
    @test dck_invalid("The value of 'list_editable[0]' refers to 'id', which is not editable through the admin.", "admin.E125",
                      DckSong; list_display = [:title, :id], list_editable = [:id])                         # test_pk_not_editable
    @test dck_valid(DckSong; list_display = [:pk, :title], list_editable = [:title],
                    fieldsets = ["" => [:title, :original_release]])                                       # test_editable
    @test dck_valid(DckSong; fields = [:title])                                   # test_custom_modelforms_with_fields_fieldsets
    @test dck_valid(DckSong; fields = [:title, :extra_data])                      # test_non_model_fields (a form's own field)
    @test dck_valid(DckSong; fields = [:extra_data, :title])                      # test_non_model_first_field
    @test dck_invalid("The value of 'exclude' contains duplicate field(s).", "admin.E015", DckBook; exclude = (:name, :name),
                      hint = "Remove duplicates of 'name'.")                                               # test_exclude_duplicate_values
    @test dck_invalid("Cannot exclude the field 'album', because it is the foreign key to the parent model '$ALBUM'.", "admin.E201",
                      DckAlbum; inlines = [Admin.StackedInline(DckSong; exclude = [:album])])               # test_exclude_inline_model_admin
    # generic inlines (GenericInlineModelAdminChecks)
    @test dck_valid(DckSong; inlines = [Admin.GenericStackedInline(DckInfluence)])                         # test_valid_generic_inline_model_admin
    @test dck_invalid("'$BOOK' has no GenericForeignKey.", "admin.E301", DckSong;
                      inlines = [Admin.GenericStackedInline(DckBook)])                                     # test_generic_inline_model_admin_non_generic_model
    @test dck_invalid("'ct_field' references 'nonexistent', which is not a field on '$INFL'.", "admin.E302", DckSong;
                      inlines = [Admin.GenericStackedInline(DckInfluence; ct_field = :nonexistent)])       # test_generic_inline_model_admin_bad_ct_field
    @test dck_invalid("'ct_fk_field' references 'nonexistent', which is not a field on '$INFL'.", "admin.E303", DckSong;
                      inlines = [Admin.GenericStackedInline(DckInfluence; ct_fk_field = :nonexistent)])    # test_generic_inline_model_admin_bad_fk_field
    @test dck_invalid("'$INFL' has no GenericForeignKey using content type field 'name' and object ID field 'object_id'.", "admin.E304",
                      DckSong; inlines = [Admin.GenericStackedInline(DckInfluence; ct_field = :name)])     # test_generic_inline_model_admin_non_gfk_ct_field
    @test dck_invalid("'$INFL' has no GenericForeignKey using content type field 'content_type' and object ID field 'name'.", "admin.E304",
                      DckSong; inlines = [Admin.GenericStackedInline(DckInfluence; ct_fk_field = :name)])  # test_generic_inline_model_admin_non_gfk_fk_field
    @test dck_invalid("The value of 'raw_id_fields[0]' refers to 'nonexistent', which is not a field of '$ALBUM'.", "admin.E002",
                      DckAlbum; raw_id_fields = (:nonexistent,))                                           # test_app_label_in_admin_checks
    @test dck_valid(DckAlbum; inlines = [Admin.TabularInline(DckTwoAlbumFKAndAnE; exclude = (:e,), fk = :album1)])     # test_fk_exclusion
    @test dck_invalid("'project.DckTwoAlbumFKAndAnE' has more than one ForeignKey to '$ALBUM'. You must specify a 'fk_name' attribute.",
                      "admin.E202", DckAlbum; inlines = [Admin.TabularInline(DckTwoAlbumFKAndAnE)])        # test_inline_self_check
    @test dck_valid(DckAlbum; inlines = [Admin.TabularInline(DckTwoAlbumFKAndAnE; fk = :album1)])          # test_inline_with_specified
    @test dck_valid(DckState; inlines = [Admin.TabularInline(DckCity)])                                    # test_inlines_property
    # readonly_fields (E035). (test_readonly_on_method, _on_modeladmin, _dynamic_attribute_on_modeladmin, test_readonly_lambda:
    # Juango's readonly_fields are names, of the model's fields and attributes.)
    @test dck_valid(DckSong; readonly_fields = (:title,))                                                  # test_readonly
    @test dck_valid(DckSong; readonly_fields = (:readonly_method_on_model,))                               # test_readonly_method_on_model
    @test dck_valid(DckSong; readonly_fields = (:album__title, :pk))
    @test dck_invalid("The value of 'readonly_fields[1]' refers to 'nonexistent', which is not a callable, an attribute of 'ModelAdmin', or an attribute of '$SONG'.",
                      "admin.E035", DckSong; readonly_fields = (:title, :nonexistent))                     # test_nonexistent_field
    @test dck_invalid("The value of 'readonly_fields[0]' refers to 'i_dont_exist', which is not a callable, an attribute of 'TabularInline', or an attribute of 'project.DckCity'.",
                      "admin.E035", DckState; inlines = [Admin.TabularInline(DckCity; readonly_fields = [:i_dont_exist])])   # test_nonexistent_field_on_inline
    @test dck_invalid("The value of 'fields' cannot include the ManyToManyField 'authors', because that field manually specifies a relationship model.",
                      "admin.E013", DckBook; fields = [:authors])                                          # test_graceful_m2m_fail
    @test dck_invalid("The value of 'fieldsets[1][1][\"fields\"]' cannot include the ManyToManyField 'authors', because that field manually specifies a relationship model.",
                      "admin.E013", DckBook; fieldsets = ["Header 1" => [:name], "Header 2" => [:authors]])  # test_cannot_include_through
    # (test_nested_fields, test_nested_fieldsets: Juango's fields are a flat list)
    @test dck_valid(DckBook; fields = [:price, :name, :subtitle])
    @test dck_valid(DckBook; inlines = [Admin.TabularInline(DckAuthorsBooks)])                             # test_explicit_through_override
    @test dck_invalid("The value of 'fields' contains duplicate field(s).", "admin.E006", DckSong; fields = [:state, :state],
                      hint = "Remove duplicates of 'state'.")                                              # test_check_sublists_for_duplicates
    @test dck_invalid("There are duplicate field(s) in 'fieldsets[0][1]'.", "admin.E012", DckSong;
                      fieldsets = ["" => [:title, :album, :title, :album]], hint = "Remove duplicates of 'title', 'album'.")  # test_check_fieldset_sublists_for_duplicates
    @test dck(DckSong; fieldsets = ["Header 1" => [:title, :album], "Header 2" => [:album, :name], "Header 3" => [:name, :other, :title]]) ==
          [("admin.E012", "There are duplicate field(s) in 'fieldsets[1][1]'.", "Remove duplicates of 'album'."),
           ("admin.E012", "There are duplicate field(s) in 'fieldsets[2][1]'.", "Remove duplicates of 'title', 'name'.")]   # test_check_multiple_duplicates_across_fieldsets
    @test dck_valid(DckBook; list_filter = [:dckauthorsbooks__featured])          # test_list_filter_works_on_through_field_even_when_apps_not_ready
    @test dck_valid(DckSong; list_display = [:pk, :original_release, :album__title])                      # test_related_field_list_display
    @test dck_invalid("The value of 'list_display[2]' refers to 'album__hello', which is not a callable or attribute of 'ModelAdmin', or an attribute, method, or field on '$SONG'.",
                      "admin.E108", DckSong; list_display = [:pk, :original_release, :album__hello])      # test_related_field_list_display_wrong_field
    @test dck_valid(DckSong; list_display = [:__str__, :readonly_method_on_model, :album, :album_id])
    # (E008, E014, E034, E120: "must be a list or tuple"; Juango's options are typed)
end
