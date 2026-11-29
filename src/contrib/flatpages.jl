# Flat pages -------------------------------------------------------------------------------------------------
#
# Simple pages kept in the database and edited in the admin ("About", "Terms"...). Add
# "juango.sites" and "juango.flatpages" to INSTALLED_APPS, then either
#
#     MIDDLEWARE = vcat(settings.MIDDLEWARE, [FlatpageFallbackMiddleware])    # any 404 tries a flat page
#     path("pages/", flatpage_urls())                                          # or under a prefix
#
# A page renders `template_name` (default "flatpages/default.html") with `flatpage` in the
# context; its `content` is HTML, inserted unescaped. As Django's, a page belongs to `sites`, and only the
# current site's pages (SITE_ID, or the request's host) are served (#270).

"""
A flat page's URL, as Django's FlatpageForm checks it: letters, digits and `. _ - / ~` only, a leading
slash, and a trailing one when APPEND_SLASH and CommonMiddleware would add it.
"""
function flatpage_url_validator(v)
    occursin(r"^[-\w/\.~]+\z", v) ||
        return gettext("This value must contain only letters, numbers, dots, underscores, dashes, slashes or tildes.")
    startswith(v, "/") || return gettext("URL is missing a leading slash.")
    settings.APPEND_SLASH && CommonMiddleware in settings.MIDDLEWARE && !endswith(v, "/") &&
        return gettext("URL is missing a trailing slash.")
    true
end

@model struct FlatPage
    url = CharField(max_length = 100, db_index = true, validators = [flatpage_url_validator], help_text = "Example: “/about/contact/”. Make sure to have leading and trailing slashes.")
    title = CharField(max_length = 200)
    content = TextField(blank = true)
    template_name = CharField(max_length = 70, blank = true,
                              help_text = "Example: “flatpages/contact_page.html”. If this isn’t provided, “flatpages/default.html” is used.")
    registration_required = BooleanField(default = false, help_text = "If this is checked, only logged-in users will be able to view the page.")
    sites = ManyToManyField(Site; verbose_name = "sites")
    Meta(table = "juango_flatpage", app_label = "flatpages", ordering = ["url"], verbose_name = "flat page", verbose_name_plural = "flat pages")
end
Base.show(io::IO, p::FlatPage) = print(io, p.url, " -- ", p.title)
"The page's URL where the flatpage view serves it (under its prefix), else its own URL, IRI-encoded (as Django)."
function get_absolute_url(p::FlatPage)
    for u in (lstrip(p.url, '/'), p.url)
        try
            return iri_to_uri(reverse_url("flatpage"; url = u))
        catch e
            e isa NoReverseMatch || rethrow()
        end
    end
    iri_to_uri(rstrip(get_script_prefix(), '/') * p.url)        # (under the script prefix, as Django's)
end

const FLATPAGES_APP = App("flatpages"; name = "juango.flatpages", verbose_name = "Flat Pages", requires = ["sites"], ready = function ()
    is_installed("admin") && !Admin.is_registered(FlatPage) &&
        Admin.register!(FlatPage; list_display = [:url, :title, :registration_required], search_fields = [:url, :title],
                        list_filter = [:sites, :registration_required], fieldsets = ["" => [:url, :title, :content, :sites],
                                                                            "Advanced options" => [:registration_required, :template_name]],
                        form_clean = flatpage_form_clean)
end)

"""
The admin form's check, as Django's FlatpageForm: no other page has the same URL on one of the chosen sites
("Flatpage with url /about/ already exists for site example.com").
"""
function flatpage_form_clean(form)
    url, sites = get(form.cleaned_data, :url, nothing), get(form.cleaned_data, :sites, nothing)
    (url === nothing || sites === nothing) && return
    inst = form.instance
    for s in sites
        qs = filter(FlatPage; url = url, sites__id = s isa Model ? s.id : s)
        inst === nothing || inst.id === nothing || (qs = exclude(qs; id = inst.id))
        exists(qs) && add_error!(form, :sites, interpolate(gettext("Flatpage with url %(url)s already exists for site %(site)s"),
                                                           Dict("url" => url, "site" => string(s isa Model ? s : get(Site; id = s)))))
    end
end

"The current site's id for flat pages: SITE_ID's site, or the request's host's."
flatpage_site_id(req) = get_current_site(req).id

