# The admin's icons (#480): Wagtail's icon sprite, `{% icon %}` and the `register_icons` hook (wagtail.admin.icons), with
# Wagtail's tests ported: wagtail/admin/tests/test_icon_sprite.py and test_templatetags.py's IconTagTest. Helpers are ic_.
# julia --project=test lib/JuangoCMS/test/cms_icons.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

"A response's body as text."
ic_text(r) = String(copy(r.body))
"The icon names admin templates and code use as `#icon-<name>` (literal names, not ones from a variable)."
function ic_used_names()
    names = Set{String}()
    root = joinpath(pkgdir(JuangoCMS))
    for dir in ("templates", "src"), (d, _, fs) in walkdir(joinpath(root, dir)), f in fs
        endswith(f, ".svg") && continue
        for m in eachmatch(r"#icon-([a-z0-9-]+)", read(joinpath(d, f), String))
            push!(names, m.captures[1])
        end
    end
    names
end

@testset "cms icons: TestIconSpriteView, TestIconSpriteHash" begin
    cms_block() do
        c = Client()
        url = JuangoCMS.icon_sprite_url()
        @test startswith(url, reverse_url("cmsadmin:sprite") * "?h=")
        # test_content_type (and the URL's hash is the sprite's)
        r = get(c, url)
        @test r.status == 200 && getheader(r, "Content-Type") == "image/svg+xml; charset=utf-8"
        @test endswith(url, "?h=" * JuangoCMS.icon_sprite_hash())
        # test_no_comments
        @test !occursin("<!--", ic_text(r))
        # (a hidden svg of symbols, one per icon: no xmlns, no <svg> of their own)
        t = ic_text(r)
        @test startswith(t, "<div hidden><svg><defs><symbol ") && endswith(t, "</defs></svg></div>")
        @test count("<symbol ", t) == length(JuangoCMS.CMS_ICON_TEMPLATES) == 118
        @test occursin("<symbol id=\"icon-lock\"", t) && occursin("id=\"icon-wagtail-icon\"", t) && !occursin("xmlns", t)
        # test_register_icons_hook: the hook gets the icons so far, and may add its own
        seen = Ref(String[])
        hook = icons -> (seen[] = copy(icons); vcat(icons, ["tests/icons/single-quotes.svg"]))   # (id='icon-single-quotes')
        JuangoCMS.with_hook("register_icons", hook) do
            r = get(c, JuangoCMS.icon_sprite_url())
            @test r.status == 200 && occursin("<symbol id='icon-single-quotes'", ic_text(r))
            @test JuangoCMS.icon_sprite_url() != url          # (a new sprite, a new hash)
        end
        @test "cms/admin/icons/wagtail.svg" in seen[]
        # (a hook taking one away)
        JuangoCMS.with_hook("register_icons", icons -> filter(!=("cms/admin/icons/lock.svg"), icons); order = 100) do
            @test !occursin("id=\"icon-lock\"", JuangoCMS.icon_sprite())
        end
        @test occursin("id=\"icon-lock\"", JuangoCMS.icon_sprite())
        # test_hash
        @test length(JuangoCMS.icon_sprite_hash()) == 8
        # (the sprite needs no login: the login page's icons use it)
        @test get(Client(), url).status == 200
    end
end

@testset "cms icons: every icon the admin uses is in the sprite (#480)" begin
    cms_block() do
        sprite = JuangoCMS.icon_sprite()
        missing_icons = sort!([n for n in ic_used_names() if !occursin("id=\"icon-$n\"", sprite)])
        @test isempty(missing_icons)
        # an admin page loads the sprite, and its icons use it: the sidebar's items have theirs
        c = Client()
        cms_login(c)
        t = ic_text(get(c, reverse_url("cmsadmin:home")))
        @test occursin("<div data-sprite></div>", t) && occursin("(\"" * JuangoCMS.icon_sprite_url() * "\")", t)
        @test occursin("<svg class=\"icon icon-folder-open-inverse icon\" aria-hidden=\"true\"><use href=\"#icon-folder-open-inverse\"></use></svg>", t)
    end
end

@testset "cms icons: IconTagTest" begin
    ic_render(s) = strip(string(render(Template(s), Dict{String,Any}())))
    # test_basic
    @test ic_render("{% load wagtailadmin_tags %}{% icon name=\"cogs\" %}") ==
          "<svg class=\"icon icon-cogs icon\" aria-hidden=\"true\"><use href=\"#icon-cogs\"></use></svg>"
    # test_with_classes_positional
    @test ic_render("{% load wagtailadmin_tags %}{% icon \"cogs\" \"myclass\" %}") ==
          "<svg class=\"icon icon-cogs myclass\" aria-hidden=\"true\"><use href=\"#icon-cogs\"></use></svg>"
    # test_with_classes_keyword
    @test ic_render("{% load wagtailadmin_tags %}{% icon name=\"warning\" classname=\"myclass\" %}") ==
          "<svg class=\"icon icon-warning myclass\" aria-hidden=\"true\"><use href=\"#icon-warning\"></use></svg>"
    # (a title for screen readers, and wrapped, as Wagtail's shared/icon.html)
    @test ic_render("{% load wagtailadmin_tags %}{% icon name=\"lock\" title=\"Locked\" wrapped=True %}") ==
          "<span class=\"icon-wrapper\"><svg class=\"icon icon-lock icon\" aria-hidden=\"true\"><use href=\"#icon-lock\"></use></svg><span class=\"w-sr-only\">Locked</span></span>"
    # (a name is needed)
    @test_throws Exception ic_render("{% load wagtailadmin_tags %}{% icon %}")
end
