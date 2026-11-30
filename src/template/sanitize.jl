# sanitize_html: an allow-list HTML sanitiser, as Python's bleach / nh3 (ammonia) (#317) ---------------------------
#
#     sanitize_html(user_html)                                    # the defaults: rich text, no scripts, safe links
#     sanitize_html(s; tags = ["p", "b", "a"], attributes = Dict("a" => ["href"]), protocols = ["https"])
#     {{ doc.body|sanitize }}
#
# The input is parsed with Juango's port of Python's HTMLParser (`hp_parse`) and the output written again from the
# parse: allowed tags with their allowed attributes, everything else as escaped text. A disallowed tag is taken out
# and its text kept; `script` and `style` (`clean_content_tags`) go with everything in them. The output is always
# well formed: tags left open are closed, end tags with nothing to close are dropped. Since nothing is copied
# through as written, a tokenizing quirk can lose content but can't let markup through.

const SANITIZE_TAGS = Set(["a", "abbr", "acronym", "b", "bdi", "bdo", "blockquote", "br", "caption", "cite", "code", "col",
    "colgroup", "dd", "del", "details", "dfn", "div", "dl", "dt", "em", "figcaption", "figure", "h1", "h2", "h3", "h4", "h5",
    "h6", "hr", "i", "img", "ins", "kbd", "li", "mark", "ol", "p", "pre", "q", "s", "samp", "small", "span", "strike", "strong",
    "sub", "summary", "sup", "table", "tbody", "td", "tfoot", "th", "thead", "time", "tr", "u", "ul", "var", "wbr"])

const SANITIZE_ATTRIBUTES = Dict{String,Vector{String}}(
    "*" => ["lang", "title", "dir"],
    "a" => ["href", "hreflang"],
    "abbr" => ["title"], "acronym" => ["title"],
    "blockquote" => ["cite"], "q" => ["cite"], "del" => ["cite", "datetime"], "ins" => ["cite", "datetime"],
    "img" => ["src", "alt", "width", "height"],
    "col" => ["span"], "colgroup" => ["span"],
    "td" => ["colspan", "rowspan", "headers"], "th" => ["colspan", "rowspan", "headers", "scope", "abbr"],
    "ol" => ["start", "reversed", "type"], "li" => ["value"],
    "time" => ["datetime"], "details" => ["open"])

const SANITIZE_PROTOCOLS = Set(["http", "https", "mailto"])

"Attributes that hold a URL, and so are checked against the allowed protocols."
const SANITIZE_URL_ATTRIBUTES = Set(["href", "src", "cite", "action", "formaction", "poster", "background", "longdesc",
    "codebase", "data", "usemap", "xlink:href", "srcset", "manifest", "icon", "ping"])

const SANITIZE_VOID = Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source",
    "track", "wbr"])

mutable struct HTMLSanitizer <: HTMLParseHandler
    out::IOBuffer
    tags::Set{String}
    attributes::Dict{String,Set{String}}
    protocols::Set{String}
    css_properties::Union{Nothing,Set{String}}
    clean_content::Set{String}
    link_rel::Union{Nothing,String}
    attribute_filter::Any
    stack::Vector{String}               # the allowed elements open in the output
    skipping::Vector{String}            # the clean-content elements open in the input (their content is dropped)
end

"A URL attribute's value, if its scheme is allowed (or it has none: a relative URL); otherwise nothing."
function sanitize_url(v::AbstractString, protocols)
    # (browsers ignore control characters and whitespace in a scheme: "java\tscript:" is javascript:)
    t = replace(v, r"[\x00-\x20\x7f]" => "")
    m = match(r"^([A-Za-z][A-Za-z0-9+.\-]*):", t)
    m === nothing && return String(v)                   # relative (a ':' after a '/', '?' or '#' isn't a scheme)
    lowercase(m[1]) in protocols ? String(v) : nothing
end

"`srcset`: each candidate URL checked; nothing if any isn't allowed."
function sanitize_srcset(v::AbstractString, protocols)
    for c in split(v, ',')
        u = first(split(strip(c), r"\s+"; limit = 2))
        isempty(u) && continue
        sanitize_url(u, protocols) === nothing && return nothing
    end
    String(v)
end

