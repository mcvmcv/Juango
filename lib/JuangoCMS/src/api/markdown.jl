# Rich text as Markdown (Wagtail's wagtail/admin/rich_text/converters/markdown_db.py, from_database_format): the API's
# `db_markdown` and `markdown` rich text formats. The stored HTML is read as Wagtail's editor reads it (its ContentState:
# blocks of text with inline styles and entities, only the field's features kept), then written as Markdown, as
# draftjs_exporter's Markdown exporter does:
#
#     markdown_from_database_format("<p>Hello <b>bold</b></p><h2>T</h2>")              # "Hello **bold**\n\n## T\n\n"
#     markdown_from_database_format("<p><a linktype=\"page\" id=\"2\">home</a></p>")   # "[home](wagtail://page?id=2)\n\n"
#     markdown_from_database_format(html; resolved = true)                              # links, documents and images by URL
#
# `resolved = false` (db_markdown) keeps references to pages, documents, images and media as `wagtail://` URLs and line
# breaks as bare newlines, so it round-trips; `resolved = true` (markdown) gives their public URLs, as `expand_db_html`
# does for HTML (a page or document that's gone becomes plain text). Markdown input (Wagtail's to_database_format, for the
# v3 API's writes) isn't here.

"An entity of the content (Wagtail's ContentState entities): a link, a document link, an image, a media embed or a rule."
struct MdEntity
    type::Symbol                          # :link, :document, :image, :embed, :hr
    data::Dict{String,Any}
end
"A run of text with its inline styles and the entity it's part of."
struct MdSeg
    text::String
    styles::Vector{Symbol}                # :bold, :italic, :strikethrough, :code, :superscript, :subscript
    entity::Union{Nothing,MdEntity}
end
"A block of the content: a paragraph (:unstyled), a heading, a list item (:ul, :ol), a quote, code, or an atomic entity."
mutable struct MdBlock
    type::Symbol
    level::Int                            # (a heading's)
    depth::Int                            # (a list item's)
    segs::Vector{MdSeg}
    entity::Union{Nothing,MdEntity}       # (an atomic block's)
end
MdBlock(type::Symbol; level::Int = 0, depth::Int = 0) = MdBlock(type, level, depth, MdSeg[], nothing)

mutable struct MdState
    features::Set{String}
    blocks::Vector{MdBlock}
    current::Union{Nothing,MdBlock}
    resume::Union{Nothing,MdBlock}        # (the block an atomic entity interrupted: its text goes on in a block like it)
    lists::Vector{Symbol}                 # (the enclosing ul/ol elements)
end

md_text_of(b::MdBlock) = join(s.text for s in b.segs)

const MD_INLINE_STYLES = Dict("b" => (:bold, "bold"), "strong" => (:bold, "bold"), "i" => (:italic, "italic"), "em" => (:italic, "italic"),
                              "code" => (:code, "code"), "s" => (:strikethrough, "strikethrough"), "del" => (:strikethrough, "strikethrough"),
                              "sup" => (:superscript, "superscript"), "sub" => (:subscript, "subscript"))

function md_open_block!(st::MdState, b::MdBlock)
    md_close_block!(st)
    push!(st.blocks, b)
    st.current = b
end
function md_close_block!(st::MdState)
    b = st.current
    b === nothing && return
    # (trailing spaces dropped, as the editor's)
    while !isempty(b.segs) && endswith(b.segs[end].text, ' ')
        s = b.segs[end]
        t = rstrip(==(' '), s.text)
        isempty(t) ? pop!(b.segs) : (b.segs[end] = MdSeg(String(t), s.styles, s.entity))
    end
    st.current = nothing
end

function md_add_text!(st::MdState, text::AbstractString, styles, entity)
    content = replace(String(text), r"[ \t\n\r\f]+" => " ")
    if st.current === nothing
        if st.resume !== nothing
            r = st.resume
            md_open_block!(st, MdBlock(r.type; level = r.level, depth = r.depth))
        else
            strip(content) == "" && return
            md_open_block!(st, MdBlock(:unstyled))
        end
    end
    b = st.current
    t = md_text_of(b)
    (isempty(t) || endswith(t, ' ') || endswith(t, '\n')) && (content = lstrip(==(' '), content))
    isempty(content) || push!(b.segs, MdSeg(String(content), copy(styles), entity))
