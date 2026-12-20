# Rich text (Wagtail's wagtail.rich_text): HTML stored with placeholders for what can change (a link to a page is
# `<a linktype="page" id="3">`, an image `<embed embedtype="image" id="7" format="left" alt="..."/>`), expanded into
# front-end HTML when it's shown (`expand_db_html`, the `richtext` filter, a `RichText` value in a template).

"""
    RichText(source)

A rich text value (a `RichTextBlock`'s): `source` is the HTML as stored. In a template it shows as its front-end HTML
(`expand_db_html(source)`); `isempty(rt)` when there's no source.
"""
struct RichText
    source::String
end
RichText(::Nothing) = RichText("")
RichText(r::RichText) = r
RichText(s::AbstractString) = RichText(String(s))
Base.:(==)(a::RichText, b::RichText) = a.source == b.source
Base.hash(r::RichText, h::UInt) = hash(r.source, hash(:RichText, h))
Base.isempty(r::RichText) = isempty(r.source)
Juango.__html__(r::RichText) = expand_db_html(r.source)
Base.show(io::IO, r::RichText) = print(io, "RichText(", repr(r.source), ")")
Base.print(io::IO, r::RichText) = print(io, expand_db_html(r.source))

const FIND_A_TAG = r"<a(\b[^>]*)>"
const FIND_EMBED_TAG = r"<embed(\b[^>]*)/>"
const FIND_ATTRS = r"([\w-]+)\=\"([^\"]*)\""

"A tag's attributes as a Dict of unescaped strings (Wagtail's `extract_attrs`)."
function extract_attrs(s::AbstractString)
    d = Dict{String,String}()
    for m in eachmatch(FIND_ATTRS, s)
        d[m.captures[1]] = replace(m.captures[2], "&lt;" => "<", "&gt;" => ">", "&quot;" => "\"", "&amp;" => "&")
    end
    d
end

"""
The link handlers by `linktype` (Wagtail's `register_rich_text_features` link rules): each takes the list of
attribute Dicts of a text's links of that type and returns the opening tags that replace them. `"page"` is built in.
"""
const LINK_HANDLERS = Dict{String,Function}()
"The embed handlers by `embedtype`: each takes a list of attribute Dicts and returns the HTML for each."
const EMBED_HANDLERS = Dict{String,Function}()

"""
    register_link_handler!(linktype, f)
    register_embed_handler!(embedtype, f)

Expand `<a linktype="linktype" ...>` (or `<embed embedtype="embedtype" .../>`) in rich text: `f(attrs_list)` gets
every such tag's attributes (a Vector of Dicts, so a handler can fetch all its objects in one query) and returns
the HTML for each, in order.
"""
register_link_handler!(linktype::AbstractString, f::Function) = (LINK_HANDLERS[String(linktype)] = f; nothing)
register_embed_handler!(embedtype::AbstractString, f::Function) = (EMBED_HANDLERS[String(embedtype)] = f; nothing)

"Pages' links: `<a href=\"url\">` for each, or `<a>` for a page that's gone (one query, as Wagtail's)."
function page_link_handler(attrs_list)
    ids = [tryparse(Int, get(a, "id", "")) for a in attrs_list]
    found = Dict{Int,Any}()
    wanted = Int[i for i in ids if i !== nothing]
    if !isempty(wanted)
        for p in specific(filter(objects(Page); id__in = wanted))
            found[p.id] = p
        end
    end
    String[(i === nothing || !haskey(found, i)) ? "<a>" :
           (u = page_url(found[i]); u === nothing ? "<a>" : "<a href=\"" * Juango.escape_html(u) * "\">")
           for i in ids]
end

function link_type(attrs)
    haskey(attrs, "linktype") && return attrs["linktype"]
    href = get(attrs, "href", "")
    isempty(href) && return nothing
    (startswith(href, "http:") || startswith(href, "https:")) && return "external"
    startswith(href, "mailto:") && return "email"
    startswith(href, "#") && return "anchor"
    nothing
end

