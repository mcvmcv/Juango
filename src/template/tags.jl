# Template engine: built-in tags --------------------------------------------------------------

# --- if -------------------------------------------------------------------------------

abstract type Cond end
struct CondValue <: Cond
    fe::FilterExpr
end
struct CondOp <: Cond
    op::Symbol
    args::Vector{Cond}
end
CondOp(op::AbstractString, args) = CondOp(Symbol(op), args)
const OP_NOT_IN, OP_IS_NOT = Symbol("not in"), Symbol("is not")

mutable struct CondParser
    toks::Vector{String}
    i::Int
end
peekt(cp::CondParser) = cp.i <= length(cp.toks) ? cp.toks[cp.i] : nothing
nextt!(cp::CondParser) = (t = peekt(cp); cp.i += 1; t)

function parse_cond(toks::Vector{String})
    isempty(toks) && throw(TemplateSyntaxError("'if' statement requires a condition"))
    cp = CondParser(toks, 1)
    c = parse_or(cp)
    peekt(cp) === nothing || throw(TemplateSyntaxError("unused '$(peekt(cp))' in if expression"))
    c
end
function parse_or(cp)
    l = parse_and(cp)
    while peekt(cp) == "or"
        nextt!(cp)
        l = CondOp("or", [l, parse_and(cp)])
    end
    l
end
function parse_and(cp)
    l = parse_not(cp)
    while peekt(cp) == "and"
        nextt!(cp)
        l = CondOp("and", [l, parse_not(cp)])
    end
    l
end
function parse_not(cp)
    if peekt(cp) == "not"
        nextt!(cp)
        return CondOp("not", [parse_not(cp)])
    end
    parse_cmp(cp)
end
const CMP_OPS = ("==", "!=", "<", ">", "<=", ">=", "in", "is", "=")
function parse_cmp(cp)
    t = nextt!(cp)
    t === nothing && throw(TemplateSyntaxError("unexpected end of if expression"))
    t in ("and", "or", "not") && throw(TemplateSyntaxError("unexpected '$t' in if expression"))
    l = CondValue(parse_filter_expr(t))
    op = peekt(cp)
    if op == "not" && cp.i + 1 <= length(cp.toks) && cp.toks[cp.i+1] == "in"
        cp.i += 2
        return CondOp("not in", [l, parse_operand_cond(cp)])
    elseif op == "is" && cp.i + 1 <= length(cp.toks) && cp.toks[cp.i+1] == "not"
        cp.i += 2
        return CondOp("is not", [l, parse_operand_cond(cp)])
    elseif op !== nothing && op in CMP_OPS
        nextt!(cp)
        return CondOp(op == "=" ? "==" : op, [l, parse_operand_cond(cp)])
    end
    l
end
function parse_operand_cond(cp)
    t = nextt!(cp)
    t === nothing && throw(TemplateSyntaxError("missing right-hand operand in if expression"))
    CondValue(parse_filter_expr(t))
end

function value_eq(a, b)
    a isa SafeString && (a = a.s)
    b isa SafeString && (b = b.s)
    try
        return isequal(a, b) || a == b
    catch
        return false
    end
end
function value_in(a, b)
    a isa SafeString && (a = a.s)
    b isa SafeString && (b = b.s)
    b === nothing && return false
    try
        b isa AbstractString && return occursin(string(a), b)
        b isa AbstractDict && return haskey(b, a) || (a isa AbstractString && haskey(b, Symbol(a)))
        return any(x -> value_eq(a, x), b)
    catch
        return false
    end
end

function eval_cond(c::CondValue, ctx)
    v = eval_fe(c.fe, ctx; ignore_failures = true)
    v === UNDEF ? nothing : v
end
function eval_cond(c::CondOp, ctx)
    op = c.op
    op === :not && return !truthy(eval_cond(c.args[1], ctx))
    op === :and && return truthy(eval_cond(c.args[1], ctx)) && truthy(eval_cond(c.args[2], ctx))
    op === :or && return truthy(eval_cond(c.args[1], ctx)) || truthy(eval_cond(c.args[2], ctx))
    compare(op, eval_cond(c.args[1], ctx), eval_cond(c.args[2], ctx))
end
"A comparison in `{% if %}`: `==`, `!=`, `in`, `not in`, `is`, `is not`, `<`, `>`, `<=`, `>=`."
function compare(op::Symbol, a, b)
    op === :(==) && return value_eq(a, b)
    op === :(!=) && return !value_eq(a, b)
    op === :in && return value_in(a, b)
    op === OP_NOT_IN && return !value_in(a, b)
    op === :is && return a === b
    op === OP_IS_NOT && return a !== b
    a isa SafeString && (a = a.s)
    b isa SafeString && (b = b.s)
    try
        op === :< && return a < b
        op === :> && return a > b
        op === :<= && return a <= b
        op === :>= && return a >= b
    catch
        return false
    end
    false