end
function md_add_break!(st::MdState, styles, entity)
    st.current === nothing && return
    push!(st.current.segs, MdSeg("\n", copy(styles), entity))
end
function md_add_atomic!(st::MdState, e::MdEntity)
    interrupted = st.current
    md_close_block!(st)
    b = MdBlock(:atomic)
    b.entity = e
    push!(st.blocks, b)
    interrupted === nothing || (st.resume = interrupted)
end

"The entity of a stored link, by its link type (Wagtail's contentstate link handlers): nothing for a link of a feature that's off."
function md_link_entity(st::MdState, t::HTag)
    lt = attr(t, "linktype")
    if lt === nothing
        ("link" in st.features && has_attr(t, "href")) || return nothing
        return MdEntity(:link, Dict{String,Any}("url" => attr(t, "href")))
    elseif lt == "page"
        "link" in st.features || return nothing
        id = tryparse(Int, something(attr(t, "id"), ""))
        id === nothing && return MdEntity(:link, Dict{String,Any}())
        p = first(filter(objects(Page); id = id))
        p === nothing && return MdEntity(:link, Dict{String,Any}("id" => id))
        url = try
            page_url(specific(p))
        catch e
            e isa NoReverseMatch || rethrow()
            nothing
        end
        return MdEntity(:link, Dict{String,Any}("id" => id, "url" => url))
    elseif lt == "document"
        "document-link" in st.features || return nothing
        id = tryparse(Int, something(attr(t, "id"), ""))
        d = id === nothing ? nothing : first(filter(objects(get_document_model()); id = id))
        d === nothing && return MdEntity(:document, Dict{String,Any}("id" => id))
        return MdEntity(:document, Dict{String,Any}("id" => id, "url" => document_url(d)))
    end
    nothing
end

"The entity of a stored embed (Wagtail's image and media embed handlers), or nothing."
function md_embed_entity(st::MdState, t::HTag)
    et = attr(t, "embedtype")
    if et == "image"
        "image" in st.features || return nothing
        id = tryparse(Int, something(attr(t, "id"), ""))
        img = id === nothing ? nothing : first(filter(objects(get_image_model()); id = id))
        data = Dict{String,Any}("id" => something(id, attr(t, "id")), "alt" => attr(t, "alt"), "format" => attr(t, "format"))
        if img !== nothing
            f = try
                get_image_format(something(attr(t, "format"), ""))
            catch e
                e isa KeyError || rethrow()
                nothing
            end
            if f !== nothing
                data["format"] = f.name
                data["src"] = get_rendition_or_not_found(img, f.filter_spec).file.url
            end
        end
        return MdEntity(:image, data)
    elseif et == "media"
        "embed" in st.features || return nothing
        return MdEntity(:embed, Dict{String,Any}("url" => attr(t, "url")))
    end
    nothing
end

function md_walk!(st::MdState, n::HText, styles, entity)
    md_add_text!(st, n.text, styles, entity)
end
function md_walk!(st::MdState, t::HTag, styles, entity)
    name = t.name
    fs = st.features
    walk_children(sty = styles, ent = entity) = foreach(c -> md_walk!(st, c, sty, ent), t.children)
    heading = match(r"^h([1-6])$", name)
    if name == "br"
        md_add_break!(st, styles, entity)
    elseif name == "p" || (heading !== nothing && name in fs) || (name == "blockquote" && "blockquote" in fs) ||
           (name == "li" && !isempty(st.lists))
        b = name == "p" ? MdBlock(:unstyled) : heading !== nothing ? MdBlock(:heading; level = parse(Int, heading[1])) :
            name == "blockquote" ? MdBlock(:blockquote) : MdBlock(st.lists[end]; depth = length(st.lists) - 1)
        md_open_block!(st, b)
        walk_children()
        md_close_block!(st)
        st.resume = nothing
    elseif name in ("ul", "ol") && name in fs
        md_close_block!(st)
        push!(st.lists, Symbol(name))
        walk_children()
        pop!(st.lists)
    elseif haskey(MD_INLINE_STYLES, name) && MD_INLINE_STYLES[name][2] in fs
        s = MD_INLINE_STYLES[name][1]
        walk_children(s in styles ? styles : vcat(styles, [s]))
    elseif name == "a"
        e = md_link_entity(st, t)
        walk_children(styles, e === nothing ? entity : e)
    elseif name == "embed"
        e = md_embed_entity(st, t)
        e === nothing || md_add_atomic!(st, e)
    elseif name == "hr"
        "hr" in fs && md_add_atomic!(st, MdEntity(:hr, Dict{String,Any}()))
    else
        walk_children()
    end
