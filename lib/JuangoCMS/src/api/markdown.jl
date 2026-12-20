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
# does for HTML (a page or document that's gone becomes plain text).
#
# Markdown input (Wagtail's `MarkdownConverter.to_database_format`, draftjs_exporter's Markdown importer) reads the same
# Markdown back into stored HTML, `wagtail://` references becoming page and document links, image and media embeds:
#
#     markdown_to_database_format("**bold** [home](wagtail://page?id=3)")   # "<p><b>bold</b> <a linktype=\"page\" id=\"3\">home</a></p>"
#
# It reads CommonMark's paragraphs, ATX headings, quotes, fenced code, lists, rules, emphasis, code spans, links and
# images (and `<sup>`/`<sub>`); other constructs (setext headings, tables, reference links, raw HTML) stay text. Its HTML
# isn't sanitised: `convert_rich_text_input` (serializers.jl) cleans it to a field's features, reporting what it removes.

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
        return MdEntity(:embed, md_media_data(attr(t, "url")))
    end
    nothing
end

"""
A media embed's entity data (Wagtail's MediaEmbedElementHandler): with the "cmsembeds" app, the embed's (its title is
the Markdown's label), else only the URL.
"""
function md_media_data(url)
    d = Dict{String,Any}("url" => url)
    (url === nothing || !Juango.is_installed("cmsembeds")) && return d
    try
        e = get_embed(string(url))
        merge!(d, Dict{String,Any}("embedType" => e.type, "url" => e.url, "providerName" => e.provider_name,
                                   "authorName" => e.author_name, "thumbnail" => e.thumbnail_url, "title" => e.title))
    catch err
        err isa EmbedException || rethrow()
    end
    d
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
    title = get(e.data, "title", nothing)
    label = md_escape_text(title === nothing || isempty(string(title)) ? url : string(title))       # (Wagtail's `title or url`)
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

# --- reading Markdown (Wagtail's MarkdownConverter.to_database_format, draftjs_exporter's MarkdownImporter) -------------

"A Markdown reference that can't be stored (draftjs_exporter's `MarkdownParseError`): its message, and its line when known."
struct MarkdownParseError <: Exception
    message::String
    line::Union{Nothing,Int}
end
MarkdownParseError(message::AbstractString) = MarkdownParseError(String(message), nothing)
Base.showerror(io::IO, e::MarkdownParseError) = print(io, e.message, e.line === nothing ? "" : " (line $(e.line))")

"""
    MarkdownConverter(features = nothing)

Rich text to and from Markdown (Wagtail's `MarkdownConverter`): `to_database_format(c, markdown)` (stored HTML, not
sanitised) and `from_database_format(c, html; resolved)` (`markdown_from_database_format` with the features).
"""
struct MarkdownConverter
    features::Union{Nothing,Vector{String}}
end
MarkdownConverter() = MarkdownConverter(nothing)
MarkdownConverter(features::AbstractVector) = MarkdownConverter(String[string(f) for f in features])
to_database_format(c::MarkdownConverter, md::AbstractString) = markdown_to_database_format(md)
from_database_format(c::MarkdownConverter, html::AbstractString; resolved::Bool) =
    markdown_from_database_format(html; resolved = resolved, features = c.features)

const MD_PUNCT = "!\"#\$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
const MD_FENCE_RE = r"^ {0,3}(`{3,}|~{3,})(.*)$"
const MD_HR_RE = r"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"
const MD_HEADING_RE = r"^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$"
const MD_QUOTE_RE = r"^ {0,3}>[ ]?(.*)$"
const MD_ITEM_RE = r"^([ \t]*)([-*+]|[0-9]{1,9}[.)])(?:[ \t]+(.*))?$"

md_starts_block(l) = occursin(MD_FENCE_RE, l) || occursin(MD_HR_RE, l) || occursin(MD_HEADING_RE, l) || occursin(MD_QUOTE_RE, l) ||
                     occursin(MD_ITEM_RE, l)
