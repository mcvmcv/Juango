# JuangoCMS

A Wagtail-style CMS for [Juango](../../README.md). Pages live in a tree (Juango's treebeard
`MPNode`), and each page type is a model. Pages can have drafts and revisions, publish on a schedule
and expire. Several sites can share one database, and pages are served at their URL paths. Its tests
are Wagtail's own, ported (`test/cms_pages.jl`) and run on Wagtail's test fixture.

This is the first version. Still to come: StreamField-style block bodies and rich text, an image
library with renditions, the editor's interface, then workflows, search, redirects, view
restrictions and translations (#410).

```julia
# Project.toml: JuangoCMS = {url = "https://github.com/mcvmcv/Juango", subdir = "lib/JuangoCMS"} under [sources]
using Juango, JuangoCMS
configure!(INSTALLED_APPS = [..., "juango.contenttypes", "juango.auth", "cms"],
           ROOT_URLCONF = [path("admin/", admin_urls()), cms_urls()...])   # cms_urls() last: it serves every path
```

`manage.jl migrate` creates the tables, a root page, a home page under it at `/home/`, and a
default site (`localhost`, port 80) whose root is the home page.

## Page types

```julia
@model struct BlogIndex <: Page
    intro = TextField(blank = true)
    Meta(subpage_types = ["blog.BlogPost"], max_count = 1)
end
@model struct BlogPost <: Page
    date = DateField()
    body = TextField()
    Meta(parent_page_types = [BlogIndex], template = "blog/post.html")   # default: "<app>/blog_post.html"
end
```

A page type is a multi-table child of `Page`. Its options go in `Meta`:

- **Tree rules:** `subpage_types`, `parent_page_types`, `max_count`, `max_count_per_parent`, `is_creatable`.
- **Rendering:** `template`, `ajax_template`, `context_object_name`, `allowed_http_methods`.
- **Copying and admin:** `exclude_fields_in_copy`, `page_description`.

Behaviour is overridden with methods on the page type. These take the place of Wagtail's overridden methods:

```julia
JuangoCMS.get_context(p::BlogIndex, req; kw...) =
    merge(default_context(p, req), Dict("posts" => live(child_of(objects(BlogPost), p))))
JuangoCMS.serve(p::BlogPost, req; kw...) = ...            # a response
JuangoCMS.route(p::BlogIndex, req, components) = ...      # a RouteResult; default_route(p, req, components)
JuangoCMS.page_url_parts(p::BlogPost, req) = ...          # (site_id, root_url, page_path)
JuangoCMS.can_create_at(::Type{BlogPost}, parent) = ...   # default_can_create_at(T, parent)
```

## Pages

```julia
home = get(objects(Page); depth = 2)
post = add_child!(home, BlogPost(title = "Hello", date = today(), body = "..."))   # the slug comes from the title
specific(page)            # the page as its own type (cached); specific(qs) gives one query per type
page.url, page.full_url   # also page_url(page, req), relative_url(page, site)
move_page!(post, other_parent); copy_page!(post; to = parent, recursive = true, update_attrs = Dict(:slug => "copy"))
delete_page!(post)
```

`objects(Page)` (or any page type's queryset) takes these filters, each with a `not_` form:

- **Tree position:** `live`, `in_menu`, `descendant_of(qs, p; inclusive)`, `child_of`, `ancestor_of`,
  `parent_of`, `sibling_of`.
- **Type:** `of_type(qs, T...)` (Wagtail's `type`), `exact_type`.
- **Others:** `not_page`, `in_site(qs, site)`, `first_common_ancestor(qs)`.

The `*_q` forms (for example `type_q(T)`) give a `Q` you can combine with others.

## Drafts, revisions and publishing

```julia
post.title = "Hello, world"
rev = save_revision!(post; user = u)   # a draft: the live page is unchanged, has_unpublished_changes is set
publish!(rev)                          # or publish!(post); with a future go_live_at the revision is scheduled
unpublish!(post)
latest_revision_as_object(post); page_revisions(post); revision_object(rev)
lock_page!(post, u); unlock_page!(post)
```

`manage.jl publish_scheduled` (run it from cron; `--dryrun` reports without changing anything)
publishes revisions whose `go_live_at` has passed, and unpublishes expired pages. These signals are
sent: `page_published`, `page_unpublished`, `page_slug_changed`, `page_moved` and `page_copied`.

## Sites

`JuangoCMS.Site` has a hostname, a port and a root page. A request is matched to a site the way
Wagtail matches it: by hostname and port, then by the hostname of the default site, then the default
site, then the hostname on another port. `find_site(req)` returns the match and
`route_for_request(req, path)` the page. In templates, `{% load cms_tags %}` gives you
`{% pageurl page %}`, `{% fullpageurl page %}` and `{% slugurl "slug" %}`.
