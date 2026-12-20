# More template tags and filters, custom tag libraries, partials -------------------------------------------
#
# Tags: ifchanged, regroup, widthratio, templatetag, querystring, filter, lorem, resetcycle, debug,
# partialdef / partial. Libraries:
#
#     lib = TagLibrary("shop_tags")
#     price(amount; currency = "€") = "$currency$(round(amount; digits = 2))"
#     simple_tag!(price, lib, "price")
#     inclusion_tag!(lib, "cart_summary", "shop/cart_summary.html"; takes_context = true) do ctx
#         Dict("items" => ctx["cart"].items)
#     end
#     filter!(lib, "cents", (v, _) -> round(Int, 100v))
#
#     {% load shop_tags %}{% price item.cost currency="£" %} {% price 3 as p %}{{ p }} {% cart_summary %} {{ x|cents }}

# --- ifchanged ---

struct IfChangedNode <: Node
    exprs::Vector{FilterExpr}
    body::Vector{Node}
    otherwise::Vector{Node}
end
child_nodelists(n::IfChangedNode) = (n.body, n.otherwise)
function tag_ifchanged(p::Parser, t::Token)
    exprs = [parse_filter_expr(b) for b in split_contents(t.contents)[2:end]]
    body, endtag = parse_nodes(p, ["else", "endifchanged"])
    otherwise = endtag == "else" ? first(parse_nodes(p, ["endifchanged"])) : Node[]
    IfChangedNode(exprs, body, otherwise)
end
# what it last saw is kept for each run of the loop it's in (as Django's, which keeps it in the forloop)
function render!(io::IO, n::IfChangedNode, ctx::Context)
    state = get!(Dict{UInt,Any}, ctx.render_ctx, :ifchanged)
    loop = lookup(ctx, "forloop")
    rendered = isempty(n.exprs) ? render_nodes(n.body, ctx) : nothing
    current = isempty(n.exprs) ? rendered : Any[eval_fe(fe, ctx) for fe in n.exprs]
    k = objectid(n)
    last = get(state, k, nothing)
    if last === nothing || last[1] !== loop || last[2] != current
        state[k] = (loop, current)
        rendered === nothing ? render_nodes(io, n.body, ctx) : write(io, rendered)
    else
        render_nodes(io, n.otherwise, ctx)
    end
end

# --- regroup ---

struct RegroupNode <: Node
    list::FilterExpr
    by::FilterExpr
    asvar::String
end
function tag_regroup(p::Parser, t::Token)
    m = match(r"^regroup\s+(.+?)\s+by\s+(.+?)\s+as\s+(\w+)$"s, t.contents)
    m === nothing && throw(TemplateSyntaxError("'regroup' should be 'regroup <list> by <attribute> as <name>'"))
    RegroupNode(parse_filter_expr(m[1]), parse_filter_expr("juango_regroup_item." * m[2]), m[3])
end
# each group has .grouper and .list, and unpacks: {% for grouper, items in groups %} (Django's GroupedResult)
function render!(io::IO, n::RegroupNode, ctx::Context)
    groups = NamedTuple{(:grouper, :list),Tuple{Any,Vector{Any}}}[]
    for item in to_iterable(eval_fe(n.list, ctx))
        key = with_scope(() -> eval_fe(n.by, ctx), ctx, Dict{String,Any}("juango_regroup_item" => item))
        if !isempty(groups) && isequal(groups[end].grouper, key)
            push!(groups[end].list, item)
        else
            push!(groups, (grouper = key, list = Any[item]))
        end
    end
    ctx[n.asvar] = groups
    nothing
end

# --- widthratio / templatetag / lorem / debug ---

struct WidthRatioNode <: Node
    value::FilterExpr
    max::FilterExpr
    width::FilterExpr
    asvar::Union{Nothing,String}