"A `style` attribute with only the allowed CSS properties, and none whose value could load or run anything."
function sanitize_style(v::AbstractString, allowed)
    allowed === nothing && return nothing
    keep = String[]
    for decl in split(v, ';')
        k = findfirst(':', decl)
        k === nothing && continue
        prop = lowercase(strip(decl[1:prevind(decl, k)]))
        val = strip(decl[nextind(decl, k):end])
        (isempty(prop) || isempty(val) || !(prop in allowed)) && continue
        occursin(r"url\s*\(|expression\s*\(|image-set\s*\(|javascript:|[\\<>]|/\*|@import"i, val) && continue
        push!(keep, string(prop, ": ", val))
    end
    isempty(keep) ? nothing : join(keep, "; ")
end

"The tag's attributes, as Python's HTMLParser.parse_starttag reads them: (name, value or nothing)."
function sanitize_attrs(text::AbstractString)
    s = String(text)
    m = match(HP_TAGFIND, s, 2)
    m === nothing && return Pair{String,Union{Nothing,String}}[]
    k = hp_end(m)
    out = Pair{String,Union{Nothing,String}}[]
    while k <= ncodeunits(s)
        a = match(HP_ATTRFIND, s, k)
        (a === nothing || isempty(a.match)) && break
        name = lowercase(a[1])
        v = a[3]
        if v !== nothing
            if length(v) >= 2 && (v[1] == v[end] == '"' || v[1] == v[end] == '\'')
                v = v[2:prevind(v, lastindex(v))]
            end
            v = html_unescape(v)
        end
        push!(out, name => (v === nothing ? nothing : String(v)))
        k = hp_end(a)
    end
    out
end

function write_attr(io::IO, name::AbstractString, v::Union{Nothing,AbstractString})
    print(io, " ", name)
    v === nothing && return
    print(io, "=\"", replace(v, '&' => "&amp;", '"' => "&quot;", '<' => "&lt;", '>' => "&gt;"), "\"")
end

# HTML's implied end tags, as a browser's parser closes them: a new <li> closes the open <li> (unless a list opened
# since), a block element closes an open <p>, and so on. The output then nests as a browser shows the input.
const SANITIZE_P_CLOSERS = Set(["address", "article", "aside", "blockquote", "details", "div", "dl", "fieldset", "figcaption",
    "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre", "section",
    "summary", "table", "ul"])
const SANITIZE_IMPLIED = Dict(
    "li" => (Set(["li"]), Set(["ul", "ol", "menu"])),
    "dt" => (Set(["dt", "dd"]), Set(["dl"])), "dd" => (Set(["dt", "dd"]), Set(["dl"])),
    "tr" => (Set(["tr"]), Set(["table", "thead", "tbody", "tfoot"])),
    "td" => (Set(["td", "th"]), Set(["tr", "table"])), "th" => (Set(["td", "th"]), Set(["tr", "table"])),
    "thead" => (Set(["thead", "tbody", "tfoot"]), Set(["table"])), "tbody" => (Set(["thead", "tbody", "tfoot"]), Set(["table"])),
    "tfoot" => (Set(["thead", "tbody", "tfoot"]), Set(["table"])),
    "option" => (Set(["option"]), Set(["select", "datalist", "optgroup"])))
const SANITIZE_P_BARRIERS = Set(["table", "td", "th", "caption", "button", "li", "dd", "dt"])

"Close, in the output, the open element among `targets` nearest the top, unless one of `barriers` is open above it."
function sanitize_close_implied!(h::HTMLSanitizer, targets, barriers)
    for k in length(h.stack):-1:1
        t = h.stack[k]
        t in barriers && return
        t in targets && return hp_endtag(h, t)
    end
end

function sanitize_open(h::HTMLSanitizer, tag::AbstractString, text::AbstractString, selfclose::Bool)
    tag = String(tag)
    if !isempty(h.skipping) || tag in h.clean_content
        (tag in h.clean_content && !(tag in SANITIZE_VOID) && !selfclose) && push!(h.skipping, tag)
        return
    end
    tag in h.tags || return
    imp = get(SANITIZE_IMPLIED, tag, nothing)
    imp === nothing || sanitize_close_implied!(h, imp[1], imp[2])
    tag in SANITIZE_P_CLOSERS && sanitize_close_implied!(h, ("p",), SANITIZE_P_BARRIERS)
    allowed = get(h.attributes, tag, nothing)
    every = get(h.attributes, "*", nothing)
    print(h.out, "<", tag)
    seen = Set{String}()
    for (name, v) in sanitize_attrs(text)
        name in seen && continue                        # (the first wins, as browsers')
        ok = (allowed !== nothing && name in allowed) || (every !== nothing && name in every)
        ok || continue
        if name == "rel" && tag == "a" && h.link_rel !== nothing
            continue                                    # (link_rel sets it)
        end
        if v !== nothing
            if name == "srcset"
                v = sanitize_srcset(v, h.protocols)
            elseif name in SANITIZE_URL_ATTRIBUTES
                v = sanitize_url(v, h.protocols)
            elseif name == "style"
                v = sanitize_style(v, h.css_properties)
            end
            v === nothing && continue
        end
        if h.attribute_filter !== nothing
            v = h.attribute_filter(tag, name, v)
            v === nothing && continue
            v === true && (v = nothing)                 # (true: keep it as a bare attribute)
            v isa AbstractString || v === nothing || (v = string(v))
        end
        push!(seen, name)
        write_attr(h.out, name, v)
    end
    tag == "a" && h.link_rel !== nothing && write_attr(h.out, "rel", h.link_rel)
    print(h.out, ">")
    tag in SANITIZE_VOID || push!(h.stack, tag)
    nothing
