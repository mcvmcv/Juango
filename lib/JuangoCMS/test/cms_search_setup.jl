# What the search test files share (cms_search*.jl): Wagtail's search test models (django-modelsearch's
# test/testapp/models.py: Book, Author, Character, Novel, ProgrammingGuide, ...), the "cmssearch" app's table (after
# testing its migration), the fixture (search.json) and the helpers (all named srch_: test files share one process).
# Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module SrchTests
using Juango, JuangoCMS
using JuangoCMS: SearchField, AutocompleteField, FilterField, RelatedFields

@model struct Author
    name = CharField(max_length = 255)
    date_of_birth = DateField(null = true)
    Meta(app_label = "searchtests", table = "searchtests_author")
end
Base.show(io::IO, a::Author) = print(io, a.name)

@model struct Book
    title = CharField(max_length = 255)
    summary = TextField(blank = true)
    authors = ManyToManyField(Author; related_name = :books)
    publication_date = DateField()
    number_of_pages = IntegerField()
    tags = Juango.TaggableManager()
    Meta(app_label = "searchtests", table = "searchtests_book")
end
Base.show(io::IO, b::Book) = print(io, b.title)

@model struct Character
    name = CharField(max_length = 255)
    novel = ForeignKey(:Novel; related_name = :characters, on_delete = :CASCADE)
    Meta(app_label = "searchtests", table = "searchtests_character")
end
Base.show(io::IO, c::Character) = print(io, c.name)

@model struct Novel <: Book
    setting = CharField(max_length = 255)
    protagonist = OneToOneField(Character; related_name = :novel_as_protagonist, null = true, on_delete = :SET_NULL)
    Meta(app_label = "searchtests", table = "searchtests_novel")
end
Base.show(io::IO, b::Novel) = print(io, b.title)

@model struct ProgrammingGuide <: Book
    programming_language = CharField(max_length = 255, choices = ["py" => "Python", "js" => "JavaScript", "rs" => "Rust"])
    Meta(app_label = "searchtests", table = "searchtests_programmingguide")
end
Base.show(io::IO, b::ProgrammingGuide) = print(io, b.title)

@model struct UnindexedBook
    title = CharField(max_length = 255)
    publication_date = DateField()
    number_of_pages = IntegerField()
    tags = Juango.TaggableManager()
    Meta(app_label = "searchtests", table = "searchtests_unindexedbook")
end
Base.show(io::IO, b::UnindexedBook) = print(io, b.title)

@model struct AdvertWithCustomUUIDPrimaryKey
    advert_id = UUIDField(primary_key = true, default = Juango.uuid4, editable = false)
    text = CharField(max_length = 255)
    Meta(app_label = "searchtests", table = "searchtests_advertwithcustomuuidprimarykey")
end
Base.show(io::IO, a::AdvertWithCustomUUIDPrimaryKey) = print(io, a.text)

@model struct Meeting
    name = CharField(max_length = 255)
    start_time = TimeField()
    Meta(app_label = "searchtests", table = "searchtests_meeting")
end
Base.show(io::IO, m::Meeting) = print(io, m.name)
@model struct AgendaItem
    meeting = ForeignKey(Meeting; related_name = :agenda_items, on_delete = :CASCADE)
    topic = CharField(max_length = 255)
    Meta(app_label = "searchtests", table = "searchtests_agendaitem")
end
@model struct Speaker
    agenda_item = ForeignKey(AgendaItem; related_name = :speakers, on_delete = :CASCADE)
    name = CharField(max_length = 255)
    Meta(app_label = "searchtests", table = "searchtests_speaker")
end

@model struct Advert
    text = CharField(max_length = 255)
    Meta(app_label = "searchtests", table = "searchtests_advert")
end
@model struct BlogCategory
    name = CharField(unique = true, max_length = 80)
    Meta(app_label = "searchtests", table = "searchtests_blogcategory")
end
# (Wagtail's is a ClusterableModel with a ParentalKey: the select_on_queryset tests need only the reverse foreign key)
@model struct ManyToManyBlogPage
    title = CharField(max_length = 255)
    adverts = ManyToManyField(Advert; blank = true)
    Meta(app_label = "searchtests", table = "searchtests_manytomanyblogpage")
end
@model struct BlogCategoryBlogPage
    category = ForeignKey(BlogCategory; related_name = "+", on_delete = :CASCADE)
    page = ForeignKey(ManyToManyBlogPage; related_name = :categories, on_delete = :CASCADE)
    Meta(app_label = "searchtests", table = "searchtests_blogcategoryblogpage")
end

@model struct MPAnimal <: Juango.MPNode
    name = CharField(max_length = 255)
    Meta(app_label = "searchtests", table = "searchtests_mpanimal")
end
Base.show(io::IO, a::MPAnimal) = print(io, a.name)

JuangoCMS.search_fields(::Type{Author}) = [
    SearchField(:name), AutocompleteField(:name), FilterField(:date_of_birth),
    RelatedFields(:books, [FilterField(:publication_date), FilterField(:number_of_pages)])]

