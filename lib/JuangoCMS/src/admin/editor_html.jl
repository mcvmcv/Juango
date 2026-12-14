# The rich text editor's HTML (Wagtail's wagtail.whitelist and admin/rich_text/converters/editor_html.py): what the
# editor sends is cleaned to the stored format, an allow-list of elements and attributes, with links and embeds by
# id (`<a data-linktype="page" data-id="3" href="/x/">` is stored as `<a linktype="page" id="3">`); the stored
# format is expanded again for the editor (`from_database_format`).
#
#     to_database_format(EditorHTMLConverter(), "<p><b onclick=\"x\">Hi</b><script>1</script></p>")   # "<p><b>Hi</b>1</p>"
#
# The HTML is parsed into a small tree (as BeautifulSoup's html.parser tree builder: an end tag closes the nearest
# open element of its name, void elements never hold anything, comments are dropped), cleaned and written out again.

# --- a parsed document ------------------------------------------------------------------------------------------

abstract type HNode end
mutable struct HText <: HNode
    text::String                                    # (unescaped)
    parent::Union{Nothing,HNode}
end
mutable struct HTag <: HNode
    name::String
    attrs::Vector{Pair{String,String}}
    children::Vector{HNode}
    parent::Union{Nothing,HTag}
end
HTag(name, attrs = Pair{String,String}[]) = HTag(String(name), collect(Pair{String,String}, attrs), HNode[], nothing)

const HTML_VOID = Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"])

mutable struct HTreeBuilder <: Juango.HTMLParseHandler
    root::HTag
    stack::Vector{HTag}
end
function Juango.hp_data(b::HTreeBuilder, s::AbstractString)
    cur = b.stack[end]
    if !isempty(cur.children) && cur.children[end] isa HText
        cur.children[end].text *= s
    else
        push!(cur.children, HText(String(s), cur))
    end
end
function Juango.hp_starttag(b::HTreeBuilder, tag::AbstractString, text::AbstractString)
    attrs = Pair{String,String}[k => something(v, "") for (k, v) in Juango.sanitize_attrs(text)]
    t = HTag(lowercase(tag), unique(first, attrs))
    t.parent = b.stack[end]
    push!(b.stack[end].children, t)
    t.name in HTML_VOID || push!(b.stack, t)
end
Juango.hp_startendtag(b::HTreeBuilder, tag::AbstractString, text::AbstractString) =
    (Juango.hp_starttag(b, tag, text); lowercase(tag) in HTML_VOID || Juango.hp_endtag(b, tag))
function Juango.hp_endtag(b::HTreeBuilder, tag::AbstractString)
    name = lowercase(tag)
    i = findlast(t -> t.name == name, b.stack)
    (i === nothing || i == 1) && return
    resize!(b.stack, i - 1)
end

"`parse_html_tree(html)`: a document (an `HTag` named \"[document]\") of `html`."
function parse_html_tree(html::AbstractString)
    root = HTag("[document]")
    Juango.hp_parse(HTreeBuilder(root, HTag[root]), String(html))
    root
end