end

struct IfNode <: Node
    branches::Vector{Tuple{Union{Nothing,Cond},Vector{Node}}}
end
child_nodelists(n::IfNode) = [b[2] for b in n.branches]

function tag_if(p::Parser, t::Token)
    branches = Tuple{Union{Nothing,Cond},Vector{Node}}[]
    cond = parse_cond(split_contents(t.contents)[2:end])
    while true
        nodes, endtag = parse_nodes(p, ["elif", "else", "endif"])
        push!(branches, (cond, nodes))
        cmd = first(split(endtag))
        if cmd == "elif"
            cond = parse_cond(split_contents(endtag)[2:end])
        elseif cmd == "else"
            strip(endtag) == "else" || throw(TemplateSyntaxError("Malformed template tag: '$(endtag)'"))     # ({% else if %}, as Django's)
            nodes, _ = parse_nodes(p, ["endif"])
            push!(branches, (nothing, nodes))
            break
        else
            break
        end
    end
    IfNode(branches)
end
function render!(io::IO, n::IfNode, ctx::Context)
    for (cond, nodes) in n.branches
        if cond === nothing || truthy(eval_cond(cond, ctx))
            render_nodes(io, nodes, ctx)
            return
        end
    end
end

# Compiled conditions: `and`/`or`/`not` become Julia's, values and comparisons are inlined.
gen_cond(c::CondValue) = (v = gensym("c"); :(let $v = $(gen_fe(c.fe; ignore_failures = true)); $v === $(GlobalRef(_M, :UNDEF)) ? nothing : $v end))
function gen_cond(c::CondOp)
    t(x) = :($(GlobalRef(_M, :truthy))($(gen_cond(x))))
    c.op === :not && return :(!$(t(c.args[1])))
    c.op === :and && return :($(t(c.args[1])) && $(t(c.args[2])))
    c.op === :or && return :($(t(c.args[1])) || $(t(c.args[2])))
    :($(GlobalRef(_M, :compare))($(QuoteNode(c.op)), $(gen_cond(c.args[1])), $(gen_cond(c.args[2]))))
end

function gen_node(n::IfNode)                     # compiled: if / elseif / else
    ex = nothing
    for (cond, nodes) in Iterators.reverse(n.branches)
        body = gen_nodes(nodes)
        ex = cond === nothing ? body :
             Expr(:if, :($(GlobalRef(_M, :truthy))($(gen_cond(cond)))),
                  body, (ex === nothing ? () : (ex,))...)
    end
    something(ex, :nothing)
end

# --- for ------------------------------------------------------------------------------

struct ForNode <: Node
    loopvars::Vector{String}
    iterable::FilterExpr
    reversed::Bool
    body::Vector{Node}
    empty::Vector{Node}
end
child_nodelists(n::ForNode) = (n.body, n.empty)