const BOOK_SEARCH_FIELDS = [
    SearchField(:title; boost = 10.0), SearchField(:summary; boost = 2.0), AutocompleteField(:title), FilterField(:title),
    FilterField(:authors),
    RelatedFields(:authors, [SearchField(:name), AutocompleteField(:name), FilterField(:date_of_birth)]),
    FilterField(:publication_date), FilterField(:number_of_pages),
    RelatedFields(:tags, [SearchField(:name), FilterField(:slug)]),
    FilterField(:tags)]
JuangoCMS.search_fields(::Type{Book}) = BOOK_SEARCH_FIELDS

# Don't index books as Books when they have a more specific type, nor books titled "Don't index me!"
function JuangoCMS.get_indexed_objects(::Type{Book})
    qs = JuangoCMS.default_indexed_objects(Book)
    qs = exclude(qs; id__in = values_list(objects(Novel), :id; flat = true))
    qs = exclude(qs; id__in = values_list(objects(ProgrammingGuide), :id; flat = true))
    exclude(qs; title = "Don't index me!")
end
JuangoCMS.get_indexed_objects(::Type{Novel}) = exclude(JuangoCMS.default_indexed_objects(Novel); title = "Don't index me!")
JuangoCMS.get_indexed_objects(::Type{ProgrammingGuide}) = exclude(JuangoCMS.default_indexed_objects(ProgrammingGuide); title = "Don't index me!")
# A book is indexed as its Novel or ProgrammingGuide, when it's one
function JuangoCMS.indexed_instance(b::Book)
    something(first(filter(objects(Novel); id = b.id)), first(filter(objects(ProgrammingGuide); id = b.id)), b)
end

JuangoCMS.search_fields(::Type{Character}) = [
    SearchField(:name),
    RelatedFields(:novel_as_protagonist, [SearchField(:title), FilterField(:title)]),
    RelatedFields(:novel, [FilterField(:setting), FilterField(:publication_date)])]

JuangoCMS.search_fields(::Type{Novel}) = vcat(BOOK_SEARCH_FIELDS, [
    SearchField(:setting), AutocompleteField(:setting),
    RelatedFields(:characters, [SearchField(:name; boost = 0.25), FilterField(:name)]),
    RelatedFields(:protagonist, [SearchField(:name; boost = 0.5), FilterField(:name), FilterField(:novel)]),
    FilterField(:protagonist)])

JuangoCMS.search_fields(::Type{ProgrammingGuide}) = vcat(BOOK_SEARCH_FIELDS, [
    SearchField(:get_programming_language_display), FilterField(:programming_language)])

JuangoCMS.search_fields(::Type{AdvertWithCustomUUIDPrimaryKey}) = [SearchField(:text)]

JuangoCMS.search_fields(::Type{Meeting}) = [
    SearchField(:name), SearchField(:start_time), FilterField(:start_time),
    RelatedFields(:agenda_items, [SearchField(:topic), RelatedFields(:speakers, [SearchField(:name)])])]

JuangoCMS.search_fields(::Type{MPAnimal}) = [SearchField(:name), FilterField(:id), FilterField(:path), FilterField(:depth)]
end # module SrchTests

const SRCH_MODELS = Any[SrchTests.Author, SrchTests.Book, SrchTests.Character, SrchTests.Novel, SrchTests.ProgrammingGuide,
                        SrchTests.UnindexedBook, SrchTests.AdvertWithCustomUUIDPrimaryKey, SrchTests.Meeting,
                        SrchTests.AgendaItem, SrchTests.Speaker, SrchTests.MPAnimal, Juango.through(SrchTests.Book, :authors),
                        SrchTests.Advert, SrchTests.BlogCategory, SrchTests.ManyToManyBlogPage, SrchTests.BlogCategoryBlogPage,
                        Juango.through(SrchTests.ManyToManyBlogPage, :adverts)]
const SRCH_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmssearch"])

# --- the migration, then the tables ----------------------------------------------------------------------------------

@testset "cmssearch migrations" begin
    override_settings(; INSTALLED_APPS = SRCH_APPS) do
        redirect_stdout(devnull) do
            call_command("migrate", "cmssearch")
        end
        @test Juango.table_exists(Juango.backend(), "cmssearch_indexentry")
        IS_POSTGRES || IS_MYSQL || @test Juango.table_exists(Juango.backend(), "cmssearch_indexentry_fts")
        redirect_stdout(devnull) do
            call_command("migrate", "cmssearch", "zero")
        end
        @test !Juango.table_exists(Juango.backend(), "cmssearch_indexentry")
        IS_POSTGRES || IS_MYSQL || @test !Juango.table_exists(Juango.backend(), "cmssearch_indexentry_fts")
        redirect_stdout(devnull) do
            call_command("migrate", "cmssearch")     # (the real table, with the vendor's full-text index)
        end
    end
end

redirect_stdout(devnull) do
    Juango.sync_models!(SRCH_MODELS)
    append!(PORT_MODELS, SRCH_MODELS)
    push!(PORT_MODELS, JuangoCMS.IndexEntry)
end

