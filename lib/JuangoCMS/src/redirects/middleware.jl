# The middleware that follows redirects (Wagtail's wagtail.contrib.redirects.middleware).

"The redirect for this exact (normalised) path on the request's site: its own before one for every site."
function find_redirect(req, path::AbstractString)
    occursin('\0', path) && return nothing           # (a NUL breaks PostgreSQL's queries, Wagtail's #4496)
    site = find_site(req)
    rs = collect(filter(get_for_site(site); old_path = path))
    isempty(rs) && return nothing
    length(rs) == 1 && return rs[1]
    # (one for the site and one for every site: the site's own)
    i = findfirst(r -> site !== nothing && r.site_id == site.id, rs)
    i === nothing ? rs[1] : rs[i]
end

"The redirect for a percent-encoded path: as decoded UTF-8 first, then as it is (Wagtail's `get_redirect`)."
function get_redirect(req, encoded_path::AbstractString)
    decoded = Juango.uri_to_iri(encoded_path)
    r = find_redirect(req, decoded)
    r === nothing && decoded != encoded_path && (r = find_redirect(req, encoded_path))
    r
end

"""
    RedirectMiddleware

Answers a 404 with a redirect, when there's one from the request's path (Wagtail's RedirectMiddleware): the normalised
path with its query string, then without; a redirect of the request's site before one for every site. A permanent
redirect answers 301, a temporary one 302; one without a target (or whose page has no URL) leaves the 404. Put it last
in MIDDLEWARE (it needs the "cmsredirects" app):

    configure!(MIDDLEWARE = [..., RedirectMiddleware])
"""
function RedirectMiddleware(get_response)
    function (req::Request)
        resp = get_response(req)
        resp.status == 404 || return resp
        Juango.is_installed("cmsredirects") || return resp
        # (the path as Django's get_full_path gives it, percent-encoded: normalised without decoding it, as get_redirect
        # tries it decoded first)
        full = Juango.escape_uri_path(req.path) * (isempty(req.query_string) ? "" : "?" * Juango.iri_to_uri(req.query_string))
        path = normalise_path(full; decode_unicode = false)
        r = get_redirect(req, path)
        if r === nothing
            without_query = split_url(path)[3]
            without_query == path && return resp
            r = get_redirect(req, without_query)
            r === nothing && return resp
        end
        link = redirect_link_url(r)
        link === nothing && return resp
        r.is_permanent ? Juango.HttpResponsePermanentRedirect(link) : Juango.HttpResponseRedirect(link)
    end
end