end
function tag_widthratio(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    asvar = length(bits) == 5 && bits[4] == "as" ? bits[5] : nothing
    asvar === nothing || (bits = bits[1:3])
    length(bits) == 3 || throw(TemplateSyntaxError("'widthratio' takes three arguments (and optionally 'as name')"))
    WidthRatioNode(parse_filter_expr(bits[1]), parse_filter_expr(bits[2]), parse_filter_expr(bits[3]), asvar)
end
# as Django's: Python's float() of the value and maximum and int() of the width; "" for a value it can't
# use, "0" for a maximum of 0, and Python's round (half to even)
function render!(io::IO, n::WidthRatioNode, ctx::Context)
    wv = eval_fe(n.width, ctx)
    w = wv isa Real && !(wv isa Bool) ? (isfinite(wv) ? trunc(Int, wv) : nothing) : wv isa AbstractString || wv isa SafeString ? tryparse(Int, strip(str(wv))) : nothing
    w === nothing && throw(TemplateSyntaxError("widthratio final argument must be a number"))
    pyfloat(x) = x isa Real ? Float64(x) : x isa AbstractString || x isa SafeString ? tryparse(Float64, strip(str(x))) : nothing
    v, m = pyfloat(eval_fe(n.value, ctx)), pyfloat(eval_fe(n.max, ctx))
    r = if v === nothing || m === nothing
        ""
    elseif m == 0
        "0"
    else
        x = v / m * w
        isfinite(x) ? string(round(Int, x, RoundNearest)) : ""
    end
    n.asvar === nothing ? write(io, r) : (ctx[n.asvar] = r; nothing)
end

const TEMPLATETAG_BITS = Dict("openblock" => "{%", "closeblock" => "%}", "openvariable" => "{{", "closevariable" => "}}",
                              "openbrace" => "{", "closebrace" => "}", "opencomment" => "{#", "closecomment" => "#}")
function tag_templatetag(p::Parser, t::Token)
    bits = split_contents(t.contents)
    (length(bits) == 2 && haskey(TEMPLATETAG_BITS, bits[2])) ||
        throw(TemplateSyntaxError("'templatetag' takes one of: $(join(sort(collect(keys(TEMPLATETAG_BITS))), ", "))"))
    TextNode(TEMPLATETAG_BITS[bits[2]])
end

const LOREM_COMMON_P = "Lorem ipsum dolor sit amet, consectetur adipisicing elit, sed do eiusmod tempor incididunt ut labore et " *
    "dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo " *
    "consequat. Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur. " *
    "Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum."
const LOREM_COMMON_WORDS = split("lorem ipsum dolor sit amet consectetur adipisicing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua")
const LOREM_WORDS = split("exercitationem perferendis perspiciatis laborum eveniet sunt iure nam nobis eum cum officiis excepturi " *
    "odio consectetur quasi aut quisquam vel eligendi itaque non odit tempore quaerat dignissimos facilis neque nihil expedita " *
    "vitae vero ipsum nisi animi cumque pariatur velit modi natus iusto eaque sequi illo sed ex et voluptatibus tempora veritatis " *
    "ratione assumenda incidunt nostrum placeat aliquid fuga provident praesentium rem necessitatibus suscipit adipisci quidem " *
    "possimus voluptas debitis sint accusantium unde sapiente voluptate qui aspernatur laudantium soluta amet quo aliquam saepe " *
    "culpa libero ipsa dicta reiciendis nesciunt doloribus autem impedit minima maiores repudiandae ipsam obcaecati ullam enim " *
    "totam delectus ducimus quis voluptates dolores molestiae harum dolorem quia voluptatem molestias magni distinctio omnis illum " *
    "dolorum voluptatum ea quas quam corporis quae blanditiis atque deserunt laboriosam earum consequuntur hic cupiditate quibusdam " *
    "accusamus ut rerum error minus eius ab ad nemo fugit officia at in id quos reprehenderit numquam iste fugiat sit inventore " *
    "beatae repellendus magnam recusandae quod explicabo doloremque aperiam consequatur asperiores commodi optio dolor labore " *
    "temporibus repellat veniam architecto est esse mollitia nulla a similique eos alias dolore tenetur deleniti porro facere " *
    "maxime corrupti")

"`k` different words, at random (Python's `random.sample`)."
lorem_sample(k::Int) = String.(shuffle(LOREM_WORDS)[1:k])      # (Random here is the ORM's Random())
"""
Django's lorem_ipsum `words`: `n` words, the common ones first (with `common`); past the 19 of them, random different
words (as many sets as it takes). As Python's slice, a negative `n` is that many fewer common words.
"""
function lorem_words(n::Int, common::Bool)
    wl = common ? String.(LOREM_COMMON_WORDS) : String[]
    c = length(wl)
    if n > c
        n -= c
        while n > 0
            k = min(n, length(LOREM_WORDS))
            n -= k
            append!(wl, lorem_sample(k))
        end
    else
        wl = wl[1:(n >= 0 ? n : max(0, c + n))]
    end
    join(wl, " ")
end
function lorem_sentence()
    sections = [join(lorem_sample(rand(3:12)), " ") for _ in 1:rand(1:5)]
    s = join(sections, ", ")
    uppercasefirst(s) * rand(("?", "."))
end
lorem_paragraph() = join([lorem_sentence() for _ in 1:rand(1:4)], " ")
lorem_paragraphs(n::Int, common::Bool) = [i == 1 && common ? LOREM_COMMON_P : lorem_paragraph() for i in 1:n]

struct LoremNode <: Node
    count::FilterExpr
    method::String
    common::Bool
end
function tag_lorem(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    common = !(!isempty(bits) && bits[end] == "random")
    common || pop!(bits)
    method = !isempty(bits) && bits[end] in ("w", "p", "b") ? pop!(bits) : "b"
    length(bits) <= 1 || throw(TemplateSyntaxError("incorrect format for 'lorem' tag"))
    LoremNode(parse_filter_expr(isempty(bits) ? "1" : bits[1]), method, common)
end
function render!(io::IO, n::LoremNode, ctx::Context)
    k = Int(tonum(eval_fe(n.count, ctx)))
    n.method == "w" && return write(io, lorem_words(k, n.common))
    ps = lorem_paragraphs(k, n.common)
    write(io, n.method == "p" ? join(["<p>$x</p>" for x in ps], "\n\n") : join(ps, "\n\n"))
end

struct DebugNode <: Node end
tag_debug(p::Parser, t::Token) = DebugNode()
function render!(io::IO, ::DebugNode, ctx::Context)
    settings.DEBUG || return nothing                 # (nothing unless DEBUG, as Django's)
    merged = Dict{String,Any}()
    for d in ctx.stack
        merge!(merged, d)
    end
    lines = ["$(k) => $(repr(v; context = :limit => true))" for (k, v) in sort(collect(merged); by = first)]
    write(io, "<pre>", escape_html(join(lines, "\n")), "</pre>")
end

# --- resetcycle ---

struct ResetCycleNode <: Node
    name::Union{Nothing,String}
end
function tag_resetcycle(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) <= 2 || throw(TemplateSyntaxError("'resetcycle' takes at most one argument"))
    # (a cycle it can reset must come before it, as Django's)
    if length(bits) == 2
        haskey(get(p.extra, :named_cycles, Dict()), bits[2]) || throw(TemplateSyntaxError("Named cycle '$(bits[2])' does not exist."))
    else
        haskey(p.extra, :last_cycle) || throw(TemplateSyntaxError("No cycles in template."))
    end
    ResetCycleNode(length(bits) == 2 ? bits[2] : nothing)
end
function render!(io::IO, n::ResetCycleNode, ctx::Context)
    counters = get!(IdDict{Any,Int}, ctx.render_ctx, :cycles)::IdDict{Any,Int}
    k = n.name === nothing ? get(ctx.render_ctx, :last_cycle, nothing) :
        get(get(ctx.render_ctx, :cycle_names, Dict{String,Any}()), n.name, nothing)
    k === nothing || (counters[k] = 0)
    nothing
end

# --- filter / querystring ---

struct FilterBlockNode <: Node
    fe::FilterExpr
    body::Vector{Node}
end
child_nodelists(n::FilterBlockNode) = (n.body,)
function tag_filter(p::Parser, t::Token)
    bits = split(t.contents; limit = 2)
    length(bits) == 2 || throw(TemplateSyntaxError("'filter' needs at least one filter"))
    any(f -> strip(first(split(f, ':'))) in ("escape", "safe"), split(bits[2], '|')) &&
        throw(TemplateSyntaxError("use {% autoescape %} instead of the 'escape' or 'safe' filters in 'filter'"))
    FilterBlockNode(parse_filter_expr("juango_filter_content|" * bits[2]), first(parse_nodes(p, ["endfilter"])))
end
function render!(io::IO, n::FilterBlockNode, ctx::Context)
    content = render_nodes(n.body, ctx)
    v = with_scope(() -> eval_fe(n.fe, ctx), ctx, Dict{String,Any}("juango_filter_content" => SafeString(content)))
    write(io, display_string(v))          # the content was escaped as it was rendered
end

"""
`{% querystring page=2 sort=None %}`: the current request's query string with those changes
(`None` removes a key; a list gives repeated values), as `?a=1&b=2`. An optional first
argument (a dict or QueryDict) replaces the request's parameters.
"""
struct QueryStringNode <: Node
    base::Union{Nothing,FilterExpr}
    changes::Vector{Tuple{String,FilterExpr}}
    asvar::Union{Nothing,String}
end
function tag_querystring(p::Parser, t::Token)
    bits, asvar = split_asvar(split_contents(t.contents)[2:end])
    base = !isempty(bits) && !occursin('=', bits[1]) ? parse_filter_expr(popfirst!(bits)) : nothing
    QueryStringNode(base, parse_kwargs(bits), asvar)
end
function render!(io::IO, n::QueryStringNode, ctx::Context)
    params = Dict{String,Vector{String}}()
    order = String[]
    # (with no QueryDict given it needs the request, as Django's)
    n.base === nothing && ctx.request === nothing && throw(TemplateSyntaxError("'querystring' needs the request in the context, or a QueryDict"))
    src = n.base !== nothing ? eval_fe(n.base, ctx) : ctx.request.GET
    if src isa QueryDict
        for k in keys(src.data)
            params[k] = copy(src.data[k]); push!(order, k)
        end
    elseif src isa AbstractDict
        for (k, v) in src
            params[string(k)] = v isa AbstractVector ? [display_string(x) for x in v] : [display_string(v)]; push!(order, string(k))
        end
    end
    sort!(order)
    for (k, fe) in n.changes
        v = eval_fe(fe, ctx)
        if v === nothing || v isa Undefined
            delete!(params, k)
        else
            params[k] = v isa AbstractVector ? [display_string(x) for x in v] : [display_string(v)]
            k in order || push!(order, k)
        end
    end
    q = join(["$(URIs.escapeuri(k))=$(URIs.escapeuri(v))" for k in order if haskey(params, k) for v in params[k]], "&")
    out = isempty(q) ? "?" : "?" * q
    n.asvar === nothing ? write(io, ctx.autoescape ? escape_html(out) : out) : (ctx[n.asvar] = out; nothing)
end

# --- partials: {% partialdef name [inline] %}...{% endpartialdef %} and {% partial name %} ---

struct PartialDefNode <: Node
    name::String
    inline::Bool
    body::Vector{Node}
end
child_nodelists(n::PartialDefNode) = (n.body,)
function tag_partialdef(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    (1 <= length(bits) <= 2 && (length(bits) == 1 || bits[2] == "inline")) ||
        throw(TemplateSyntaxError("'partialdef' takes a name and optionally 'inline'"))
    body, _ = parse_nodes(p, ["endpartialdef", "endpartialdef $(bits[1])"])
    partials = get!(Dict{String,PartialDefNode}, p.extra, :partials)
    haskey(partials, bits[1]) && throw(TemplateSyntaxError("partial '$(bits[1])' is defined twice"))
    partials[bits[1]] = PartialDefNode(bits[1], length(bits) == 2, body)
end
render!(io::IO, n::PartialDefNode, ctx::Context) = n.inline ? render_nodes(io, n.body, ctx) : nothing

struct PartialNode <: Node
    name::String
    partials::Dict{String,PartialDefNode}     # the template's own, filled in as it is parsed
    template::String
end
function tag_partial(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) == 2 || throw(TemplateSyntaxError("'partial' takes one argument: the partial's name"))
    PartialNode(bits[2], get!(Dict{String,PartialDefNode}, p.extra, :partials), p.name)
end
function render!(io::IO, n::PartialNode, ctx::Context)
    d = get(n.partials, n.name, nothing)
    d === nothing && throw(TemplateSyntaxError("partial '$(n.name)' is not defined in template '$(n.template)'"))
    render_nodes(io, d.body, ctx)
end

"`get_template(\"page.html#name\")`: just that partial of the template, as a Template."
function partial_template(fullname::AbstractString, engine = nothing)
    base, part = split(fullname, '#'; limit = 2)
    t = engine === nothing ? get_template(base) : getfield(get_template(engine, base), :template)
    for d in nodes_of_type(PartialDefNode, t.nodes)
        d.name == part && return Template(String(fullname), d.body, t.origin)
    end
    throw(TemplateDoesNotExist("partial '$part' not found in template '$base'", String[]))
end

# --- custom tag libraries ---

"A set of custom tags and filters that templates load with `{% load name %}`."
struct TagLibrary
    name::String
    tags::Dict{String,Function}
    filters::Dict{String,TemplateFilter}
end
const TAG_LIBRARIES = Dict{String,TagLibrary}()
"Built-in library names: their tags are always available, so `{% load %}` only adds their filters (if any)."
const BUILTIN_LIBRARIES = Set(["static", "i18n", "l10n", "tz", "cache", "humanize", "admin_urls", "admin_list", "admin_modify"])

"`TagLibrary(\"name\")`: create (or replace) the library loaded by `{% load name %}`."
function TagLibrary(name::AbstractString)
    lib = TagLibrary(String(name), Dict{String,Function}(), Dict{String,TemplateFilter}())
    TAG_LIBRARIES[lib.name] = lib
    lib
end

"Register a full tag in a library: `f(parser, token) -> Node`, as for `register_tag!`."
tag!(lib::TagLibrary, name, f) = (lib.tags[string(name)] = f; lib)
tag!(f::Function, lib::TagLibrary, name) = tag!(lib, name, f)

"""
    filter!(lib, name, f; is_safe=false, needs_autoescape=false)

Register a filter that comes with the library: templates use it after `{% load lib %}`
(or `{% load name from lib %}`). Global filters are registered with `register_filter!`.
"""
function Base.filter!(lib::TagLibrary, name, f; is_safe = false, needs_autoescape = false)
    lib.filters[string(name)] = TemplateFilter(f, is_safe, needs_autoescape)
    clear_template_cache!()
    lib
end
Base.filter!(f::Function, lib::TagLibrary, name; kw...) = filter!(lib, name, f; kw...)

"Arguments of a simple/inclusion tag: positional and `name=value`, then an optional `as var`."
function parse_tag_args(bits)
    bits, asvar = split_asvar(bits)
    args = FilterExpr[]
    kwargs = Tuple{String,FilterExpr}[]
    for b in bits
        m = match(r"^(\w+)=(.+)$"s, b)
        m === nothing ? (isempty(kwargs) ? push!(args, parse_filter_expr(b)) :
                         throw(TemplateSyntaxError("positional argument '$b' after keyword arguments"))) :
                        push!(kwargs, (String(m[1]), parse_filter_expr(m[2])))
    end
    args, kwargs, asvar
end
"A tag argument's value; string literals arrive as plain `String`s."
tag_arg(fe::FilterExpr, ctx) = (v = eval_fe(fe, ctx); fe.base isa Literal && isempty(fe.filters) && v isa SafeString ? v.s : v)
eval_tag_args(ctx, args, kwargs) = (Any[tag_arg(a, ctx) for a in args],
                                     (; (Symbol(k) => tag_arg(fe, ctx) for (k, fe) in kwargs)...))

struct SimpleTagNode <: Node
    f::Function
    takes_context::Bool
    args::Vector{FilterExpr}
    kwargs::Vector{Tuple{String,FilterExpr}}
    asvar::Union{Nothing,String}
end
function render!(io::IO, n::SimpleTagNode, ctx::Context)
    a, kw = eval_tag_args(ctx, n.args, n.kwargs)
    v = n.takes_context ? n.f(ctx, a...; kw...) : n.f(a...; kw...)
    n.asvar === nothing ? write(io, ctx.autoescape ? conditional_escape(v) : display_string(v)) : (ctx[n.asvar] = v; nothing)
end

"""
    simple_tag!(f, lib, name; takes_context=false)

`{% name arg1 arg2 key=value [as var] %}` calls `f(arg1, arg2; key=value)` (with the
template `Context` first when `takes_context`) and outputs the result, escaped unless it
is a `SafeString`; `as var` stores it instead.
"""
function simple_tag!(f::Function, lib::TagLibrary, name; takes_context = false)
    tag!(lib, name, (p, t) -> SimpleTagNode(f, takes_context, parse_tag_args(split_contents(t.contents)[2:end])...))
end

struct SimpleBlockTagNode <: Node
    f::Function
    takes_context::Bool
    nodes::Vector{Node}
    args::Vector{FilterExpr}
    kwargs::Vector{Tuple{String,FilterExpr}}
    asvar::Union{Nothing,String}
end
child_nodelists(n::SimpleBlockTagNode) = (n.nodes,)
function render!(io::IO, n::SimpleBlockTagNode, ctx::Context)
    content = SafeString(render_nodes(n.nodes, ctx))
    a, kw = eval_tag_args(ctx, n.args, n.kwargs)
    v = n.takes_context ? n.f(ctx, content, a...; kw...) : n.f(content, a...; kw...)
    n.asvar === nothing ? write(io, ctx.autoescape ? conditional_escape(v) : display_string(v)) : (ctx[n.asvar] = v; nothing)
end

"""
    simple_block_tag!(f, lib, name; takes_context = false, end_name = "end" * name)

`{% name arg1 key=value [as var] %}...{% endname %}` calls `f(content, arg1; key=value)` with the rendered
content between the tags (a `SafeString`; the template `Context` comes first when `takes_context`) and outputs the
result, escaped unless it's a `SafeString` (Django 5.2's `simple_block_tag`); `as var` stores it instead.
`end_name` names the closing tag.
"""
function simple_block_tag!(f::Function, lib::TagLibrary, name; takes_context = false, end_name = nothing)
    endn = end_name === nothing ? "end" * string(name) : string(end_name)
    tag!(lib, name, (p, t) -> begin
        args, kwargs, asvar = parse_tag_args(split_contents(t.contents)[2:end])
        nodes, _ = parse_nodes(p, [endn])
        SimpleBlockTagNode(f, takes_context, nodes, args, kwargs, asvar)
    end)
end

struct InclusionTagNode <: Node
    f::Function
    template::String
    takes_context::Bool
    args::Vector{FilterExpr}
    kwargs::Vector{Tuple{String,FilterExpr}}
end
function render!(io::IO, n::InclusionTagNode, ctx::Context)
    a, kw = eval_tag_args(ctx, n.args, n.kwargs)
    d = to_context_dict(n.takes_context ? n.f(ctx, a...; kw...) : n.f(a...; kw...))
    t = context_get_template(ctx, n.template)
    sub = Context(d; request = ctx.request)
    sub.autoescape = ctx.autoescape
    sub.render_ctx = inner_render_ctx(ctx.render_ctx, t)
    haskey(d, "csrf_token") || (tok = lookup(ctx, "csrf_token"); tok === UNDEF || (sub["csrf_token"] = tok))
    run_nodes(io, t.nodes, sub)
end

"""
    inclusion_tag!(f, lib, name, template; takes_context=false)

`{% name args... %}` renders `template` with the Dict that `f(args...; kwargs...)` returns
(only that: the page's variables aren't visible unless `takes_context` passes them on).
"""
function inclusion_tag!(f::Function, lib::TagLibrary, name, template; takes_context = false)
    tag!(lib, name, function (p, t)
        args, kwargs, asvar = parse_tag_args(split_contents(t.contents)[2:end])
        asvar === nothing || throw(TemplateSyntaxError("inclusion tag '$name' doesn't support 'as'"))
        InclusionTagNode(f, string(template), takes_context, args, kwargs)
    end)
end

"An engine's library: a `TagLibrary`, or a registered library's name (`nothing` for Juango's built-in ones, always loaded)."
function engine_library(v)
    v isa TagLibrary && return v
    name = string(v)
    haskey(TAG_LIBRARIES, name) && return TAG_LIBRARIES[name]
    name in BUILTIN_LIBRARIES && return nothing
    throw(ArgumentError("Invalid template library: '$name' is not a registered tag library"))
end

"""
    engine_libraries(engine) -> Dict{String,TagLibrary}

The libraries `{% load %}` finds in an engine's templates (Django's `engine.libraries`): the registered
ones, then the engine's own `libraries` (which take precedence).
"""
function engine_libraries(e::JuangoTemplates)
    d = copy(TAG_LIBRARIES)
    for (k, v) in e.libraries
        l = engine_library(v)
        l === nothing ? delete!(d, k) : (d[k] = l)
    end
    d
end
"`engine_builtins(engine)`: the libraries an engine's templates have without `{% load %}` (Django's `engine.builtins`, after its default tags and filters)."
engine_builtins(e::JuangoTemplates) = TagLibrary[l for l in (engine_library(b) for b in e.builtins) if l !== nothing]

add_engine_builtins!(p, filters, e) = nothing
function add_engine_builtins!(p, filters, e::JuangoTemplates)
    isempty(e.builtins) && return nothing
    tags = get!(Dict{String,Function}, p.extra, :tags)
    for l in engine_builtins(e)
        merge!(tags, l.tags)
        merge!(filters, l.filters)
    end
    nothing
end

"`{% load lib1 lib2 %}` or `{% load name1 name2 from lib %}`: make a library's tags and filters available in this template."
function load_libraries!(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    tags = get!(Dict{String,Function}, p.extra, :tags)
    filters = LOADED_FILTERS[]
    e = PARSE_ENGINE[]
    own = e isa JuangoTemplates ? e.libraries : Dict{String,Any}()
    lib(name) = haskey(own, name) ? engine_library(own[name]) : haskey(TAG_LIBRARIES, name) ? TAG_LIBRARIES[name] :
        name in BUILTIN_LIBRARIES ? nothing :
        throw(TemplateSyntaxError("'$name' is not a registered tag library. Known: " *
                                  join(sort!(collect(union(keys(TAG_LIBRARIES), BUILTIN_LIBRARIES, keys(own)))), ", ")))
    if length(bits) >= 3 && bits[end-1] == "from"
        libname = bits[end]
        l = lib(libname)
        for name in bits[1:end-2]
            if l !== nothing && haskey(l.tags, name)
                tags[name] = l.tags[name]
            elseif l !== nothing && haskey(l.filters, name)
                filters[name] = l.filters[name]
            elseif !(libname in BUILTIN_LIBRARIES && haskey(TAGS, name))    # built-in tags are always loaded
                throw(TemplateSyntaxError("'$name' is not a tag or filter in library '$libname'"))
            end
        end
    else
        for name in bits
            l = lib(name)
            l === nothing && continue
            merge!(tags, l.tags)
            merge!(filters, l.filters)
        end
    end
    nothing
end

"For an unknown filter: which library would provide it."
function load_hint(name::AbstractString)
    for l in values(TAG_LIBRARIES)
        haskey(l.filters, name) && return ". Did you forget {% load $(l.name) %}?"
    end
    ""
end

for (name, f) in ("ifchanged" => tag_ifchanged, "regroup" => tag_regroup, "widthratio" => tag_widthratio,
                  "templatetag" => tag_templatetag, "lorem" => tag_lorem, "debug" => tag_debug,
                  "resetcycle" => tag_resetcycle, "filter" => tag_filter, "querystring" => tag_querystring,
                  "partialdef" => tag_partialdef, "partial" => tag_partial)
    TAGS[name] = f
end

# --- filters ---

const PHONE_LETTERS = Dict(c => d for (d, cs) in ('2' => "abc", '3' => "def", '4' => "ghi", '5' => "jkl", '6' => "mno",
                                                   '7' => "pqrs", '8' => "tuv", '9' => "wxyz") for c in cs)

function unordered_list_html(items, ae)
    io = IOBuffer()
    function walk(list, indent)
        i = 1
        list = collect(list)
        while i <= length(list)
            item = list[i]
            sub = i < length(list) && list[i+1] isa AbstractVector ? list[i+1] : nothing
            text = ae ? conditional_escape(item) : display_string(item)
            print(io, "\t"^indent, "<li>", text)
            if sub !== nothing
                print(io, "\n", "\t"^indent, "<ul>\n")
                walk(sub, indent + 1)
                print(io, "\t"^indent, "</ul>\n", "\t"^indent)
                i += 1
            end
            print(io, "</li>\n")
            i += 1
        end
    end
    walk(items, 1)
    rstrip(take_string!(io), '\n')
end


let F(name, f; kw...) = register_filter!(name, f; kw...)
    F("get_digit", (v, a) -> begin
        n = v isa Integer ? v : tryparse(Int, str(v)); k = tonum(a)
        (n === nothing || !(k isa Integer) || k < 1) && return v
        s = string(abs(n)); k > length(s) ? 0 : parse(Int, s[end-k+1])
    end)
    F("unordered_list", (v, _, ae) -> SafeString(unordered_list_html(to_iterable(v), ae)); needs_autoescape = true)
    F("escapejs", (v, _) -> join(c in "\\'\"<>&=-;`\u2028\u2029" || c < ' ' || '\x7f' <= c <= '\u9f' ? "\\u" * uppercase(string(UInt32(c), base = 16, pad = 4)) : string(c)
                                 for c in str(v)))
    F("timeuntil", (v, a) -> (r = try timeuntil(v, a) catch; "" end; something(r, "")))
    F("escapeseq", (v, _) -> [SafeString(conditional_escape(x)) for x in to_iterable(v)])
    F("safeseq", (v, _) -> [SafeString(display_string(x)) for x in to_iterable(v)])
    F("pprint", (v, _) -> sprint(show, MIME"text/plain"(), v))
end