# --- helpers --------------------------------------------------------------------------------------------------------

# (Django's loaddata saves a multi-table child's row alone, raw; Juango's saves its parents' too and can't take a
# child's row alone: the novels' and programming guides' rows are put in with SQL after the rest, and the characters,
# which refer to the novels, after them)
const SRCH_FIXTURE_ITEMS = Juango.JSON.parse(read(joinpath(@__DIR__, "fixtures", "search.json"), String))
function srch_fixture_file(models)
    path = joinpath(mktempdir(), "search.json")
    write(path, Juango.JSON.json([x for x in SRCH_FIXTURE_ITEMS if x["model"] in models]))
    path
end
const SRCH_CHILD_LABELS = Dict("searchtests.novel" => SrchTests.Novel, "searchtests.programmingguide" => SrchTests.ProgrammingGuide)
# (no nested set trees in Juango: NSAnimal isn't ported)
const SRCH_FIXTURE = srch_fixture_file(Set(x["model"] for x in SRCH_FIXTURE_ITEMS
                                           if !(x["model"] in ("searchtests.character", "searchtests.nsanimal")) && !haskey(SRCH_CHILD_LABELS, x["model"])))
const SRCH_FIXTURE_CHARACTERS = srch_fixture_file(Set(["searchtests.character"]))
"Load the search fixture (search.json)."
function srch_loaddata()
    redirect_stdout(devnull) do
        Juango.loaddata(SRCH_FIXTURE)
    end
    protagonists = Tuple{Any,Any}[]
    for x in SRCH_FIXTURE_ITEMS
        T = get(SRCH_CHILD_LABELS, x["model"], nothing)
        T === nothing && continue
        fields = copy(x["fields"])
        p = pop!(fields, "protagonist", nothing)
        p === nothing || push!(protagonists, (x["pk"], p))
        cols = vcat([Juango.pk_colname(T)], collect(keys(fields)))
        Juango.execute("INSERT INTO $(Juango.qname(Juango.modelmeta(T).table)) (" * join(Juango.qname.(cols), ", ") * ") VALUES (" *
                       join(fill("?", length(cols)), ", ") * ")", Any[x["pk"], values(fields)...])
    end
    redirect_stdout(devnull) do
        Juango.loaddata(SRCH_FIXTURE_CHARACTERS)
    end
    for (pk, p) in protagonists
        Juango.execute("UPDATE searchtests_novel SET protagonist_id = ? WHERE $(Juango.qname(Juango.pk_colname(SrchTests.Novel))) = ?", Any[p, pk])
    end
end
"The vendor's database backend's name in `get_search_backend` (the fallback is \"database.fallback\")."
const SRCH_VENDOR_BACKEND = IS_POSTGRES ? "database.postgres" : IS_MYSQL ? "database.mysql" : "database.sqlite"

"""
A block of Wagtail's search TestCase: the search app installed, `backends` as WAGTAILSEARCH_BACKENDS, the fixture
(search.json) loaded with `fixture`, the tables emptied after.
"""
function srch_block(f; fixture::Bool = true, backends = Dict("default" => Dict("BACKEND" => "database")), settings_kw...)
    port_block() do
        override_settings(; INSTALLED_APPS = SRCH_APPS, WAGTAILSEARCH_BACKENDS = backends, settings_kw...) do
            foreach(get_for_model, SRCH_MODELS)
            fixture && srch_loaddata()
            try
                f()
            finally
                # (the tags the tests gave the search models)
                delete!(filter(objects(Juango.TaggitItem); content_type__in = [get_for_model(T) for T in SRCH_MODELS]))
            end
        end
    end
end

"The titles of the results, sorted (Python's assertCountEqual)."
srch_titles(rs) = sort!([string(r.title) for r in rs])
"The names of the results, sorted."
srch_names(rs) = sort!([string(r.name) for r in rs])
"Rebuild the backend's index (Wagtail's setUp: `rebuild_modelsearch_index` with chunks of 50)."
srch_rebuild(name) = redirect_stdout(devnull) do
    call_command("update_index", "--backend", name, "--chunk_size", "50")
end

"""
Run Wagtail's BackendTests (cms_search_backends_setup.jl) against the backend `backend_path` names, leaving out
`skips` (test name => why). The tests that don't change the data share one fixture and index.
"""
function srch_run_backend_tests(label, backend_path; skips = Dict{String,String}())
    backends = Dict("default" => Dict("BACKEND" => backend_path))
    @testset "$label" begin
        srch_block(; backends) do
            srch_rebuild("default")
            b = get_search_backend("default")
            for (n, mutates, f) in SRCH_BT
                (mutates || haskey(skips, n)) && continue
                @testset "$n" begin
                    f(b, "default")
                end
            end
        end
        for (n, mutates, f) in SRCH_BT
            (mutates && !haskey(skips, n)) || continue
            srch_block(; backends) do
                srch_rebuild("default")
                @testset "$n" begin
                    f(get_search_backend("default"), "default")
                end
            end
        end
    end
end

include(joinpath(@__DIR__, "cms_search_backends_setup.jl"))