"A line's text in a block: its indent and trailing spaces (a hard break's) dropped."
md_line_text(l) = String(rstrip(lstrip(l)))

"""
The blocks of Markdown (draftjs_exporter's block parsing): `(type, level, depth, text, line)` for each, a list item's
depth from its indent, code with its text as it is.
"""
function md_read_blocks(md::AbstractString)
    lines = split(replace(String(md), "\r\n" => "\n", "\r" => "\n"), '\n')
    out = Any[]
    indents = Int[]                       # (the open lists' indents)
    i = 1
    n = length(lines)
    while i <= n
        l = lines[i]
        if isempty(strip(l))
            i += 1
            continue
        end
        m = match(MD_FENCE_RE, l)
        if m !== nothing
            fence = m[1]
            closing = Regex("^ {0,3}" * (fence[1] == '`' ? "`" : "~") * "{$(length(fence)),}[ \\t]*\$")
            start = i
            body = String[]
            i += 1
            while i <= n && !occursin(closing, lines[i])
                push!(body, lines[i])
                i += 1
            end
            i += 1                            # (the closing fence)
            push!(out, (:code, 0, 0, join(body, "\n"), start))
            empty!(indents)
            continue
        end
        if occursin(MD_HR_RE, l)
            push!(out, (:hr, 0, 0, "", i))
            empty!(indents)
            i += 1
            continue
        end
        m = match(MD_HEADING_RE, l)
        if m !== nothing
            push!(out, (:heading, length(m[1]), 0, m[2] === nothing ? "" : String(m[2]), i))
            empty!(indents)
            i += 1
            continue
        end
        if occursin(MD_QUOTE_RE, l)
            # (consecutive quoted lines are one quote, its lines broken; an empty `>` line ends one quote and starts another)
            start, buf = i, String[]
            while i <= n && (q = match(MD_QUOTE_RE, lines[i])) !== nothing
                t = md_line_text(q[1])
                if isempty(t)
                    isempty(buf) || push!(out, (:blockquote, 0, 0, join(buf, "\n"), start))
                    buf = String[]
                    start = i + 1
                else
                    push!(buf, t)
                end
                i += 1
            end
            isempty(buf) || push!(out, (:blockquote, 0, 0, join(buf, "\n"), start))
            empty!(indents)
            continue
        end
        m = match(MD_ITEM_RE, l)
        if m !== nothing
            indent = length(replace(m[1], "\t" => "    "))
            while !isempty(indents) && indent < indents[end]
                pop!(indents)
            end
            (isempty(indents) || indent > indents[end]) && push!(indents, indent)
            type = m[2][end] in ('.', ')') ? :ol : :ul
            start, buf = i, String[m[3] === nothing ? "" : md_line_text(m[3])]
            i += 1
            # (lines after it that start nothing else go on with its text)
            while i <= n && !isempty(strip(lines[i])) && !md_starts_block(lines[i])
                push!(buf, md_line_text(lines[i]))
                i += 1
            end
            push!(out, (type, 0, length(indents) - 1, join(buf, "\n"), start))
            continue
        end
        start, buf = i, String[md_line_text(l)]
        i += 1
        while i <= n && !isempty(strip(lines[i])) && !md_starts_block(lines[i])
            push!(buf, md_line_text(lines[i]))
            i += 1
        end
        push!(out, (:unstyled, 0, 0, join(buf, "\n"), start))
        empty!(indents)
    end
    out
end

