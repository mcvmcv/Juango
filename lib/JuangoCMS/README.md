# JuangoCMS

A Wagtail-style CMS for [Juango](../../README.md). Pages live in a tree (Juango's treebeard
`MPNode`), and each page type is a model. Pages can have drafts and revisions, publish on a schedule
and expire. Several sites can share one database, and pages are served at their URL paths. Its tests
are Wagtail's own, ported (`test/cms_pages.jl`) and run on Wagtail's test fixture.

Page bodies can be StreamFields made of blocks, or rich text, and there's an image library with
renditions (`test/cms_blocks.jl` and `test/cms_images.jl` port Wagtail's tests for those). Editors work in
a web interface of its own (`test/cms_admin.jl` and `test/cms_editor.jl`). Search is Wagtail's (see
Search), and so are moderation workflows (see Workflows), comments (see Comments) and translations (see Translations). Still to come:
the rest of Wagtail's editor (#414).

```julia
# Project.toml: JuangoCMS = {url = "https://github.com/mcvmcv/Juango", subdir = "lib/JuangoCMS"} under [sources]
using Juango, JuangoCMS
configure!(INSTALLED_APPS = [..., "juango.contenttypes", "juango.auth", "taggit", "cms"],
           MEDIA_ROOT = "media", MEDIA_URL = "/media/",
           ROOT_URLCONF = [path("admin/", admin_urls()), path("cms-admin/", cms_admin_urls()),
                           image_serve_urls()..., cms_urls()...])   # cms_urls() last: it serves every path
```

`manage.jl migrate` creates the tables, a root page, a home page under it at `/home/`, a
default site (`localhost`, port 80) whose root is the home page, the root image collection, and Wagtail's default groups:
"Moderators" (add, change, publish, lock and unlock pages at the root) and "Editors" (add and change pages at the root),
both with the editor's access and the image and document permissions (add, change and choose at the root collection).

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
- **Rendering:** `template`, `ajax_template`, `context_object_name`, `allowed_http_methods`, `response_media_types`.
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

### A base page of your own

Wagtail 8 can swap its `Page` for a model of the project's (`WAGTAIL_PAGE_MODEL = "basepage.BasePage"`, a subclass of
`AbstractPage`), so that fields every page shares are in the page table itself. JuangoCMS's `Page` can't be swapped: its
own models (sites, permissions, revisions, the audit log...) refer to `Page`'s table, and a Julia type is fixed when the
package is compiled. `get_page_model()` (Wagtail's `swapper.load_model("wagtailcore", "Page")`) is always `Page`, and
`get_page_model_string()` the setting (`"cms.Page"` by default); a `WAGTAIL_PAGE_MODEL` naming another model is an
`ImproperlyConfigured` error and the `cms.E001` check's. What JuangoCMS has in its place is an abstract model below `Page`
for the project's page types to share (as Wagtail's advice for reusable apps, a mixin and a `Page` subclass):

```julia
@abstract_model struct BasePage <: Page
    category = CharField(max_length = 100, blank = true)
    review_date = DateField(blank = true, null = true)
end
JuangoCMS.promote_panels(T::Type{<:BasePage}) =
    vcat(invoke(JuangoCMS.promote_panels, Tuple{Any}, T), Panel[FieldPanel(:category), FieldPanel(:review_date)])
@model struct HomePage <: BasePage end          # a page type, with category and review_date in its own table
```

Each page type below it has the fields (in its own table, so they're queried on its own type: `filter(objects(HomePage);
category = "news")`, not on `objects(Page)`) and the methods written for `BasePage`. Tests: `test/cms_base_page.jl`.

### Serving pages

`cms_urls()`'s view (Wagtail's `wagtail.views.serve`) routes the path to a page, runs the `before_serve_page` hooks
(`(page, req, args, kwargs) -> response or nothing`: the first response is sent as it is), then the page's `serve`
wrapped by the `on_serve_page` hooks, and adds the page's `get_vary_headers(page, req)` to the response's `Vary`:
`X-Requested-With` for a type with an `ajax_template`, `Accept` for one with more than one of `response_media_types`.
An `on_serve_page` hook takes the next function of the chain and returns one in its place (the first registered is the
outermost; JuangoCMS's own checks the view restrictions):

```julia
register_hook!("on_serve_page") do next
    (page, req, args, kwargs) -> setheader!(Juango.to_response(next(page, req, args, kwargs)), "Custom-Header", "value")
end
```

A page can answer in several formats (Wagtail's
[varying page responses](https://docs.wagtail.org/en/stable/advanced_topics/varying_page_responses.html)): list them
in `Meta(response_media_types = ["text/html", "text/markdown"])` and pick one with `get_response_media_type(page, req)`,
which reads the `Accept` header (the first type when the client has no preference or accepts none of them):

```julia
function JuangoCMS.serve(p::BlogPage, req, args...; kw...)
    get_response_media_type(p, req) == "text/markdown" &&
        return TemplateResponse(req, "blog/blog_page.md", get_context(p, req, args...; kw...); content_type = "text/markdown; charset=utf-8")
    default_serve(p, req, args...; kw...)                  # Wagtail's super().serve(request)
end
JuangoCMS.get_vary_headers(p::MemberPage, req) = [default_vary_headers(p, req); "Cookie"]   # varies on other headers too
```

Every response of such a page varies on `Accept`, HTML included; responses of `before_serve_page` hooks, previews and
404s don't. `manage.jl check` reports a `response_media_types` that isn't a non-empty list of media types without
wildcards (wagtailcore.E008).

`page.cache_key` (`page_cache_key(page)`) identifies a page in its present state: an MD5 of `get_cache_key_components(page)`
(its id, URL path and last publication, as Wagtail's; a page type's own method may add others). Fragment caching
(`{% load wagtail_cache %}`, Wagtail's) is Juango's `{% cache %}` that's left out in the editor's preview and without
a request: `{% wagtailcache 500 sidebar %}...{% endwagtailcache %}`; `{% wagtailpagecache 500 sidebar %}` also varies
on the context's `page` and the request's site (its key is `make_wagtail_template_fragment_key("sidebar", page, site)`).
`{% wagtail_site as site %}` (in `cms_tags`) gives the request's site.

## Pages

```julia
home = get(objects(Page); depth = 2)
post = add_child!(home, BlogPost(title = "Hello", date = today(), body = "..."))   # the slug comes from the title
specific(page)            # the page as its own type (cached); specific(qs): lazily, one query per type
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

`specific(qs)` is lazy, as Wagtail's `qs.specific()`: a `SpecificQuerySet`, which is still filtered, ordered, sliced and
annotated as a queryset (`order_by(live(specific(qs)), "-first_published_at")[1:10]`), and read when it's first used
as a vector (iterated, `length`, `sq[1]`). Reading it takes the queryset's query, then one per specific type among the
rows, with the rows' annotations kept. `count`, `exists`, `first` and `get` query as on the queryset. A page whose
type's model is gone stays a `Page`, and so does one whose type's row is missing, with a warning.

```julia
specific(qs; defer = true)        # one query: each page its own type, its type's fields deferred (loaded when read)
select_related(specific(qs), :feed_image; for_specific_subqueries = true)        # in each type's query
prefetch_related(specific(qs), "categories"; for_specific_subqueries = true)   # (`nothing` clears them)
defer_streamfields(qs)            # StreamFields left out, in the specific types' queries too (listings, sitemaps)
iterator(specific(qs); chunk_size = 100)       # in chunks: one query per type in each chunk
specific_deferred(page)           # the page as its own type without a query (page.specific_deferred)
```

## StreamField, blocks and rich text

A `StreamField` holds a sequence of blocks of the types you name, in any order, stored as JSON
(`[{"type": "heading", "value": "...", "id": "..."}, ...]`). Its value is a `StreamValue`, a vector of
`StreamChild`ren (`block_type(c)`, `c.value`, `c.id`):

```julia
@model struct BlogPost <: Page
    body = StreamField([
        :heading   => CharBlock(form_classname = "title"),
        :paragraph => RichTextBlock(),
        :person    => StructBlock([:name => CharBlock(), :photo_page => PageChooserBlock(required = false)];
                                  template = "blog/blocks/person.html"),
        :links     => ListBlock(URLBlock()),
        :quote     => BlockQuoteBlock(),
    ]; blank = true)                     # also min_num, max_num, block_counts = Dict("heading" => Dict("max_num" => 1))
end

post.body = [("heading", "Hello"), ("paragraph", "<p>World</p>")]   # or the stored JSON, or a StreamValue
push!(post.body, ("quote", "Now is the time..."))
blocks_by_name(post.body, "heading"); first_block_by_name(post.body, "paragraph")
clean(stream_block(BlogPost, :body), post.body)    # a BlockValidationError: error_json(e) for the editor
```

A field block's `ValidationError` keeps the field's code, as Wagtail's: `e.code == "required"`, `"invalid_choice"`,
`"max_length"`... (`e.error_list` for each message's), in a `BlockValidationError`'s `block_errors` and a typed table's
`cell_errors` too.

These are the blocks:

- **Field blocks:** `CharBlock`, `TextBlock`, `BlockQuoteBlock`, `EmailBlock`, `URLBlock`, `IntegerBlock`,
  `FloatBlock`, `DecimalBlock`, `RegexBlock`, `BooleanBlock`, `DateBlock`, `TimeBlock`, `DateTimeBlock`,
  `ChoiceBlock`, `MultipleChoiceBlock`, `RichTextBlock`, `RawHTMLBlock`.
- **Others:** `PageChooserBlock`, `StaticBlock`.
- **Blocks of blocks:** `StructBlock` (its value is a `StructValue`, a Dict; `value_class = MyTag` makes it a
  `StructValue{MyTag}`, whose `Juango.tattr` methods give templates computed attributes, as Wagtail's `value_class`),
  `ListBlock` (a `ListValue`) and `StreamBlock` (nested streams).
- **Tables:** `TableBlock` and `TypedTableBlock` (Wagtail's `wagtail.contrib.table_block` and `typed_table_block`; see
  Tables below).

Each block takes Wagtail's options as keywords (`required`, `default`, `label`, `help_text`, `template`,
`icon`, `group`, `search_index`, ...), plus `get_context` and `get_template` functions to change how it renders.
Its functions are Wagtail's methods: `to_python`, `get_prep_value`, `normalize`, `get_default`,
`clean`, `render`, `render_basic`, `get_searchable_content`, `bulk_to_python` and
`get_api_representation`. For a block type of your own, write a struct `<: Block` with a
`meta::BlockMeta` field and give it methods of these.

In templates, `{{ page.body }}` renders each block in a `<div class="block-heading">`. To control the
markup yourself, loop over the blocks:

```django
{% load cms_tags %}
{% for block in page.body %}
    {% if block.block_type == "heading" %}<h2>{{ block.value }}</h2>{% else %}{% include_block block %}{% endif %}
{% endfor %}
```

`{% include_block value with name=value only %}` renders a block value with its block's template and the
page's context. A StructBlock's template gets the value as `value` (`{{ value.name }}`) and can render a
child as `{{ value.bound_blocks.name.render }}`.

Values are converted only when used. Each block type's values are converted together, so a stream's page
choosers take one query. A child you don't touch is saved back as it was stored.

Rich text is HTML stored with placeholders for what can change. A link to a page is stored as
`<a linktype="page" id="3">`, so it follows the page when the page moves. A `RichTextBlock`'s value is a
`RichText`, which shows as its expanded HTML. A `RichTextField` model field is shown with
`{{ page.intro|richtext }}`. `register_link_handler!` and `register_embed_handler!` add other link and
embed types: each handler gets all of a text's tags of its type together. A media embed (`<embed embedtype="media" url="..."/>`, the editor's
"embed" feature) shows the provider's HTML when the `"cmsembeds"` app is installed (see Embeds), else nothing.

### The StreamField editor

