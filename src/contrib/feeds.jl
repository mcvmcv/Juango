# Syndication feeds (RSS 2.0 and Atom 1.0) -------------------------------------------------------------------
#
#     latest = Feed(title = "My blog", link = "/blog/", description = "New posts",
#                   items = () -> filter(Post; published = true)[1:10],
#                   item_description = p -> p.body, item_pubdate = :created)
#     atom = Feed(latest; feed_type = :atom)                         # the same feed as Atom
#     urlpatterns = [path("feed/", latest), path("feed/atom/", atom), ...]
#
# A feed is a view. For feeds about one object, `get_object(req; url_kwargs...)` finds it and
# the feed-level functions receive it: `title = author -> "Posts by $(author.name)"`.

"""
    Feed(; title, link, items, description="", subtitle=nothing, item_title=escape_html∘string, item_description=nothing,
         item_link=get_absolute_url, item_pubdate=nothing, item_updateddate=nothing,
         item_author_name=nothing, item_author_email=nothing, item_author_link=nothing,
         item_guid=nothing, item_guid_is_permalink=nothing, item_categories=nothing, item_comments=nothing,
         item_enclosures=nothing, item_copyright=nothing, get_object=nothing, feed_type=:rss, language=nothing,
         author_name=nothing, author_email=nothing, author_link=nothing, categories=nothing, feed_copyright=nothing,
         feed_url=nothing, ttl=nothing, title_template=nothing, description_template=nothing,
         geometry=nothing, item_geometry=nothing, geo_format=:georss)

A syndication feed, usable directly as a view. Feed-level options are values or functions
(of the object from `get_object`, or of nothing); item options are values, functions of
the item, or `Symbol`s naming one of its fields. Links may be paths: they are made absolute
with the request's host (`add_domain`). `title_template`/`description_template` render each item's title or
description with `obj` (the item) and `site` (the host) in the context. `item_enclosures` gives
`(url, length, mime_type)` tuples (RSS allows one per item). Naive datetimes are taken to be in TIME_ZONE.

Geographic feeds (Django's `django.contrib.gis.feeds`): `item_geometry` gives each item a point, line or polygon (a
GIS geometry in SRID 4326, or `(lon, lat)`), and `geometry` the feed a box (`(xmin, ymin, xmax, ymax)` or
`((xmin, ymin), (xmax, ymax))`), written as GeoRSS elements (`georss:point`, ...), or, with `geo_format = :w3c`, as
W3C Geo's `geo:lat`/`geo:lon` (points only, on RSS).
"""
Base.@kwdef struct Feed
    title::Any
    link::Any
    items::Any
    description::Any = ""
    subtitle::Any = nothing
    item_title::Any = nothing
    item_description::Any = nothing
    item_link::Any = nothing
    item_pubdate::Any = nothing
    item_updateddate::Any = nothing
    item_author_name::Any = nothing
    item_author_email::Any = nothing
    item_author_link::Any = nothing
    item_guid::Any = nothing
    item_guid_is_permalink::Any = nothing
    item_categories::Any = nothing
    item_comments::Any = nothing
    item_enclosures::Any = nothing
    item_copyright::Any = nothing
    item_enclosure_url::Any = nothing
    item_enclosure_length::Any = nothing
    item_enclosure_mime_type::Any = nothing
    item_extra_kwargs::Any = nothing
    get_object::Any = nothing
    feed_type::Any = :rss
    language::Any = nothing
    author_name::Any = nothing
    author_email::Any = nothing
    author_link::Any = nothing
    categories::Any = nothing
    feed_copyright::Any = nothing
    feed_url::Any = nothing
    ttl::Any = nothing
    feed_guid::Any = nothing
    stylesheets::Any = nothing
    feed_extra_kwargs::Any = nothing
    title_template::Any = nothing
    get_context_data::Any = nothing
    description_template::Any = nothing
    geometry::Any = nothing
    item_geometry::Any = nothing
    geo_format::Symbol = :georss
end
"A copy of a feed with some options changed: `Feed(rss_feed; feed_type = :atom)`."
Feed(f::Feed; kw...) = Feed(; (k => getfield(f, k) for k in fieldnames(Feed))..., kw...)

feed_value(f, obj) = f isa Function ? (applicable(f, obj) ? f(obj) : f()) : f
item_attr(f, item, default = nothing) = f === nothing ? default : f isa Symbol ? getproperty(item, f) : f isa Function ? f(item) : f