"""
The entity of a link or image destination (Wagtail's `scheme_resolver`s): `wagtail://page?id=` and
`wagtail://document?id=` links, `wagtail://image?id=&format=` and `wagtail://media?url=` images, else a plain link or
image. An id that isn't a number is a `MarkdownParseError`.
"""
function md_resolve(dest::AbstractString, label::AbstractString, image::Bool, line::Int)
    m = match(r"^wagtail://([^?/#]*)/?(?:\?(.*))?$", dest)
    if m !== nothing
        kind = String(m[1])
        types = image ? Dict("image" => :image, "media" => :embed) : Dict("page" => :link, "document" => :document)
        if haskey(types, kind)
            data = Dict{String,Any}()
            for part in split(something(m[2], ""), '&'; keepempty = false)
                k, v = occursin('=', part) ? split(part, '='; limit = 2) : (part, "")
                k, v = Juango.percent_decode(String(k)), Juango.percent_decode(String(v))
                if k == "id"
                    id = tryparse(Int, v)
                    id === nothing && throw(MarkdownParseError("Invalid value for 'id' in $(dest): '$v' is not an integer", line))
                    data["id"] = id
                else
                    data[k] = v
                end
            end
            image && kind == "image" && (data["alt"] = String(label))
            return MdEntity(types[kind], data)
        end
    end
    image ? MdEntity(:image, Dict{String,Any}("src" => String(dest), "alt" => String(label))) :
            MdEntity(:link, Dict{String,Any}("url" => String(dest)))
end

"Unescape Markdown's backslash escapes."
md_unescape(s::AbstractString) = replace(String(s), r"\\([!\"#$%&'()*+,\-./:;<=>?@\[\\\]^_`{|}~])" => s"\1")

"The index of the `]` closing the `[` at `i` (escapes skipped, brackets balanced), or nothing."
function md_closing_bracket(cs::Vector{Char}, i::Int)
    depth = 0
    j = i
    while j <= length(cs)
        c = cs[j]
        if c == '\\'
            j += 2
            continue
        elseif c == '['
            depth += 1
        elseif c == ']'
            depth -= 1
            depth == 0 && return j
        end
        j += 1
    end
    nothing
end
"The destination in `(...)` at `i` (`(dest)`, `(<dest>)` or `(dest \"title\")`) and the index after it, or nothing."
function md_destination(cs::Vector{Char}, i::Int)
    (i <= length(cs) && cs[i] == '(') || return nothing
    j = i + 1
    while j <= length(cs) && cs[j] in (' ', '\t')
        j += 1
    end
    if j <= length(cs) && cs[j] == '<'
        k = j + 1
        while k <= length(cs) && cs[k] != '>' && cs[k] != '\n'
            k += 1
        end
        (k <= length(cs) && cs[k] == '>') || return nothing
        dest = String(cs[(j + 1):(k - 1)])
        j = k + 1
    else
        k, depth = j, 0
        while k <= length(cs)
            c = cs[k]
            if c == '\\' && k < length(cs)
                k += 2
                continue
            end
            (c == ' ' || c == '\t' || c == '\n') && break
            c == '(' && (depth += 1)
            if c == ')'
                depth == 0 && break
                depth -= 1
            end
            k += 1
        end
        dest = md_unescape(String(cs[j:(k - 1)]))
        j = k
    end
    while j <= length(cs) && cs[j] in (' ', '\t', '\n')
        j += 1
    end
    if j <= length(cs) && cs[j] in ('"', '\'')           # (a title: dropped)
        k = findnext(==(cs[j]), cs, j + 1)
        k === nothing && return nothing
        j = k + 1
        while j <= length(cs) && cs[j] in (' ', '\t', '\n')
            j += 1
        end
    end
    (j <= length(cs) && cs[j] == ')') || return nothing
    dest, j + 1
end

"The length of the run of `c` at `i`."
md_run(cs, i, c) = (j = i; while j <= length(cs) && cs[j] == c; j += 1; end; j - i)
md_isspace(c) = c in (' ', '\t', '\n')
md_isword(c) = isletter(c) || isdigit(c)

"The start of the backtick run of length `r` closing a code span, from `j`, or nothing."
function md_code_end(cs::Vector{Char}, j::Int, r::Int)
    while j <= length(cs)
        if cs[j] == '`'
            k = md_run(cs, j, '`')
            k == r && return j
            j += k
        else
            j += 1
        end
    end
    nothing
end