end

hp_starttag(h::HTMLSanitizer, tag::AbstractString, text::AbstractString) = sanitize_open(h, tag, text, false)
function hp_startendtag(h::HTMLSanitizer, tag::AbstractString, text::AbstractString)
    sanitize_open(h, tag, text, true)
    tag in SANITIZE_VOID || hp_endtag(h, tag)           # (<b/> is <b></b>: written so, the output stays well formed)
end

function hp_endtag(h::HTMLSanitizer, tag::AbstractString)
    if !isempty(h.skipping)
        k = findlast(==(tag), h.skipping)
        k === nothing || resize!(h.skipping, k - 1)
        return
    end
    k = findlast(==(tag), h.stack)
    k === nothing && return                             # (nothing to close: dropped)
    for t in Iterators.reverse(@view h.stack[k:end])
        print(h.out, "</", t, ">")
    end
    resize!(h.stack, k - 1)
    nothing
end

hp_data(h::HTMLSanitizer, t::AbstractString) = isempty(h.skipping) && escape_html(h.out, t)

"""
    sanitize_html(html; tags, attributes, protocols, css_properties = nothing, clean_content_tags = ["script", "style"],
                  link_rel = "noopener noreferrer", attribute_filter = nothing) -> SafeString

HTML from someone you don't trust, made safe to show, as Python's bleach / nh3: only the allowed `tags` kept (others
taken out, their text kept), with only the allowed `attributes` (a Dict from tag to names; `"*"` for every tag). The
elements in `clean_content_tags` go with all they hold. URL attributes (`href`, `src`, ...) are kept only for a URL
whose scheme is in `protocols` (or with none: relative). `style` is kept, if allowed for the tag, with only the CSS
properties in `css_properties` (none when it's `nothing`) and none that loads anything (`url(...)`) or comments.
Every `<a>` gets `rel="link_rel"` (`nothing`: links keep their own `rel`, if allowed). `attribute_filter(tag, name,
value)` sees each attribute that passed: it returns the value to write, `nothing` to drop it, or `true` for a bare
attribute. Comments, doctypes and processing instructions are dropped. Text is escaped, and the result is well
formed. The defaults (`Juango.SANITIZE_TAGS`, `SANITIZE_ATTRIBUTES`, `SANITIZE_PROTOCOLS`) are for rich text:
headings, paragraphs, lists, tables, links, images, emphasis.
"""
function sanitize_html(html; tags = SANITIZE_TAGS, attributes = SANITIZE_ATTRIBUTES, protocols = SANITIZE_PROTOCOLS,
                       css_properties = nothing, clean_content_tags = ("script", "style"),
                       link_rel::Union{Nothing,AbstractString} = "noopener noreferrer", attribute_filter = nothing)
    s = String(display_string(html))
    attrs = Dict{String,Set{String}}(lowercase(string(k)) => Set(lowercase.(string.(v))) for (k, v) in attributes)
    h = HTMLSanitizer(IOBuffer(), Set(lowercase.(string.(tags))), attrs, Set(lowercase.(string.(protocols))),
                      css_properties === nothing ? nothing : Set(lowercase.(string.(css_properties))),
                      Set(lowercase.(string.(clean_content_tags))), link_rel === nothing ? nothing : String(link_rel),
                      attribute_filter, String[], String[])
    hp_parse(h, s; convert_charrefs = true)
    for t in Iterators.reverse(h.stack)
        print(h.out, "</", t, ">")
    end
    SafeString(String(take!(h.out)))
end

register_filter!("sanitize", (v, _) -> sanitize_html(v); is_safe = true)