end

# --- writing Markdown (draftjs_exporter's Markdown exporter, with Wagtail's entity decorators) ------------------------

"Text with Markdown's special characters escaped (as draftjs_exporter's `md_escape_text`)."
function md_escape_text(s::AbstractString)
    out = IOBuffer()
    for c in s
        c in ('\\', '`', '*', '_', '[', ']', '<', '~') && write(out, '\\')
        write(out, c)
    end
    String(take!(out))
end
"A link destination: in `<>` when it has spaces, its parentheses escaped."
function md_link_destination(url::AbstractString)
    occursin(r"[\s<>]", url) && return "<" * replace(url, "<" => "%3C", ">" => "%3E") * ">"
    replace(url, "(" => "\\(", ")" => "\\)")
end
"Percent-encode a query value as Python's `quote(s, safe=\"\")`."
function md_quote(s::AbstractString)
    out = IOBuffer()
    for b in codeunits(String(s))
        c = Char(b)
        if ('A' <= c <= 'Z') || ('a' <= c <= 'z') || ('0' <= c <= '9') || c in ('_', '.', '-', '~')
            write(out, c)
        else
            print(out, '%', uppercase(string(b; base = 16, pad = 2)))
        end
    end
    String(take!(out))
end
"A `wagtail://kind?k=v` reference (Wagtail's `wagtail_ref`)."
md_wagtail_ref(kind, params::Pair...) = "wagtail://" * kind * "?" * join((k * "=" * md_quote(string(something(v, ""))) for (k, v) in params), "&")

const MD_STYLE_ORDER = (:bold, :italic, :strikethrough, :code, :superscript, :subscript)
const MD_STYLE_MARKS = Dict(:bold => ("**", "**"), :italic => ("*", "*"), :strikethrough => ("~~", "~~"), :code => ("`", "`"),
                            :superscript => ("<sup>", "</sup>"), :subscript => ("<sub>", "</sub>"))

"A run of styled text: its markers around it, the spaces at its ends outside them (CommonMark's emphasis can't start or end on one)."
function md_styled(seg::MdSeg, resolved::Bool)
    text = :code in seg.styles ? seg.text : md_escape_text(seg.text)
    text = replace(text, "\n" => resolved ? "\\\n" : "\n")
    isempty(seg.styles) && return text
    m = match(r"^(\s*)(.*?)(\s*)$"s, text)
    lead, core, trail = m[1], m[2], m[3]
    isempty(core) && return text
    styles = [s for s in MD_STYLE_ORDER if s in seg.styles]
    lead * join(MD_STYLE_MARKS[s][1] for s in styles) * core * join(MD_STYLE_MARKS[s][2] for s in reverse(styles)) * trail
end

"A link entity's text as Markdown (Wagtail's `_resolved_link`, `_page_or_external_ref_link` and `_document_ref_link`)."
function md_decorate(e::MdEntity, inner::AbstractString, resolved::Bool)
    url = get(e.data, "url", nothing)
    if resolved
        (url === nothing || isempty(string(url))) && return inner
        return "[" * inner * "](" * md_link_destination(string(url)) * ")"
    end
    e.type === :document && return "[" * inner * "](" * md_wagtail_ref("document", "id" => get(e.data, "id", nothing)) * ")"
    id = get(e.data, "id", nothing)
    id === nothing || return "[" * inner * "](" * md_wagtail_ref("page", "id" => id) * ")"
    "[" * inner * "](" * md_link_destination(string(something(url, ""))) * ")"
end

function md_block_text(b::MdBlock, resolved::Bool)
    out = IOBuffer()
    i = 1
    segs = b.segs
    while i <= length(segs)
        e = segs[i].entity
        j = i
        while j < length(segs) && segs[j + 1].entity === e
            j += 1
        end
        inner = join(md_styled(s, resolved) for s in segs[i:j])
        write(out, e === nothing ? inner : md_decorate(e, inner, resolved))
        i = j + 1
    end
    String(take!(out))