"""
The closing run of an emphasis opened with `n` (1, 2 or 3) of `c` whose text starts at `from`: the index of a run of
`n` (or, for 3, more) not after a space; runs of other sizes in between are nested emphasis. Nothing if there's none.
"""
function md_closing_run(cs::Vector{Char}, from::Int, c::Char, n::Int)
    j = from
    while j <= length(cs)
        ch = cs[j]
        if ch == '\\'
            j += 2
            continue
        elseif ch == '`'
            r = md_run(cs, j, '`')
            k = md_code_end(cs, j + r, r)
            j = k === nothing ? j + r : k + r
            continue
        elseif ch == c
            r = md_run(cs, j, c)
            closes = j > from && !md_isspace(cs[j - 1]) && (c != '_' || j + r > length(cs) || !md_isword(cs[j + r]))
            closes && (r == n || (n == 3 && r > 3) || (n == 2 && r == 3)) && return j
            j += r
            continue
        end
        j += 1
    end
    nothing
end

"""
Inline Markdown as runs of text (draftjs_exporter's inline parsing): emphasis, strong, `~~`, code spans, `<sup>` and
`<sub>`, links (their text read too) and images (`(:image, entity)` items: the caller makes them atomic blocks).
"""
function md_read_inline(text::AbstractString, line::Int, styles::Vector{Symbol} = Symbol[], entity = nothing)
    cs = collect(String(text))
    out = Any[]
    buf = IOBuffer()
    flush!() = (t = String(take!(buf)); isempty(t) || push!(out, MdSeg(t, copy(styles), entity)))
    with_style(s) = s in styles ? styles : vcat(styles, [s])
    i = 1
    while i <= length(cs)
        c = cs[i]
        if c == '\\' && i < length(cs) && (cs[i + 1] in MD_PUNCT || cs[i + 1] == '\n')
            write(buf, cs[i + 1])
            i += 2
        elseif c == '`'
            r = md_run(cs, i, '`')
            k = md_code_end(cs, i + r, r)
            if k === nothing
                write(buf, String(cs[i:(i + r - 1)]))
                i += r
            else
                flush!()
                code = replace(String(cs[(i + r):(k - 1)]), '\n' => ' ')
                length(code) >= 2 && startswith(code, ' ') && endswith(code, ' ') && !isempty(strip(code)) && (code = code[2:(end - 1)])
                push!(out, MdSeg(code, copy(with_style(:code)), entity))
                i = k + r
            end
        elseif (c == '!' && i < length(cs) && cs[i + 1] == '[') || c == '['
            image = c == '!'
            open_ = image ? i + 1 : i
            close_ = md_closing_bracket(cs, open_)
            d = close_ === nothing ? nothing : md_destination(cs, close_ + 1)
            if d === nothing || (!image && entity !== nothing)
                write(buf, image ? "![" : "[")
                i = open_ + 1
            else
                flush!()
                label = String(cs[(open_ + 1):(close_ - 1)])
                e = md_resolve(d[1], md_unescape(label), image, line)
                image ? push!(out, (:image, e)) : append!(out, md_read_inline(label, line, styles, e))
                i = d[2]
            end
        elseif c == '<' && i + 4 <= length(cs) && String(cs[i:(i + 4)]) in ("<sup>", "<sub>")
            tag = String(cs[(i + 1):(i + 3)])
            rest = String(cs[(i + 5):end])
            k = findfirst("</" * tag * ">", rest)
            if k === nothing
                write(buf, c)
                i += 1
            else
                flush!()
                inner = rest[1:prevind(rest, first(k))]
                append!(out, md_read_inline(inner, line, with_style(tag == "sup" ? :superscript : :subscript), entity))
                i += 5 + length(inner) + 6
            end
        elseif c == '~' && md_run(cs, i, '~') == 2 && i + 2 <= length(cs) && !md_isspace(cs[i + 2])
            k = nothing
            j = i + 3
            while j <= length(cs)
                if cs[j] == '~' && md_run(cs, j, '~') == 2 && !md_isspace(cs[j - 1])
                    k = j
                    break
                end
                j += cs[j] == '\\' ? 2 : 1
            end
            if k === nothing
                write(buf, "~~")
                i += 2
            else
                flush!()
                append!(out, md_read_inline(String(cs[(i + 2):(k - 1)]), line, with_style(:strikethrough), entity))
                i = k + 2
            end
        elseif c == '*' || c == '_'
            r = md_run(cs, i, c)
            n = min(r, 3)
            can_open = i + r <= length(cs) && !md_isspace(cs[i + r]) && (c != '_' || i == 1 || !md_isword(cs[i - 1]))
            k = can_open ? md_closing_run(cs, i + r, c, n) : nothing
            if k === nothing && can_open && n == 3
                n = 2
                k = md_closing_run(cs, i + r, c, n)
            end
            if k === nothing
                write(buf, String(cs[i:(i + r - 1)]))
                i += r
            else
                write(buf, String(cs[i:(i + r - n - 1)]))       # (a longer run's extra delimiters: text)
                flush!()
                sty = styles
                for s in (n == 3 ? (:bold, :italic) : n == 2 ? (:bold,) : (:italic,))
                    s in sty || (sty = vcat(sty, [s]))
                end
                append!(out, md_read_inline(String(cs[(i + r):(k - 1)]), line, sty, entity))
                i = k + n
            end
        else
            write(buf, c)
            i += 1
        end
    end
    flush!()
    out