"A string escaped as Django's `escape`: & < > \" and ' (as &#x27;)."
html_escape(s::AbstractString) = replace(String(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;", "'" => "&#x27;")

function write_node(io::IO, n::HText)
    print(io, html_escape(n.text))
end
function write_node(io::IO, t::HTag)
    if t.name == "[document]"
        foreach(c -> write_node(io, c), t.children)
        return
    end
    print(io, "<", t.name)
    for (k, v) in t.attrs
        print(io, " ", k, "=\"", html_escape(v), "\"")
    end
    if t.name in HTML_VOID && isempty(t.children)
        print(io, "/>")
        return
    end
    print(io, ">")
    foreach(c -> write_node(io, c), t.children)
    print(io, "</", t.name, ">")
end
"A node as HTML."
node_html(n::HNode) = sprint(write_node, n)
Base.show(io::IO, n::HNode) = print(io, node_html(n))

attr(t::HTag, k, default = nothing) = (i = findfirst(p -> p.first == k, t.attrs); i === nothing ? default : t.attrs[i].second)
has_attr(t::HTag, k) = any(p -> p.first == k, t.attrs)
"Take a node out of its parent."
function extract!(n::HNode)
    p = n.parent
    p === nothing && return n
    i = findfirst(c -> c === n, p.children)
    i === nothing || deleteat!(p.children, i)
    n.parent = nothing
    n
end
"Replace a tag by its children (BeautifulSoup's `unwrap`)."
function unwrap!(t::HTag)
    p = t.parent
    p === nothing && return t
    i = findfirst(c -> c === t, p.children)
    kids = t.children
    foreach(c -> c.parent = p, kids)
    splice!(p.children, i, kids)
    t.children = HNode[]
    t.parent = nothing
    t
end
function replace_with!(old::HNode, new::HNode)
    p = old.parent
    i = findfirst(c -> c === old, p.children)
    p.children[i] = new
    new.parent = p
    old.parent = nothing
    new
end

# --- the whitelister ------------------------------------------------------------------------------------------

const ALLOWED_URL_SCHEMES = ["http", "https", "ftp", "mailto", "tel"]
const PROTOCOL_RE = r"^[a-z0-9][-+.a-z0-9]*:"

"`check_url(url)`: the URL, or nothing if its scheme isn't allowed (control characters and spaces in it ignored, as browsers do)."
function check_url(url::AbstractString)
    u = replace(lowercase(url), "&lt;" => "<", "&gt;" => ">", "&amp;" => "&")
    u = replace(u, r"[`\x00-\x20\x7f-\xa0\s]+" => "", "�" => "")
    m = match(PROTOCOL_RE, u)
    m !== nothing && !(split(u, ':'; limit = 2)[1] in ALLOWED_URL_SCHEMES) && return nothing
    String(url)
end

"""
    attribute_rule(allowed) -> rule

An element rule keeping the attributes `allowed` names: `true` keeps it, a function replaces it with what the function
gives (nothing drops it), anything else (or no entry) drops it.
"""
function attribute_rule(allowed::AbstractDict)
    rules = Dict{String,Any}(string(k) => v for (k, v) in allowed)
    function (t::HTag)
        out = Pair{String,String}[]
        for (k, v) in t.attrs
            r = get(rules, k, nothing)
            if r isa Function
                nv = r(v)
                nv === nothing || push!(out, k => string(nv))
            elseif r === true || (r !== nothing && r !== false && !(r isa Function))
                push!(out, k => v)
            end
        end
        t.attrs = out
        t
    end
end
const allow_without_attributes = attribute_rule(Dict{String,Any}())

const DEFAULT_ELEMENT_RULES = Dict{String,Any}(
    "[document]" => allow_without_attributes, "a" => attribute_rule(Dict("href" => check_url)), "b" => allow_without_attributes,
    "br" => allow_without_attributes, "div" => allow_without_attributes, "em" => allow_without_attributes,
    "h1" => allow_without_attributes, "h2" => allow_without_attributes, "h3" => allow_without_attributes,
    "h4" => allow_without_attributes, "h5" => allow_without_attributes, "h6" => allow_without_attributes,
    "hr" => allow_without_attributes, "i" => allow_without_attributes,
    "img" => attribute_rule(Dict("src" => check_url, "width" => true, "height" => true, "alt" => true)),
    "li" => allow_without_attributes, "ol" => allow_without_attributes, "p" => allow_without_attributes,
    "strong" => allow_without_attributes, "sub" => allow_without_attributes, "sup" => allow_without_attributes,
    "ul" => allow_without_attributes)

"""
    Whitelister(element_rules = DEFAULT_ELEMENT_RULES)

Cleans HTML to allowed elements and attributes (Wagtail's `Whitelister`): `element_rules` maps an element's name to
its rule (`attribute_rule(...)`); an element without one is taken out, its contents kept.
"""
struct Whitelister
    element_rules::Dict{String,Any}
end
Whitelister() = Whitelister(DEFAULT_ELEMENT_RULES)

"`clean_html(w, html)`: the HTML with only what `w` allows."
function clean_html(w, html::AbstractString)
    doc = parse_html_tree(html)
    clean_node!(w, doc, doc)
    node_html(doc)
end
clean_node!(w, doc, n::HText) = clean_string_node!(w, doc, n)
clean_node!(w, doc, n::HTag) = clean_tag_node!(w, doc, n)
clean_string_node!(w, doc, n::HText) = n
clean_tag_node!(w::Whitelister, doc, t::HTag) = apply_element_rule!(w, doc, t)
"Clean a tag's children, then apply its element's rule (or unwrap it when there's none)."
function apply_element_rule!(w, doc, t::HTag)
    for c in copy(t.children)
        clean_node!(w, doc, c)
    end
    rule = get(w.element_rules, t.name, nothing)
    rule === nothing && return (unwrap!(t); nothing)
    rule(t)
    t
end
"Take a node away (BeautifulSoup's `decompose`)."
clean_unknown_node!(w, doc, n::HNode) = (extract!(n); nothing)

# --- rich text features: what each lets through, and its links and embeds ---------------------------------------

struct WhitelistRule
    element::String
    handler::Any
end
"A link type's conversion: `db_attributes(tag)` the stored `<a>`'s attributes; `expand(attrs)` the editor's `<a ...>` tag."
struct LinkTypeRule
    link_type::String
    db_attributes::Any
    expand::Any
end
"An embed type's conversion: `db_attributes(tag)` the stored `<embed>`'s attributes; `expand(attrs)` the editor's HTML."
struct EmbedTypeRule
    embed_type::String
    db_attributes::Any
    expand::Any
end

"The editor converter rules of each rich text feature (Wagtail's `features.register_converter_rule(\"editorhtml\", ...)`)."
const RICHTEXT_FEATURE_RULES = Dict{String,Vector{Any}}()
"The features a rich text field has when it doesn't name its own (Wagtail's default features)."
const DEFAULT_RICHTEXT_FEATURES = ["hr", "h2", "h3", "h4", "ol", "ul", "bold", "italic", "link", "document-link", "image", "embed"]

"""
    register_richtext_feature!(name, rules)

A rich text feature for the editor: `rules` is a vector of `WhitelistRule`, `LinkTypeRule` and `EmbedTypeRule` (what the
editor's HTML may hold with the feature on, and how its links or embeds are stored).
"""
register_richtext_feature!(name::AbstractString, rules) = (RICHTEXT_FEATURE_RULES[String(name)] = collect(Any, rules); nothing)

function page_link_db_attributes(t::HTag)
    Dict{String,String}("id" => something(attr(t, "data-id"), ""))
end
"The editor's tag of a page link: its id, its parent's and its URL (`<a>` for a page that's gone)."
function page_link_editor_tag(attrs)
    id = tryparse(Int, get(attrs, "id", ""))
    p = id === nothing ? nothing : first(filter(objects(Page); id = id))
    p === nothing && return "<a>"
    s = "data-linktype=\"page\" data-id=\"$(p.id)\" "
    p.depth > 1 && (s *= "data-parent-id=\"$(get_parent(p).id)\" ")
    "<a " * s * "href=\"" * Juango.escape_html(something(page_url(specific(p)), "")) * "\">"
end
image_embed_db_attributes(t::HTag) = Dict{String,String}("id" => something(attr(t, "data-id"), ""), "format" => something(attr(t, "data-format"), ""),
                                                         "alt" => something(attr(t, "data-alt"), ""))
function image_embed_editor_html(attrs)
    M = get_image_model()
    id = tryparse(Int, get(attrs, "id", ""))
    img = id === nothing ? nothing : first(filter(objects(M); id = id))
    img === nothing && return "<img>"
    f = try get_image_format(get(attrs, "format", "")) catch e; e isa KeyError || rethrow(); first(get_image_formats()) end
    image_to_editor_html(f, img, get(attrs, "alt", ""))
end

function register_default_richtext_features!()
    empty!(RICHTEXT_FEATURE_RULES)
    for h in ("h1", "h2", "h3", "h4", "h5", "h6")
        register_richtext_feature!(h, [WhitelistRule(h, allow_without_attributes)])
    end
    register_richtext_feature!("ol", [WhitelistRule("ol", allow_without_attributes), WhitelistRule("li", allow_without_attributes)])
    register_richtext_feature!("ul", [WhitelistRule("ul", allow_without_attributes), WhitelistRule("li", allow_without_attributes)])
    register_richtext_feature!("bold", [WhitelistRule("b", allow_without_attributes), WhitelistRule("strong", allow_without_attributes)])
    register_richtext_feature!("italic", [WhitelistRule("i", allow_without_attributes), WhitelistRule("em", allow_without_attributes)])
    register_richtext_feature!("hr", [WhitelistRule("hr", allow_without_attributes)])
    register_richtext_feature!("code", [WhitelistRule("code", allow_without_attributes)])
    register_richtext_feature!("superscript", [WhitelistRule("sup", allow_without_attributes)])
    register_richtext_feature!("subscript", [WhitelistRule("sub", allow_without_attributes)])
    register_richtext_feature!("strikethrough", [WhitelistRule("s", allow_without_attributes)])
    register_richtext_feature!("blockquote", [WhitelistRule("blockquote", allow_without_attributes)])
    register_richtext_feature!("link", [WhitelistRule("a", attribute_rule(Dict("href" => check_url))),
                                        LinkTypeRule("page", page_link_db_attributes, page_link_editor_tag)])
    register_richtext_feature!("document-link", [LinkTypeRule("document", document_link_db_attributes, document_link_editor_tag)])
    register_richtext_feature!("image", [EmbedTypeRule("image", image_embed_db_attributes, image_embed_editor_html)])
    register_richtext_feature!("embed", [EmbedTypeRule("media", t -> Dict{String,String}("url" => something(attr(t, "data-url"), "")),
                                                       a -> "<div data-embedtype=\"media\" data-url=\"" * Juango.escape_html(get(a, "url", "")) * "\"></div>")])
    nothing
end

# --- the editor's converter -------------------------------------------------------------------------------------

const BASE_WHITELIST_RULES = Dict{String,Any}("[document]" => allow_without_attributes, "p" => allow_without_attributes,
                                              "div" => allow_without_attributes, "br" => allow_without_attributes)

"""
The whitelister of the editor's HTML (Wagtail's `DbWhitelister`): the base elements and the features' elements; an
element with `data-embedtype` becomes the stored `<embed>`, an `<a data-linktype>` the stored link (an unknown type is
dropped, an unknown link type's `<a>` unwrapped), and a `div` a `p`.
"""
struct DbWhitelister
    element_rules::Dict{String,Any}
    link_rules::Dict{String,LinkTypeRule}
    embed_rules::Dict{String,EmbedTypeRule}
end
function DbWhitelister(rules::AbstractVector)
    el = copy(BASE_WHITELIST_RULES)
    links, embeds = Dict{String,LinkTypeRule}(), Dict{String,EmbedTypeRule}()
    for r in rules
        r isa WhitelistRule && (el[r.element] = r.handler)
        r isa LinkTypeRule && (links[r.link_type] = r)
        r isa EmbedTypeRule && (embeds[r.embed_type] = r)
    end
    DbWhitelister(el, links, embeds)
end
sorted_attrs(d) = sort!(Pair{String,String}[string(k) => string(v) for (k, v) in d]; by = first)
clean_tag_node!(w::DbWhitelister, doc, t::HTag) = db_whitelist_tag!(w, doc, t)
"DbWhitelister's cleaning of a tag, for any whitelister with its `element_rules`, `link_rules` and `embed_rules`."
function db_whitelist_tag!(w, doc, t::HTag)
    if has_attr(t, "data-embedtype")
        et = attr(t, "data-embedtype")
        r = get(w.embed_rules, et, nothing)
        r === nothing && return (extract!(t); nothing)
        a = Dict{String,String}(r.db_attributes(t))
        a["embedtype"] = et
        return replace_with!(t, HTag("embed", sorted_attrs(a)))
    elseif t.name == "a" && has_attr(t, "data-linktype")
        for c in copy(t.children)
            clean_node!(w, doc, c)
        end
        lt = attr(t, "data-linktype")
        r = get(w.link_rules, lt, nothing)
        r === nothing && return (unwrap!(t); nothing)
        a = Dict{String,String}(r.db_attributes(t))
        a["linktype"] = lt
        t.attrs = sorted_attrs(a)
        return t
    end
    t.name == "div" && (t.name = "p")
    apply_element_rule!(w, doc, t)
end

"""
    EditorHTMLConverter(features = nothing)

Converts between the rich text editor's HTML and the stored format for a set of features (nothing: the default
features): `to_database_format(c, html)` and `from_database_format(c, html)`.
"""
struct EditorHTMLConverter
    rules::Vector{Any}
    whitelister::DbWhitelister
end
function EditorHTMLConverter(features = nothing)
    fs = features === nothing ? DEFAULT_RICHTEXT_FEATURES : String[string(f) for f in features]
    rules = Any[]
    for f in fs
        append!(rules, get(RICHTEXT_FEATURE_RULES, f, Any[]))
    end
    EditorHTMLConverter(rules, DbWhitelister(rules))
end
to_database_format(c::EditorHTMLConverter, html::AbstractString) = clean_html(c.whitelister, html)
to_database_format(c::EditorHTMLConverter, ::Nothing) = ""
"Stored rich text as the editor shows it: links and embeds expanded by the features' rules (an unknown link is `<a>`, an unknown embed nothing)."
function from_database_format(c::EditorHTMLConverter, html::AbstractString)
    links = Dict{String,Function}(k => (as -> String[r.expand(a) for a in as]) for (k, r) in c.whitelister.link_rules)
    embeds = Dict{String,Function}(k => (as -> String[r.expand(a) for a in as]) for (k, r) in c.whitelister.embed_rules)
    html = rewrite_tags(html, FIND_A_TAG, link_type, links, (t, n) -> t in ("email", "external", "anchor") ? nothing : fill("<a>", n))
    rewrite_tags(html, FIND_EMBED_TAG, a -> get(a, "embedtype", nothing), embeds, (t, n) -> fill("", n))
end
from_database_format(c::EditorHTMLConverter, ::Nothing) = ""

# --- database HTML input (Wagtail's admin/rich_text/converters/db_html.py) ---------------------------------------------

"""
One construct taken out of rich text input (Wagtail's `RichTextRemoval`): the element's `tag`, the `action`
(\"unwrapped\" or \"removed\"), the `reason` (\"feature_disabled\", \"unknown_linktype\", \"unknown_embedtype\" or
\"missing_attribute\"), `attribute` (reserved) and `detail`, the start of the element's markup (raw input: untrusted).
"""
struct RichTextRemoval
    tag::String
    action::String
    reason::String
    attribute::Union{Nothing,String}
    detail::Union{Nothing,String}
end
RichTextRemoval(tag, action, reason; attribute = nothing, detail = nothing) =
    RichTextRemoval(String(tag), String(action), String(reason), attribute, detail)

"""
The whitelister of rich text input already in the database format (Wagtail's `DbHtmlInputWhitelister`): the database
attributes of links and embeds are renamed to the editor's (`linktype` to `data-linktype`, ...), DbWhitelister cleans
the result, and every element taken out is recorded in `removals` (attributes dropped aren't, as in the editor).
"""
struct DbHtmlInputWhitelister
    element_rules::Dict{String,Any}
    link_rules::Dict{String,LinkTypeRule}
    embed_rules::Dict{String,EmbedTypeRule}
    removals::Vector{RichTextRemoval}
end
DbHtmlInputWhitelister(w::DbWhitelister) = DbHtmlInputWhitelister(w.element_rules, w.link_rules, w.embed_rules, RichTextRemoval[])

function db_input_rename_attributes!(t::HTag)
    for c in t.children
        c isa HTag || continue
        marker = c.name == "a" ? "linktype" : c.name == "embed" ? "embedtype" : nothing
        if marker !== nothing && has_attr(c, marker)
            c.attrs = Pair{String,String}["data-" * k => v for (k, v) in c.attrs]
        end
        db_input_rename_attributes!(c)
    end
end
db_input_record!(w::DbHtmlInputWhitelister, t::HTag, action, reason) =
    push!(w.removals, RichTextRemoval(t.name, action, reason; detail = first(node_html(t), 80)))
"Whether a link's or embed's rule needs an attribute the tag hasn't got (Wagtail's handlers raise KeyError)."
db_input_missing_attribute(r, t::HTag) = any(k -> !has_attr(t, "data-" * string(k)), keys(r.db_attributes(t)))

function clean_html(w::DbHtmlInputWhitelister, html::AbstractString)
    empty!(w.removals)
    doc = parse_html_tree(html)
    db_input_rename_attributes!(doc)
    clean_node!(w, doc, doc)
    node_html(doc)
end
function clean_tag_node!(w::DbHtmlInputWhitelister, doc, t::HTag)
    et = attr(t, "data-embedtype")
    lt = t.name == "a" ? attr(t, "data-linktype") : nothing
    if et !== nothing && !haskey(w.embed_rules, et)
        db_input_record!(w, t, "removed", "unknown_embedtype")
        extract!(t)
        return nothing
    end
    if lt !== nothing && !haskey(w.link_rules, lt)
        db_input_record!(w, t, "unwrapped", "unknown_linktype")
        foreach(c -> clean_node!(w, doc, c), copy(t.children))     # (before unwrapping, or what's inside would get past)
        unwrap!(t)
        return nothing
    end
    (et !== nothing || lt !== nothing || haskey(w.element_rules, t.name)) || db_input_record!(w, t, "unwrapped", "feature_disabled")
    if et !== nothing && db_input_missing_attribute(w.embed_rules[et], t)
        db_input_record!(w, t, "removed", "missing_attribute")
        extract!(t)
        return nothing
    elseif lt !== nothing && db_input_missing_attribute(w.link_rules[lt], t)
        foreach(c -> clean_node!(w, doc, c), copy(t.children))
        db_input_record!(w, t, "unwrapped", "missing_attribute")
        unwrap!(t)
        return nothing
    end
    db_whitelist_tag!(w, doc, t)
end

"""
    DbHTMLConverter(features = nothing)

Rich text input already in the database format, checked against a field's features (nothing: the default features) as
the editor's input is (Wagtail's `DbHTMLConverter`): `clean(c, html)` gives the cleaned HTML and a vector of the
`RichTextRemoval`s, one for each element unwrapped or removed.

    clean(DbHTMLConverter(["bold"]), "<p><b>x</b> <i>y</i></p>")   # ("<p><b>x</b> y</p>", [RichTextRemoval("i", "unwrapped", "feature_disabled", ...)])
"""
struct DbHTMLConverter
    whitelister::DbHtmlInputWhitelister
end
DbHTMLConverter(features::Union{Nothing,AbstractVector} = nothing) = DbHTMLConverter(DbHtmlInputWhitelister(EditorHTMLConverter(features).whitelister))
function Juango.clean(c::DbHTMLConverter, html::AbstractString)
    cleaned = clean_html(c.whitelister, html)
    cleaned, copy(c.whitelister.removals)
end