function tag_for(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    length(bits) >= 3 || throw(TemplateSyntaxError("'for' statements should have at least four words: $(t.contents)"))
    reversed = bits[end] == "reversed"
    reversed && pop!(bits)
    inpos = findlast(==("in"), bits)
    inpos === nothing && throw(TemplateSyntaxError("'for' statements should use the format 'for x in y'"))
    loopvars = String.(split(join(bits[1:inpos-1], " "), r" *, *"))
    # (as Django's: names, not empty, quoted or filtered)
    any(v -> isempty(v) || any(c -> c in " \"'|", v), loopvars) &&
        throw(TemplateSyntaxError("'for' tag received an invalid argument: $(t.contents)"))
    iterable = parse_filter_expr(join(bits[inpos+1:end], " "))
    body, endtag = parse_nodes(p, ["empty", "endfor"])
    empty = Node[]
    if endtag == "empty"
        empty, _ = parse_nodes(p, ["endfor"])
    end
    ForNode(loopvars, iterable, reversed, body, empty)
end

"Materialise something iterable for `{% for %}`."
to_iterable(::Nothing) = Any[]
to_iterable(::Undefined) = Any[]
to_iterable(x::AbstractString) = collect(x)
to_iterable(x::SafeString) = collect(x.s)
to_iterable(x::AbstractVector) = x            # (callers don't change it)
to_iterable(x) = collect(x)

"""
`forloop` inside `{% for %}`: `counter`, `counter0`, `revcounter`, `revcounter0`, `first`,
`last`, `length` and `parentloop`. One object per loop, updated in place each iteration (as
Django updates its dict).
"""
mutable struct ForLoop
    counter::Int
    counter0::Int
    revcounter::Int
    revcounter0::Int
    first::Bool
    last::Bool
    length::Int
    parentloop::Any
end
function tattr(l::ForLoop, ::Val{S}) where {S}
    S in (:counter, :counter0, :revcounter, :revcounter0, :first, :last, :length, :parentloop) ? getfield(l, S) : NOTFOUND
end
Base.getindex(l::ForLoop, k::AbstractString) = getfield(l, Symbol(k))     # forloop["counter"], as with the old Dict
# `{{ forloop.counter }}` is looked up on every iteration: no dispatch on the Val
function getattr(l::ForLoop, part::AbstractString, sym::Symbol, @nospecialize(val), idx::Int)
    sym === :counter && return l.counter
    sym === :counter0 && return l.counter0
    sym === :first && return l.first
    sym === :last && return l.last
    sym === :revcounter && return l.revcounter
    sym === :revcounter0 && return l.revcounter0
    sym === :length && return l.length
    sym === :parentloop && return l.parentloop
    getattr_other(l, part, sym, val, idx)
end

render!(io::IO, n::ForNode, ctx::Context) =
    run_for(io, n, ctx, (io, ctx) -> render_nodes(io, n.body, ctx), (io, ctx) -> render_nodes(io, n.empty, ctx))
gen_node(n::ForNode) =                             # compiled: the body and empty part as closures
    :($(GlobalRef(@__MODULE__, :run_for))(io, $(QuoteNode(n)), ctx,
        (io, ctx) -> ($(gen_nodes(n.body)); nothing), (io, ctx) -> ($(gen_nodes(n.empty)); nothing)))
"A `{% for %}` loop with its body and `{% empty %}` part given as functions `(io, ctx) -> nothing` (compiled or not)."
function run_for(io::IO, n::ForNode, ctx::Context, body, empty)
    raw = eval_fe(n.iterable, ctx)
    items = if raw isa AbstractDict
        length(n.loopvars) == 1 ? collect(keys(raw)) : collect(pairs(raw))
    else
        to_iterable(raw)
    end
    n.reversed && (items = Base.reverse(items))
    if isempty(items)
        empty(io, ctx)
        return
    end
    parent = lookup(ctx, "forloop")
    len = length(items)
    loop = ForLoop(0, 0, 0, 0, false, false, len, parent === UNDEF ? nothing : parent)
    scope = take_scope!(ctx)
    push_scope!(ctx, scope)
    try
        scope["forloop"] = loop
        for_items(io, n, ctx, body, items, loop, len)
    finally
        pop_scope!(ctx)
        give_scope!(ctx, scope)
    end
end
# A loop's scope is a Dict from this render's pool, emptied and put back when the loop ends: a list page runs a loop
# for each row, and a new Dict's first entry allocates its tables.
function take_scope!(ctx::Context)
    pool = get(ctx.render_ctx, :scope_pool, nothing)
    pool === nothing || isempty(pool) ? Dict{String,Any}() : pop!(pool::Vector{Dict{String,Any}})
end
give_scope!(ctx::Context, d::Dict{String,Any}) =
    (empty!(d); push!(get!(Vector{Dict{String,Any}}, ctx.render_ctx, :scope_pool)::Vector{Dict{String,Any}}, d); nothing)
# A function barrier: the loop is compiled for the items' type (usually Vector{Any}), not iterated
# through dynamic dispatch, which boxed every step.
function for_items(io::IO, n::ForNode, ctx::Context, body::F, items::V, loop::ForLoop, len::Int) where {F,V}
    scope = ctx.stack[end]
    single = length(n.loopvars) == 1
    var = n.loopvars[1]
    i = 0
    for item in items
        i += 1
        loop.counter, loop.counter0, loop.revcounter, loop.revcounter0 = i, i - 1, len - i + 1, len - i
        loop.first, loop.last = i == 1, i == len
        if single
            scope[var] = item
        else
            vals = item isa Pair ? (item.first, item.second) : item isa Union{Tuple,NamedTuple,AbstractVector} ? item :
                   item isa AbstractString ? collect(item) : (item,)
            # (as Django's: the item must have one value for each name)
            length(vals) == length(n.loopvars) ||
                throw(ArgumentError("Need $(length(n.loopvars)) values to unpack in for loop; got $(length(vals)). "))
            for (j, v) in enumerate(n.loopvars)
                scope[v] = vals[j]
            end
        end
        body(io, ctx)
    end
end

# --- inheritance: extends / block -------------------------------------------------------

struct BlockNode <: Node
    name::String
    nodes::Vector{Node}
end
child_nodelists(n::BlockNode) = (n.nodes,)

struct ExtendsNode <: Node
    parent::FilterExpr
    nodes::Vector{Node}
    blocks::Dict{String,BlockNode}
end
child_nodelists(n::ExtendsNode) = (n.nodes,)

mutable struct BlockContext
    blocks::Dict{String,Vector{BlockNode}}
end
BlockContext() = BlockContext(Dict{String,Vector{BlockNode}}())
add_blocks!(bc::BlockContext, blocks) =
    for (name, b) in blocks
        pushfirst!(get!(bc.blocks, name, BlockNode[]), b)
    end
pop_block!(bc::BlockContext, name) = (v = get(bc.blocks, name, nothing); v === nothing || isempty(v) ? nothing : pop!(v))
push_block!(bc::BlockContext, name, b) = push!(get!(bc.blocks, name, BlockNode[]), b)
get_block(bc::BlockContext, name) = (v = get(bc.blocks, name, nothing); v === nothing || isempty(v) ? nothing : v[end])

"`{{ block.super }}` support."
struct BlockRef
    node::BlockNode
    ctx::Context
end
function tattr(b::BlockRef, ::Val{:super})
    bc = get(b.ctx.render_ctx, :block_context, nothing)
    # (in a template that extends nothing there's no parent block, an error as Django's)
    bc === nothing && throw(TemplateSyntaxError("{{ block.super }} used in '$(b.node.name)', a block of a base template, which extends nothing"))
    get_block(bc, b.node.name) === nothing && return SafeString("")
    io = IOBuffer()
    render_block(io, b.node, b.ctx)
    SafeString(take_string!(io))
end

function tag_block(p::Parser, t::Token)
    bits = split(t.contents)
    length(bits) == 2 || throw(TemplateSyntaxError("'block' tag takes exactly one argument"))
    seen = get!(() -> Set{String}(), p.extra, :block_names)::Set{String}
    bits[2] in seen && throw(TemplateSyntaxError("'block' tag with name '$(bits[2])' appears more than once"))   # (as Django's)
    push!(seen, String(bits[2]))
    nodes, endtag = parse_nodes(p, ["endblock"])
    eb = split(endtag)
    length(eb) > 1 && eb[2] != bits[2] &&
        throw(TemplateSyntaxError("mismatched endblock: expected '$(bits[2])', got '$(eb[2])'"))
    BlockNode(String(bits[2]), nodes)
end

function render_block(io::IO, n::BlockNode, ctx::Context)
    bc = get(ctx.render_ctx, :block_context, nothing)
    with_scope(ctx) do
        if bc === nothing
            ctx["block"] = BlockRef(n, ctx)
            run_nodes(io, n.nodes, ctx)
        else
            b = pop_block!(bc, n.name)
            b === nothing && (b = n)
            ctx["block"] = BlockRef(b, ctx)
            try
                run_nodes(io, b.nodes, ctx)
            finally
                push_block!(bc, n.name, b)
            end
        end
    end
end
render!(io::IO, n::BlockNode, ctx::Context) = render_block(io, n, ctx)

"""
    construct_relative_path(current, relative; allow_recursion = false)

A `./` or `../` template name (`{% extends "./base.html" %}`, `{% include "../x.html" %}`) made relative to the
name of the template the tag is in (`current`; `nothing` or `"<string>"` for a template made from a string), as
Django's (#475). `relative` may be a tag's quoted argument (the result keeps its quotes); any other name comes back
as it is.
"""
function construct_relative_path(current, relative::AbstractString; allow_recursion::Bool = false)
    new = strip(relative, ['"', '\''])
    (startswith(new, "./") || startswith(new, "../")) || return relative
    (current === nothing || current == "<string>") &&
        throw(TemplateSyntaxError("The relative path $relative cannot be evaluated due to an unknown template origin."))
    cur = lstrip(current, '/')
    new = normpath(joinpath(dirname(cur), new))
    Sys.iswindows() && (new = replace(new, '\\' => '/'))
    (startswith(new, "../") || new == "..") &&
        throw(TemplateSyntaxError("The relative path '$relative' points outside the file hierarchy that template '$current' is in."))
    !allow_recursion && cur == new &&
        throw(TemplateSyntaxError("The relative path '$relative' was translated to template name '$current', the same template in which the tag appears."))
    quoted = length(relative) >= 2 && relative[1] in ('"', '\'') && relative[1] == relative[end]
    quoted ? string(relative[1], new, relative[1]) : String(new)
end

function tag_extends(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) == 2 || throw(TemplateSyntaxError("'extends' takes one argument"))
    parent = parse_filter_expr(construct_relative_path(p.name, bits[2]))
    nodes, _ = parse_nodes(p)
    any(x -> x isa ExtendsNode, nodes) && throw(TemplateSyntaxError("'extends' cannot appear more than once in the same template"))
    blocks = Dict{String,BlockNode}(b.name => b for b in nodes_of_type(BlockNode, nodes))
    ExtendsNode(parent, nodes, blocks)
end

"""
    context_get_template(ctx, name; skip = nothing)

The template `name` for a tag rendering in `ctx` (`{% extends %}`, `{% include %}`, an inclusion tag): from the engine
the template being rendered came from (`get_template(engine, name)`, `from_string(engine, src)`), as Django's
`context.template.engine`, else from TEMPLATES (#577).
"""
function context_get_template(ctx::Context, name::AbstractString; skip = nothing)
    e = get(ctx.render_ctx, :engine, nothing)
    e === nothing && return get_template(name; skip = skip)
    occursin('#', name) && return partial_template(name, e)
    tried = String[]
    t = skip === nothing || isempty(skip) ? engine_template(e, name, tried) : engine_template(e, name, tried, skip)
    t === nothing && throw(TemplateDoesNotExist(String(name), tried))
    t
end
"The first of `names` that exists, looked up as `{% include %}` looks up one name (the engine, relative paths)."
function context_select_template(ctx::Context, origin_name, names)
    isempty(names) && throw(TemplateDoesNotExist("No template names provided", String[]))
    for x in names
        try
            return context_get_template(ctx, construct_relative_path(origin_name, string(x)))
        catch e
            e isa TemplateDoesNotExist || rethrow()
        end
    end
    throw(TemplateDoesNotExist(join((string(x) for x in names), ", "), String[]))
end
"The render state for a template rendered inside another (an include, a component): a fresh history, the same engine."
function inner_render_ctx(rc::Dict{Symbol,Any}, t)
    d = Dict{Symbol,Any}(:extends_history => Any[template_skip_key(t)])
    haskey(rc, :engine) && (d[:engine] = rc[:engine])
    d
end

function render!(io::IO, n::ExtendsNode, ctx::Context)
    bc = get!(BlockContext, ctx.render_ctx, :block_context)
    add_blocks!(bc, n.blocks)
    pname = eval_fe(n.parent, ctx)
    (pname === nothing || pname === UNDEF || (pname isa AbstractString && isempty(pname))) &&
        throw(TemplateSyntaxError("Invalid template name in 'extends' tag: ''."))           # (as Django's)
    # (#475) the templates this chain has been through are skipped, as Django's: a template can extend another of the
    # same name (a project's base.html extending an app's)
    hist = get!(() -> Any[], ctx.render_ctx, :extends_history)
    parent = if pname isa Template
        pname
    else
        found = context_get_template(ctx, display_string(pname); skip = hist)
        push!(hist, template_skip_key(found))
        found
    end
    rec = current_debug_record()
    rec === nothing || record_template!(rec, parent.name, "extends", nothing)
    note_template_rendered(parent, () -> flatten_context(ctx.stack))
    if !any(x -> x isa ExtendsNode, parent.nodes)
        add_blocks!(bc, Dict(b.name => b for b in nodes_of_type(BlockNode, parent.nodes)))
    end
    run_nodes(io, parent.nodes, ctx)
end

# --- include --------------------------------------------------------------------------

struct IncludeNode <: Node
    template::FilterExpr
    extra::Vector{Tuple{String,FilterExpr}}
    only::Bool
    origin_name::String           # the name of the template the tag is in, for a relative name from a variable
end
IncludeNode(template, extra, only) = IncludeNode(template, extra, only, "<string>")

"Parse `a=b c=d` keyword arguments."
function parse_kwargs(bits)
    out = Tuple{String,FilterExpr}[]
    for b in bits
        m = match(r"^(\w+)=(.+)$"s, b)
        m === nothing && throw(TemplateSyntaxError("expected keyword argument, got '$b'"))
        push!(out, (String(m[1]), parse_filter_expr(m[2])))
    end
    out
end

function tag_include(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) >= 2 || throw(TemplateSyntaxError("'include' requires a template name"))
    rest = bits[3:end]
    only = !isempty(rest) && rest[end] == "only"
    only && pop!(rest)
    extra = Tuple{String,FilterExpr}[]
    if !isempty(rest)
        rest[1] == "with" || throw(TemplateSyntaxError("expected 'with' in include tag"))
        length(rest) >= 2 || throw(TemplateSyntaxError("\"with\" in 'include' tag needs at least one keyword argument."))
        extra = parse_kwargs(rest[2:end])
    end
    IncludeNode(parse_filter_expr(construct_relative_path(p.name, bits[2]; allow_recursion = true)), extra, only, p.name)
end

function render!(io::IO, n::IncludeNode, ctx::Context)
    name = eval_fe(n.template, ctx)
    # (a list of names: the first that exists, as Django's include does with select_template; looked up in
    # the template's own engine, as a single name is)
    t = name isa Template ? name : name isa Union{AbstractVector,Tuple} ? context_select_template(ctx, n.origin_name, name) :
        context_get_template(ctx, construct_relative_path(n.origin_name, display_string(name)))
    values = Dict{String,Any}(k => eval_fe(fe, ctx) for (k, fe) in n.extra)
    rec = current_debug_record()
    rec === nothing || record_template!(rec, t.name, "include", isempty(values) ? nothing : [values])
    note_template_rendered(t, () -> merge!(flatten_context(n.only ? Dict{String,Any}[] : ctx.stack), values))
    saved_stack, saved_rc = ctx.stack, ctx.render_ctx
    ctx.render_ctx = inner_render_ctx(saved_rc, t)
    n.only && (ctx.stack = [Dict{String,Any}()])
    try
        with_scope(() -> run_nodes(io, t.nodes, ctx), ctx, values)
    catch e
        note_template_name!(e, t)
        rethrow()
    finally
        ctx.stack, ctx.render_ctx = saved_stack, saved_rc
    end
end

# --- with -----------------------------------------------------------------------------

struct WithNode <: Node
    assigns::Vector{Tuple{String,FilterExpr}}
    nodes::Vector{Node}
end
child_nodelists(n::WithNode) = (n.nodes,)
function tag_with(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    assigns = if length(bits) == 3 && bits[2] == "as"
        [(bits[3], parse_filter_expr(bits[1]))]
    else
        parse_kwargs(bits)
    end
    isempty(assigns) && throw(TemplateSyntaxError("'with' expects at least one variable assignment"))
    nodes, _ = parse_nodes(p, ["endwith"])
    WithNode(assigns, nodes)
end
render!(io::IO, n::WithNode, ctx::Context) =
    with_scope(() -> render_nodes(io, n.nodes, ctx), ctx,
               Dict{String,Any}(k => eval_fe(fe, ctx) for (k, fe) in n.assigns))

# --- url ------------------------------------------------------------------------------

struct URLNode <: Node
    name::FilterExpr
    args::Vector{FilterExpr}
    kwargs::Vector{Tuple{String,FilterExpr}}
    asvar::Union{Nothing,String}
end
function tag_url(p::Parser, t::Token)
    bits = split_contents(t.contents)[2:end]
    isempty(bits) && throw(TemplateSyntaxError("'url' takes at least one argument, a URL pattern name"))
    asvar = nothing
    if length(bits) >= 3 && bits[end-1] == "as"
        asvar = bits[end]
        bits = bits[1:end-2]
    end
    args, kwargs = FilterExpr[], Tuple{String,FilterExpr}[]
    for b in bits[2:end]
        if occursin(r"^\w+=", b)
            append!(kwargs, parse_kwargs([b]))
        else
            push!(args, parse_filter_expr(b))
        end
    end
    URLNode(parse_filter_expr(bits[1]), args, kwargs, asvar)
end
function render!(io::IO, n::URLNode, ctx::Context)
    name = display_string(eval_fe(n.name, ctx))
    args = [eval_fe(a, ctx) for a in n.args]
    kw = Dict{Symbol,Any}(Symbol(k) => eval_fe(v, ctx) for (k, v) in n.kwargs)
    url = try
        reverse_url(name, args...; kw...)
    catch e
        (e isa NoReverseMatch && n.asvar !== nothing) ? "" : rethrow()
    end
    if n.asvar === nothing
        write(io, ctx.autoescape ? escape_html(url) : url)
    else
        ctx[n.asvar] = url
    end
end

# --- csrf_token / static / load -------------------------------------------------------

struct CsrfTokenNode <: Node end
tag_csrf_token(p, t) = CsrfTokenNode()
function render!(io::IO, ::CsrfTokenNode, ctx::Context)
    tok = lookup(ctx, "csrf_token")
    (tok === UNDEF || tok === nothing) && return
    write(io, "<input type=\"hidden\" name=\"csrfmiddlewaretoken\" value=\"", escape_html(display_string(tok)), "\">")
end

struct StaticNode <: Node
    path::FilterExpr
    asvar::Union{Nothing,String}
end
function tag_static(p, t)
    bits = split_contents(t.contents)
    length(bits) in (2, 4) || throw(TemplateSyntaxError("'static' takes one argument"))
    StaticNode(parse_filter_expr(bits[2]), length(bits) == 4 ? bits[4] : nothing)
end
function static_url(p)
    rel = String(lstrip(anystring(p), '/'))
    u = static_file_url(stored_static_name(rel))      # staticfiles.jl
    current_debug_record() === nothing || record_static_file!(rel, u)   # (the debug toolbar's static files panel)
    u
end
function render!(io::IO, n::StaticNode, ctx::Context)
    url = static_url(display_string(eval_fe(n.path, ctx)))
    n.asvar === nothing ? write(io, escape_html(url)) : (ctx[n.asvar] = url)
end

# {% csp_nonce_attr %} and {% csp_nonce_attr media %} (Django 6, #510): ` nonce="..."` from the context's `csp_nonce`
# (nothing without one), or a form's media with the nonce on each <link> and <script>
struct CspNonceAttrNode <: Node
    media::Union{Nothing,FilterExpr}
end
function tag_csp_nonce_attr(p, t)
    bits = split_contents(t.contents)
    length(bits) <= 2 || throw(TemplateSyntaxError("'csp_nonce_attr' received too many positional arguments"))
    CspNonceAttrNode(length(bits) == 2 ? parse_filter_expr(bits[2]) : nothing)
end
function render!(io::IO, n::CspNonceAttrNode, ctx::Context)
    nonce = lookup(ctx, "csp_nonce")
    nonce = nonce === UNDEF || nonce === nothing ? nothing : display_string(nonce)
    if n.media !== nothing
        m = eval_fe(n.media, ctx)
        truthy(m) && return write(io, render_media(m; attrs = nonce === nothing ? nothing : Dict{String,Any}("nonce" => nonce)).s)
    end
    nonce === nothing || write(io, "nonce=\"", escape_html(nonce), "\"")
    nothing
end

# {% get_static_prefix %} and {% get_media_prefix %} (or `... as name`): STATIC_URL and MEDIA_URL
struct PrefixNode <: Node
    setting::Symbol
    asvar::Union{Nothing,String}
end
function prefix_tag(setting::Symbol)
    (p, t) -> begin
        bits = split_contents(t.contents)
        (length(bits) == 1 || (length(bits) == 3 && bits[2] == "as")) ||
            throw(TemplateSyntaxError("'$(bits[1])' takes no arguments, or 'as name'"))
        PrefixNode(setting, length(bits) == 3 ? bits[3] : nothing)
    end
end
function render!(io::IO, n::PrefixNode, ctx::Context)
    v = string(getproperty(settings, n.setting))
    n.asvar === nothing ? write(io, escape_html(v)) : (ctx[n.asvar] = v)
    nothing
end

tag_load(p, t) = load_libraries!(p, t)       # templatetags.jl

# --- comment / verbatim / spaceless / autoescape ----------------------------------------

# (its content isn't parsed, as Django's: anything up to {% endcomment %} goes)
function tag_comment(p::Parser, t::Token)
    while p.pos <= length(p.tokens)
        tok = p.tokens[p.pos]
        p.pos += 1
        tok.kind === :block && tok.contents == "endcomment" && return nothing
    end
    throw(TemplateSyntaxError("Unclosed tag 'comment'. Looking for one of: endcomment."))
end

struct VerbatimNode <: Node
    s::String
end
function tag_verbatim(p::Parser, t::Token)
    endname = "end" * join(split(t.contents), " ")
    io = IOBuffer()
    while p.pos <= length(p.tokens)
        tok = p.tokens[p.pos]
        p.pos += 1
        tok.kind === :block && tok.contents == endname && return VerbatimNode(take_string!(io))
        print(io, tok.contents)
    end
    throw(TemplateSyntaxError("unclosed verbatim tag"))
end
render!(io::IO, n::VerbatimNode, ::Context) = write(io, n.s)

struct SpacelessNode <: Node
    nodes::Vector{Node}
end
child_nodelists(n::SpacelessNode) = (n.nodes,)
tag_spaceless(p, t) = SpacelessNode(first(parse_nodes(p, ["endspaceless"])))
render!(io::IO, n::SpacelessNode, ctx::Context) =
    write(io, replace(strip(render_nodes(n.nodes, ctx)), r">\s+<" => "><"))

struct AutoescapeNode <: Node
    on::Bool
    nodes::Vector{Node}
end
child_nodelists(n::AutoescapeNode) = (n.nodes,)
function tag_autoescape(p, t)
    bits = split(t.contents)
    (length(bits) == 2 && bits[2] in ("on", "off")) || throw(TemplateSyntaxError("'autoescape' argument should be 'on' or 'off'"))
    AutoescapeNode(bits[2] == "on", first(parse_nodes(p, ["endautoescape"])))
end
function render!(io::IO, n::AutoescapeNode, ctx::Context)
    old = ctx.autoescape
    ctx.autoescape = n.on
    try
        render_nodes(io, n.nodes, ctx)
    finally
        ctx.autoescape = old
    end
end

# --- cycle / firstof / now --------------------------------------------------------------

mutable struct CycleNode <: Node        # (mutable: a key of the render's counters, not boxed for each use)
    values::Vector{FilterExpr}
    asvar::Union{Nothing,String}
    silent::Bool
end
# as Django's: {% cycle a b c %}, {% cycle a b as name [silent] %}, and {% cycle name %} for the named one
# (the same node, so it moves on the same cycle)
function tag_cycle(p, t)
    args = split_contents(t.contents)
    length(args) < 2 && throw(TemplateSyntaxError("'cycle' tag requires at least two arguments"))
    named = get!(Dict{String,CycleNode}, p.extra, :named_cycles)
    if length(args) == 2
        isempty(named) && throw(TemplateSyntaxError("No named cycles in template. '$(args[2])' is not defined"))
        haskey(named, args[2]) || throw(TemplateSyntaxError("Named cycle '$(args[2])' does not exist"))
        return named[args[2]]
    end
    silent, as_form = false, false
    if length(args) > 4
        if args[end-2] == "as"
            args[end] == "silent" || throw(TemplateSyntaxError("Only 'silent' flag is allowed after cycle's name, not '$(args[end])'."))
            silent, as_form = true, true
            args = args[1:end-1]
        elseif args[end-1] == "as"
            as_form = true
        end
    end
    node = as_form ? CycleNode([parse_filter_expr(b) for b in args[2:end-2]], args[end], silent) :
                     CycleNode([parse_filter_expr(b) for b in args[2:end]], nothing, false)
    as_form && (named[args[end]] = node)
    p.extra[:last_cycle] = node
    node
end
"Set a variable in the innermost scope that has it, or the outermost (Django's `Context.set_upward`)."
function set_upward!(ctx::Context, k::String, v)
    for d in Iterators.reverse(ctx.stack)
        haskey(d, k) && return (d[k] = v)
    end
    ctx.stack[1][k] = v
end
function render!(io::IO, n::CycleNode, ctx::Context)
    # (keyed by the node itself: a key made per row would be boxed into these Dicts)
    counters = get!(IdDict{Any,Int}, ctx.render_ctx, :cycles)::IdDict{Any,Int}
    ctx.render_ctx[:last_cycle] = n                                   # for {% resetcycle %}
    n.asvar === nothing || (get!(Dict{String,Any}, ctx.render_ctx, :cycle_names)[n.asvar] = n)
    i = get(counters, n, 0)
    counters[n] = i + 1
    v = eval_fe(n.values[mod(i, length(n.values))+1], ctx)
    n.asvar === nothing || set_upward!(ctx, n.asvar, v)
    n.silent || write(io, ctx.autoescape ? conditional_escape(v) : display_string(v))
end

struct FirstOfNode <: Node
    values::Vector{FilterExpr}
end
struct FirstOfAsNode <: Node
    values::Vector{FilterExpr}
    asvar::String
end
"A tag's arguments without a trailing `as var`, and `var` (or `nothing`)."
split_asvar(bits) = length(bits) >= 2 && bits[end-1] == "as" ? (bits[1:end-2], bits[end]) : (bits, nothing)
function tag_firstof(p, t)
    bits, asvar = split_asvar(split_contents(t.contents)[2:end])
    isempty(bits) && throw(TemplateSyntaxError("'firstof' statement requires at least one argument"))
    fes = [parse_filter_expr(b) for b in bits]
    asvar === nothing ? FirstOfNode(fes) : FirstOfAsNode(fes, asvar)
end
function firstof_value(values, ctx)
    for fe in values
        v = eval_fe(fe, ctx)
        truthy(v) && return v
    end
    ""
end
function render!(io::IO, n::FirstOfNode, ctx::Context)
    v = firstof_value(n.values, ctx)
    write(io, ctx.autoescape ? conditional_escape(v) : display_string(v))
end
# {% firstof a b as name %}: the value in name, nothing written (as Django's)
render!(io::IO, n::FirstOfAsNode, ctx::Context) = (ctx[n.asvar] = firstof_value(n.values, ctx); nothing)

struct NowNode <: Node
    fmt::FilterExpr
end
function tag_now(p, t)
    bits = split_contents(t.contents)
    length(bits) == 2 || throw(TemplateSyntaxError("'now' statement takes one argument"))
    NowNode(parse_filter_expr(bits[2]))
end
render!(io::IO, n::NowNode, ctx::Context) =
    # (USE_TZ: in the current time zone; a named format is the language's, as Django's date filter)
    write(io, escape_html(format_date(timezone_now(), format_by_name(display_string(eval_fe(n.fmt, ctx))))))

for (name, f) in (
    "if" => tag_if, "for" => tag_for, "block" => tag_block, "extends" => tag_extends,
    "include" => tag_include, "with" => tag_with, "url" => tag_url, "csrf_token" => tag_csrf_token,
    "static" => tag_static, "get_static_prefix" => prefix_tag(:STATIC_URL), "get_media_prefix" => prefix_tag(:MEDIA_URL),
    "load" => tag_load, "comment" => tag_comment, "verbatim" => tag_verbatim,
    "spaceless" => tag_spaceless, "autoescape" => tag_autoescape, "cycle" => tag_cycle,
    "firstof" => tag_firstof, "now" => tag_now, "csp_nonce_attr" => tag_csp_nonce_attr)
    TAGS[name] = f
end