# Replace each tag `rx` finds, grouped by its type, with what that type's handler gives (`unknown(type, n)` when there's
# none: nothing leaves the tags as they are).
function rewrite_tags(html::AbstractString, rx::Regex, typeof_tag, handlers, unknown)
    groups = Dict{String,Vector{Tuple{UnitRange{Int},Dict{String,String}}}}()
    for m in eachmatch(rx, html)
        attrs = extract_attrs(m.captures[1])
        t = typeof_tag(attrs)
        t === nothing && continue
        push!(get!(groups, t, Tuple{UnitRange{Int},Dict{String,String}}[]), (m.offset:(m.offset + ncodeunits(m.match) - 1), attrs))
    end
    isempty(groups) && return String(html)
    reps = Tuple{UnitRange{Int},String}[]
    for (t, ms) in groups
        h = get(handlers, t, nothing)
        out = h === nothing ? unknown(t, length(ms)) : h([a for (_, a) in ms])
        out === nothing && continue
        for ((r, _), s) in zip(ms, out)
            push!(reps, (r, String(s)))
        end
    end
    sort!(reps; by = first ∘ first)
    io = IOBuffer()
    pos = 1
    for (r, s) in reps
        write(io, SubString(html, pos, prevind(html, first(r))))
        write(io, s)
        pos = last(r) + 1
    end
    pos <= ncodeunits(html) && write(io, SubString(html, pos))
    String(take!(io))
end

"""
    expand_db_html(html) -> String

Rich text as stored, made front-end HTML (Wagtail's `expand_db_html`): each `<a linktype="...">` becomes what its
link handler gives (a link of an unknown type becomes `<a>`; plain `href` links are kept), each `<embed embedtype=...
/>` what its embed handler gives (nothing for an unknown type).
"""
function expand_db_html(html::AbstractString)
    html = rewrite_tags(html, FIND_A_TAG, link_type, LINK_HANDLERS,
                        (t, n) -> t in ("email", "external", "anchor") ? nothing : fill("<a>", n))
    rewrite_tags(html, FIND_EMBED_TAG, a -> get(a, "embedtype", nothing), EMBED_HANDLERS, (t, n) -> fill("", n))
end
expand_db_html(::Nothing) = ""

"""
    text_for_indexing(html) -> String

Rich text as plain text for search (Wagtail's `get_text_for_indexing`): the tags stripped, with a space after
each paragraph, heading, list item, blockquote and line break so their words don't run together.
"""
function text_for_indexing(html::AbstractString)
    s = replace(html, r"(</(p|h\d|li|blockquote)>)"i => s"\1 ")
    s = replace(s, r"(<(br|hr)\s*/>)"i => s"\1 ")
    Juango.html_unescape(strip(String(Juango.strip_tags(s))))
end

"""
    richtext_filter(value)

The `richtext` template filter (`{{ page.body|richtext }}`): a rich text field's stored HTML as front-end HTML.
A `RichText` shows as itself; nothing as "".
"""
richtext_filter(v, _ = nothing) = v === nothing ? SafeString("") : v isa RichText ? SafeString(Juango.__html__(v)) :
    v isa AbstractString ? SafeString(expand_db_html(v)) :
    throw(ArgumentError("richtext filter expected a string or RichText, got $(repr(v))"))

"""
    RichTextField(; features = nothing, kw...)

A model field of rich text (Wagtail's `RichTextField`): a text column holding the stored HTML. Show it with
`{{ page.body|richtext }}`. `features` names the editor's features (kept for the editor).
"""
function RichTextField(; features = nothing, get_prep_value = richtext_prep_value, kw...)
    f = Juango.TextField(; get_prep_value, kw...)
    f.widget === nothing && (f.widget = RichTextArea(features))  # (admin/block_forms.jl: the editor)
    features === nothing || (RICHTEXT_FEATURES[f] = String[string(x) for x in features])
    f
end
"""
    NoFutureDateValidator(; message = nothing)

A validator for date fields that refuses dates after today (Wagtail's `wagtail.fields.NoFutureDateValidator`): code
\"future_date\", \"Date cannot be in the future.\". An empty value passes (the field's `required` deals with it).

    date = DateField(validators = [NoFutureDateValidator()])
"""
struct NoFutureDateValidator <: Juango.Validator
    message::Any
    code::String
end
NoFutureDateValidator(; message = nothing) = NoFutureDateValidator(message, "future_date")
function Juango.validation_error(v::NoFutureDateValidator, x)
    (x === nothing || x === missing || x == "") && return nothing
    d = x isa DateTime ? Date(x) : x
    d isa Date && d > Dates.today() ? (v.code, v.message === nothing ? gettext("Date cannot be in the future.") : string(v.message)) : nothing
end
"A `RichText` value saved or looked up in a `RichTextField`: its stored HTML (every backend binds it as text)."
richtext_prep_value(v) = v isa RichText ? v.source : v
"The `features` of each `RichTextField` given them."
const RICHTEXT_FEATURES = IdDict{Any,Vector{String}}()