"""
    add_domain(domain, url; secure = false) -> String

Django's syndication `add_domain`: a URL with a scheme (`http:`, `https:`, `mailto:` ...) stays as it is,
`//host/path` gets `http:` (or `https:`), and a path gets the scheme and `domain`.
"""
function add_domain(domain::AbstractString, url::AbstractString; secure::Bool = false)
    scheme = secure ? "https" : "http"
    occursin(r"^[a-z][a-z0-9+.-]*:"i, url) && return String(url)
    startswith(url, "//") && return scheme * ":" * url
    scheme * "://" * domain * (startswith(url, "/") ? url : "/" * url)
end

"An aware datetime for a feed: naive ones are taken to be in TIME_ZONE (Django's), dates are midnight."
feed_datetime(d::TimeZones.ZonedDateTime) = d
feed_datetime(d::DateTime) = make_aware(d, default_timezone())
feed_datetime(d::Date) = feed_datetime(DateTime(d))
feed_datetime(x) = (d = todatetime(x); d === nothing ? nothing : feed_datetime(d))

# (django.utils.feedgenerator's: a naive datetime as it is, marked -0000 or Z; a date at midnight)
"Django's `rfc2822_date`: `Fri, 14 Nov 2008 13:37:00 +0100` (an aware time's offset; `-0000` for a naive one or a date)."
function rfc2822_date(d)
    dt = d isa TimeZones.ZonedDateTime ? DateTime(d) : todatetime(d)
    Dates.format(dt, "e, dd u yyyy HH:MM:SS") * " " * (d isa TimeZones.ZonedDateTime ? replace(offset_string(d), ":" => "") : "-0000")
end
"Django's `rfc3339_date`: `2008-11-14T13:37:00+02:00` (an aware time's offset; `Z` for a naive one or a date)."
function rfc3339_date(d)
    dt = d isa TimeZones.ZonedDateTime ? DateTime(d) : todatetime(d)
    Dates.format(dt, "yyyy-mm-ddTHH:MM:SS") * (d isa TimeZones.ZonedDateTime ? offset_string(d) : "Z")
end
"Django's `get_tag_uri`: a TagURI for an item's link and date (`tag:example.org,2004-10-25:/foo/bar/headline`)."
function get_tag_uri(url::AbstractString, date)
    m = match(r"^(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?(?://(?:[^@/?#]*@)?(\[[^\]]*\]|[^:/?#]*)(?::\d*)?)?([^?#]*)(?:\?[^#]*)?(?:#(.*))?$", url)
    host, path, frag = lowercase(something(m[1], "")), m[2], something(m[3], "")
    d = date === nothing ? "" : "," * Dates.format(Date(todatetime(date)), "yyyy-mm-dd")
    "tag:$host$d:$path/$frag"
end

# The feed generators (Django's django.utils.feedgenerator) ------------------------------------------------------
#
#     feed = Rss201rev2Feed("Poynter E-Media Tidbits", "http://www.poynter.org/column.asp?id=31",
#                           "A group blog by the sharpest minds in online journalism."; language = "en")
#     add_item!(feed, "Hello", "http://www.holovaty.com/test/", "Testing.")
#     write(io, feed)                      # or write_string(feed)
#
# A custom generator is a struct with `feed` and `items` fields under one of the generator types, with methods of the
# hooks (`root_attributes`, `add_root_elements`, `item_attributes`, `add_item_elements`); `invoke` on the parent type is
# Python's `super()`:
#
#     struct ITunesFeed <: Rss201rev2Feed
#         feed::Dict{String,Any}
#         items::Vector{Dict{String,Any}}
#     end
#     Juango.root_attributes(f::ITunesFeed) =
#         merge(invoke(Juango.root_attributes, Tuple{Rss201rev2Feed}, f), Dict("xmlns:itunes" => "http://www.itunes.com/dtds/podcast-1.0.dtd"))
#     function Juango.add_root_elements(f::ITunesFeed, handler)
#         invoke(Juango.add_root_elements, Tuple{Rss201rev2Feed,Any}, f, handler)
#         Juango.add_quick_element(handler, "itunes:explicit", "clean")
#     end
#     podcast = Feed(...; feed_type = ITunesFeed)

"XML 1.0 can't hold control characters (Django's `UnserializableContentError`)."
struct UnserializableContentError <: Exception
    msg::String
end
UnserializableContentError() = UnserializableContentError("Control characters are not supported in XML 1.0")
Base.showerror(io::IO, e::UnserializableContentError) = print(io, "UnserializableContentError: ", e.msg)
const XML_CONTROL_CHARS = r"[\x00-\x08\x0B-\x0C\x0E-\x1F]"