"Render the flat page at `url` (raising Http404 if there is none)."
function render_flatpage(req::Request, url::AbstractString)
    url = startswith(url, "/") ? String(url) : "/" * url
    site = flatpage_site_id(req)
    page = first(filter(FlatPage; url = url, sites__id = site))
    if page === nothing
        if settings.APPEND_SLASH && !endswith(url, "/") && exists(filter(FlatPage; url = url * "/", sites__id = site))
            # (to this request's path plus the slash: under a prefix, the page's url isn't the path)
            return HttpResponsePermanentRedirect(req.path * "/" * (isempty(req.query_string) ? "" : "?" * req.query_string))
        end
        throw(Http404("No FlatPage matches the given query."))
    end
    page.registration_required && !is_authenticated(req.user) && return redirect_to_login(req)
    # title and content are HTML from the admin, shown as is
    fp = Dict{String,Any}("id" => page.id, "url" => page.url, "title" => mark_safe(page.title), "content" => mark_safe(page.content),
                          "template_name" => page.template_name, "registration_required" => page.registration_required, "object" => page)
    render(req, isempty(page.template_name) ? ["flatpages/default.html"] : [page.template_name, "flatpages/default.html"],
           Dict{String,Any}("flatpage" => fp))
end

"The flat page view: `path(\"pages/<path:url>\", flatpage)` looks up `/<url>`."
flatpage(req::Request; url = req.path_info, kw...) = (require_app("flatpages", "the flatpage view"); render_flatpage(req, url))

"URL patterns serving flat pages under a prefix: `path(\"pages/\", flatpage_urls())` serves `/pages/about/` from the page with url `/about/`."
flatpage_urls() = include_urls([path("<path:url>", flatpage; name = "flatpage")])   # urls.jl may load before INSTALLED_APPS is set

"""
Middleware: when a response is a 404, serve the flat page for the request's path instead,
if there is one. Put it last in MIDDLEWARE.
"""
function FlatpageFallbackMiddleware(get_response)
    function (req::Request)
        resp = get_response(req)
        resp.status == 404 || return resp
        try
            return render_flatpage(req, req.path_info)
        catch e
            e isa Http404 || (settings.DEBUG && rethrow())
            return resp
        end
    end
end
push!(MIDDLEWARE_APPS, FlatpageFallbackMiddleware => "flatpages")

"""
`{% get_flatpages ['/prefix/'] [for user] as pages %}`: the current site's flat pages (the context's
`request`, else SITE_ID) ordered by URL, optionally under a prefix. Pages that need a login are left out unless
`for user` names a logged-in user.
"""
struct GetFlatpagesNode <: Node
    prefix::Union{Nothing,FilterExpr}
    user::Union{Nothing,FilterExpr}
    asvar::String
end
function tag_get_flatpages(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    (length(bits) >= 2 && bits[end-1] == "as") || throw(TemplateSyntaxError("get_flatpages expects a syntax of get_flatpages ['url_starts_with'] [for user] as context_name"))
    asvar = bits[end]
    bits = bits[1:end-2]
    user = nothing
    if length(bits) >= 2 && bits[end-1] == "for"
        user = parse_filter_expr(bits[end]); bits = bits[1:end-2]
    end
    length(bits) <= 1 || throw(TemplateSyntaxError("get_flatpages expects a syntax of get_flatpages ['url_starts_with'] [for user] as context_name"))
    GetFlatpagesNode(isempty(bits) ? nothing : parse_filter_expr(bits[1]), user, asvar)
end
function render!(io::IO, n::GetFlatpagesNode, ctx::Context)
    req = ctx["request"]
    site = req isa Request ? flatpage_site_id(req) : get(settings, :SITE_ID, nothing)
    qs = filter(objects(FlatPage); sites__id = site)
    n.prefix === nothing || (qs = filter(qs; url__startswith = display_string(eval_fe(n.prefix, ctx))))
    u = n.user === nothing ? nothing : eval_fe(n.user, ctx)
    (u !== nothing && is_authenticated(u)) || (qs = filter(qs; registration_required = false))
    ctx[n.asvar] = collect(order_by(qs, "url"))
    nothing
end
const FLATPAGES_LIBRARY = tag!(TagLibrary("flatpages"), "get_flatpages", tag_get_flatpages)

"""
    flatpage_sitemap(; kw...) -> Sitemap

Django's `FlatPageSitemap`: the flat pages that don't need a login, at their `get_absolute_url`.
"""
flatpage_sitemap(; kw...) = Sitemap(() -> filter(objects(FlatPage); registration_required = false, sites__id = settings.SITE_ID); kw...)