A stream's "+ Add" button, and the "+" between its blocks (and before the first), open its block picker: the block types
in their `group`s (in the order their first block comes, as Wagtail's `grouped_child_blocks`), each with its `icon`
(\"placeholder\" by default), label and `description` (a field block's `help_text` when it has none). A block with a
preview shows it there: `block_preview_value(block)` (its `preview_value`, a function called each time, else its default)
rendered with `block_preview_template(block, value, ctx)` (its `preview_template`, else the project's
`wagtailcore/shared/block_preview.html`, else JuangoCMS's `cms/shared/block_preview.html`) and `block_preview_context`, as
a page of its own (`cmsadmin:block_preview`, `?id=` of `block_definition_id(block)`; Wagtail's StreamFieldBlockPreview).
`block_is_previewable(block)` is Wagtail's rule (a `preview_template`, or a preview value and the project's global preview
template; `is_previewable = true/false` decides); a block type of your own gives these functions methods.

Each block in a stream or list can be moved, deleted, duplicated (a copy after it, with new ids) and collapsed: its
header then shows a summary, `block_summary(block, value)` (a StructBlock's `label_format`, `"{surname}, {first_name}"`,
else its first value). `collapsed = true` on a StreamBlock or ListBlock starts its blocks collapsed, and on a block in one
(a StructBlock, say) starts that block collapsed (one with an error starts open). A StructBlock's `form_layout` lays its form out (Wagtail's BlockGroup): `BlockGroup([:link, :title];
settings = [:open_in_new_tab])` puts the settings behind a "Settings" toggle, and a nested `BlockGroup([...]; heading,
icon, help_text, classname = "collapsed", attrs, label_format)` is a collapsible section; a list of names is a BlockGroup
of them, and the children are put in the layout's order. `form_template` renders a StructBlock's form with a template of
your own (`{{ children.title.render_form }}`, `settings`, `prefix`, `block_definition`, `help_text`; it can't show nested
BlockGroups, `block_check_errors`' wagtailcore.E007), and `form_attrs` are the HTML attributes of a block's form.

### Tables

```julia
body = StreamField([
    :table => TableBlock(table_options = Dict("startRows" => 4, "renderer" => "html")),   # over DEFAULT_TABLE_OPTIONS
    :prices => TypedTableBlock([:item => CharBlock(), :price => DecimalBlock(), :link => PageChooserBlock()]),
])
```

A `TableBlock` is a grid of text. Its value is the Dict the editor writes: `"data"` (rows of strings, `nothing` for an
empty cell), `"table_header_choice"` (`"row"`, `"column"`, `"both"` or `"neither"`, which sets
`"first_row_is_table_header"` and `"first_col_is_header"`; publishing needs one), `"table_caption"`, each cell's
`"className"` and `"hidden"` (`"cell"`) and `"mergeCells"`. A cell's `"renderer"` is dropped when the value is read or
saved, so that it can't run script. Cells are shown as text, unless `table_options` has `"renderer" => "html"`. The
template `table_block/blocks/table.html` gets Wagtail's variables (`table_header`, `data`, `first_col_is_header`,
`html_renderer`, `table_caption`, `classnames`, `hidden`, `spans`), and `{% load table_block_tags %}` has Wagtail's
`cell_classname`, `cell_hidden` and `cell_span` tags. In the editor the table is a grid of text areas, with the
caption, the header choice and buttons that add and delete rows and columns. The grid is written back as JSON
into the block's hidden input. Wagtail uses Handsontable here; JuangoCMS's editor has no right-click menu, alignment
or cell merging. A table that has them keeps them.

A `TypedTableBlock`'s columns are blocks: the editor adds columns of any of its types, each with a heading, and rows.
Its value is a `TypedTable` (`t.columns`, each a Dict of `"block"` and `"heading"`; `t.row_data`, each row's
`"values"`; `t.caption`; `typed_table_rows(t)` gives each row as `BoundBlock`s, `{{ value.rows }}` in a template). It's
stored as `{"columns": [{"type", "heading"}], "rows": [{"values": [...]}], "caption": ...}` and rendered with
`typed_table_block/typed_table_block.html`. Each cell is cleaned by its column's block. A bad cell raises a
`TypedTableBlockValidationError`, whose `cell_errors` are keyed by row and column position, from 1, as a ListBlock's
are. The cells are searched and indexed for references, and the v3 API reads and writes a typed table in the stored
shape, converting rich text cells from the API's formats. `clean_deferred(block, value)` cleans as when a draft is
saved.

### StreamField data migrations

When a StreamField's blocks change (one renamed, removed, or moved into a list or a struct), the stored JSON is changed
by a migration with a `MigrateStreamData` operation (Wagtail's `wagtail.blocks.migrations`):

```julia
using Juango.Migrations, JuangoCMS
Migration(
    dependencies = [("blog", "0007_blogpage_body")],
    operations = [
        MigrateStreamData("blog", "BlogPage", "body", [
            (RenameStreamChildrenOperation("field1", "block1"), ""),        # (operation, block path)
            (AlterBlockValueOperation("foo"), "stream1.block2"),
        ]; revisions_from = Date(2026, 7, 25)),
    ],
)
```

Each `(operation, block_path)` is applied in turn to the field of every row, and to the model's revisions (a page type's, or
a `RevisionMixin` model's): all of them, or with `revisions_from` those made from then on and always the live and latest
ones. The block path names the blocks from the top level down to the one whose value the operation gets, joined with `.`
(`""` is the top-level stream; a ListBlock's child is `item`: `"list1.item.stream1"`). The operations are Wagtail's:
`RenameStreamChildrenOperation(old, new)`, `RenameStructChildrenOperation(old, new)`, `RemoveStreamChildrenOperation(name)`,
`RemoveStructChildrenOperation(name)`, `StreamChildrenToListBlockOperation(block_name, list_block_name)`,
`StreamChildrenToStreamBlockOperation(block_names, stream_block_name)`, `StreamChildrenToStructBlockOperation(block_name,
struct_block_name)`, `ListChildrenToStructBlockOperation(block_name)` and `AlterBlockValueOperation(new_value)`; one of your
own is a struct `<: BaseBlockOperation` with methods of `apply_block_operation(op, raw_value)` and
`operation_name_fragment(op)` (its part of the name `makemigrations` suggests). A ListBlock's items stored in the format
before Wagtail 2.16 (plain values) are converted on the way. A path through a block the definition doesn't have is an
`InvalidBlockDefError` naming the object (and the revision); in an older revision it's logged (logger
`wagtail.blocks.migrations.migrate_operation`) and the revision left alone. Unapplying the migration doesn't change the data.
`apply_changes_to_raw_data(raw_data, block_path, operation; streamfield = (BlogPage, :body))` applies one operation to
stored data, outside a migration.

The blocks' definitions are the field's as it is now: Juango's migration state doesn't keep a StreamField's blocks, as
Django's historical models keep Wagtail's. A data migration that must still run after the blocks change again can give
the definition as it was then, `stream_block = StreamBlock([...])`. Tests: `test/cms_streamfield_migrations.jl` (Wagtail's
`wagtail/tests/streamfield_migrations`).

## Child objects (ParentalKey)

JuangoCMS has django-modelcluster, which Wagtail's InlinePanel is built on: objects that belong to a parent and are
kept in memory with it until the parent is saved.

```julia
@model struct Band
    name = CharField(max_length = 255)
end
@model struct BandMember <: Orderable                 # sort_order, and ordering by it
    band = ParentalKey(Band; related_name = :members)
    name = CharField(max_length = 255)
end

beatles = Band(; name = "The Beatles", members = [BandMember(; name = "John"), BandMember(; name = "Paul")])
filter(beatles.members, name = "Paul")                # in memory: nothing is saved yet
save!(beatles)                                        # saves the band, then its members
beatles.members = [BandMember(; name = "George")]     # in memory again: John and Paul are deleted on the next save!
```

While a parent holds its children in memory, `parent.members` is a `FakeQuerySet` over them, with `filter`, `exclude`,
`order_by`, `get`, `values_list` and the rest, and templates' `{{ band.members.all }}`. Otherwise it's the database's
queryset. `ParentalManyToManyField` does the same for many-to-many relations. `serializable_data(obj)` and
`from_serializable_data(T, data)` write and read a parent with its children (nested clusters too), and
`copy_cluster(obj)` and `copy_all_child_relations(src, target)` copy them. `clusterform_factory(Band; fields = [:name],
formsets = [:members])` makes a form with a formset for each child relation, which `save!(form; commit = false)` leaves in
memory.

A page's child objects are part of its revisions (each relation under its name in `rev.content`, nested ones too, and a
ParentalManyToManyField's keys), so drafts and previews have their own children and `publish!` writes them (children no
longer in the revision are deleted). `copy_page!` copies them, with `process_child_object = (source, copy, relation,
child) -> ...` to adjust each copy and `exclude_fields` naming relations to leave out. In the editor an `InlinePanel`
edits them:

```julia
JuangoCMS.content_panels(::Type{BandPage}) = [TitleFieldPanel(:title),
    InlinePanel(:members; label = "member", min_num = 1, max_num = 10, help_text = "The line-up")]
JuangoCMS.model_panels(::Type{BandMember}) = [:name, :instrument, InlinePanel(:albums)]   # a child's own panels
```

A page type with InlinePanels has a `ClusterForm` (`page_form(T)`): add, delete and reorder children in the form (with
the up and down buttons, or by dragging a child's handle); a draft may leave their fields empty, and have fewer than
`min_num`. A child model may have its own primary key (`custom_id = AutoField(primary_key = true)`).

Tags kept with a cluster (modelcluster's `ClusterTaggableManager`) work on pages and on child objects:

```julia
@model struct BandMember <: Orderable
    band = ParentalKey(Band; related_name = :members)
    name = CharField(max_length = 255)
    tags = ClusterTaggableManager(blank = true)
end
JuangoCMS.model_panels(::Type{BandMember}) = [:name, :tags]   # a TagField in the editor ("drums, \"lead vocals\"")
m = BandMember(; name = "Ringo", tags = ["drums"])
add!(m.tags, "vocals"); remove!(m.tags, "drums"); set!(m.tags, ["drums"]); clear!(m.tags)   # in memory
count(m.tags), tag_names(m.tags)                              # m.tags: a ClusterTagManager over TaggitTags
```

The tags are written when the object is saved (a page's children when the page is), are part of revisions (a list of names
under the field's name) and copies, and filter as a TaggableManager's (`tags__tag__name`). A `ClusterForm` with the field
in its `fields`, or with `fields = "__all__"` (unless `exclude` names it), has a TagField for it (a plain `TaggableManager`
too, set when the object is saved; required unless the manager is `blank`), passed through the form's `formfield_callback`.
An InlinePanel without panels of its own and a snippet without panels show the child's or snippet's tags too.
`prefetch_related(qs, "tags")` loads the tags of all the objects in 2 queries (the items with their tags joined), for a
ClusterTaggableManager (`obj.tags`) and a plain TaggableManager (`tag_names(obj)`); adding or removing tags afterwards
forgets the prefetched ones.

In the editor a tag field is Wagtail's: `AdminTagField(; tag_model = TaggitTag, free_tagging = nothing)` with the
`AdminTagWidget` (`data-controller="w-tag"`, the autocomplete URL and the options `allowSpaces`
(`WAGTAIL_TAG_SPACES_ALLOWED`), `tagLimit` (`WAGTAIL_TAG_LIMIT`) and `autocompleteOnly`, and a help text below it). Tags
over 100 characters are refused; with `free_tagging = false` only existing tags are kept. The autocomplete views,
`cmsadmin:tag_autocomplete` (`tag-autocomplete/?term=`) and `cmsadmin:tag_model_autocomplete`
(`tag-autocomplete/<app_label>/<model_name>/`), give the first 10 tag names starting with the term, as JSON. Another tag
model (a model with a unique `name` and `slug`) is one with `JuangoCMS.is_tag_model(::Type{M}) = true`, and
`JuangoCMS.free_tagging(::Type{M}) = false` makes its fields autocomplete-only (Wagtail's `free_tagging = False`). Tests:
`test/cms_tag_widgets.jl`.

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
publishes revisions whose `go_live_at` has passed, and unpublishes expired pages. `manage.jl purge_revisions`
(`--days N`, `--pages`, `--non-pages`; `purge_revisions(; days, pages, non_pages)`) deletes the revisions that aren't
their object's latest, scheduled, or in a workflow in progress (one a protected foreign key refers to stays). These signals are
sent: `page_published`, `page_unpublished`, `page_slug_changed`, `pre_page_move` (before a move), `page_moved` (after it) and `page_copied`.

## The audit log

What's done to pages and other objects is logged, as Wagtail's audit log (`src/audit_log.jl`, `test/cms_audit_log.jl`):
a page's entries are `PageLogEntry`s, any other model's `ModelLogEntry`s (a content type and the object's key), each
with its action (`"wagtail.publish"`), the user, the time, a label (the object's title then), the revision, JSON
`data`, `content_changed`, `deleted` and a `uuid` grouping the entries of one request.

```julia
log_action(obj, "wagtail.edit"; user = u, revision = rev, data = Dict(...), content_changed = true)   # Wagtail's log()
with_log_context(; user = u) do ctx ... end        # Wagtail's LogContext: the user and one uuid for what's logged inside
get_logs_for_instance(obj)                         # its entries, the latest first; log_entries_for_model(L, T), _for_user
log_entry_message(e); log_entry_comment(e); log_entry_user_display_name(e)   # "Draft saved", "system", "user 3 (deleted)"
```

Pages log their creation, edits and reverts (`save_revision!(page; log_action = true)`, as the editor does),
publishing, renaming, scheduling and cancelling a schedule, unpublishing, locking, moving and reordering, copying,
deleting (each descendant too, `deleted = true`; the entries stay), privacy changes, and making and converting aliases;
snippets and the generic model admin log create, edit, revert, publish, unpublish, lock, unlock and delete; redirects
their admin's create, edit, delete and import. The editor's views run in a log context of the request's user, so
anything they log is theirs. An action must be registered: `register_hook!(reg -> register_log_action!(reg,
"myapp.archive", "Archive", "Archived"), "register_log_actions")` (the message may be a function of the entry).

In the editor: a page's history (`cmsadmin:history`, linked from the edit view) and the history of a snippet or of any
ModelViewSet's object (`:history`) list the entries (each with a results view, `cmsadmin:history_results` and
`:history_results`, the listing alone as the filters reload it), filtered by action, user, date and whether they're about comments; an entry with a revision links to its
preview, to reviewing or editing it, to comparing it with the one before and the current one, and to cancelling its
scheduled publication. Reports > Site history (`cmsadmin:site_history`) lists every entry the user may see (the pages
they may explore, the models they have a permission of; deleted pages' for superusers and those with permissions on the
root), filtered by name, type, action, user and date, and downloads as CSV or XLSX. The generic model admin's
"Updated" column of a model without revisions is its latest log entry's time (sortable, as Wagtail's).

Reports (Wagtail's `wagtail.admin.views.reports`): Reports > Locked pages (`cmsadmin:locked_pages`, for users who may
unlock: the locked pages they may change, and those locked by them; filtered by who locked them, when and whether they're
live; an Unlock button where they may), Aging pages (`cmsadmin:aging_pages`, with `WAGTAIL_AGING_PAGES_ENABLED`, on by
default: live pages by when they were last published and by whom, filtered by status, date and page type) and Page types
usage (`cmsadmin:page_types_usage`: each page type's page count and last edited page, filtered by locale with i18n on and
by site when there are several). Each has a results view (`..._results`) and downloads as XLSX or CSV (POSTed for locked
pages). A report of your own is a `ReportView` (Wagtail's `ReportView` with `SpreadsheetExportMixin`): its `queryset`
(`req -> qs`), `filterset` (FilterSet filters, or `(req, qs) -> FilterSet`), `list_export` (field paths, or `name =>
f(obj)`), `export_headings`, `custom_value_preprocess` (`DateTime => Dict("csv" => f, "xlsx" => f)`),
`custom_field_preprocess`, `export_filename`, `paginate_by`, `results_template_name` and `has_permission`;
`PageReportView(; ...)` adds the page columns (Title, Updated, Status, Type) and `cms/admin/reports/base_page_report_results.html`
(`listing/list_page_report.html` to extend: blocks `extra_columns`, `extra_page_data`, ...). `report_urls(rv, "reports/mine/";
name = "my_report")` gives its two URLs, for the new `register_admin_urls` hook (`() -> [path(...)]`, mounted under the
admin and wrapped as its views), and a `register_reports_menu_item` hook adds it to the menu. Tests: `cms_reports.jl`
(Wagtail's test_reports_views.py).

## Workflows

Pages and snippets can go through moderation before they're published, as with Wagtail's workflows (`src/workflows.jl`,
`src/admin/workflows.jl`, `test/cms_workflows.jl`, `test/cms_workflows_admin.jl`). A `Workflow` is an ordered list of
tasks (`WorkflowTask`). A task is a `CMSTask` (Wagtail's Task; `specific(task)` gives its own type), such as
`GroupApprovalTask`, which members of its `groups` (or superusers) approve. Assign a workflow to a page and its
descendants (`WorkflowPage`; the nearest ancestor's wins) or to a snippet model (`WorkflowContentType`). Migration 0010
makes Wagtail's default: the "Moderators approval" workflow on the root page, with one task for the "Moderators" group
(the group is made if it's missing). Every page takes part. A snippet model takes part when it's a `DraftStateMixin` (so
it has revisions) with `JuangoCMS.is_workflow_model(::Type{MySnippet}) = true` (Wagtail's WorkflowMixin).

```julia
w = create(Workflow; name = "Two-step")
t = create(GroupApprovalTask; name = "Legal"); Juango.add!(t.groups, legal)
create(WorkflowTask; workflow = w, task_id = t.id, sort_order = 0)
create(WorkflowPage; workflow = w, page = section)

ws = start_workflow!(get_workflow(page), page, user)  # submit: a WorkflowState, its first TaskState in progress
approve_task!(current_workflow_task_state(page); user = mod, comment = "ok")   # next task, or finished: published
reject_task!(current_workflow_task_state(page); user = mod)   # "needs changes": resume_workflow!(ws; user) resubmits
cancel_workflow!(ws; user = u); deactivate_workflow!(w; user = u); deactivate_task!(t; user = u)
workflow_in_progress(page); current_workflow_task(page); workflow_lock(page, user); status_string(page)  # "in moderation"
```

A custom task is a model `<: CMSTask` (and, if you like, its own `<: TaskState`). It adds methods to `user_can_access_editor`,
`locked_for_user`, `user_can_lock`, `user_can_unlock`, `get_actions` (`(name, label, needs_a_form)` tuples), `on_action!`,
`start_task!`, `task_state_model`, `task_description`, `get_task_states_user_can_moderate` and
`get_template_for_action` and `get_form_for_action` (the form an action asks for: a `(; data) -> Form` whose cleaned
data `on_action!` gets as keywords, `task_state_comment_form` by default, `nothing` for none). A task's own lock (Wagtail's `lock_class`): `JuangoCMS.lock_class(::MyTask) = MyLock`, with
`struct MyLock <: AbstractWorkflowLock; object; task; end` and `JuangoCMS.lock_message(::MyLock, user)` (the editor's
message; `lock_for_user` says whether it holds, the task's `locked_for_user` by default); anything else is a TypeError.
Settings:
- `WAGTAIL_WORKFLOW_ENABLED` (true)
- `WAGTAIL_WORKFLOW_REQUIRE_REAPPROVAL_ON_EDIT` (false)
- `WAGTAIL_WORKFLOW_CANCEL_ON_PUBLISH` (true: publishing directly cancels the workflow)
- `WAGTAIL_FINISH_WORKFLOW_ACTION` (a function, or `"Module.func"`; publishing by default)
- `WAGTAILADMIN_NOTIFICATION_USE_HTML`, `WAGTAILADMIN_NOTIFICATION_INCLUDE_SUPERUSERS` (true), `WAGTAILADMIN_NOTIFICATION_FROM_EMAIL`, `WAGTAILADMIN_BASE_URL`

Actions are logged (`wagtail.workflow.start`, `.approve`, `.reject`, `.resume`, `.cancel`, with Wagtail's data). They also
send the signals `workflow_submitted`, `workflow_approved`, `workflow_rejected`, `workflow_cancelled`, `task_submitted`,
`task_approved`, `task_rejected` and `task_cancelled`, and email the people concerned:
- the task's reviewers, when a task starts
- superusers, when an object is submitted
- the requester, when their object is approved or rejected

Each user's profile says which they want (`submitted_notifications`, `approved_notifications`,
`rejected_notifications`, `updated_comments_notifications`, on the account page's Notifications tab; see "The account
page"): `notification_enabled(user, notification)` reads it, and the emails link to it. While a task is in progress, its `WorkflowLock` keeps everyone but its reviewers out of the editor.

In the editor:
- The page editor has "Submit to <workflow>", "Resubmit to <task>", "Restart workflow" and "Cancel workflow"; the
  create view submits a new page to its parent's workflow. So has the snippet editor, for a workflow model's snippets
  (submitting a new one to its model's workflow), with the snippets' own `workflow_action`, `collect_workflow_action_data`,
  `confirm_workflow_cancellation`, `workflow_history`, `workflow_history_detail` and `workflow_preview` views. The revert
  view (a revision loaded in the editor) has no workflow actions, as Wagtail's.
- A reviewer gets the task's actions ("Approve", "Approve with comment", "Request changes"). These save the edit and act
  in one go, or go through `cmsadmin:workflow_action` / `:collect_workflow_action_data` (a comment form, JSON for a modal).
- The side panel shows the lock and the workflow's progress, with `cmsadmin:workflow_history` and `:workflow_history_detail`
  (Wagtail's tabs: "Tasks", each revision's task states, and "Timeline", the workflow's events, the latest first;
  `workflow_history_detail_context(workflow_state)`).
- `cmsadmin:workflow_preview` shows a task's revision to its reviewers.
- The dashboard has "Awaiting your review" and "Your pages and snippets in a workflow".
- The Settings menu's "Workflows" and "Workflow tasks" (`cmsadmin:workflows_index`, `:workflows_task_index`, as Wagtail's)
  list, create, edit, disable and enable workflows (their tasks, pages and snippet models) and tasks (of every task
  model). Its permissions are the models' (`add_workflow`, `change_cmstask`, ...). The task chooser (Wagtail's modal:
  `cmsadmin:workflows_task_chooser`, `_results`, `_create` with `?create_model=app.Model`, and `workflows_task_chosen`)
  searches the active tasks by name and type, 10 a page, and creates one of a chosen type, answering with JSON steps.
  The workflow form's tasks are chooser widgets that open it (Wagtail's AdminTaskChooser: `task_chooser_html(name, task)`).
- Reports > Workflows and Workflow tasks list the states the user may see, filtered (`reviewable` "Awaiting my review",
  `workflow`, `task`, `status`, `requested_by`, `created_at_after`/`_before`, `started_at_...`, `finished_at_...`, with
  removable pills), with `_results` views for the listing alone, and download as CSV or XLSX (`?export=csv`).

## Comments

Editors comment on a page's fields, as with Wagtail's comments (`src/comments.jl`, `src/admin/comments.jl`,
`test/cms_comments.jl`). A `Comment` is a child object of its page (`page.wagtail_admin_comments`) with its `text`, its
`contentpath` (a field, `"title"`, or a StreamField's block, `"body.<block id>.price"`), a `position` in the field, the
revision it was made with, and `resolved_at`/`resolved_by`; `CommentReply`s answer it (`comment.replies`). A
`PageSubscription` says whether a user is emailed about a page's comments.

```julia
c = create(Comment; page = page, user = u, text = "Is this right?", contentpath = "title")
create(CommentReply; comment = c, user = other, text = "Yes")
has_valid_contentpath(c, page); get_block_by_content_path(stream_block(T, :body), page.body, ["<block id>", "price"])
log_comment!(c, "resolve"; user = u, revision = rev)       # wagtail.comments.resolve (and create, edit, delete, create_reply, ...)
```

A page type has comments when its panels have a `CommentPanel()`: the default `settings_panels` do, unless
`WAGTAILADMIN_COMMENTS_ENABLED = false`. Its editor form then has the page's comments as a formset (`comments-TOTAL_FORMS`,
`comments-0-text`, `-contentpath`, `-position`, `-resolved`, `-DELETE`, and `comments-0-replies-...`) and a
`comment_notifications` box (the user's subscription: on for a page they create). Anyone who may edit the page may comment,
reply, resolve and move a comment within its field; only the author may change or delete their comment or reply. A
revision records the comments with their replies, but the database's are the current ones: loading or publishing a
revision doesn't bring old ones back, deleting a revision moves its comments to the next one (or deletes them with the
latest), and copies, aliases and translations don't take them. The edit view logs what changed (with the new revision)
and emails the page's subscribers and the authors of the threads that were resolved or got replies (not about edits;
`cms/notifications/updated_comments*`). The editor shows the comments in a panel of the form: who wrote each and on which
field, the text, a "Resolved" box, replies, buttons to add a comment on one of the form's fields, reply and delete, and the
notifications box; `#comments-data` is Wagtail's JSON of them, as the editor's JSON responses' `comments` are.

Comments go on a field (its "Add comment" button, or the panel's, with a choice of place), on a block of a StreamField,
down to the nested ones (the block's button: `body.<block id>`, then a struct's child by name and a list's or stream's by
id, `body.<id>.price`), or on a passage of a rich text or a rich text block (its button with text selected in its editor:
the `position` is `[{"start": s, "end": e}]`, character offsets in the rich text's text, where Wagtail's Draftail keeps
its own block keys). The panel shows each comment's place ("Body › Product › Price") and its passage
(`comment_quote(page, contentpath, position)`). Every field takes comments but a StreamField as a whole (its blocks do);
`FieldPanel(:secret; disable_comments = true)` turns a field's off, `disable_comments = false` turns a stream's on
(`field_comments_enabled(panel, form)`).

## Comparing revisions

`cmsadmin:revisions_compare` (`pages/<id>/revisions/compare/<a>...<b>/`, `a` a revision's id, `live` or `earliest`, `b`
an id, `live` or `latest`) and a snippet's `:revisions_compare` show what changed between two versions, field by field
(Wagtail's `wagtail.admin.compare`, `src/admin/compare.jl`, `test/cms_compare.jl`): text word by word, rich text by its
text, StreamFields block by block (moved, added and deleted blocks, StructBlocks child by child), choices by their
labels, foreign keys and many-to-many fields by their objects, and an InlinePanel's child objects matched by key, then
by fewest differences (added, deleted, moved). A ListBlock's items are matched by id, or by position when either side
was stored in the old format (a plain list, its items without ids: `ListChild.original_id` is nothing). The fields compared are the edit handler's panels' (`panel_comparisons`);
`register_comparison_class!(kind_or_predicate, constructor)` and a `block_comparison_class(::MyBlock)` method change how
a field or a block type is compared.

## View restrictions

A page can be made private, for itself and every page below it, with a `PageViewRestriction`; a collection, for the
images and documents in it and the collections below it, with a `CollectionViewRestriction` (Wagtail's models):

```julia
create(PageViewRestriction; page = p, restriction_type = "password", password = "swordfish")
r = create(PageViewRestriction; page = p, restriction_type = "groups"); Juango.add!(r.groups, editors)
create(CollectionViewRestriction; collection = c, restriction_type = "login")
get_view_restrictions(p)                     # its own and its ancestors' (an alias: its original's)
public(objects(Page)); private(objects(BlogPage)); not_public(qs); filter(qs, private_q())
```

`restriction_type` is `"password"` (a shared password: a visitor who gives it passes for the rest of the session, as
`mark_as_passed!` records), `"login"` (any logged-in user) or `"groups"` (members of its groups, and superusers);
`accept_request(r, req)` says whether a request passes. Serving a page checks its restrictions before the page's
`serve` (Wagtail's `check_view_restrictions`, an `on_serve_page` hook: `view_restrictions_on_serve`): a password page (the page type's `Meta(password_required_template = ...)`,
`WAGTAIL_PASSWORD_REQUIRED_TEMPLATE`, or `cms/password_required.html`, with `form` and `action_url` and the page's own
context) posts to `/_util/authenticate_with_password/<restriction>/<page>/`, and the others redirect to
`WAGTAIL_FRONTEND_LOGIN_URL` (by default the CMS's own login page, `/_util/login/`, whose template is
`WAGTAIL_FRONTEND_LOGIN_TEMPLATE`, `cms/login.html`). Responses of restricted pages aren't cached. Documents do the
same with their collections' restrictions (`WAGTAILDOCS_PASSWORD_REQUIRED_TEMPLATE`, `cms/documents/password_required.html`,
posting to `reverse_url("wagtaildocs_authenticate_with_password"; restriction_id)`).

In the editor, the "Public"/"Private" button in the page header and the explorer opens the privacy dialog
(`cmsadmin:set_privacy`) for those who may publish the page (`can_set_view_restrictions(perms)`). It offers the page
type's `Meta(private_page_options = ["password", "groups", "login"])` (none: privacy can't be changed there);
`WAGTAIL_PRIVATE_PAGE_OPTIONS = Dict("SHARED_PASSWORD" => false)` leaves out passwords. Pages made in the editor start
with the restriction their type's `get_default_privacy_setting(page, req)` gives (`Dict("type" => "none")`; a method on
your page type can return `"login"`, `Dict("type" => "password", "password" => ...)` or `Dict("type" => "groups",
"groups" => [...])`). Copying a page copies its own restriction, unless the new parent is private already. A
collection's edit page in the collections admin has the same dialog (`cmsadmin:collections_set_privacy`), for those who
may change the collection; `WAGTAILDOCS_PRIVATE_COLLECTION_OPTIONS = Dict("SHARED_PASSWORD" => false)` leaves out
passwords, and a collection below a private one links to it instead.

## Aliases

An alias is a page that shows another page's content at a URL of its own, and follows it (Wagtail's aliases):

```julia
a = create_alias!(page; parent = other_section, update_slug = "our-team", recursive = true, user = u)
convert_alias!(a; user = u)        # an ordinary page from now on, its first revision the user's
```

`create_alias!` copies the page (its fields, child objects and many-to-many relations, not its revisions) and sets
`alias_of`; with `recursive` its subpages become aliases too. Publishing the original (`publish!`) updates its aliases,
and theirs, keeping their own slugs and URLs and sending `page_published` with `alias = true`; unpublishing it
unpublishes them. An alias has no revisions (`save_revision!` refuses), its edit page says it's an alias and links to
the original and to converting it (`cmsadmin:convert_alias`, with the `before_convert_alias_page` and
`after_convert_alias_page` hooks), and the copy page's "Alias" box makes one (for those who may publish at the
destination). Deleting a page leaves its aliases as ordinary pages; copying an alias makes an ordinary page.

## Sites

`JuangoCMS.Site` has a hostname, a port and a root page. A request is matched to a site the way
Wagtail matches it: by hostname and port, then by the hostname of the default site, then the default
site, then the hostname on another port. `find_site(req)` returns the match and
`route_for_request(req, path)` the page. In templates, `{% load cms_tags %}` gives you
`{% pageurl page %}`, `{% fullpageurl page %}` and `{% slugurl "slug" %}`.

## References and usage

The reference index (Wagtail's `ReferenceIndex`) records which objects refer to which: ForeignKeys, generic foreign keys,
the chooser blocks of StreamFields, rich text links and embeds (`register_rich_text_reference_extractor!(:link, "mytype",
f)` adds your own), and the child objects of a modelcluster. It indexes pages, images, documents, snippets and the models
of other viewsets (`register_reference_index_model!(Model)` for more), and is kept up to date when they're saved or
deleted (`disable_reference_index_auto_update(f)` pauses that). `reference_index_ignore(::Type{T}) = true` leaves a model
out, and `reference_index_ignore!(field)` a field. The `rebuild_references_index` command rebuilds it (and
`show_references_index` counts it).

```julia
get_references_to(image)                        # ReferenceIndex rows pointing at it
refs = get_grouped_references_to(image)         # ReferenceGroups: (source object, references) for each object
count(refs), refs.is_protected                  # protected: an on_delete = :PROTECT reference
describe_source_field(ref), describe_on_delete(ref)   # "Feed image", "will unset the reference"
usage_count(image), get_count_references_to_in_bulk(images)
```

The editor shows it as Wagtail does: a usage page for images (`cmsadmin:images_usage`), documents (`documents_usage`),
pages (`usage`) and each viewset's objects (`<viewset>:usage`), with "(Private page)" for objects the user may not edit
and `?describe_on_delete=1` saying what deleting does to each. Image and document listings have a "Used N times" column,
order by usage count (not while searching) and filter by `usage_count_min`/`usage_count_max`; their edit views link to
the usage page. Delete views say how many times the object is referenced, and refuse when a reference protects it.

`AdminURLFinder(user)` finds an object's edit URL in the editor for a user (Wagtail's): `get_edit_url(finder, obj)` is
the URL, or `nothing` when the user may not edit it. Pages, images, documents, snippets and other viewsets, settings,
redirects, workflows and tasks have finders; `register_admin_url_finder(Model, ModelAdminURLFinder(o -> url; policy =
my_policy))` (or a function `(user, obj) -> url`) adds one.

## Translations

Pages, and any model of yours that wants them, have a `locale` and a `translation_key` (a UUID that an object
shares with its translations), as in Wagtail's internationalisation. `manage.jl migrate` makes the locale of
`LANGUAGE_CODE` and puts every page in it. Set `WAGTAIL_I18N_ENABLED = true` to get the rest:

```julia
configure!(LANGUAGES = [("en", "English"), ("fr", "French")], LANGUAGE_CODE = "en",
           WAGTAIL_I18N_ENABLED = true,
           WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")],   # a subset of LANGUAGES; by default LANGUAGE_CODE's
           INSTALLED_APPS = [..., "cms", "cmslocales", "cmssimpletranslation"],
           MIDDLEWARE = [..., SessionMiddleware, LocaleMiddleware, ...],   # LocaleMiddleware: the URL prefix's language
           ROOT_URLCONF = [path("cms-admin/", cms_admin_urls()), i18n_patterns(cms_urls()...)])

@model struct BlogCategory <: TranslatableMixin          # locale, translation_key, unique (translation_key, locale)
    name = CharField(max_length = 100)
end

fr = create(Locale; language_code = "fr")
fr_home = copy_for_translation(home, fr)                  # a page: a copy in the French tree, under the root
fr_page = copy_for_translation(page, fr; copy_parents = true)   # its untranslated parents too; alias = true for an alias
fr_cat = copy_for_translation(cat, fr); save!(fr_cat)     # another model: an unsaved copy
get_translations(page); get_translation(page, fr); has_translation(page, fr); localized(page)
translation_of(objects(Page), page); not_translation_of(objects(Page), page)
```

`Locale` has `display_name` (`locale_display_name(l)`), `language_name`, `language_info`, `is_bidi`, `is_default`
and `is_active`; `default_locale()` and `active_locale()` are Wagtail's `Locale.get_default` and `get_active`, and
`get_content_languages`, `get_supported_content_language_variant` and `get_dummy_request` its coreutils. A new page
gets its parent's locale, a new translatable object the default one. A page is translated into a locale once its
parent is (`ParentNotTranslatedError`), with a free slug; `copy_for_translation_done` is sent after each copy, and
child objects of a translatable model (a `ParentalKey`'s) keep their translation keys in the translation and get new
ones in a copy. `BootstrapTranslatableMixin` and `bootstrap_translatable_model(T, locale)` add translations to a
model that has rows already; the system checks want the unique constraint (`wagtailcore.E003`). Deleting a locale
moves the root page to another one.

With `WAGTAIL_I18N_ENABLED` each translation of a site's root page is a root of its own: pages are served under
`i18n_patterns` (`/en/…`, `/fr/…`), `page.url` and `{% pageurl %}` give the URL in the page's language, a site's root
URL is served in the active language, and `localized` is the page in the active locale. In the editor, the explorer,
the edit and create pages have a locale switcher (to the page's translations the user may edit, or to the new page's
parent in another locale), the explorer filters by `?locale=`, and pages added under the root take `?locale=`.
Snippets and other models of the generic admin get a locale column and filter, `?locale=` on their add view, the
switcher on their forms, and the chooser a locale filter; the forms listing filters by locale too. Deleting, moving
or unpublishing a page tells you about its translations, and with `construct_translated_pages_to_cascade_actions`
hooks the action is done to them too.

**`cmslocales`** (Wagtail's wagtail.locales) is the locales' admin (`cmsadmin:locales_index`, `_add`, `_edit`,
`_delete`, with a menu item): a locale for each content language, which can be deleted once nothing uses it
(`get_locale_usage(locale)` counts the pages and other objects). **`cmssimpletranslation`** (Wagtail's
wagtail.contrib.simple_translation) adds "Translate" to the explorer's and the edit page's buttons and to translatable
snippets' listing: choose the locales (and for a page, its subtree), and copies are made for translators to edit
(`cmsadmin:submit_page_translation`, `submit_snippet_translation`, with the `cmssimpletranslation.submit_translation`
permission). With `WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true` the trees stay in step: a new page gets aliases in
the other locales, and deleting or moving a page does the same to its translations, unpublishing to those that aren't
aliases. Tests: `test/cms_locales.jl`, `cms_translations.jl`, `cms_translations_admin.jl`,
`cms_translations_snippets.jl`. Copies for translation are logged (`wagtail.copy_for_translation`: "Copied for
translation from <title> (<language>)"). `cmsadmin:choose_parent` (`/admin/pages/create/<app>/<model>/`, `?locale=` with
i18n) asks where to create a page of a type, skipping to the add view when there's only one place the user can; it
sits under `cmsadmin:type_use` (`/admin/pages/usage/<app>/<model>/`, and `_results`: Wagtail's ContentTypeUseView), which
lists the pages of the type across the tree, searched, filtered and ordered as the explorer's, with an "Add <type>" button
(`test/cms_choose_parent.jl`). The forms index filters by locale in a drilldown with removable filter pills.

A page type's own listings are a `PageViewSet` (Wagtail's, `src/admin/page_viewsets.jl`, `test/cms_page_viewsets.jl`):
registered with `register_page_viewset!`, it gives the explorer of a page whose children are of its type (its
`parent_models`, by default the type's parent page types), the type's usage listing and its pages' editor views its
columns, filters, exports and ordering, and may replace any of its views (`vs.views["edit"] = (req; page_id) -> ...`):

```julia
register_page_viewset!(PageViewSet(; model = EventPage, parent_models = [EventIndex], icon = "calendar",
    list_display = [page_listing_columns()..., "audience"],     # title, updated, type, status, then the model's fields
    list_filter = ["audience"], list_export = ["pk", "title", "audience", "date_from"],   # ?export=csv / xlsx
    list_per_page = 10, ordering = ("date_from", "title")))
register_page_viewset!(PageListingViewSet("event_pages"; model = EventPage, menu_label = "Event pages",
    add_to_admin_menu = true, list_filter = ["audience"]))      # cmsadmin:event_pages:index, :index_results, :choose_parent
```

A `PageViewSet()` of `Page` replaces the default viewset (the views of every other page). Its `get_view_by_name`,
`(viewset, name, view) -> view`, wraps each view it serves.

## Sitemaps

The `"cmssitemaps"` app (Wagtail's `wagtail.contrib.sitemaps`, no tables) serves a site's live, public pages on
Juango's sitemaps (`Sitemap`, `sitemap_urls`): with `WAGTAIL_I18N_ENABLED` the other locales' trees too, each page
linking its live translations as `<xhtml:link rel="alternate" hreflang=...>` (`cms_sitemap(; alternates = false)` to
leave those out). A page type adds entries with a `get_sitemap_urls(page, req)` method (`default_sitemap_urls` gives the
page's own). Juango's `Sitemap` gained a `urls = (item, req) -> entries` option for this, and `items` may take the request.

```julia
urlpatterns = [cms_sitemap_urls()..., cms_urls()...]                             # /sitemap.xml
urlpatterns = [sitemap_urls(Dict("pages" => cms_sitemap(), "posts" => posts))..., cms_urls()...]
```

Tests: `test/cms_sitemaps.jl`.

## Redirects

The `"cmsredirects"` app (Wagtail's `wagtail.contrib.redirects`) answers old URLs with redirects. Install it after
`"cms"`, migrate, and put `RedirectMiddleware` last in `MIDDLEWARE`:

```julia
configure!(INSTALLED_APPS = [..., "cms", "cmsredirects"], MIDDLEWARE = [..., RedirectMiddleware])
add_redirect("/old-news", page)                                         # 301 to the page's URL
add_redirect("/promo?utm=x", "https://example.com/", false; site = site) # 302, on one site only
r = JuangoCMS.Redirect(old_path = "/a", redirect_link = "/b"); save!(r)  # the model (not exported: Juango has its own)
r.link; JuangoCMS.get_for_site(site); JuangoCMS.normalise_path("http://x.com/Hello/?b=2&a=1")   # "/Hello?a=1&b=2"
```

When a page answers 404, the middleware looks for a redirect from its path, normalised (no host or trailing slash, the
query string sorted, percent-encoded UTF-8 decoded), with its query string and then without; a redirect for the
request's site wins over one for every site. Permanent redirects answer 301, temporary ones 302. A redirect to a page
can name a route below it (`page_route_path`), followed when it's one of a routable page's routes (below).

Moving a page or changing its slug adds redirects from its old URLs, and its live descendants', on the sites it stays
on (`WAGTAILREDIRECTS_AUTO_CREATE`: `true` for live pages, `"always"`, or `false`). A page type that answers more paths
lists them with `JuangoCMS.page_route_paths(p::MyPage) = ["/", "/archive/"]`, and each gets its redirect.

The editor's "Redirects" page (`reverse_url("cmsadmin:redirects_index")`, in the sidebar for those with the
`cmsredirects.add_redirect`, `change_redirect` or `delete_redirect` permission) lists them, searched, filtered by type
and site, ordered, and downloaded as CSV or XLSX; redirects are added, edited and deleted there, and imported from a
CSV, TSV or XLSX file: you choose the file, then its "from" and "to" columns, the site and the type. The file waits
between the two steps in the temporary directory, or the cache with `WAGTAIL_REDIRECTS_FILE_STORAGE = "cache"`. From
the command line: `manage.jl import_redirects --src redirects.csv [--from 0 --to 1 --site 2 --permanent false
--format csv --offset 10 --limit 100 --dry-run --ask]`.

## Embeds

The `"cmsembeds"` app (Wagtail's `wagtail.embeds`) turns media URLs (a YouTube video, a tweet...) into the HTML their
provider gives, for rich text's media embeds and `{% embed %}`:

```julia
configure!(INSTALLED_APPS = [..., "cms", "cmsembeds"])
e = JuangoCMS.get_embed("https://www.youtube.com/watch?v=..."; max_width = 640)    # an Embed: e.html, e.title, e.width...
```

```django
{% load wagtailembeds_tags %}{% embed page.video_url 640 %}
```

`get_embed` keeps each embed in the Embed table (by a hash of the URL and the sizes), so a provider is asked once, or
again after the `cache_age` it gave; deleting a row has it asked again. The finders in `WAGTAILEMBEDS_FINDERS` find
embeds, the first that takes the URL; the default is one oEmbed finder of every provider Wagtail knows
(`JuangoCMS.OEMBED_PROVIDERS`; `Dict("class" => "oembed", "providers" => [JuangoCMS.OEMBED_YOUTUBE], "options" =>
Dict(...))` narrows it). A finder of your own subtypes `EmbedFinder` with `JuangoCMS.finder_accept(f, url)` and
`JuangoCMS.find_embed(f, url; max_width, max_height)`, returning a Dict of the Embed's fields. In rich text an embed is
shown in a `<div>` (`cms/embeds/embed_frontend.html`), a box keeping its ratio with `WAGTAILEMBEDS_RESPONSIVE_HTML =
true`; an embed no finder gets shows nothing. `manage.jl purge_embeds` deletes every kept embed.

Besides the oEmbed finder there are Wagtail's others, named by `"class"`:

```julia
WAGTAILEMBEDS_FINDERS = [
    Dict("class" => "facebook", "app_id" => "...", "app_secret" => "..."),     # Facebook's oEmbed endpoints, with an app's token
    Dict("class" => "instagram", "app_id" => "...", "app_secret" => "...", "omitscript" => true),
    Dict("class" => "embedly", "key" => "..."),                                # Embed.ly's API, for every URL
    Dict("class" => "oembed"),
]
```

The Facebook and Instagram finders send the token to the endpoint only (not to where it redirects); a refused token is an
`AccessDeniedFacebookOEmbedException` or `AccessDeniedInstagramOEmbedException`, a refused Embed.ly key an
`AccessDeniedEmbedlyException`. All finders ask through `JuangoCMS.OEMBED_HTTP[]` (`(url, headers[, unredirected]) ->
(status, body)`), which tests replace.

An `EmbedBlock` is a StreamField block holding a media URL (Wagtail's, a `URLBlock`): stored as the URL, its value an
`EmbedValue` (`value.url`), which shows as the embed's HTML (`{{ value }}`, or `{% embed value.url 500 %}` at another
size). `EmbedBlock(max_width = 640, max_height = 480)` asks for those sizes; a URL no finder gets isn't valid.

```julia
body = StreamField([:video => EmbedBlock(), :text => RichTextBlock()])
```

With the app installed, the rich text editor's "Embed" button (the `embed` feature) opens Wagtail's embed chooser
(`cmsadmin:embeds_chooser`): it asks for a URL and puts the embed in the text, shown in the editor as a placeholder with
its title, provider, author and thumbnail (`cms/embeds/embed_editor.html`; `JuangoCMS.embed_to_editor_html(url)`).

## Routable pages

A page type answers URLs below its own with handlers of its own when it declares routes (Wagtail's
`wagtail.contrib.routable_page`): Juango's `path()` and `re_path()` patterns, tried in order, then `index_route` at the
page's own URL (a route at `""` or `r"^$"` overrides it). Handlers get the page, the request and the route's arguments
(`re_path`'s unnamed groups positionally, named groups and `path` parameters as keywords); a pattern without a `name`
is named after its handler:

```julia
archive_by_year(page, req, year) = HttpResponse("ARCHIVE BY YEAR: $year")
by_title(page, req; title) = routable_render(page, req; context_overrides = Dict("title" => title), template = "blog/by_title.html")
JuangoCMS.routable_routes(::Type{BlogIndex}) = Any[
    re_path(raw"^archive/year/(\d+)/$", archive_by_year),
    Juango.path("archive/title/<slug:title>/", by_title; name = "archive_by_title"),
]

reverse_subpage(blog, "archive_by_year"; args = ("2014",))     # "archive/year/2014/"
view, args, kwargs = resolve_subpage(blog, "/archive/year/2014/")   # Http404 if no route answers
```

`routable_render` is what serving the page does (its template, or `template`, with `get_context`), with
`context_overrides`. The page's route answers before its child pages do; a page that isn't live answers none.
`routable_resolver_match(req)` is the route a request was served by. The editor's preview shows the route at `"/"`. In
templates, `{% load cms_routablepage_tags %}{% routablepageurl page "archive_by_year" "2014" %}` gives a route's URL,
relative to the request's site, and `routablefullpageurl` the full URL. Install `"cmsroutablepage"` with them, as
Wagtail's app; the routes work without it. The system checks warn (wagtailroutablepage.W001) of a `path()` route that
looks like a regular expression. Tests: `test/cms_routable.jl`.

## Frontend cache

The `"cmsfrontendcache"` app (Wagtail's `wagtail.contrib.frontend_cache`) purges a page's URLs from a cache in front
of the site (Varnish, Cloudflare, CloudFront, Azure CDN or Front Door) when it's published, unpublished (or deleted),
moved, or its slug changes; redirects purge their old URLs when they're added, edited, deleted or made automatically:

```julia
configure!(INSTALLED_APPS = [..., "cms", "cmsfrontendcache"], WAGTAILFRONTENDCACHE = Dict(
    "varnish" => Dict("BACKEND" => HTTPBackend, "LOCATION" => "http://localhost:8000"),
    "cloudflare" => Dict("BACKEND" => "CloudflareBackend", "ZONEID" => "...", "BEARER_TOKEN" => "...", "HOSTNAMES" => ["www.example.com"]),
    "cloudfront" => Dict("BACKEND" => CloudfrontBackend, "DISTRIBUTION_ID" => "...", "AWS_ACCESS_KEY_ID" => "...", "AWS_SECRET_ACCESS_KEY" => "..."),
    "azure" => Dict("BACKEND" => AzureCdnBackend, "RESOURCE_GROUP_NAME" => "...", "CDN_PROFILE_NAME" => "...", "CDN_ENDPOINT_NAME" => "...",
                    "SUBSCRIPTION_ID" => "...", "CREDENTIALS" => () -> access_token())))
JuangoCMS.get_cached_paths(p::BlogIndex) = ["/", "/archive/"]      # what's purged below its URL (["/"] by default)

purge_page_from_cache(page); purge_pages_from_cache(pages; backends = ["varnish"])
purge_url_from_cache("https://www.example.com/feed/"); purge_urls_from_cache(urls; backend_settings = Dict(...))
batch = PurgeBatch(); add_page!(batch, page); add_url!(batch, url); purge!(batch)
```

A `"BACKEND"` is a backend type, or its name (Wagtail's dotted path works too); a backend of your own is a
`FrontendCacheBackend` subtype with a `hostnames` field, made from its settings Dict, with `JuangoCMS.purge(b, url)`
(and `purge_batch(b, urls)`). Each backend purges the URLs of its `"HOSTNAMES"` (every host by default); a host none
purges is logged (logger `wagtail.frontendcache`), as are failed purges. Purges run when the current transaction
commits. `cache_object` (a page or a PurgeBatch) keeps the site root paths, so many pages' URLs cost one query. With
`WAGTAILFRONTENDCACHE_LANGUAGES` (or `WAGTAIL_I18N_ENABLED` and the content languages) and pages under
`i18n_patterns`, each URL is purged in each language. `WAGTAILFRONTENDCACHE_LOCATION` is an HTTPBackend at that
location. CloudFront and Azure are called through their REST APIs (requests signed with AWS Signature Version 4; an
Azure access token from `"CREDENTIALS"` or `AZURE_ACCESS_TOKEN`), not their SDKs. Tests: `test/cms_frontend_cache.jl`.

## The REST API

The `"cmsapi"` app (Wagtail's `wagtail.api.v2`) is a read-only JSON API of the live, public pages, the images and the
documents. Register endpoints on a router and include its URLs:

```julia
configure!(INSTALLED_APPS = [..., "cms", "cmsapi"])
const API = WagtailAPIRouter("wagtailapi")
register_endpoint!(API, "pages", PagesAPIViewSet); register_endpoint!(API, "images", ImagesAPIViewSet)
register_endpoint!(API, "documents", DocumentsAPIViewSet)
urlpatterns = [path("api/v2/", api_router_urls(API)), ...]

JuangoCMS.api_fields(::Type{BlogPage}) = Any["date", "body", "tags", "feed_image", "related_links",
    APIField("feed_image_thumbnail"; serializer = ImageRenditionField("fill-300x300"; source = "feed_image"))]
```

Each endpoint has a listing (`/api/v2/pages/`), a detail view (`/pages/<id>/`) and `find` (`/pages/find/?html_path=/blog/`,
or `?id=`: a redirect to the detail view). Query parameters, as Wagtail's: `fields=` (`*`, `_`, `-title`,
`feed_image(width,height)`), `type=app.Model`, a field's exact value (`?title=`, `?tags=a,b`), `search=` and
`search_operator=and|or` (with the `"cmssearch"` app), `order=` (`-title`, `random`), `limit`/`offset`
(`WAGTAILAPI_LIMIT_MAX`, 20 by default), `child_of`, `ancestor_of`, `descendant_of`, `translation_of`, `locale`, `site`, and
`rich_text_format=db_html|html|db_markdown|markdown` (or `WAGTAILAPI_RICH_TEXT_FORMAT`; the Markdown formats, as
Wagtail's, are Markdown of the field's features, with `wagtail://page?id=` references or public URLs). Errors are JSON `{"message": ...}` with Wagtail's
words (400, 404). A page type's `api_fields` are fields, properties, child relations (with all their fields), tags or
`APIField`s with a serializer field of their own (`APISerializerField`: `api_get_attribute`, `api_to_representation`);
StreamFields show their blocks' `get_api_representation`. An endpoint of your own is a subtype of one of the viewsets
(`endpoint_model`, `body_fields`, `meta_fields`, `listing_default_fields`, ... are methods of its type). URLs are made
absolute with `WAGTAILAPI_BASE_URL` (else the site's root URL); `WAGTAILAPI_SEARCH_ENABLED = false` turns search off.
An endpoint's authentication and permissions are methods of its type too (DRF's `authentication_classes` and
`permission_classes`, as Wagtail's docs set them on a `PagesAPIViewSet` subclass): `api_permission_classes(V)` (default
`[APIAllowAny()]`; `APIIsAuthenticated()`, `APIIsAdminUser()` or a function `req -> Bool`) and
`api_authentication_classes(V)` (default `[APISessionAuthentication()]`; `APITokenAuthentication()` takes the CMS's API
tokens as `Authorization: Bearer <token>`). A refused request is DRF's: 401 `{"detail": "Authentication credentials were
not provided."}` with `WWW-Authenticate: Bearer` when the first authentication is the token's (else 403), 401 `Invalid
token.` for a bad token, 403 for a user without the permission:

```julia
abstract type PrivatePagesAPIViewSet <: PagesAPIViewSet end
JuangoCMS.api_permission_classes(::Type{PrivatePagesAPIViewSet}) = [APIIsAuthenticated()]
JuangoCMS.api_authentication_classes(::Type{PrivatePagesAPIViewSet}) = [APITokenAuthentication(), APISessionAuthentication()]
register_endpoint!(API, "pages", PrivatePagesAPIViewSet)
```
With `WAGTAILAPI_USE_FRONTENDCACHE` and the `"cmsfrontendcache"` app, publishing, unpublishing or deleting a page, and
saving or deleting an image or document, purges its detail URL. The API answers JSON only (there's no browsable API).
Markdown goes both ways: `markdown_from_database_format(html; resolved, features)` makes it, and
`markdown_to_database_format(md)` (or `to_database_format(MarkdownConverter(features), md)`, Wagtail's) reads it back
into database HTML: headings, paragraphs, nested lists, quotes, code, rules, emphasis, strikethrough, `<sup>`/`<sub>`,
links (`wagtail://page?id=`, `wagtail://document?id=`) and images (`wagtail://image?id=&format=&alt=`); an unknown
reference raises `MarkdownParseError` with its line. Rich text input is cleaned to a field's features as the editor's is,
with a report of what was taken out (Wagtail's `DbHTMLConverter.clean` and `APIRichText.convert_input`):
`clean(DbHTMLConverter(features), html)` and `convert_rich_text_input(value; features)` (a database HTML string, or
`Dict("format" => "db_markdown", "content" => md)`) give the cleaned HTML and a vector of `RichTextRemoval`s (`tag`,
`action` "unwrapped" or "removed", `reason`, `detail`). Listings load what their fields need in a few queries whatever their length (`api_prefetch_field!`
for a field type of your own): pages' locales, foreign keys, image renditions, the admin API's statuses and child counts.

The editor's own API (Wagtail's `wagtail.admin.api`) is at `/admin/api/main/` (`admin_api_router()`, for logged-in
editors): the pages endpoint lists every page, drafts and private pages too, with `status`, `children`, `descendants`,
`ancestors`, `translations` and `latest_revision_created_at` meta fields, `admin_display_title` (a page type's own
`JuangoCMS.admin_display_title(p::EventPage)` method, Wagtail's `get_admin_display_title`, as the explorer, choosers and
search show it; `JuangoCMS.default_admin_display_title(p)` is the plain one), `__types` (the types'
verbose names), `?has_children=` and `?for_explorer=1` (the `construct_explorer_page_queryset` hooks and the user's
explorable pages); images have a `thumbnail`. `POST /admin/api/main/pages/<id>/action/<name>/` runs a page action
(`copy`, `delete`, `publish`, `unpublish`, `move`, `convert_alias`, `copy_for_translation`, `create_alias`,
`revert_to_page_revision`) with Wagtail's fields, permission checks and messages. `/admin/api/explorer/<page_id>/` is
Wagtail's v3 explorer endpoint (a page, its translations and its children, `limit`/`offset`, 50 at most). The
`construct_admin_api` hooks change the router. Tests: `test/cms_api_pages.jl`, `cms_api_pages_detail.jl`,
`cms_api_images.jl`, `cms_api_documents.jl` (on Wagtail's demosite) and `cms_api_admin.jl`.

The v3 snippets API (Wagtail's `wagtail.snippets.api.v3`) reads and writes the snippet models that have `api_fields`, for
clients with a bearer token: mount `path("api/v3/", cms_api_v3_urls())` (namespace `"cmsapi_v3"`) and give each client a
token (`token, plaintext = create_api_token!(; user, name = "CI")`: only an HMAC of it is stored, in `APIToken`;
`revoke_api_token!(token)`; tokens made under a key in `SECRET_KEY_FALLBACKS` still work). Requests send
`Authorization: Bearer <plaintext>`; a session never authenticates. `snippets/<app.Model>/` lists (`{"count", "items"}`, with
`limit`/`offset`, a field's exact value (the key by its own name: a UUID key is `"uuid"` in the items and filters as
`?uuid=`), a TaggableManager's tags (`?tags=a&tags=b`: those with all of them), `order=`, `search=`; parameters it doesn't
know are ignored, as Wagtail's) and creates (201); `snippets/<app.Model>/<pk>/` shows
(`?version=draft`: the latest revision), updates (PATCH: only the fields given) and deletes; `revisions/` and
`revisions/<id>/`, `actions/{publish,unpublish,revert,delete}/`, `workflow/` (the workflow, its state with each task's,
and the transitions the user may make), `workflow/history/` and `actions/workflow/{submit,approve,reject,resume,cancel}/`
(`{"comment", "task_state_id"}` for approve and reject) follow Wagtail's actions, permission checks and messages. Writes go
through a form of the `APIField(...; writable = true)` fields the user's panels show; a draft-state model saves a draft
revision unless `"meta": {"action": "publish"}` (required fields may be empty in a draft), checking locks and the publish
permission. Rich text input is cleaned to the field's features and what was taken out is in `meta.warnings`. Errors are
RFC 7807 `application/problem+json` (`{"type", "title", "status", "detail", "errors"}`: 401 without a valid token, 403,
404, 422 with each error's `type`, `loc` and `msg`, a workflow in the wrong state included).

Writes take StreamFields as Wagtail's v3 does (`[{"type", "value", "id"?}, ...]`: struct blocks as objects, list blocks as
arrays, stream blocks nested, choosers as keys, an `ImageBlock` as `{"image", "decorative", "alt_text"}`; a block's `id`
keeps it, one without gets a new id; errors such as `body: unrecognised block type 'x'`) and child relations
(InlinePanels) as arrays of objects of their writable `api_fields`: the array replaces the set, an item with the `id` of
an existing child edits it in place, others are new, and an omitted relation is left alone (a nested one too: a speaker
given without its `awards` keeps them, `[]` clears them); a child's errors are at
`["sections", 0, "field"]` (`"__all__"` for its `clean`). Writes go through the editor's own form (`page_form`) narrowed
to the writable fields, so its checks all run, and then `api_base_form_class(Model)`'s, when a model defines one:
`JuangoCMS.api_base_form_class(::Type{M}) = form -> ...` (add errors with `add_error!(plain_form(form), field, msg)`;
`is_deferred_form(form)` is true for a draft). Translatable snippets filter by `?locale=fr` and `?translation_of=<pk>`
(422 for a model that isn't translatable) and `actions/copy_for_translation/` (`{"locale"}`, 201: the submit translation
and change permissions, 404 while `WAGTAIL_I18N_ENABLED` is off).

The same API serves pages, images and documents: `pages/` lists the live public pages (all those the token's user may
edit or publish, for a token) with `type` (several), `child_of` (`root`), `descendant_of`, `ancestor_of`,
`translation_of`, `locale`, `site`, field filters, `tags` (`?type=blog.BlogPage&tags=a&tags=b`) and `order` (unknown
parameters ignored), and creates (`"meta": {"type", "parent_id", "action"?}`,
the editor's create checks, a draft unless published); `pages/find/?html_path=` redirects to the detail; `pages/<id>/`
shows, updates (PATCH) and deletes; `revisions/`, `workflow/` and `workflow/history/` are as the snippets', and
`actions/{publish,unpublish,copy,move,delete,revert,convert_alias,create_alias,copy_for_translation}/` and
`actions/workflow/...` follow Wagtail's actions (`{"destination_id", "recursive", "keep_live", "slug", "title"}` for copy,
`{"destination_id", "position"}` for move, `{"locale", "copy_parents", "alias", "recursive"}` for translations).
`images/` and `documents/` list (open to anyone, leaving out restricted collections) and create (multipart: `file`,
`title`, `collection_id`, ...; the admin's form checks the upload and the collections the user may add to);
`images/<id>/` and `documents/<id>/` show, update (JSON PATCH, not the file) and delete, with the collection permission
policy's ownership rules. A document's `download_url` is absolute (on `WAGTAILAPI_BASE_URL`, else the request's host); an
image's is its file's URL, as Wagtail's. The listings load the tags of a page of results in one query. `openapi.json` is
the OpenAPI 3.1 schema of all of it (each model's read, create and update schema from its fields), and `docs/` its Swagger
UI page; both are open, and 404 when `WAGTAILAPI_DOCS_ENABLED = false`. Swagger UI's files come from
`WAGTAILAPI_SWAGGER_UI_URL`: by default the jsDelivr CDN's `swagger-ui-dist@5` (as Django Ninja's without its static
files); a path is under `STATIC_URL` (put `swagger-ui-bundle.js` and `swagger-ui.css` from the `swagger-ui-dist` npm
package there to serve them yourself), a URL is used as it is. `WAGTAILAPI_SWAGGER_UI_SETTINGS` (a Dict) is merged into
`SwaggerUIBundle`'s options.

The v3 API also has (Wagtail's routers): `whoami/` (the token's user: `{"user": {"id", "username", "email", "first_name",
"last_name", "is_superuser"}, "profile": {"avatar_url"}, "groups": [...]}`); `schema/` (the content types it serves:
`{"types": [{"name": "app.Model", "label"}]}`: page types, snippets with `api_fields`, the image and document models) and
`schema/<app.Model>/` (the type's `read`, `create` and `patch` JSON schemas, each with its own `$defs`; the base `Page`'s
create and patch are `{"description": "Not available."}`); `sites/` and `sites/<id>/` (list, create, show, replace with
PUT, delete: `id`, `hostname`, `port`, `site_name`, `root_page_id`, `is_default_site`; the Site permissions; the site
form's checks: a lowercased hostname, unique hostname and port, one default site, a root page that exists); `locales/`
and `locales/<id>/` (with `"cmslocales"`: `meta.type`, `id`, `language_code`, `display_name`, `is_bidi`, `is_default`;
created from `{"language_code"}` with the locale form's choices; a locale in use or the last one can't be deleted, 422);
`redirects/`, `redirects/find/` and `redirects/<id>/` (with `"cmsredirects"`: reads open to anyone, filtered by a field's
exact value and ordered with `order=`; `find/?html_path=` (as the middleware matches it) or `?id=` redirects to the
detail; writes with a token and the Redirect permissions, through the redirect form: `old_path` normalised, `site`,
`is_permanent`, `redirect_page_id`, `redirect_page_route_path`, `redirect_link`; each item has its `location`). Each write
is logged (`wagtail.create`, `wagtail.edit`, `wagtail.delete`); `openapi.json` describes them.

The editor's Settings menu has "API tokens" (`cmsadmin:api_tokens_*`, Wagtail's token views): the tokens the user may
manage, filtered by owner, creation and last use dates and being revoked; a new token (its plaintext shown once, on the
response); renaming; revoking (the row is kept, logged as `wagtail.apitoken.revoke`); history. It takes the APIToken
model's permissions (`cms.add_apitoken`, ...): a user manages their own tokens, and others' only with the user model's
change permission, and a superuser's only as a superuser (`user_can_manage_token`, `get_manageable_token_owners`). The
`api_tokens` command does the same from a shell: `juango api_tokens create --user alice --name CI [--json]`, `list
[--user] [--include-revoked]`, `revoke (--id | --user [--prefix])`. Tests: `cms_api_snippets.jl`, `cms_api_v3_writes.jl`,
`cms_api_v3_pages.jl`, `cms_api_v3_media.jl`, `cms_api_v3_misc.jl`, `cms_api_tokens_admin.jl`.

## Settings

The `"cmssettings"` app (Wagtail's `wagtail.contrib.settings`) gives a site settings that editors change in the editor.
A setting is a model with one object per site (`BaseSiteSetting`) or one for every site (`BaseGenericSetting`):

```julia
configure!(INSTALLED_APPS = [..., "cms", "cmssettings"], CONTEXT_PROCESSORS = [..., cp_cms_settings])
@model struct SocialMediaSettings <: BaseSiteSetting
    facebook = URLField(blank = true)
    privacy_page = ForeignKey(Page; null = true, related_name = "+", on_delete = :SET_NULL)
    Meta(app_label = "blog", select_related = [:privacy_page])     # select_related: read with the setting, in one query
end
@model struct SiteBanner <: BaseGenericSetting
    text = CharField(max_length = 255, blank = true)
    Meta(app_label = "blog")
end
register_setting(SocialMediaSettings; icon = "site")   # where it's defined (a package's __init__ registers it again on load)
register_setting(SiteBanner; order = 10, name = "banner")   # or SiteBanner |> register_setting(order = 10, name = "banner")

s = for_request(SocialMediaSettings, req)    # the request's site's (kept on the request), made if there's none yet
for_site(SocialMediaSettings, site); load_setting(SiteBanner)     # load_setting(SiteBanner, req) keeps it on the request
get_page_url(s, :privacy_page)               # the page's URL, relative to the request's site (kept on the object)
```

In templates, `{{ settings.blog.SocialMediaSettings.facebook }}` reads the request's site's setting (the model name in any
case; each setting is read once per request), and `{{ settings.blog.SocialMediaSettings.page_url.privacy_page }}` the
page's URL. Without the context processor, `{% load cms_settings_tags %}{% get_settings %}` puts `settings` in the
context, `{% get_settings use_default_site=True as site_settings %}` the default site's under another name. A site
setting with no request and no default site is an error.

The editor's sidebar has a "Settings" menu with each registered setting its user may change. A setting's form comes from
its panels: `JuangoCMS.model_panels(::Type{SocialMediaSettings}) = [...]`, or `JuangoCMS.edit_handler(::Type{T}) =
TabbedInterface([...])`, else every editable field (`setting_edit_handler(T)` gives them; InlinePanels work for a
setting with child objects). `FieldPanel(:secret; permission = "blog.can_edit_secret")` shows a field only to the users
with that permission (an InlinePanel's child panels too, the child model's `model_panels` included). A site setting's page has a switcher of the sites the user may edit. Changing a setting needs its
`change_<model>` permission: for a site setting, either the model permission (every site) or a group's permission on
one site, `grant_site_permission!(group, site, "change"; model = SocialMediaSettings)` (Wagtail's `GroupSitePermission`,
in the cms app as Wagtail's: its migration 0019, and the settings app's 0002 moves an older install's rows there; asked
through `SitePermissionPolicy`). The hooks `before_edit_setting` and `after_edit_setting` get `(req, setting)`,
and `register_permissions` lists the settings' permissions. Previews of settings, and the group views that give site
permissions, aren't there yet.

## Form pages

The `"cmsforms"` app (Wagtail's `wagtail.contrib.forms`) keeps the submissions of form pages: pages whose editors make
the form, field by field, that visitors fill in. The page types and their field models are in your app:

```julia
configure!(INSTALLED_APPS = [..., "cms", "cmsforms"])
@model struct ContactPage <: AbstractEmailForm          # or <: AbstractForm: no email
    intro = RichTextField(blank = true)
    Meta(app_label = "blog", template = "blog/contact_page.html")   # the landing page: blog/contact_page_landing.html
end
@model struct ContactField <: AbstractFormField           # label, clean_name, field_type, required, choices, ...
    page = ParentalKey(ContactPage; related_name = :form_fields, on_delete = :CASCADE)
    Meta(app_label = "blog")
end
JuangoCMS.content_panels(::Type{ContactPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:intro),
    InlinePanel(:form_fields; label = "form field"),
    MultiFieldPanel([FieldPanel(:to_address), FieldPanel(:from_address), FieldPanel(:subject)]; heading = "Email"),
    FormSubmissionsPanel()]
```

A form page is a page (a child of `Page`, as any page type) that is also a Julia subtype of `AbstractForm`, so its
behaviour is given by methods on it. A GET shows its template with `form` in the context; a valid POST saves a
`FormSubmission` (the data as JSON, `get_data(submission)` with the submit time) and shows the landing page with
`form_submission`. An `AbstractEmailForm` also emails the data to `to_address` (addresses separated by commas) from
`from_address`, through Juango's mail. Its previews have the modes "form" and "landing". To change it, give your type
methods of: `get_form_fields(page)` (the field objects: `page.form_fields`, else another relation),
`get_data_fields(page)` (the listing's and export's columns, `default_get_data_fields` for the usual ones),
`get_submission_class(page)` (your own `<: AbstractFormSubmission` model, with more fields: `get_data(s)` gives its
values), `process_form_submission(page, form)`, `render_landing_page(page, req, submission)`, `serve`,
`get_landing_page_template`, `render_email(page, form)`, `get_submissions_list_view_class(page)` (a
`SubmissionsListView(; paginate_by, default_ordering, ordering_csv, orderable_fields)`), and `form_builder(page)`.

A field's form field comes from its builder (`FormBuilder`): `create_field(builder, Val(:singleline), field,
options)` for each type of `FORM_FIELD_CHOICES` (singleline, multiline, email, number, url, checkbox, checkboxes,
dropdown, multiselect, radio, date, datetime, hidden). A builder of your own (`struct MyBuilder <:
AbstractFormBuilder; fields::Vector{Any}; end`, `JuangoCMS.form_builder(::ContactPage) = MyBuilder`) changes them or adds
types (with a `field_type` field of more choices on your field model). A field's name is its `clean_name`, set from
its label when it's first saved (`get_field_clean_name`: ASCII snake case, other characters escaped as Wagtail does;
your field model can have its own method). The help text is escaped unless `WAGTAILFORMS_HELP_TEXT_ALLOW_HTML = true`.

The editor's "Forms" page (`reverse_url("cmsadmin:forms_index")`, in the sidebar for those who may change some form
page) lists the form pages, searched and filtered by type; each page's submissions are listed, filtered by date,
ordered, downloaded as CSV or XLSX, and deleted. The hook `filter_form_submissions_for_user` (`(user, pages) -> pages`)
narrows the pages whose submissions a user sees (`get_forms_for_user(user)`). The page editor refuses two fields with
the same name; a page type with a check of its own adds a method of `page_form_clean(::Type{T}, form)` that calls
`form_page_form_clean(T, form)`.

## Images

```julia
img = create(Image; title = "Harbour", file = UploadedFile("harbour.jpg", read("harbour.jpg")))
img.width, img.height                         # read from the file; also file_size and file_hash
r = get_rendition(img, "fill-300x200")        # made once, then found (in the database, or the "renditions" cache)
r.url, r.width, r.height; img_tag(r, Dict("class" => "photo"))
rs = get_renditions(img, "width-400", "width-800|format-webp")   # several at once: one query to look, one to save
set_focal_point!(img, Rect(100, 50, 300, 250)); save!(img)       # fill crops keep the focal point in view
objects(Image) |> qs -> prefetch_renditions(qs, "fill-300x200")  # so get_rendition needs no query
```

Filter specs are Wagtail's: `original`, `fill-WxH[-cN]`, `max-WxH`, `min-WxH`, `width-N`, `height-N`,
`scale-N`, `format-{jpeg,png,gif,webp}`, `jpegquality-N`, `bgcolor-hex`, joined with `|`.
`register_image_operation!` adds your own. SVGs are cropped and resized by rewriting their `viewBox`, and
`preserve-svg` drops what an SVG can't do. A missing source file gives a broken `<img>` instead of an error.

In templates, `{% load cms_image_tags %}` gives you `{% image page.photo fill-300x200 class="photo" %}`
(or `... as photo` to use `photo.url` and `photo.attrs`), `{% srcset_image img width-{400,800} sizes="50vw" %}`,
`{% picture img format-{webp,jpeg} width-400 %}` and `{% image_url img "width-400" %}`. That last one is a URL
of `image_serve_urls()`'s view, which makes the rendition on the first request; its URLs are signed with
`SECRET_KEY`. In StreamFields, `ImageChooserBlock()` stores an image and `ImageBlock()` an image with its alt
text (or marked decorative). Rich text embeds images as `<embed embedtype="image" id="3" format="left" alt="…">`,
and `register_image_format!` adds formats to the default `fullwidth`, `left` and `right` (an `ImageFormat`, or a type
of your own `<: AbstractImageFormat` with an `image_to_html` method for other HTML; `default_image_to_html` is the
`<img>`). `format-ico` renditions are ICO files (the image at each icon size up to 256 pixels, as Pillow's).
`WAGTAILIMAGES_IMAGE_FORM_BASE` and `WAGTAILDOCS_DOCUMENT_FORM_BASE` (an `AdminFormClass`: its `extra_fields`, `widgets`,
`clean_fields` and `clean`) are the base of the admin's image and document forms (`get_image_base_form()`,
`get_document_base_form()`); `WAGTAILIMAGES_USAGE_PAGE_SIZE` (20) is the image usage page's page size.
`image_serve_urls(; name = "wagtailimages_sendfile", action = "sendfile", backend = ...)` hands renditions to the web
server (Wagtail's SendFileView, `sendfile_response`). `julia manage.jl wagtail_update_image_renditions [--purge-only]
[--chunk-size n]` deletes the renditions and makes them again.

The images are decoded, resized and encoded in pure Julia (`JuangoCMS.Imaging`): PNG, GIF, JPEG, WebP, AVIF,
BMP and TIFF in; PNG, GIF, JPEG, WebP and AVIF out (`format-avif`, `avifquality-N`, `format-avif-lossless`,
`WAGTAILIMAGES_AVIF_QUALITY`). AVIF is read by a pure-Julia AV1 decoder (8 to 12 bits, 4:2:0, 4:2:2, 4:4:4
and monochrome, alpha, grids, rotation and mirroring, film grain, and the inter frames of image sequences) and written
by an AV1 encoder (8, 10 or 12 bits, 4:2:0, 4:2:2, 4:4:4 or monochrome; CDEF, Wiener restoration, chroma from luma,
rectangular partitions (up to speed 5, and the 3- and 4-way ones up to speed 2), 8×4, 4×8 and 4×4 blocks (up to speed 4,
and speed 8 for screen content), transform sizes
chosen per block (up to speed 8) and types per transform block (flipped ADSTs too in inter blocks, the identity and
1-D ones too for screenshots and graphics), and palettes (also of 6, 4 and 2 colours by k-means, up to speed 6) and intra
block copy for screen content; `save_as_avif(img; speed = 0:10)`, 6 by default, as libavif's; `aq = true` for adaptive quantization, the busier
64×64s coarser and the flatter ones finer: about 1% smaller at the same SSIM, 0.8% bigger at the same PSNR, so off by
default). Animated GIFs, WebPs and AVIF image sequences
keep their animation in renditions (an AVIF one as a key frame, then inter frames from the frame before). EXIF rotation is applied, and resizing uses Lanczos. HEIC (HEVC) and feature detection aren't
supported. `WAGTAILIMAGES_IMAGE_MODEL` names your own
image model (`@model struct MyImage <: AbstractImage`, with a rendition model `<: AbstractRendition` whose
`image = ForeignKey(MyImage; related_name = :renditions)`).

## Documents

Wagtail's document library (wagtail.documents): files of any kind, with a title, collection and tags.

```julia
doc = create(Document; title = "Annual report", file = UploadedFile("report.pdf", read("report.pdf")))
doc.url, doc.filename, doc.file_extension, doc.content_type    # "/documents/3/report.pdf", "report.pdf", "pdf", "application/pdf"
set_document_file_metadata!(doc); save!(doc)                   # file_size and file_hash (the admin's forms do this)
is_editable_by_user(doc, user)
```

`document_serve_urls()` adds the view that serves them at `documents/<id>/<filename>`, and a document's `url` points
there. How it serves them is `WAGTAILDOCS_SERVE_METHOD`, as Wagtail's:

- `"serve_view"` streams the file from the view, with an ETag from its hash (so `If-None-Match` gives 304).
- `"redirect"` redirects to the storage's URL.
- `"direct"` makes `url` the storage's URL itself.

When it isn't set, files on a local disk are streamed and other storages are redirected to. With `SENDFILE_BACKEND`
(`:x_sendfile`, `:x_accel_redirect` with `SENDFILE_ROOT` and `SENDFILE_URL`, or a function), local files are handed to
the web server instead (django-sendfile's backends: `sendfile_response`). Content types in
`WAGTAILDOCS_INLINE_CONTENT_TYPES` (default PDF) are served inline, everything else as an attachment.
`WAGTAILDOCS_CONTENT_TYPES` maps extensions to content types. Served files get `Content-Security-Policy: default-src
'none'` unless `WAGTAILDOCS_BLOCK_EMBEDDED_CONTENT = false`. The view also sends the `document_served` signal and runs
the `before_serve_document` hooks, whose response, if they return one, is served instead. A document in a private
collection asks for the password or a login first (see [View restrictions](#view-restrictions)).

`WAGTAILDOCS_EXTENSIONS` limits the extensions a document may have (checked by the model's `clean`, so by the admin's
forms too), and `WAGTAILDOCS_MAX_UPLOAD_SIZE` the size of an upload (default no limit). `WAGTAILDOCS_DOCUMENT_MODEL`
names your own document model (`@model struct MyDocument <: AbstractDocument`), as `get_document_model()` returns it.
A document's file is deleted from storage when the document is deleted (after the transaction commits).

In StreamFields, `DocumentChooserBlock()` stores a document and renders a link to it. In rich text, a document link is
`<a linktype="document" id="3">`. The editor's "Documents" page (`reverse_url("cmsadmin:documents_index")`) works as
the images one does: a listing searched by title, filtered by collection and tag, and ordered, adding one or several
documents, editing (with a new file) and deleting. The document chooser opens from a `DocumentChooserBlock`, from a
page's ForeignKey to the document model (`AdminDocumentChooser`, which `FieldPanel` uses for them), and from the rich
text editor's "Document" tool. It searches and uploads, and `construct_document_chooser_queryset` narrows what it offers.
Permissions are collection permissions, as for images (`add_document`, `change_document`, `choose_document`, with
`grant_collection_permission!(group, collection, "add_document"; model = Document)`), and `document_permission_policy()`
is their policy.

## Snippets

Snippets (wagtail.snippets) are models that aren't pages, edited in the CMS admin: adverts, footers, people, anything a
page links to. `register_snippet` gives a model its views under `/admin/snippets/<app>/<model>/`: a listing (searched,
filtered, ordered and paginated), add, edit, copy, delete (one or the listing's selected rows), inspect, history and,
with the mixins below, publish, unpublish, revert, unschedule, lock, unlock and preview. The "Snippets" menu item lists
the registered models the user may see that have no menu item of their own.

```julia
register_snippet(Advert)                                    # returns the model (Wagtail's decorator)
register_snippet(SnippetViewSet(Person;
    icon = "user", menu_label = "People", add_to_admin_menu = true, menu_order = 200,
    list_display = Any["__str__", "email", :_updated_at], list_filter = ["team"], search_fields = [:name, :email],
    ordering = ["name"], list_per_page = 50, copy_view_enabled = true, inspect_view_enabled = true,
    panels = Any[FieldPanel(:name), FieldPanel(:email), FieldPanel(:team)]))     # or form_fields, or edit_handler
snippet_models(), is_snippet_model(Person), snippet_viewset(Person)
viewset_url(snippet_viewset(Person), "edit", person)        # reverse_url("cmsadmin:wagtailsnippets_myapp_person:edit"; pk = ...)
```

A viewset's URL names are Wagtail's (`list`, `add`, `edit`, `copy`, `delete`, `inspect`, `history`, `unpublish`,
`revisions_revert`, `revisions_view`, `revisions_unschedule`, `lock`, `unlock`, `preview_on_add`, `preview_on_edit`), in
the namespace `cmsadmin:wagtailsnippets_<app>_<model>` (or `name`), and its chooser's (`choose`, `choose_results`,
`chosen`) in `cmsadmin:wagtailsnippetchoosers_<app>_<model>`. Permissions are the model's (`add_`, `change_`,
`delete_`, `view_`, and `publish_`, `lock_`, `unlock_` that `create_snippet_permissions!()` makes after migrating), or the
viewset's `permission_policy`. The hooks are Wagtail's: `before_`/`after_create_snippet`, `before_`/`after_edit_snippet`,
`before_`/`after_delete_snippet` (whose response, if they return one, is the view's), `before_`/`after_unpublish`, and
`register_snippet_listing_buttons` / `construct_snippet_listing_buttons` (`ListingButton`, `ButtonWithDropdown`) for the
listing's buttons. A `ListingButton` has the classes `button button-small button-secondary` after its own (a button in a
dropdown has none), and a button with `template_name` (and `context`) is rendered by that template, with `button`,
`request` (`{% csrf_token %}` works), `base_attrs_string` and `icon_html`: a form posting somewhere, say. The create and edit views answer JSON when asked to (`Accept: application/json`).

`SnippetChooserBlock(Advert)` (or `"app.Advert"`) chooses one in a StreamField, and a ForeignKey to a snippet model is a
chooser in the editor's forms (`AdminSnippetChooser`, which `FieldPanel` uses for them): both open the model's chooser
modal, which searches the viewset's `search_fields` and pages through the snippets.

The mixins (abstract models to subclass with `<:`) add Wagtail's features to a snippet, or to any model:

- `RevisionMixin`: revisions (`save_revision!(obj)`, `object_revisions(obj)`, `latest_revision`), as pages have.
- `DraftStateMixin` (with revisions): `live`, `has_unpublished_changes`, publishing (`publish!(revision)`,
  `unpublish!(obj)`, the `published` and `unpublished` signals) and scheduled publishing (`go_live_at`, `expire_at`, with
  `PublishingPanel()`; `publish_scheduled()` publishes and expires them as it does pages).
- `LockableMixin` (`LockableRevisionMixin`, `LockableDraftStateMixin`): `locked`, `locked_by`, `locked_at`, and the edit
  view refuses to save an object someone else has locked (anyone, with `WAGTAILADMIN_GLOBAL_EDIT_LOCK`).
- Previews: overload `is_previewable_model(::Type{T}) = true` and `preview_template(obj, req, mode)` (and `preview_modes`,
  `default_preview_mode`, `preview_context` for more): the editor gets a Preview button.

Revisions are one model for pages and other objects (a content type and an object key, as Wagtail's `Revision`).
The generic model admin snippets are built on is there for other models too: `register_viewset!(ModelViewSet(Model;
url_prefix = "people", ...))` gives the same views under `/admin/people/` without the snippets' listing, and with a
usage page (see References and usage). A snippet's history is its log entries (see The audit log), and its revisions
can be compared (see Comparing revisions).

A viewset's other options (Wagtail's): `list_filter` (fields, or a Dict of field => lookups) is a FilterSet's filters,
labelled as django-filter labels them, and `filterset_class` filters of your own (`name => Filter` pairs, or
`(data, queryset, request) -> FilterSet`); the listing shows the filters in use (pills, each removing its filter).
`list_export` (field paths, or `label => obj -> value`) adds Download CSV and Download XLSX (`?export=csv`; a POST for
snippets), headed by `export_headings`, named `export_filename`. `sort_order_field` (an `Orderable`'s `sort_order` by
default) lets users who may change the objects (publish them, for a draft-state model) sort the listing by it
("Sort item order") and drag rows (`reorder/<pk>/?position=`); new objects go last. `form_class` makes the create and edit
views' form (`(model; for_update, data, files, instance, deferred, handler) -> form`); a `FieldPanel`'s `widget` overrides
a field's widget. `<view>_template_name` (`index`, `index_results`, `create`, `edit`, `delete`, `inspect`, `history`) and
`template_prefix` give a view its template, and `cms/admin/snippets/<app>/<model>/<view>.html` (or `.../<app>/<view>.html`;
`generic/` for other viewsets) is looked for first. `inspect_view_fields` may name methods (called with the object) and
relations (joined); images show their rendition, documents a link with their type and size. The views' keys use
Wagtail's path converters (`int`, `uuid`, else `str`), and the inspect URL is there only with `inspect_view_enabled`.
`register_viewset_group!(ModelViewSetGroup([vs1, vs2]; menu_label, menu_icon, add_to_settings_menu))` puts viewsets
under one menu item (in the Settings menu with `add_to_settings_menu`, as a viewset's own `add_to_settings_menu`).
A viewset's permission policy is its model's (`register_permission_policy(Model, policy)`, `permission_policy_for(Model)`:
Wagtail's `policy_registry`). The snippet editor's action menu takes `register_snippet_action_menu_item` hooks
(`model -> ActionMenuItem(label, name; icon_name, classname, order, url, js, css)` or nothing) and
`construct_snippet_action_menu` hooks (`(items, request, context)`, changing the items, the save and publish buttons
among them). The snippets REST API is the v3 API (see the API section). Tests: `test/cms_viewset_features.jl`.

### Admin views of your own, and choosers

Views of your own go in the editor as a viewset (Wagtail's `ViewSet` and the `register_admin_viewset` hook; the
`register_admin_urls` hook, see The audit log, mounts plain URL patterns):

```julia
calendar = AdminViewSet("calendar"; icon = "date", menu_label = "The Calendar", add_to_admin_menu = true,
                        urlpatterns = [path("", calendar_index; name = "index"), path("month/", calendar_month; name = "month")])
register_hook!(() -> calendar, "register_admin_viewset")         # or register_admin_viewset!(calendar)
reverse_url("cmsadmin:calendar:index")                            # "/admin/calendar/": behind the editor's login
```

Its URLs go under `url_prefix` (the name), named in `url_namespace` (the name) inside `cmsadmin`; `urlpatterns` may be a
function of the viewset. With `add_to_admin_menu` or `add_to_settings_menu` it has a menu item (`menu_label`, `menu_icon`,
`menu_order`, `menu_name`, linking to `menu_url` or its first view), or with `menu_hook` one in another menu.
A viewset type of your own is a struct `<: BaseAdminViewSet` with a `name` field (and those others as it likes) and a
method of `get_urlpatterns(vs)`; its views can call functions of the viewset, so a type below an abstract one of yours
changes a view with a method for itself (Wagtail's `inject_view_methods`). `on_register!(vs)` runs when it's registered.
`ViewSetGroup([vs1, vs2]; menu_label, menu_icon, submenu_hook, add_to_settings_menu)` puts viewsets of any kind (these,
`ModelViewSet`s, snippets' viewsets, choosers) under one menu item, followed by the items other code registers for its
`submenu_hook`. The hook's functions return a viewset, a group or a vector of them, and are called when
`cms_admin_urls()` builds the URLs (each result registered once).

A chooser for any model is a `ChooserViewSet` (Wagtail's), registered the same way:

```julia
advert_chooser = ChooserViewSet(Advert; name = "advert_chooser", icon = "pick", choose_one_text = "Choose an advert",
                                search_fields = [:text], form_fields = [:text, :url], url_filter_parameters = ["url"],
                                preserve_url_parameters = ["multiple", "url"], get_object_list = () -> filter(objects(Advert); live = true))
register_hook!(() -> advert_chooser, "register_admin_viewset")
body = StreamField([:advert => ChooserBlock(advert_chooser)])    # get_block_class(advert_chooser)(; required = false)
```

Its modal lists the objects (`get_object_list`, in `ordering` or the model's, searched by `?q=` in `search_fields`,
filtered by the request's `url_filter_parameters`, `per_page` a page), and has a "Create" tab with `creation_form_class`
(`(; data, files) -> form`) or `form_fields` / `exclude_form_fields`, for users the model's permission policy lets add.
Its views are `cmsadmin:<name>:choose`, `:choose_results`, `:chosen` (`{"step": "chosen", "result": {"id", "title",
"edit_url"}}`), `:chosen_multiple` (`?multiple=1`: a checkbox for each, several chosen at once) and `:create`.
`widget_class(vs)` (`chooser_widget(vs; linked_fields)`, an `AdminChooserWidget`) is its form widget: `linked_fields =
Dict("url" => "#id_cool_url")` gives the modal the value of another field of the form as a parameter. With
`register_widget` (the default) it's the editor's widget for foreign keys to the model. Tests: `test/cms_admin_viewsets.jl`.

## Search

Search (wagtail.search, now django-modelsearch) finds a model's objects by the text of its search fields. A model
declares them (`JuangoCMS.search_fields(::Type{T})`); pages index their title and filter on Page's fields, page types
index Page's fields unless they declare their own, images and documents index their titles, descriptions and tags.

```julia
JuangoCMS.search_fields(::Type{BlogPage}) = vcat(search_fields(Page), [
    SearchField(:body), SearchField(:intro; boost = 2), AutocompleteField(:intro), FilterField(:date),
    RelatedFields(:authors, [SearchField(:name), FilterField(:name)])])

search(objects(BlogPage), "moon ponies")                          # SearchResults, by relevance (every word)
search(filter(live(objects(BlogPage)), date__year = 2026), "moon ponies"; operator = "or", fields = ["title"])
search(order_by(objects(BlogPage), "-date"), "moon"; order_by_relevance = false)
search(objects(BlogPage), PlainText("moon") & ~Phrase("blue moon") | Boost(PlainText("ponies"), 2.0))
Juango.autocomplete(objects(BlogPage), "moo")                      # words starting with it, over AutocompleteFields
annotate_score(search(objects(BlogPage), "moon"), :_score)         # r._score
filters, query = parse_query_string("moon \"blue moon\" author:fred")   # what a user typed
JuangoCMS.facet(search(objects(BlogPage), MATCH_ALL), :category)  # count per value
JuangoCMS.specific(search(objects(Page), "moon"))                 # the specific pages
```

The results are a lazy, sliceable (`r[1:10]`), countable list. The queryset searched may filter and be ordered only on
`FilterField`s (else `FilterFieldError` / `OrderByFieldError`); `fields` must name `SearchField`s (`SearchFieldError`).
On PostgreSQL a field that isn't a column (a method) is searched in its own text, which the index keeps
(`field_texts`, cmssearch migration 0003: entries indexed before it have none until `update_index`).

Backends come from `WAGTAILSEARCH_BACKENDS` (`get_search_backend(name)`), by default
`Dict("default" => Dict("BACKEND" => "database"))`:

- `"database"`: the database's own full-text search when the "cmssearch" app is installed
  (`INSTALLED_APPS = [..., "cms", "cmssearch"]`), else the fallback. It keeps an index table (`cmssearch_indexentry`)
  that saves and deletes of indexed objects update (`AUTO_UPDATE`, default true), rebuilt with
  `julia manage.jl update_index [--backend name] [--chunk_size n] [--schema-only]` (also named
  `rebuild_modelsearch_index` and `wagtail_update_index`). `MODELSEARCH_BACKENDS` is read when
  `WAGTAILSEARCH_BACKENDS` isn't set; `JuangoCMS.search_auto_update(::Type{MyPage}) = false` stops saves and deletes
  of a model updating the index (Wagtail's `search_auto_update = False`). SQLite: FTS5, ranked by bm25, no
  boosts. PostgreSQL: weighted tsvectors (`SEARCH_CONFIG` names the text search configuration), ranked by ts_rank with
  the fields' boosts. MySQL: FULLTEXT indexes in boolean mode (stopwords and words under 3 letters aren't indexed,
  and only committed rows are). InnoDB's relevance counts in the entries deleted or updated since its index was last
  rebuilt, so on an index with many of them common words can rank above rare ones: `OPTIMIZE TABLE` on the index
  table rebuilds it, but InnoDB does that as a copy of the table, which blocks writes to it meanwhile (about a second
  for 20,000 entries), so `update_index` runs it at its end only when the entries deleted or changed since the last
  time are `FULLTEXT_OPTIMIZE_RATIO` (in the backend's params, 0.1) of the entries or more: the index's writes note
  how many they deleted or changed (`cmssearch_indexentrychange`, cmssearch migration 0006, which counts every entry
  there as changed, so the next `update_index` optimizes). An `update_index` that changes no text doesn't optimize.
  `julia manage.jl optimize_search_index [--backend name] [--if-needed]` runs it on its own (say nightly, or after
  deleting many objects; `--if-needed` as `update_index`). It isn't run in a transaction, which it would commit.
  Entries deleted with raw SQL or by a content type's cascade aren't noted. (The entries are written without
  `INSERT ... ON DUPLICATE KEY UPDATE`, which on MariaDB takes one off InnoDB's estimate of the table's rows for
  every row it finds, and the relevance divides by that estimate: unchanged ones aren't written at all.) `fields` narrows the search to those fields: on PostgreSQL their own text (a column's
  value, or a method's in the index), on SQLite and MySQL the index's match and then the fields' text containing the
  query's words (`icontains`; a method's text is read from the matching objects).
- `"database.fallback"`: no index; the model's own text fields among its `SearchField`s, matched with `icontains`
  (no ranking, related fields, boosts or callables).
- `"database.sqlite"`, `"database.postgres"`, `"database.mysql"`, or a function of the params that makes a backend
  of your own (a `JuangoCMS.SearchBackend` subtype). Wagtail's dotted names work too.

`Fuzzy("ponnies")` (django-modelsearch's) finds words alike by trigram similarity (pg_trgm's word similarity), or by
Levenshtein distance with `FUZZY_ALGORITHM = "levenshtein"` in the backend's params. `FUZZY_SIMILARITY_THRESHOLD` (0.3)
and `FUZZY_PREFIX_BOOST` tune it, `Fuzzy(q; unaccent = true)` ignores accents. On PostgreSQL it runs in the database:
`julia manage.jl enable_trigram` first (the pg_trgm extension and its indexes), `enable_fuzzystrmatch` for Levenshtein,
`enable_unaccent` for accents. A trigram match there is pg_trgm's `<%` operator (the title's first, then the body's),
which its GIN indexes narrow, with `pg_trgm.word_similarity_threshold` set to `FUZZY_SIMILARITY_THRESHOLD` for the
query (`set_config(..., true)` in a transaction of its own, set back after; a threshold outside 0 to 1 compares the
similarities as they are). On SQLite and MySQL the same similarities are computed in Julia, over only the index
entries that can reach the threshold: a side table (`cmssearch_indexentryterm`, kept with the index, filled from the entries there by cmssearch
migration 0004 and rebuilt by `update_index`) holds each entry's trigrams or words, and the search reads the entries sharing enough trigrams with
the query (or, for Levenshtein, a word close enough to it), with the same results and scores as scoring every entry.
A query whose trigrams most entries have ("the") skips the table and scores every entry, which costs less than counting
them per entry: the side table's rows of its trigrams are counted first (on MySQL, estimated by `EXPLAIN`).
The table keeps only what the configured backends search by: the trigrams, or the words of a backend with
`FUZZY_ALGORITHM = "levenshtein"` (both when two backends differ), and nothing when every backend has
`FUZZY_PREFILTER = false` (which also scores every entry): indexing then costs what it did without the table, so a site
that never uses `Fuzzy` can turn it off. A kind of terms that wasn't kept whole (turned on, or the algorithm changed) isn't
read until `update_index` (or `JuangoCMS.rebuild_entry_terms!()`) rebuilds it: until then Fuzzy scores every entry, with
the same results. `update_index` fills the table without its lookup index (`cmssearch_term_lookup`) and makes the index
again at its end, or when it fails, which costs less than keeping it up to date row by row (in a transaction on MySQL,
where DDL would commit it, the index stays); until then Fuzzy scores every entry. The matches' ranks go to the query
through a temporary table, so a search matching thousands of entries orders them as fast as a few.

The editor's image, document, page and snippet listings and choosers search with the default backend (the image,
document and snippet listings and other viewsets autocomplete, as Wagtail's generic index views, with a warning for an
indexed model that has no `AutocompleteField`). Not ported:
Elasticsearch/OpenSearch.

### Search promotions

The `"cmssearchpromotions"` app (Wagtail's `wagtail.contrib.search_promotions`) keeps the search terms people used and
how often (`Query`, `QueryDailyHits`), and the pages or links editors recommend for a term (`SearchPromotion`):

```julia
configure!(INSTALLED_APPS = [..., "cms", "cmssearchpromotions"])
q = JuangoCMS.get_promotion_query("Moon Ponies")      # normalised: "moon ponies"
add_query_hit!(q)                                     # count today's search
get_search_promotions("moon ponies")                  # its recommendations, in order
most_popular_queries(; date_since = today() - Day(7)) # each with `_hits`
```

In a template: `{% load cms_search_promotions_tags %}{% get_search_promotions search_query as picks %}` (each pick's
`title`, `link` and `description`). The editor's Settings menu has "Promoted search results" (listed by term, searched,
ordered by term or views; add and edit a term's recommendations, a page or an external link each, in order, in an
InlinePanel; choose from popular terms in a modal), and superusers' Reports menu has "Search terms" (filtered by date, exported as CSV or XLSX).
`julia manage.jl searchpromotions_garbage_collect` deletes daily hits older than `WAGTAILSEARCH_HITS_MAX_AGE` days (7)
and the terms with neither hits nor recommendations.

## Testing page types

Wagtail's `WagtailPageTestCase` assertions are functions (as Juango's `assert_contains`): each returns `true` or throws
an `AssertionError` that says what was wrong (`msg = "..."` replaces the message).

```julia
@test assert_can_create_at(BlogIndex, BlogPost)                  # also assert_can_not_create_at
@test assert_allowed_subpage_types(BlogIndex, [BlogPost])        # exactly these (assert_allowed_parent_page_types too)
c = Client(); force_login!(c, editor)
@test assert_can_create(home, BlogPost, nested_form_data(Dict("title" => "Hello", "intro" => rich_text("<p>Hi</p>"),
                        "body" => streamfield([("text", "Hello"), ("product", Dict("name" => "pegs", "price" => "1"))]),
                        "links" => inline_formset([Dict("url" => "https://example.com/")]))); client = c)
@test assert_page_is_routable(post)                    # assert_page_is_routable(post, "archive/2024/") for another route
@test assert_page_is_renderable(post; query_data = Dict("p" => 2), user = nothing, accept_404 = false, accept_redirect = false)
@test assert_page_is_editable(post)                    # the edit view's GET, then a POST of the form's own data
@test assert_page_is_previewable(post; mode = "")      # the preview's POST and GET
```

`assert_can_create` posts to the editor's create view (publishing, unless `publish = false`) with the given client,
logged in as someone who may add the page; its failure lists the form's errors. The others make their own requests
(`client`: by default a new one that raises the views' exceptions), as `user` when given; `assert_page_is_editable`
and `assert_page_is_previewable` log in a superuser otherwise ("assertpageiseditable", "assertpageispreviewable") and
read the edit form's data with `querydict_from_html(html; form_id = "page-edit-form")`. The form data helpers are
Wagtail's: `nested_form_data` flattens nested dicts to `parent-child` keys, `streamfield` and `inline_formset` give a
StreamField's and an InlinePanel's data, and `rich_text(html; features)` gives rich text as the editor posts it (HTML).

## The editor

`cms_admin_urls()` is the editor (Wagtail's admin for pages), with its URLs named in the `cmsadmin` namespace
(`reverse_url("cmsadmin:edit"; page_id = 3)`). It has a dashboard, an explorer of the page tree, forms to add and edit
pages (save a draft, publish, schedule with "go live" and "expiry" dates, preview), each page's revisions (preview one, or
bring it back), and pages to delete, unpublish, move, copy, lock and unlock pages. Child pages are reordered by dragging
them in the explorer when it's sorted by "ord". StreamFields are edited as blocks you can add, move and delete, and
rich text in a small editor whose HTML is cleaned by Wagtail's whitelister rules. Page choosers open a page browser.

The editor has its own sign-in page (`cmsadmin:login`, with "Forgotten password?"), `cmsadmin:logout` (a POST, then to
`WAGTAILADMIN_LOGIN_URL` when set) and Wagtail's password reset pages (`cmsadmin:password_reset`, `_done`,
`_confirm` with `uidb64` and `token`, `_complete`; the email's link on `WAGTAILADMIN_BASE_URL`, else the request's host;
off, as 404s, with `WAGTAIL_PASSWORD_RESET_ENABLED = false` or `WAGTAIL_PASSWORD_MANAGEMENT_ENABLED = false`). A visitor
who isn't signed in goes to `WAGTAILADMIN_LOGIN_URL` (else `cmsadmin:login`) with `?next=`; an AJAX request
(`X-Requested-With: XMLHttpRequest`) gets a 403 instead. Tests: `test/cms_admin_auth.jl`.

Signing in to it needs the `cms.access_admin` permission (or a superuser), and what someone may do to a page comes
from their groups' page permissions, as Wagtail's: "add", "change", "publish", "bulk_delete", "lock" and "unlock",
each given at a page for that page and everything below it.

```julia
editors = create(Group; name = "Editors")
grant_page_permission!(editors, page_at("/home/news/"), "add")          # may add pages there, and edit their own
grant_page_permission!(editors, page_at("/home/news/"), "publish")
perms = page_permissions(page, user)                                    # Wagtail's PagePermissionTester
can_edit(perms), can_publish(perms), can_move_to(perms, other_page)
explorable_pages(user), pages_user_has_any_permission_for(user, ["change"])
```

A page type's form comes from its panels: `content_panels`, `promote_panels` and `settings_panels`, functions of the
type you can give your own methods (`JuangoCMS.content_panels(::Type{BlogPage}) = [TitleFieldPanel(:title),
FieldPanel(:intro; heading = "Introduction"), MultiFieldPanel([FieldPanel(:date), FieldPanel(:author)]; heading = "About")]`),
or replace them all with `edit_handler(::Type{BlogPage}) = TabbedInterface([...])`. In a panel list, a field's name
stands for its FieldPanel and a child relation's for its InlinePanel (`[:title, :body, :related_links]`). A ForeignKey to
a page gets the page chooser (`AdminPageChooser(; target_models, can_choose_root, user_perms)`, limited to the
ForeignKey's page type; `PageChooserPanel(:page, "blog.BlogPage"; can_choose_root = true)` chooses otherwise), one to the
image model the image chooser (`AdminImageChooser`), as documents and snippets get theirs. Saving a draft doesn't require the
fields that can be left empty in the database for now (text, and fields with `null = true`), nor the blocks in a
StreamField; publishing requires everything.

A page type's own form class (Wagtail's `base_form_class`) is a method of `base_form_class` giving an `AdminFormClass`: its
`clean(form)` (a `ValidationError` is a non-field error), `clean_fields` (`name => (form, value) -> value`), `extra_fields`
(fields that aren't the model's, which a `FieldPanel` can show; not saved) and `widgets`. The create and edit views use it
(snippets and settings edited with panels too). `form_for_user(form)` is the user the form is for (Wagtail's
`form.for_user`: the editor's user in the views, `page_form(...; for_user)` and the v3 API's token user), so a check may
depend on it:

```julia
JuangoCMS.base_form_class(::Type{EventPage}) = AdminFormClass(; clean = function (form)
    a, b = get(form.cleaned_data, :date_from, nothing), get(form.cleaned_data, :date_to, nothing)
    a !== nothing && b !== nothing && a > b && throw(ValidationError("The end date must be after the start date"))
end)
# (Wagtail's ValidatedPageForm: "superbar" only for a superuser)
JuangoCMS.base_form_class(::Type{ValidatedPage}) = AdminFormClass(; clean_fields = Dict(:foo => function (form, v)
    u = form_for_user(form)
    v == "bar" || (v == "superbar" && u !== nothing && u.is_superuser) || throw(ValidationError("Field foo must be bar"))
    v
end))
```

`TitleFieldPanel(:title)` (Wagtail's) is the title's FieldPanel that fills in the slug as the title is typed, until the
page has been published (`apply_if_live = true`: always), with `targets` (default `[:slug]`) and `placeholder`
("Page title*"); slug fields get a `SlugInput` (Wagtail's: it slugifies what's typed, as `WAGTAIL_ALLOW_UNICODE_SLUGS`
says), the copy page's slug too. `register_form_field_override(DateField; override = Dict(:widget => ...))` (Wagtail's)
gives every editor form's field of a model field type its widget or other options (`to = Image` for a ForeignKey to
that model; `exact_class = true`). `NoFutureDateValidator()` refuses dates in the future. The explorer orders a page's
children by `Meta(admin_default_ordering = "title")` or a method of `get_admin_default_ordering(page)` (default
`"-latest_revision_created_at"`). The copy page's form starts from `copy_form_initial(page, user)` (default
`default_copy_form_initial`) and is checked by `clean_copy_form!(page, values, errors, user)` (Wagtail's customised
copy form, a page type's methods).

The admin's generic UI components (Wagtail's `wagtail.admin.ui`): `AdminTable(columns, data; base_url, ordering, ...)`
with typed columns (`TableColumn`, `TitleColumn`, `NumberColumn`, `StatusFlagColumn`, `StatusTagColumn`,
`LiveStatusTagColumn`, `BooleanColumn`, `DateColumn`, `UpdatedAtColumn`, `UserColumn`, `LocaleColumn`,
`DownloadColumn`, `RelatedObjectsColumn`, `BulkActionsCheckboxColumn`), which viewsets' `list_display` take too; an
`AdminComponent` of your own (`component_template_name`, `component_context`, `render_html`) renders with
`{% component obj %}`. The `wagtailadmin_tags` library has `{% fragment as x %}...{% endfragment %}`, `{% dialog id=...
title=... %}...{% enddialog %}` and `{% dialog_toggle %}`, `{% dropdown %}` and `{% dropdown_button %}`, `{% help_block %}`,
`{% panel %}`, `{% status %}` and `{% classnames %}`.

Panels take Wagtail's options: `icon` (by the heading; a FieldPanel's defaults to its field type's, `panel_icon(panel,
form)`), `attrs` (the HTML attributes of the panel's element, `Dict("data-controller" => "my-controller")`; `true` a bare
attribute) and a `classname` with "collapsed", which starts it collapsed (its heading's toggle opens it; one with an error
starts open). `HelpPanel(content; template = "myapp/help.html")` renders the whole panel from a template (`self.content`,
`self.heading`, `self.classname`, `self.attrs_html`). `MultipleChooserPanel(:gallery_images; chooser_field_name = :image,
label = "image")` is an InlinePanel whose "Add" button opens the chooser of the children's ForeignKey (images and documents
several at a time, ticked in the chooser; snippets and pages one at a time) and adds a child for each object chosen. A panel
type of your own (`struct MyPanel <: Panel`) adds fields to the form with a method of `get_form_options(p)` (`Dict("fields"
=> [:start, :end], "widgets" => Dict(:start => widget))`, Wagtail's) and shows itself with `render_panel(p, form; instance)`.

In the browser, `window.wagtail.editHandler` is the form's panels (Wagtail's client-side panels API): each has `type`
("TabbedInterface", "FieldPanel", "InlinePanel"...), `prefix`, `element` and `getPanelByName(name)`; groups have `children`;
a FieldPanel has `getBoundWidget()` (`getValue()`, `setValue(v)`, `focus()`; a StreamField's `getValue()` is its blocks'
`{type, id, value}`s), `getErrorMessage()` and `setErrorMessage(message)`; an InlinePanel has `addForm()`. InlinePanels
dispatch Wagtail's `w-formset:ready` (the panel), `w-formset:added` and `w-formset:removed` (the child) events, with the
formset's prefix as `event.detail.formsetPrefix`.

`manage.jl check` has Wagtail's panel checks: `wagtailadmin.W002` for a model in a page's InlinePanel (or a snippet) with
its own `content_panels`, `promote_panels` or `settings_panels` method, which have no effect there (give it `model_panels`,
or an `edit_handler`), and `wagtailadmin.E001` for a `base_form_class` that isn't an `AdminFormClass`.

Wagtail's hooks are there: `register_hook!("before_edit_page") do req, page ... end` (or `with_hook` in tests). A hook
that returns a response replaces the view's. The hooks are `before_`/`after_` + `create_page`, `edit_page`,
`publish_page`, `delete_page`, `unpublish_page`, `move_page` and `copy_page`, and `construct_explorer_page_queryset`.

Wagtail's hooks that extend the admin are there too (`src/admin/admin_hooks.jl`; tests: `test/cms_admin_hooks.jl`):

- the page editor's action menu: `register_page_action_menu_item` hooks give an `ActionMenuItem` (or nothing; no
  arguments), `construct_page_action_menu` hooks get `(items, request, context)` and change the list in place, the first
  item being the default action. The built-in items are `ActionMenuItem`s named as Wagtail's (`action-save-draft`,
  `action-publish`, `action-submit`, `action-restart-workflow`, `action-cancel-workflow`, `action-page-locked`, the
  workflow task's actions), ordered 0 to 10000; the context has `"view"` (`create`, `edit` or `revisions_revert`),
  `"page"`, `"parent_page"`, `"request"`, `"locked_for_user"` and `"user_page_permissions_tester"`. An item's `js` and
  `css` are put in the page. (Snippets have `register_snippet_action_menu_item` and `construct_snippet_action_menu`.)
- the dashboard's panels: `construct_homepage_panels` hooks get `(request, panels)`, `HomepagePanel(name; order, html,
  template, js, css)`s (a template sees the dashboard's context and `panel`); the built-in ones are
  `user_objects_in_workflow_moderation` (210), `workflow_objects_to_moderate` (220), `recent_edits` (250) and
  `locked_pages` (300), each a template in `cms/admin/home/`.
- `construct_page_chooser_queryset` hooks get `(pages, request)` and return the page chooser's pages (browsing or searching).
- the explorer's rows: `register_page_listing_buttons` hooks (`(page, user, next_url) -> buttons`: `ListingButton`s,
  `ButtonWithDropdown`s, `ButtonWithDropdownFromHook(label; hook_name, page, user, next_url)`s of a hook of your own),
  `register_page_listing_more_buttons` hooks (`Button`s in a "More" menu) and `construct_page_listing_buttons` hooks
  (`(buttons, page, user, context)`, in place), after the row's own links. A two-argument hook (`(page, user)`) works too.
- the admin's search areas: `register_admin_search_area` hooks give a `SearchArea(label, url; name, classname, icon_name,
  attrs, order, is_shown = request -> ..., is_active = (request, current) -> ...)`, after the built-in Pages (100), Images
  (200), Documents (400) and Users (600), each for those who may use it; `construct_search` hooks (`(request, areas)`)
  change the list. `{% search_other %}` (`{% load wagtailadmin_tags %}`, `current="name"` optional) shows them as "Other
  searches", with the request's `?q=`; the page search's results have it.
- `register_account_menu_item` hooks (`request -> Dict("url", "label", "help_text")` or nothing) add a "More actions" tab
  to the account page.
- `insert_global_admin_css` (in the head of every admin page), `insert_global_admin_js` (at its end) and
  `insert_editor_js` (the page, snippet and viewset editors and the page copy view) hooks return HTML (`() -> html`);
  `{% hook_output "name" %}` puts a hook's in a template. (Wagtail 6 removed `insert_editor_css`: use
  `insert_global_admin_css`.)

The admin's templates have Wagtail's branding blocks, for a template of your own that extends them: `branding_title`
(after the page's title, "JuangoCMS"), `branding_favicon` and `branding_logo` (the sidebar's) in `cms/admin/base.html`,
`branding_welcome` in `cms/admin/home.html`, `branding_login`, `above_login`, `below_login`, `login_form`, `fields`,
`extra_fields` and `submit_buttons` in `cms/admin/login.html` (`branding_logo` too, empty), and `above_form`,
`below_form`, `extra_fields` and `submit_buttons` in `cms/admin/account/password_reset/form.html`.
`WAGTAILADMIN_USER_LOGIN_FORM` is the sign-in form (a form type: Juango's `AuthenticationForm` by default; give it
`username` and `password`, and a `clean_form` method that calls `AuthenticationForm`'s) and
`WAGTAILADMIN_USER_PASSWORD_RESET_FORM` the password reset form (`PasswordResetForm`, with `email`); their other fields
are shown after the built-in ones, as Wagtail's `extra_fields`.
`register_richtext_feature!` adds features to the rich text editor's cleaning (the defaults are Wagtail's:
`h2 h3 h4 ol ul bold italic link document-link image embed`), and `RichTextField(features = [...])` limits a field.

The sidebar is a menu (Wagtail's `wagtail.admin.menu`): the `register_admin_menu_item` hook's items, each a
`MenuItem(label, url; name, icon_name, order, is_shown = req -> ...)`, an `AdminOnlyMenuItem`, a `SubmenuMenuItem(label,
Menu("my_submenu_hook"))` or a Dict, shown in order to the users they're for, then changed by `construct_main_menu`
hooks (`(req, items) -> ...`). The Settings submenu is the `register_settings_menu_item` hook's items (Collections, the
settings' items...), changed by `construct_settings_menu` hooks; the Reports submenu (Locked pages, Workflows, Workflow tasks,
Site history, Aging pages, Page types usage, Search terms) the `register_reports_menu_item` hook's, changed by `construct_reports_menu`; the Help submenu (the Editor Guide)
the `register_help_menu_item` hook's, changed by `construct_help_menu`. Pages, Images, Documents, Snippets, Reports,
Workflows, Settings (and each of its items), Redirects, Locales and Forms are hidden from users without a permission they
need. `DismissibleMenuItem` and `DismissibleSubmenuMenuItem` (Help and the Editor Guide) are marked until the user opens
them: the sidebar then PATCHes `cmsadmin:dismissibles` (`{"editor-guide": true}`), which keeps them in their profile's
`dismissibles` (a GET gives them back).

The editor's icons are Wagtail's (its SVG set, Font Awesome's free icons): a sprite of `<symbol id="icon-<name>">`s that
each admin page loads from `cmsadmin:sprite` (kept in the browser's local storage, its URL carrying a hash of it) and that
`{% load wagtailadmin_tags %}{% icon name="lock" classname="..." title="..." %}` draws. The `register_icons` hook
changes the set: `register_hook!(icons -> vcat(icons, ["myapp/toucan.svg"]), "register_icons")`, each a template of an
`<svg id="icon-toucan" xmlns="http://www.w3.org/2000/svg" viewBox="...">` (removing one of `cms/admin/icons/*.svg`
takes it away). A menu item's or button's `icon_name` is one of these names.

The explorer searches below the page it shows (or the whole site), and filters, as Wagtail's PageFilterSet, by page type,
date updated, owner, editor, site, locale and whether a page has children; `cmsadmin:search` is the admin's page search,
with a count of the results by page type (`WAGTAILADMIN_PAGE_SEARCH_FILTER_BY_PERMISSIONS = false` shows every page
in both). Listings of pages, snippets, images and documents have bulk actions at `cmsadmin:wagtail_bulk_action`
(`bulk/<app_label>/<model_name>/<action>/?id=...`, or `id=all`): pages' move, delete, publish and unpublish (with their
descendants), images' and documents' add tags, add to collection and delete, snippets' delete. Your own are
`BulkAction`s registered with the hook `register_bulk_action` (one with the same `action_type` for a model replaces
the built-in), and the `before_bulk_action`/`after_bulk_action` hooks (`(request, action_type, objects, view)`) can
return a response to replace the view's:

```julia
register_hook!(BulkAction("disable"; display_name = "Disable", aria_label = "Disable selected adverts", models = [Advert],
                          execute = (v, objs) -> (foreach(disable!, objs); (length(objs), 0)),
                          success_message = (v, n, _) -> "$n adverts disabled"), "register_bulk_action")
```

The page and snippet editors autosave, as Wagtail's: a moment after a change (`WAGTAIL_AUTOSAVE_INTERVAL`
milliseconds, 500 by default; 0 turns it off) the form is posted with `Accept: application/json`, and the view answers
`{"success": true, "pk", "revision_id", "revision_created_at", "field_updates", "html"}` (the new ids of child objects
in `field_updates`; in `html`, `<template data-controller="w-teleport">`s of the parts of the page that changed) or
`{"success": false, "error_code", "error_message"}` (`validation_error`, `locked`, `invalid_revision`, `blocked_by_hook`).
The next save sends the revision back as `overwrite_revision_id`, and replaces that revision (the user's latest)
instead of adding one; a save whose `loaded_revision_id`/`loaded_revision_created_at` isn't the latest revision any more
is refused ("Saving will overwrite a newer version."). A create view that autosaved gets the new object's edit URL and
a `hydrate_url` (`?_w_hydrate_create_view=1`), the edit view's parts it doesn't have yet.

The editors' preview panel (the "Preview" toggle, `mod+p`) shows the page or snippet as the site would, in an iframe
updated a moment after each change (`WAGTAIL_AUTO_UPDATE_PREVIEW_INTERVAL` milliseconds, 500 by default; 0: a refresh
button instead), in each of its `preview_modes(obj)` (a page type's `page_preview_template(page, req, mode)` picks the
template; `default_preview_mode`) and `preview_sizes(obj)` (Wagtail's mobile, tablet and desktop; `default_preview_size`).
A type whose `preview_modes` is empty has no preview. The preview views take the form's data by POST
(`{"is_valid", "is_available"}`; a page without a title or slug previews with placeholders), show it by GET (`?mode=`;
with `X-Frame-Options: SAMEORIGIN` whatever `X_FRAME_OPTIONS` says, as Wagtail's override, for the panel's iframe)
and forget it by DELETE; the data is kept in a `FormState` row per user and object (Wagtail's), so a signed-cookie
session stays small; rows not updated for 24 hours are deleted when the next data is kept. A page editor also has a
"Checks" side panel: the content checker's configuration (below) and slots for its metrics, for a project that adds
axe-core.

The page and snippet edit views record who has them open (`EditingSession`, Wagtail's): the page's sessions module pings
`cmsadmin:editing_sessions_ping` every `WAGTAIL_EDITING_SESSION_PING_INTERVAL` milliseconds (10000), answering with the
other users there (idle after 10 minutes, gone after 25), whether they have unsaved changes and whether one saved a newer
revision, and releases the session (`cmsadmin:editing_sessions_release`) on leaving. Sessions not seen for an hour are
deleted when an editor opens. The module's script (`cms/admin/includes/editing_sessions.html`, Wagtail's w-session
controller) pings while the page is visible (and at once when it's shown again), marks the session as editing at the
edit form's first change, follows autosaves' new revisions (the `w-autosave:success` event) and releases the session with
a beacon as the page goes away.

`{% wagtailuserbar %}` (in `cms_tags` or `wagtailuserbar`) in a page's template gives editors (`cms.access_admin`) a menu
of links to the editor, and on a page to it in the explorer, to edit it and to add a child page, as each may (on a
snippet's revision or workflow preview, "Edit this <model>": Wagtail has none yet); the hook
`construct_wagtail_userbar` gets `(request, items, page)` (items are `UserbarItem`s with a `render_userbar_item(item,
request)` method, or HTML). Its last item is the content checker's "Checks" (Wagtail's `ContentCheckerItem`, the only
item in the preview panel): its Axe configuration as JSON in `<script id="checker-axe-configuration">`; change it with
`ContentCheckerItem(; axe_include, axe_exclude, axe_run_only, axe_rules, axe_custom_rules, axe_custom_checks,
axe_messages)` or a type `<: AbstractContentCheckerItem` with methods of `axe_include(item, request)` etc., put in place
by `construct_wagtail_userbar`. The dashboard starts with a summary of the pages, images and documents the user may work
with; `construct_homepage_summary_items` gets `(request, items)` (`SummaryItem`s with `render_summary_item(item)`, or HTML). Its
"Your most recent edits" (Wagtail's RecentEditsPanel) lists the pages the user last saved a draft of, from the audit log's
"wagtail.edit" entries (copying and publishing aren't editing), at most `WAGTAILADMIN_RECENT_EDITS_LIMIT` (5), with their
language, privacy, lock, status and the time of the edit; `recent_edits(user)` gives them as `(time, page)` pairs.

### Images in the editor

The editor's "Images" page (`reverse_url("cmsadmin:images_index")`) lists the image library as a grid or a list,
searched by title, filtered by collection and tag, and ordered. From there images are added one at a time or several
at once (each upload gets its own small form to fill in afterwards), edited (title, collection, tags, alt text, a new
file, a focal point), deleted, and given rendition URLs with the URL generator. Image choosers in StreamFields
(`ImageChooserBlock`, `ImageBlock`) and the rich text editor open a chooser that searches, filters by tag, and uploads.
Uploading an image that's already in the library (the same file hash) asks whether to keep the new one.
Choosing a file fills an empty title from its name, without the extension (Wagtail's `w-sync`). The upload form then
gets a `wagtail:images-upload` event (`event.detail.data.title`, `filename`, `maxTitleLength`): a listener may change
`event.detail.data.title` or call `event.preventDefault()` to leave the title empty; documents have
`wagtail:documents-upload`, the same way.

On the "Add images" and "Add documents" pages for several files (Wagtail's add-multiple), each file chosen or dropped
on the page is checked (its extension and size), then uploaded in turn, with a progress bar. Its title comes from its
name without the extension, by way of the same `wagtail:images-upload` / `wagtail:documents-upload` event (sent from the
page's form): a listener changes `event.detail.data.title`, or calls `event.preventDefault()` to have the file's whole
name as the title. Each uploaded file then shows its edit form, which saves it or deletes it without leaving the page; an
image that's already in the library asks first whether to keep it.

Uploads are checked as Wagtail's are: the file must decode as an image, its extension must be in
`WAGTAILIMAGES_EXTENSIONS` (default `gif jpg jpeg png`, the formats Juango reads), and match its format, and it must
fit `WAGTAILIMAGES_MAX_UPLOAD_SIZE` (10 MB) and `WAGTAILIMAGES_MAX_IMAGE_PIXELS` (128 million, counting each frame of a
GIF). The `construct_image_chooser_queryset` hook narrows what the chooser offers.

What someone may do to images comes from collection permissions: `add_image`, `change_image` and `choose_image`, given
to a group at a collection, hold for that collection and every collection below it. Someone with `add_image` may also
change and delete the images they uploaded themselves. The rules are Wagtail's permission policies, which you can use for
your own models too:

```julia
grant_collection_permission!(editors, get(objects(Collection); name = "Photos"), "add_image")
policy = image_permission_policy()      # a CollectionOwnershipPermissionPolicy on the image model
user_has_permission(policy, user, "add")
user_has_permission_for_instance(policy, user, "change", img)
instances_user_has_permission_for(policy, user, "choose")       # a queryset of images
collections_user_has_any_permission_for(policy, user, ["add", "change"])
users_with_permission(policy, "change")
```

The other policies are `BlanketPermissionPolicy`, `AuthenticationOnlyPermissionPolicy`, `ModelPermissionPolicy`,
`OwnershipPermissionPolicy`, `CollectionPermissionPolicy` and `CollectionManagementPermissionPolicy`.

### Collections in the editor

The Settings menu's "Collections" (`reverse_url("cmsadmin:collections_index")`, Wagtail's collections admin) lists the
collection tree below the root, siblings sorted by name (`node_order_by(::Type{Collection}) = [:name]`), and adds,
renames, moves and deletes collections. What a user may do comes from the collection-management permissions
(`add_collection`, `change_collection`, `delete_collection`) given to their groups at a collection,
`collection_permission_policy()` (a `CollectionManagementPermissionPolicy`): "add" there and below, "change" and "delete"
only below it. A collection can be moved by those who may add collections, under one they may add to (not under itself
or a collection below it), except the collection their own permissions were given at; the root can't be edited or
deleted. A collection that holds anything can't be deleted: the `describe_collection_contents` hooks (`collection ->
Dict("count", "count_text", "url")` or nothing) say what it holds (its images, documents and descendant collections by
default). Each collection's edit page has its privacy dialog (see [View restrictions](#view-restrictions)).

### Users and groups in the editor

The Settings menu's "Users" and "Groups" (Wagtail's `wagtail.users`, at `cmsadmin:wagtailusers_users:index` and
`cmsadmin:wagtailusers_groups:index`, with `:add`, `:edit`, `:delete` and `:index_results`) list, add, edit and delete
them, for those with the model permissions (`add_user`, `change_group`...). A user's form has their username, email,
names, password (twice; `WAGTAILUSERS_PASSWORD_REQUIRED = false` makes it optional for a new user, who then has none,
and `WAGTAILUSERS_PASSWORD_ENABLED = false` leaves it out), whether they're an administrator (a superuser) and active,
and their groups. Users editing themselves can't change the last two, nor delete themselves; only a superuser deletes a
superuser. The users' listing is searched, filtered (`group`, `is_superuser`, `is_active`, `last_login_from`,
`last_login_to`) and ordered. Hooks: `before_`/`after_` + `create_user`, `edit_user` and `delete_user`.

Each user's and group's edit page has a status panel (last updated, by whom, and "Used N times"), with their history
(`:history`, `:history_results`: their audit log, filtered by action, user and date) and usage (`:usage`, what refers
to them; a user that something PROTECTs can't be deleted). `cmsadmin:wagtailusers_users:copy` opens the add form filled
from a user. The users' listing has a "More" dropdown on each row (Edit, Copy, Delete, and the buttons of the
`register_user_listing_buttons` hooks, `(user, request_user) -> [ListingButton or Button...]`) and the bulk actions
"Delete", "Change active state" (not for oneself) and "Assign role" (add to a group). Custom forms, as Wagtail's settings:
`WAGTAIL_USER_CREATION_FORM` and `WAGTAIL_USER_EDIT_FORM` (functions called with `data`, `files`, `instance` and
`editing_self`), `WAGTAIL_USER_CUSTOM_FIELDS` (more fields of a custom user model on the built-in forms) and
`WAGTAIL_GROUP_FORM` (`(; data, instance) -> form`). Tests: `test/cms_users.jl`, `test/cms_users_bulk_actions.jl`.

A group's page has its model permissions, a table of the permissions the `register_permissions` hooks give (each a
queryset of permissions; the editor's own, the users', groups', workflows', redirects' and each viewset's model's are
there), by model with columns for add, change and delete and the others as custom permissions;
`register_permission_order("app.model"; order)` puts a model first. Saving keeps the permissions the table doesn't show.
Then its permission panels: the pages the group has permissions at (and which: add, edit, publish, bulk delete, lock,
unlock), and each `register_group_permission_panel` hook's: collection permissions, image and document permissions per
collection, and each site setting's sites. A hook returns a constructor `(; data, instance) -> panel` (or a list of them)
of a `GroupPermissionPanel` with `panel_is_valid`, `panel_save!(panel, group)` and `panel_html` methods. The admin URL
finder knows users and groups.

### The account page

Each user has a `UserProfile` (Wagtail's, made when first wanted: `get_user_profile(user)`; migration 0015): their
notification preferences, `preferred_language` and `current_time_zone` (the admin's, for every editor view:
`preferred_language(profile)`, `profile_time_zone(profile)`), `theme`, `density` and `contrast` (classes on the admin's
`<html>`), `keyboard_shortcuts` and `dismissibles`. `cmsadmin:account` (the sidebar's "Account") edits them in panels
on a Profile and a Notifications tab: "Name and Email" (`WAGTAIL_EMAIL_MANAGEMENT_ENABLED = false`: the name only),
"Notifications" (what the user can get: "submitted" for those who may publish, the others for editors), "Locale" (the
languages of `WAGTAILADMIN_PERMITTED_LANGUAGES`, else `LANGUAGES`, and with USE_TZ the time zones of
`WAGTAIL_USER_TIME_ZONES`, else all; shown when there's a choice), "Theme preferences" and "Password" (unless
`WAGTAIL_PASSWORD_MANAGEMENT_ENABLED = false` or the user has no usable password; ignored when left empty), and "Profile
picture": `UserProfile.avatar` (migration 0018), an upload scaled down to fit 400×400 (`resized_avatar`, turned upright
by its EXIF orientation), replacing the old file; `user_avatar_url(user; size = 50)` gives its URL (the comments show
it): a `get_avatar_url` hook's (`(user, size) -> url or nothing`), else the profile picture, else the user's Gravatar
(`get_gravatar_url(email; size, default_params)`, from `WAGTAIL_GRAVATAR_PROVIDER_URL`, `//www.gravatar.com/avatar` by
default, `nothing` for none: only a URL, nothing is fetched), else the default picture (Wagtail's, the static file
`juangocms/images/default-user-avatar.png`). More panels
from `register_account_settings_panel` hooks: `(req, user, profile) -> AccountPanel(name, title, tab, order, form; save)`.
Tests: `test/cms_account.jl`.

## Commands and a project template

`julia manage.jl fixtree [--noinput] [--full] [--delete-orphans]` checks the page and collection trees (Wagtail's):
pages missing their specific row are deleted, wrong depths and child counts fixed, orphans (with their descendants)
deleted when you say so, and `--full` closes the holes in the paths (`renumber_tree_paths!`). `move_pages from_id to_id`
moves a page's children under another page. `start_cms_project("mysite")` (Wagtail's `wagtail start`) makes a project
with the CMS's apps and URLs, a `HomePage` type and its template, a search page and 404/500 templates.
Editor forms' date and time fields use `AdminDateInput`, `AdminDateTimeInput` and `AdminTimeInput` (text inputs in that
format, also read back) when `WAGTAIL_DATE_FORMAT`, `WAGTAIL_DATETIME_FORMAT` or `WAGTAIL_TIME_FORMAT` is set.