end

"An entity checked (Wagtail's `_validate_entity_map`): a reference without its id is an error; empty values are dropped."
function md_check_entity(e::MdEntity)
    if e.type === :link
        haskey(e.data, "id") || haskey(e.data, "url") || throw(MarkdownParseError("wagtail://page reference requires id"))
        return e
    end
    e.type === :document && !haskey(e.data, "id") && throw(MarkdownParseError("wagtail://document reference requires id"))
    filter!(p -> p.second != "", e.data)
    e
end

"A block split by an image: the spaces at its ends dropped."
function md_trim!(b::MdBlock)
    isempty(b.segs) && return b
    f, l = b.segs[1], b.segs[end]
    b.segs[1] = MdSeg(String(lstrip(f.text)), f.styles, f.entity)
    l = b.segs[end]
    b.segs[end] = MdSeg(String(rstrip(l.text)), l.styles, l.entity)
    filter!(s -> !isempty(s.text), b.segs)
    b
end

"The blocks of Markdown as the editor's content (`MdBlock`s): an image in a block's text becomes an atomic block of its own."
function md_parse(md::AbstractString)
    blocks = MdBlock[]
    has_text(b) = any(s -> !isempty(strip(s.text)), b.segs)
    for (type, level, depth, text, line) in md_read_blocks(md)
        if type === :hr
            b = MdBlock(:atomic); b.entity = MdEntity(:hr, Dict{String,Any}()); push!(blocks, b)
            continue
        elseif type === :code
            b = MdBlock(:code); push!(b.segs, MdSeg(text, Symbol[], nothing)); push!(blocks, b)
            continue
        end
        cur = MdBlock(type; level = level, depth = depth)
        split_ = false
        for item in md_read_inline(text, line)
            if item isa MdSeg
                item.entity === nothing || md_check_entity(item.entity)
                push!(cur.segs, item)
            else
                has_text(cur) && push!(blocks, md_trim!(cur))
                a = MdBlock(:atomic); a.entity = md_check_entity(item[2]); push!(blocks, a)
                cur = MdBlock(type; level = level, depth = depth)
                split_ = true
            end
        end
        split_ ? (has_text(cur) && push!(blocks, md_trim!(cur))) : push!(blocks, cur)
    end
    blocks
end

md_attr_escape(s) = replace(string(s), "&" => "&amp;", "\"" => "&quot;", "<" => "&lt;", ">" => "&gt;")
md_tag(name, attrs) = "<" * name * join(" " * k * "=\"" * md_attr_escape(v) * "\"" for (k, v) in attrs if v !== nothing)