end

"An atomic block's entity as Markdown (Wagtail's image, media and rule decorators)."
function md_atomic(e::MdEntity, resolved::Bool)
    e.type === :hr && return "---"
    if e.type === :image
        alt = md_escape_text(string(something(get(e.data, "alt", nothing), "")))
        src = get(e.data, "src", nothing)
        resolved && src !== nothing && return "![" * alt * "](" * md_link_destination(string(src)) * ")"
        return "![" * alt * "](" * md_wagtail_ref("image", "id" => get(e.data, "id", nothing), "format" => get(e.data, "format", nothing)) * ")"
    end
    url = string(something(get(e.data, "url", nothing), ""))
    label = md_escape_text(string(something(get(e.data, "title", nothing), url)))
    resolved && return "[" * label * "](" * md_link_destination(url) * ")"
    "![" * label * "](" * md_wagtail_ref("media", "url" => url) * ")"
end

"A line break at the end of a block has no Markdown form (Wagtail's `strip_trailing_line_breaks`)."
function md_strip_trailing_breaks!(b::MdBlock)
    while !isempty(b.segs) && endswith(b.segs[end].text, '\n')
        s = b.segs[end]
        t = rstrip(==('\n'), s.text)
        isempty(t) ? pop!(b.segs) : (b.segs[end] = MdSeg(String(t), s.styles, s.entity))
    end
end

md_is_list(b::MdBlock) = b.type === :ul || b.type === :ol

function md_render(blocks::Vector{MdBlock}, resolved::Bool)
    out = IOBuffer()
    prev = nothing
    counters = Dict{Int,Int}()
    for b in blocks
        resolved && md_strip_trailing_breaks!(b)
        if prev !== nothing
            sep = md_is_list(prev) && md_is_list(b) && (prev.type === b.type || prev.depth != b.depth) ? "\n" :
                  prev.type === :blockquote && b.type === :blockquote ? "\n>\n" : "\n\n"
            write(out, sep)
        end
        md_is_list(b) || empty!(counters)
        if b.type === :atomic
            write(out, md_atomic(b.entity, resolved))
        elseif b.type === :heading
            write(out, "#"^b.level, " ", md_block_text(b, resolved))
        elseif b.type === :ul
            for d in collect(keys(counters))
                d >= b.depth && delete!(counters, d)
            end
            write(out, "  "^b.depth, "- ", md_block_text(b, resolved))
        elseif b.type === :ol
            for d in collect(keys(counters))
                d > b.depth && delete!(counters, d)
            end
            continuing = prev !== nothing && md_is_list(prev) && ((prev.type === :ol && prev.depth == b.depth) || prev.depth > b.depth)
            continuing || (counters[b.depth] = 0)
            n = counters[b.depth] = get(counters, b.depth, 0) + 1
            write(out, "   "^b.depth, string(n), ". ", md_block_text(b, resolved))
        elseif b.type === :blockquote
            write(out, join(("> " * l for l in split(md_block_text(b, resolved), '\n')), "\n"))
        else
            write(out, md_block_text(b, resolved))
        end
        prev = b
    end
    String(take!(out))
end

"""
    markdown_from_database_format(html; resolved = false, features = nothing) -> String

Stored rich text as Markdown (Wagtail's `MarkdownConverter(features).from_database_format(html, resolved=...)`):
`features` are the field's (the default features when nothing); what they don't include is kept as plain text.
"""
function markdown_from_database_format(html::AbstractString; resolved::Bool = false, features = nothing)
    fs = Set{String}(features === nothing ? DEFAULT_RICHTEXT_FEATURES : String[string(f) for f in features])
    st = MdState(fs, MdBlock[], nothing, nothing, Symbol[])
    for c in parse_html_tree(html).children
        md_walk!(st, c, Symbol[], nothing)
    end
    md_close_block!(st)
    filter!(b -> b.type === :atomic || !isempty(b.segs), st.blocks)
    md = strip(==('\n'), md_render(st.blocks, resolved))
    isempty(md) ? "" : md * "\n\n"
end