"""
    SimplerXMLGenerator(io)

The XML writer a feed generator's hooks get as `handler` (Django's `SimplerXMLGenerator`): `start_element(h, name,
attrs)`, `end_element(h, name)`, `add_quick_element(h, name, contents = nothing, attrs = Dict())`, `characters(h, text)`
and `processing_instruction(h, target, data)`. Attributes are written sorted; an element with no content is
self-closing (`<link href="..."/>`); control characters raise `UnserializableContentError`.
"""
mutable struct SimplerXMLGenerator
    io::IO
    pending::Bool
end
SimplerXMLGenerator(io::IO) = SimplerXMLGenerator(io, false)
finish_pending!(h::SimplerXMLGenerator) = (h.pending && (print(h.io, '>'); h.pending = false); nothing)
start_document(h::SimplerXMLGenerator) = print(h.io, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n")
function start_element(h::SimplerXMLGenerator, name, attrs = Dict{String,Any}())
    kv = sort!([(string(k), string(v)) for (k, v) in attrs if v !== nothing]; by = first)
    any(occursin(XML_CONTROL_CHARS, v) for (_, v) in kv) && throw(UnserializableContentError())
    finish_pending!(h)
    print(h.io, '<', name)
    foreach(((k, v),) -> print(h.io, ' ', k, "=\"", xml_escape(v), '"'), kv)
    h.pending = true
    nothing
end
function end_element(h::SimplerXMLGenerator, name)
    h.pending ? print(h.io, "/>") : print(h.io, "</", name, '>')
    h.pending = false
    nothing
end
function characters(h::SimplerXMLGenerator, content)
    (content === nothing || isempty(string(content))) && return nothing
    s = string(content)
    occursin(XML_CONTROL_CHARS, s) && throw(UnserializableContentError())
    finish_pending!(h)
    print(h.io, replace(s, "&" => "&amp;", "<" => "&lt;", ">" => "&gt;"))
    nothing
end
"Markup written as it is (GeoRSS elements, say)."
raw_markup(h::SimplerXMLGenerator, s) = isempty(s) ? nothing : (finish_pending!(h); print(h.io, s); nothing)
function add_quick_element(h::SimplerXMLGenerator, name, contents = nothing, attrs = Dict{String,Any}())
    start_element(h, name, attrs)
    contents === nothing || characters(h, contents)
    end_element(h, name)
end
processing_instruction(h::SimplerXMLGenerator, target, data) = (finish_pending!(h); print(h.io, "<?", target, ' ', data, "?>"); nothing)

"""
    Stylesheet(url, mimetype = "", media = "screen")

An `<?xml-stylesheet?>` for an RSS feed (Django 5.2's): `mimetype` is guessed from the URL when `""` (`text/xsl` for
`.xsl`/`.xslt`), and left out when `nothing`, as is `media`. `url` may be a `reverse_lazy` or a function, read when the
feed is written.
"""
struct Stylesheet
    url::Any
    mimetype::Any
    media::Any
    Stylesheet(url, mt = "", md = "screen"; mimetype = mt, media = md) = new(url, mimetype, media)
end
stylesheet_url(s::Stylesheet) = iri_to_uri(string(s.url isa Function ? s.url() : s.url))
function stylesheet_mimetype(s::Stylesheet, u = nothing)
    s.mimetype == "" || return s.mimetype
    ext = lowercase(splitext(first(split(u === nothing ? stylesheet_url(s) : u, r"[?#]")))[2])
    ext in (".xsl", ".xslt") && return "text/xsl"
    t = get(MIME_TYPES, ext, nothing)
    t === nothing ? nothing : String(strip(first(split(t, ';'))))
end
Base.string(s::Stylesheet) = (u = stylesheet_url(s); String(strip(flatatt(Dict("href" => u, "type" => stylesheet_mimetype(s, u), "media" => s.media)))))
Base.print(io::IO, s::Stylesheet) = print(io, string(s))
Base.show(io::IO, s::Stylesheet) = (u = stylesheet_url(s); print(io, "(", repr(u), ", ", repr(stylesheet_mimetype(s, u)), ", ", repr(s.media), ")"))

"An enclosure (a podcast's audio, say): `Enclosure(url, length, mime_type)`."
struct Enclosure
    url::String
    length::String
    mime_type::String
    Enclosure(url, length, mime_type) = new(iri_to_uri(string(url)), string(length), string(mime_type))
end
as_enclosure(e::Enclosure) = e
as_enclosure(e) = Enclosure(e[1], e[2], e[3])         # (a (url, length, mime_type) tuple)

"""
    SyndicationFeed

The feed generators' type (Django's `django.utils.feedgenerator`): `RssFeed` (`Rss201rev2Feed`, alias
`DefaultFeed`, and `RssUserland091Feed`) and `Atom1Feed`. Each is built as `T(title, link, description; language,
author_email, author_name, author_link, subtitle, categories, feed_url, feed_copyright, feed_guid, ttl, stylesheets,
extra...)` and filled with `add_item!`; `write(io, feed)` and `write_string(feed)` give the XML. A generator has its
values in `feed.feed` and `feed.items` (dictionaries with Django's keys, extra keywords included).
"""
abstract type SyndicationFeed end
abstract type RssFeed <: SyndicationFeed end
abstract type Rss201rev2Feed <: RssFeed end
abstract type RssUserland091Feed <: RssFeed end
abstract type Atom1Feed <: SyndicationFeed end
const DefaultFeed = Rss201rev2Feed
# (the stock generators: the types above are abstract, so custom generators can be subtypes of them)
for (S, T) in ((:BaseSyndicationFeed, :SyndicationFeed), (:StockRss201rev2Feed, :Rss201rev2Feed),
               (:StockRssUserland091Feed, :RssUserland091Feed), (:StockAtom1Feed, :Atom1Feed))
    @eval begin
        struct $S <: $T
            feed::Dict{String,Any}
            items::Vector{Dict{String,Any}}
        end
        stock_feed_type(::Type{$T}) = $S
    end
end
stock_feed_type(::Type{T}) where {T<:SyndicationFeed} = isconcretetype(T) ? T :
    throw(ArgumentError("$T is an abstract feed type: define a struct with feed and items fields under it"))

function (::Type{T})(title, link, description; language = nothing, author_email = nothing, author_name = nothing,
                     author_link = nothing, subtitle = nothing, categories = nothing, feed_url = nothing,
                     feed_copyright = nothing, feed_guid = nothing, ttl = nothing, stylesheets = nothing,
                     kwargs...) where {T<:SyndicationFeed}
    str(s) = s === nothing ? nothing : string(s)
    if stylesheets !== nothing
        stylesheets isa Union{Stylesheet,AbstractString} && throw(ArgumentError("stylesheets should be a list, not $(typeof(stylesheets))"))
        stylesheets = Any[s isa Stylesheet ? s : Stylesheet(s) for s in stylesheets]
    end
    feed = Dict{String,Any}("title" => str(title), "link" => iri_to_uri(str(link)), "description" => str(description),
        "language" => str(language), "author_email" => str(author_email), "author_name" => str(author_name),
        "author_link" => iri_to_uri(str(author_link)), "subtitle" => str(subtitle),
        "categories" => categories === nothing ? String[] : String[string(c) for c in categories],
        "feed_url" => iri_to_uri(str(feed_url)), "feed_copyright" => str(feed_copyright),
        "id" => something(str(feed_guid), str(link), Some(nothing)), "ttl" => str(ttl), "stylesheets" => stylesheets)
    for (k, v) in kwargs
        feed[string(k)] = v
    end
    stock_feed_type(T)(feed, Dict{String,Any}[])
end
(::Type{T})(; title, link, description = nothing, kw...) where {T<:SyndicationFeed} = T(title, link, description; kw...)

"""
    add_item!(feed, title, link, description; author_email, author_name, author_link, pubdate, comments, unique_id,
              unique_id_is_permalink, categories, item_copyright, ttl, updateddate, enclosures, extra...)

Adds an item to a feed generator (Django's `add_item`). `enclosures` are `Enclosure`s or `(url, length, mime_type)`
tuples; extra keywords are kept in the item for a custom generator's `add_item_elements`.
"""
function add_item!(f::SyndicationFeed, title, link, description; author_email = nothing, author_name = nothing,
                   author_link = nothing, pubdate = nothing, comments = nothing, unique_id = nothing,
                   unique_id_is_permalink = nothing, categories = (), item_copyright = nothing, ttl = nothing,
                   updateddate = nothing, enclosures = nothing, kwargs...)
    str(s) = s === nothing ? nothing : string(s)
    item = Dict{String,Any}("title" => str(title), "link" => iri_to_uri(str(link)), "description" => str(description),
        "author_email" => str(author_email), "author_name" => str(author_name), "author_link" => iri_to_uri(str(author_link)),
        "pubdate" => pubdate, "updateddate" => updateddate, "comments" => str(comments), "unique_id" => str(unique_id),
        "unique_id_is_permalink" => unique_id_is_permalink,
        "enclosures" => enclosures === nothing ? Enclosure[] : Enclosure[as_enclosure(e) for e in enclosures],
        "categories" => categories === nothing ? String[] : String[string(c) for c in categories],
        "item_copyright" => str(item_copyright), "ttl" => str(ttl))
    for (k, v) in kwargs
        item[string(k)] = v
    end
    push!(f.items, item)
    f
end
add_item!(f::SyndicationFeed; title, link, description = nothing, kw...) = add_item!(f, title, link, description; kw...)
num_items(f::SyndicationFeed) = length(f.items)

"Extra attributes of the root element (`<channel>`, `<feed>`)."
root_attributes(::SyndicationFeed) = Dict{String,Any}()
"Writes the root element's children (title, link, ...)."
add_root_elements(::SyndicationFeed, handler) = nothing
"Writes the feed's `<?xml-stylesheet?>`s."
add_stylesheets(::SyndicationFeed, handler) = nothing
"Extra attributes of each item's element (`<item>`, `<entry>`)."
item_attributes(::SyndicationFeed, item) = Dict{String,Any}()
"Writes an item's children."
add_item_elements(::SyndicationFeed, handler, item) = nothing
"The generator's Content-Type."
feed_content_type(::RssFeed) = "application/rss+xml; charset=utf-8"
feed_content_type(::Atom1Feed) = "application/atom+xml; charset=utf-8"
Base.write(io::IO, f::SyndicationFeed) = throw(ArgumentError("subtypes of SyndicationFeed must provide a write method"))
"The feed's XML as a string (Django's `writeString`)."
write_string(f::SyndicationFeed) = sprint(write, f)

date_key(d::TimeZones.ZonedDateTime) = DateTime(TimeZones.astimezone(d, UTC_TZ))
date_key(d) = todatetime(d)
"The latest item's `updateddate` or `pubdate`, or now (in UTC) when there are none."
function latest_post_date(f::SyndicationFeed)
    latest = nothing
    for item in f.items, k in ("updateddate", "pubdate")
        d = get(item, k, nothing)
        d === nothing && continue
        (latest === nothing || date_key(d) > date_key(latest)) && (latest = d)
    end
    something(latest, TimeZones.now(UTC_TZ))
end

# (GeoRSS: the Feed view's geometry and item_geometry; Django's gis GeoRSSFeed/GeoAtom1Feed/W3CGeoFeed)
geo_w3c(f::SyndicationFeed) = get(f.feed, "geo_format", nothing) === :w3c
function geo_namespace!(attrs, f::SyndicationFeed)
    fmt = get(f.feed, "geo_format", nothing)
    fmt === nothing && return attrs
    fmt === :w3c ? (attrs["xmlns:geo"] = "http://www.w3.org/2003/01/geo/wgs84_pos#") : (attrs["xmlns:georss"] = "http://www.georss.org/georss")
    attrs
end

function Base.write(io::IO, f::RssFeed)
    h = SimplerXMLGenerator(io)
    start_document(h)
    add_stylesheets(f, h)                   # (before any element)
    start_element(h, "rss", rss_attributes(f))
    start_element(h, "channel", root_attributes(f))
    add_root_elements(f, h)
    write_items(f, h)
    end_element(h, "channel")
    end_element(h, "rss")
end
rss_version(::Rss201rev2Feed) = "2.0"
rss_version(::RssUserland091Feed) = "0.91"
rss_attributes(f::RssFeed) = geo_namespace!(Dict{String,Any}("version" => rss_version(f), "xmlns:atom" => "http://www.w3.org/2005/Atom"), f)
function write_items(f::SyndicationFeed, h)
    tag = f isa Atom1Feed ? "entry" : "item"
    for item in f.items
        start_element(h, tag, item_attributes(f, item))
        add_item_elements(f, h, item)
        end_element(h, tag)
    end
end
add_stylesheets(f::RssFeed, h) = foreach(s -> processing_instruction(h, "xml-stylesheet", string(s)), something(f.feed["stylesheets"], ()))
function add_root_elements(f::RssFeed, h)
    feed = f.feed
    add_quick_element(h, "title", feed["title"])
    add_quick_element(h, "link", feed["link"])
    add_quick_element(h, "description", feed["description"])
    feed["feed_url"] === nothing || add_quick_element(h, "atom:link", nothing, Dict("rel" => "self", "href" => feed["feed_url"]))
    feed["language"] === nothing || add_quick_element(h, "language", feed["language"])
    foreach(c -> add_quick_element(h, "category", c), feed["categories"])
    feed["feed_copyright"] === nothing || add_quick_element(h, "copyright", feed["feed_copyright"])
    add_quick_element(h, "lastBuildDate", rfc2822_date(latest_post_date(f)))
    feed["ttl"] === nothing || add_quick_element(h, "ttl", feed["ttl"])
    raw_markup(h, georss_element(get(feed, "geometry", nothing), geo_w3c(f)))
end
function add_item_elements(::RssUserland091Feed, h, item)
    add_quick_element(h, "title", item["title"])
    add_quick_element(h, "link", item["link"])
    item["description"] === nothing || add_quick_element(h, "description", item["description"])
end
function add_item_elements(f::Rss201rev2Feed, h, item)
    add_quick_element(h, "title", item["title"])
    add_quick_element(h, "link", item["link"])
    item["description"] === nothing || add_quick_element(h, "description", item["description"])
    name, email = item["author_name"], item["author_email"]
    if name !== nothing && email !== nothing
        add_quick_element(h, "author", "$email ($name)")
    elseif email !== nothing
        add_quick_element(h, "author", email)
    elseif name !== nothing             # (RSS's author is an address: a name alone is a dc:creator)
        add_quick_element(h, "dc:creator", name, Dict("xmlns:dc" => "http://purl.org/dc/elements/1.1/"))
    end
    item["pubdate"] === nothing || add_quick_element(h, "pubDate", rfc2822_date(item["pubdate"]))
    item["comments"] === nothing || add_quick_element(h, "comments", item["comments"])
    if item["unique_id"] !== nothing
        perma = get(item, "unique_id_is_permalink", nothing)
        add_quick_element(h, "guid", item["unique_id"], perma isa Bool ? Dict("isPermaLink" => string(perma)) : Dict{String,Any}())
    end
    item["ttl"] === nothing || add_quick_element(h, "ttl", item["ttl"])
    encs = item["enclosures"]
    length(encs) > 1 && throw(ArgumentError(
        "RSS feed items may only have one enclosure, see http://www.rssboard.org/rss-profile#element-channel-item-enclosure"))
    for e in encs
        add_quick_element(h, "enclosure", "", Dict("url" => e.url, "length" => e.length, "type" => e.mime_type))
    end
    foreach(c -> add_quick_element(h, "category", c), item["categories"])
    raw_markup(h, georss_element(get(item, "geometry", nothing), geo_w3c(f)))
end

function Base.write(io::IO, f::Atom1Feed)
    h = SimplerXMLGenerator(io)
    start_document(h)
    start_element(h, "feed", root_attributes(f))
    add_root_elements(f, h)
    write_items(f, h)
    end_element(h, "feed")
end
function root_attributes(f::Atom1Feed)
    attrs = Dict{String,Any}("xmlns" => "http://www.w3.org/2005/Atom")
    f.feed["language"] === nothing || (attrs["xml:lang"] = f.feed["language"])
    geo_namespace!(attrs, f)
end
function atom_author(h, name, email, link)
    name === nothing && return
    start_element(h, "author")
    add_quick_element(h, "name", name)
    email === nothing || add_quick_element(h, "email", email)
    link === nothing || add_quick_element(h, "uri", link)
    end_element(h, "author")
end
function add_root_elements(f::Atom1Feed, h)
    feed = f.feed
    add_quick_element(h, "title", feed["title"])
    add_quick_element(h, "link", "", Dict("rel" => "alternate", "href" => feed["link"]))
    feed["feed_url"] === nothing || add_quick_element(h, "link", "", Dict("rel" => "self", "href" => feed["feed_url"]))
    add_quick_element(h, "id", feed["id"])
    add_quick_element(h, "updated", rfc3339_date(latest_post_date(f)))
    atom_author(h, feed["author_name"], feed["author_email"], feed["author_link"])
    feed["subtitle"] === nothing || add_quick_element(h, "subtitle", feed["subtitle"])
    foreach(c -> add_quick_element(h, "category", "", Dict("term" => c)), feed["categories"])
    feed["feed_copyright"] === nothing || add_quick_element(h, "rights", feed["feed_copyright"])
    raw_markup(h, georss_element(get(feed, "geometry", nothing), geo_w3c(f)))
end
function add_item_elements(f::Atom1Feed, h, item)
    add_quick_element(h, "title", item["title"])
    add_quick_element(h, "link", "", Dict("href" => item["link"], "rel" => "alternate"))
    item["pubdate"] === nothing || add_quick_element(h, "published", rfc3339_date(item["pubdate"]))
    # (Atom requires <updated>: an item with only a publication date has it there; Django leaves it out)
    upd = something(item["updateddate"], item["pubdate"], Some(nothing))
    upd === nothing || add_quick_element(h, "updated", rfc3339_date(upd))
    atom_author(h, item["author_name"], item["author_email"], item["author_link"])
    add_quick_element(h, "id", something(item["unique_id"], Some(nothing)) === nothing ? get_tag_uri(item["link"], item["pubdate"]) : item["unique_id"])
    item["description"] === nothing || add_quick_element(h, "summary", item["description"], Dict("type" => "html"))
    for e in item["enclosures"]
        add_quick_element(h, "link", "", Dict("rel" => "enclosure", "href" => e.url, "length" => e.length, "type" => e.mime_type))
    end
    foreach(c -> add_quick_element(h, "category", "", Dict("term" => c)), item["categories"])
    item["item_copyright"] === nothing || add_quick_element(h, "rights", item["item_copyright"])
    raw_markup(h, georss_element(get(item, "geometry", nothing), geo_w3c(f)))
end

"The generator type of a Feed's `feed_type`: `:rss`, `:atom`, `:rss091`, or a `SyndicationFeed` type."
function feed_generator_type(t)
    t === :rss && return Rss201rev2Feed
    t === :atom && return Atom1Feed
    t === :rss091 && return RssUserland091Feed
    t isa Type && t <: SyndicationFeed && return t
    throw(ArgumentError("feed_type must be :rss, :atom, :rss091 or a SyndicationFeed type, not $(repr(t))"))
end

"The template context of a feed's `title_template`/`description_template` (Django's `Feed.get_context_data`)."
feed_context_data(; item = nothing, site = nothing, kw...) = Dict{String,Any}("obj" => item, "site" => site)

kwargs_of(d) = d === nothing ? () : (Symbol(k) => v for (k, v) in pairs(d))

"""
    get_feed(feed::Feed, obj, req) -> SyndicationFeed

The feed's generator, filled with its items (Django's `Feed.get_feed`): what the view writes.
"""
function get_feed(f::Feed, obj, req::Request)
    site = site_domain(req)
    abs_(u) = u === nothing ? nothing : add_domain(site, string(u); secure = is_secure(req))
    desc = feed_value(f.description, obj)
    geo = f.geometry !== nothing || f.item_geometry !== nothing
    gen = feed_generator_type(f.feed_type)(feed_value(f.title, obj), abs_(feed_value(f.link, obj)), something(desc, "");
        # (the subtitle defaults to the description: Atom has no description)
        subtitle = something(feed_value(f.subtitle, obj), desc === nothing || isempty(string(desc)) ? nothing : desc, Some(nothing)),
        language = something(feed_value(f.language, obj), get_language()),
        feed_url = abs_(something(feed_value(f.feed_url, obj), full_path(req))),
        author_name = feed_value(f.author_name, obj), author_link = feed_value(f.author_link, obj),
        author_email = feed_value(f.author_email, obj), categories = feed_value(f.categories, obj),
        feed_copyright = feed_value(f.feed_copyright, obj), feed_guid = feed_value(f.feed_guid, obj),
        ttl = feed_value(f.ttl, obj), stylesheets = feed_value(f.stylesheets, obj),
        geo_format = geo ? f.geo_format : nothing, geometry = feed_value(f.geometry, obj),
        kwargs_of(f.feed_extra_kwargs === nothing ? nothing : feed_value(f.feed_extra_kwargs, obj))...)
    load_tpl(name) = name === nothing ? nothing : try load_template(name) catch e
        e isa TemplateDoesNotExist || rethrow(); nothing end         # (a missing template: the item option, as Django)
    title_tpl, desc_tpl = load_tpl(f.title_template), load_tpl(f.description_template)
    function item_link(item)
        l = item_attr(f.item_link, item, nothing)
        l !== nothing && return l
        item isa AbstractString && return item
        u = absolute_url(item)
        u === nothing && throw(ImproperlyConfigured("Give your $(nameof(typeof(item))) class a get_absolute_url() method, or define an item_link in your Feed."))
        u
    end
    function enclosures(item)
        encs = item_attr(f.item_enclosures, item)
        encs === nothing || return Enclosure[(e = as_enclosure(x); Enclosure(abs_(e.url), e.length, e.mime_type)) for x in encs]
        url = item_attr(f.item_enclosure_url, item)
        (url === nothing || isempty(string(url))) && return Enclosure[]
        [Enclosure(abs_(url), something(item_attr(f.item_enclosure_length, item), ""), something(item_attr(f.item_enclosure_mime_type, item), ""))]
    end
    aware(d) = d === nothing ? nothing : feed_datetime(d)
    for item in feed_value(f.items, obj)
        ctx = title_tpl === nothing && desc_tpl === nothing ? nothing :
              (f.get_context_data === nothing ? feed_context_data : f.get_context_data)(; item, site, obj, request = req)
        # (the default title is the item's string, HTML-escaped: double-escaped in the XML, as Django's item_title)
        title = title_tpl !== nothing ? render(title_tpl, ctx; request = req) :
                f.item_title === nothing ? escape_html(string(item)) : item_attr(f.item_title, item)
        description = desc_tpl === nothing ? item_attr(f.item_description, item) : render(desc_tpl, ctx; request = req)
        link = abs_(item_link(item))
        author = item_attr(f.item_author_name, item)
        guid = item_attr(f.item_guid, item)
        perma = item_attr(f.item_guid_is_permalink, item)
        # (a guid other than the link isn't a permalink unless item_guid_is_permalink says so; Django leaves it unsaid)
        perma === nothing && guid !== nothing && (perma = false)
        add_item!(gen, title, link, description; unique_id = something(guid, link), unique_id_is_permalink = perma,
            enclosures = enclosures(item), pubdate = aware(item_attr(f.item_pubdate, item)),
            updateddate = aware(item_attr(f.item_updateddate, item)), author_name = author,
            author_email = author === nothing ? nothing : item_attr(f.item_author_email, item),
            author_link = author === nothing ? nothing : item_attr(f.item_author_link, item),
            comments = item_attr(f.item_comments, item), categories = item_attr(f.item_categories, item),
            item_copyright = item_attr(f.item_copyright, item),
            geometry = item_attr(f.item_geometry, item),
            kwargs_of(f.item_extra_kwargs === nothing ? nothing : item_attr(f.item_extra_kwargs, item))...)
    end
    gen
end

function (f::Feed)(req::Request; kw...)
    obj = f.get_object === nothing ? nothing : f.get_object(req; kw...)
    gen = get_feed(f, obj, req)
    resp = HttpResponse(write_string(gen); content_type = feed_content_type(gen))
    if f.item_pubdate !== nothing || f.item_updateddate !== nothing     # (for ConditionalGetMiddleware's 304s)
        latest = latest_post_date(gen)
        setheader!(resp, "Last-Modified", http_date(date_key(latest)))
    end
    resp
end

"GeoRSS coordinates: each `(x, y)` as `lat lon`, Django's \"%f %f\"."
georss_coords(cs) = join((@sprintf("%f %f", Float64(c[2]), Float64(c[1])) for c in cs), " ")
georss_point(c, w3c) = w3c ? "<geo:lat>$(@sprintf("%f", Float64(c[2])))</geo:lat><geo:lon>$(@sprintf("%f", Float64(c[1])))</geo:lon>" :
                       "<georss:point>$(georss_coords((c,)))</georss:point>"
"""A feed's or an item's geometry as GeoRSS (or W3C Geo) elements (Django's `GeoFeedMixin.add_georss_element`): a
geometry, `(x, y)`, a box `(xmin, ymin, xmax, ymax)` or `((xmin, ymin), (xmax, ymax))`."""
function georss_element(geom, w3c::Bool)
    geom === nothing && return ""
    if geom isa Union{Tuple,AbstractVector}
        box = nothing
        if first(geom) isa Union{Tuple,AbstractVector}
            length(geom) == 2 || throw(ArgumentError("Only should be two sets of coordinates."))
            box = geom
        elseif length(geom) == 2
            return georss_point(geom, w3c)
        elseif length(geom) == 4
            box = ((geom[1], geom[2]), (geom[3], geom[4]))
        else
            throw(ArgumentError("Only should be 2 or 4 numeric elements."))
        end
        w3c && throw(ArgumentError("Cannot use simple GeoRSS box in W3C Geo feeds."))
        return "<georss:box>$(georss_coords(box))</georss:box>"
    end
    georss_geometry(geom, w3c)                         # (JuangoGIS's geometries)
end