"An entity as stored HTML around its text (Wagtail's contentstate entity decorators, to_database_format)."
function md_db_entity(e::MdEntity, inner::AbstractString)
    if e.type === :link
        haskey(e.data, "id") && return md_tag("a", ["linktype" => "page", "id" => e.data["id"]]) * ">" * inner * "</a>"
        return md_tag("a", ["href" => check_url(string(get(e.data, "url", "")))]) * ">" * inner * "</a>"
    elseif e.type === :document
        return md_tag("a", ["linktype" => "document", "id" => get(e.data, "id", nothing)]) * ">" * inner * "</a>"
    elseif e.type === :image
        return md_tag("embed", ["embedtype" => "image", "format" => get(e.data, "format", nothing), "id" => get(e.data, "id", nothing),
                                "alt" => get(e.data, "alt", nothing)]) * "/>"
    elseif e.type === :embed
        return md_tag("embed", ["embedtype" => "media", "url" => get(e.data, "url", nothing)]) * "/>"
    end
    "<hr/>"
end

const MD_DB_STYLES = ((:bold, "b"), (:code, "code"), (:italic, "i"), (:strikethrough, "s"), (:subscript, "sub"), (:superscript, "sup"))
"A block's text as stored HTML: styled runs (their elements in draftjs_exporter's order), links around them, line breaks `<br/>`."
function md_db_text(b::MdBlock; breaks::Bool = true)
    out = IOBuffer()
    i = 1
    segs = b.segs
    while i <= length(segs)
        e = segs[i].entity
        j = i
        while j < length(segs) && segs[j + 1].entity === e
            j += 1
        end
        inner = IOBuffer()
        for s in segs[i:j]
            t = breaks ? replace(s.text, "\n" => "<br/>") : s.text
            for (st, tag) in reverse(MD_DB_STYLES)
                st in s.styles && (t = "<" * tag * ">" * t * "</" * tag * ">")
            end
            write(inner, t)
        end
        write(out, e === nothing ? String(take!(inner)) : md_db_entity(e, String(take!(inner))))
        i = j + 1
    end
    String(take!(out))
end

"""
    markdown_to_database_format(markdown) -> String

Markdown as stored rich text HTML (Wagtail's `MarkdownConverter().to_database_format`), not sanitised: `wagtail://page?id=`
and `wagtail://document?id=` links become page and document links, `![alt](wagtail://image?id=&format=)` an image embed,
`![...](wagtail://media?url=)` a media embed. A reference without its id, or with an id that isn't a number, is a
`MarkdownParseError`.
"""
function markdown_to_database_format(md::AbstractString)
    out = IOBuffer()
    lists = Symbol[]
    close_list!() = (while !isempty(lists); write(out, "</li></", string(pop!(lists)), ">"); end)
    for b in md_parse(md)
        if md_is_list(b)
            d = b.depth
            while length(lists) > d + 1
                write(out, "</li></", string(pop!(lists)), ">")
            end
            if length(lists) == d + 1
                if lists[end] === b.type
                    write(out, "</li>")
                else
                    write(out, "</li></", string(pop!(lists)), "><", string(b.type), ">")
                    push!(lists, b.type)
                end
            else
                while length(lists) < d + 1
                    write(out, "<", string(b.type), ">")
                    push!(lists, b.type)
                end
            end
            write(out, "<li>", md_db_text(b))
            continue
        end
        close_list!()
        if b.type === :atomic
            write(out, md_db_entity(b.entity, ""))
        elseif b.type === :code
            write(out, "<pre>", md_db_text(b; breaks = false), "</pre>")
        else
            tag = b.type === :heading ? "h$(b.level)" : b.type === :blockquote ? "blockquote" : "p"
            write(out, "<", tag, ">", md_db_text(b), "</", tag, ">")
        end
    end
    close_list!()
    String(take!(out))
end
