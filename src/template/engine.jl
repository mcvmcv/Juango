# Template engine -------------------------------------------------------------------------
#
# A Django-compatible template language:
#   {{ var.attr|filter:"arg" }}   {% if %}{% elif %}{% else %}{% endif %}
#   {% for x in xs %}{% empty %}{% endfor %}   {% extends %} {% block %} {% include %}
#   {% url %} {% csrf_token %} {% with %} {% static %} {% cycle %} {% firstof %} {% now %}
#   {% comment %} {% autoescape %} {% spaceless %} {% verbatim %} {# comments #}

"A template that can't be parsed. `template`, `origin` (its file), `line` and `source` say where."
mutable struct TemplateSyntaxError <: Exception
    msg::String
    template::Union{Nothing,String}
    origin::Union{Nothing,String}
    line::Int
    source::Union{Nothing,String}
end
TemplateSyntaxError(msg::AbstractString) = TemplateSyntaxError(String(msg), nothing, nothing, 0, nothing)
Base.showerror(io::IO, e::TemplateSyntaxError) = print(io, "TemplateSyntaxError: ", e.msg)
struct TemplateDoesNotExist <: Exception
    name::String
    tried::Vector{String}
end
Base.showerror(io::IO, e::TemplateDoesNotExist) =
    print(io, "TemplateDoesNotExist: ", e.name, isempty(e.tried) ? "" : " (tried: " * join(e.tried, ", ") * ")")

"Sentinel for a variable that could not be resolved."
struct Undefined end
const UNDEF = Undefined()
struct NotFound end
const NOTFOUND = NotFound()

"""
    tattr(obj, ::Val{name})

Extension point for computed attributes visible in templates (and, for models,
through `obj.name`). Return `Juango.NOTFOUND` when not applicable.

    Juango.tattr(p::Post, ::Val{:summary}) = first(p.body, 100)
"""
tattr(obj, ::Val) = NOTFOUND

"""
    tattr(::Type{M}, obj, ::Val{name})

A computed attribute that model `M` gives its multi-table children and proxies too (they aren't Julia subtypes
of `M`, so `tattr(obj::M, ...)` doesn't reach them). `obj` is an instance of `M` or of one of them.

    Juango.tattr(::Type{Place}, p, ::Val{:label}) = uppercase(p.name)     # place.label, restaurant.label
"""
tattr(::Type, obj, ::Val) = NOTFOUND

"""
    tattr!(obj, ::Val{name}, value)

The setter to go with a computed `tattr`: for models, `obj.name = value` and `Model(; name = value)`
(constructors, `create`, `bulk_create` lists) call it for names that aren't fields. Store the value
in the object's fields; return anything but `Juango.NOTFOUND`.

    Juango.tattr(s::Sample, ::Val{:well}) = well_name(s.position)
    Juango.tattr!(s::Sample, ::Val{:well}, v) = (s.position = well_position(v))
"""
tattr!(obj, ::Val, v) = NOTFOUND

# --- tokens ---------------------------------------------------------------------------

struct Token
    kind::Symbol      # :text, :var, :block, :comment
    contents::String
    line::Int
end

# A {% tag %} may run over several lines, a {{ variable }} or {# comment #} may not (Django's tag_re).
const TAG_RE = r"{%[\s\S]*?%}|{{.*?}}|{#.*?#}"

# The tag that ends a {% comment %} or {% verbatim [name] %} block, which is text up to it (Django's
# Lexer._raw_end_tag_re); nothing for other tags.
function raw_end_re(inner::AbstractString)
    bits = split(inner)
    (isempty(bits) || !(bits[1] in ("comment", "verbatim"))) && return nothing
    bits[1] == "comment" && return r"{%\s*endcomment\s*%}"
    Regex("{%\\s*" * join((Base.wrap_string(b, UInt32(0)) for b in ["endverbatim"; bits[2:end]]), "\\s*") * "\\s*%}")
end

function tokenize(src::AbstractString)
    tokens = Token[]
    pos = 1
    line = 1
    raw = nothing                     # the end of the comment or verbatim block we're in
    rawname = ""
    while pos <= ncodeunits(src)
        m = match(something(raw, TAG_RE), src, pos)
        m === nothing && break
        if m.offset > pos
            t = src[pos:prevind(src, m.offset)]
            push!(tokens, Token(:text, t, line))
            line += count('\n', t)
        end
        tag = m.match
        inner = strip(tag[3:end-2])
        if raw !== nothing
            push!(tokens, Token(:block, rawname, line))       # (normalised: "endverbatim name")
            raw = nothing
        elseif startswith(tag, "{{")
            push!(tokens, Token(:var, inner, line))
        elseif startswith(tag, "{%")
            push!(tokens, Token(:block, inner, line))
            raw = raw_end_re(inner)
            raw === nothing || (rawname = "end" * join(split(inner), " "))
            startswith(rawname, "endcomment") && (rawname = "endcomment")
        else
            push!(tokens, Token(:comment, inner, line))
        end
        line += count('\n', tag)
        pos = m.offset + ncodeunits(tag)
    end
    pos <= ncodeunits(src) && push!(tokens, Token(:text, src[pos:end], line))
    tokens
end

"Split tag contents on whitespace, keeping quoted strings intact."
function split_contents(s::AbstractString)
    parts = String[]
    buf = IOBuffer()
    q = nothing
    for c in s
        if q !== nothing
            print(buf, c)
            c == q && (q = nothing)
        elseif c == '"' || c == '\''
            q = c
            print(buf, c)
        elseif isspace(c)
            buf.size > 0 && push!(parts, take_string!(buf))
        else
            print(buf, c)
        end
    end
    buf.size > 0 && push!(parts, take_string!(buf))
    parts
end

# --- filters registry -----------------------------------------------------------------

struct TemplateFilter
    fn::Function
    is_safe::Bool
    needs_autoescape::Bool
end

const FILTERS = Dict{String,TemplateFilter}()
"Filters that `{% load %}` made available in the template being parsed (library filters)."
const LOADED_FILTERS = Base.ScopedValues.ScopedValue(Dict{String,TemplateFilter}())

"""
    register_filter!(name, f; is_safe=false, needs_autoescape=false)

Register a template filter. `f(value, arg)` receives `arg === nothing` when no
argument was given. With `needs_autoescape=true`, `f(value, arg, autoescape)`.

    register_filter!("shout", (v, _) -> uppercase(string(v)) * "!")
"""
function register_filter!(name, f; is_safe = false, needs_autoescape = false)
    FILTERS[string(name)] = TemplateFilter(f, is_safe, needs_autoescape)
    clear_template_cache!()          # parsed templates hold the filters they use
    nothing
end

# --- expressions ----------------------------------------------------------------------

struct Literal
    value::Any
end
"`_(\"text\")` in a template: translated where it's shown, and safe (as Django's literals)."
struct Translated
    msgid::String
end
"A template string literal's text, as Django's unescape_string_literal: only \\\" (or \\') and \\\\ are escapes."
unescape_literal(s::AbstractString, q::Char) = replace(s, "\\" * q => string(q), "\\\\" => "\\")
"""
A variable path `a.b.0`. The attribute steps are prepared when the template is parsed: their
Symbol, a `Val` instance for `tattr`, and the index for numeric steps (-1 otherwise).
"""
struct Variable
    parts::Vector{String}
    syms::Vector{Symbol}
    vals::Vector{Any}
    idx::Vector{Int}
end
function Variable(parts::AbstractVector{<:AbstractString})
    ps = String[String(p) for p in parts]
    syms = Symbol[Symbol(p) for p in ps]
    Variable(ps, syms, Any[Val(s) for s in syms], Int[all(isdigit, p) && !isempty(p) ? parse(Int, p) + 1 : -1 for p in ps])
end
mutable struct FilterExpr      # (mutable: held by reference in nodes' vectors, not copied out and boxed on each render)
    base::Union{Literal,Variable}
    filters::Vector{Tuple{TemplateFilter,Any}}   # (filter, nothing | Literal | Variable)
end

function parse_operand(s::AbstractString)
    s = strip(s)
    isempty(s) && throw(TemplateSyntaxError("empty variable"))
    if length(s) >= 2 && (s[1] == '"' || s[1] == '\'') && s[end] == s[1]
        return Literal(SafeString(unescape_literal(s[2:prevind(s, end)], s[1])))
    elseif (m = match(r"^_\((\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*')\)$"s, s)) !== nothing
        return Literal(Translated(unescape_literal(m[1][2:end-1], m[1][1])))     # _("text"): translated where it's shown, as Django's
    elseif s in ("True", "true")
        return Literal(true)
    elseif s in ("False", "false")
        return Literal(false)
    elseif s in ("None", "nothing")
        return Literal(nothing)
    end
    n = tryparse(Int, s)
    n !== nothing && return Literal(n)
    f = tryparse(Float64, s)
    (f !== nothing && occursin(r"^-?[0-9.]+(e-?[0-9]+)?$", s)) && return Literal(f)
    occursin(r"^[\w.]+$", s) || throw(TemplateSyntaxError("could not parse '$s'"))
    # (as Django's: no private attributes from templates)
    any(p -> startswith(p, "_"), split(s, '.')) && throw(TemplateSyntaxError("Variables and attributes may not begin with underscores: '$s'"))
    Variable(split(s, '.'))
end

"Read an operand starting at index `i` of `s`; returns (operand_string, next_index)."
function read_operand(s::AbstractString, i::Int)
    n = ncodeunits(s)
    start = i
    if i < n && s[i] == '_' && s[nextind(s, i)] == '('      # _("text"), a translated literal
        i = nextind(s, nextind(s, i))
        if i <= n && (s[i] == '"' || s[i] == '\'')
            q = s[i]
            i = nextind(s, i)
            while i <= n && s[i] != q
                s[i] == '\\' && (i = nextind(s, i))
                i = nextind(s, i)
            end
            i = nextind(s, i)
        end
        i <= n && s[i] == ')' || throw(TemplateSyntaxError("could not parse '$(s[start:end])'"))
        i = nextind(s, i)
    elseif i <= n && (s[i] == '"' || s[i] == '\'')
        q = s[i]
        i = nextind(s, i)
        while i <= n && s[i] != q
            s[i] == '\\' && (i = nextind(s, i))
            i = nextind(s, i)
        end
        i <= n || throw(TemplateSyntaxError("unterminated string in '$s'"))
        i = nextind(s, i)
    else
        while i <= n && !(s[i] in ('|', ':') || isspace(s[i]))
            i = nextind(s, i)
        end
    end
    s[start:prevind(s, i)], i
end

function parse_filter_expr(s::AbstractString)
    s = strip(s)
    tok, i = read_operand(s, 1)
    base = parse_operand(tok)
    filters = Tuple{TemplateFilter,Any}[]
    n = ncodeunits(s)
    while true
        while i <= n && isspace(s[i])
            i = nextind(s, i)
        end
        i > n && break
        s[i] == '|' || throw(TemplateSyntaxError("could not parse the remainder: '$(s[i:end])' from '$s'"))
        i = nextind(s, i)
        while i <= n && isspace(s[i])            # (a space after the pipe is allowed, as Django's)
            i = nextind(s, i)
        end
        j = i
        while j <= n && (isletter(s[j]) || isdigit(s[j]) || s[j] == '_')
            j = nextind(s, j)
        end
        name = s[i:prevind(s, j)]
        isempty(name) && throw(TemplateSyntaxError("missing filter name in '$s'"))
        filt = get(LOADED_FILTERS[], name, nothing)
        filt === nothing && (filt = get(FILTERS, name, nothing))
        filt === nothing && throw(TemplateSyntaxError("invalid filter: '$name'" * load_hint(name)))
        i = j
        arg = nothing
        if i <= n && s[i] == ':'
            tok, i = read_operand(s, nextind(s, i))
            arg = parse_operand(tok)
        end
        push!(filters, (filt, arg))
    end
    FilterExpr(base, filters)
end

# --- context --------------------------------------------------------------------------

mutable struct Context
    stack::Vector{Dict{String,Any}}
    autoescape::Bool
    render_ctx::Dict{Symbol,Any}
    request::Any
end
Context(d::Dict{String,Any} = Dict{String,Any}(); request = nothing) =
    Context([d], true, Dict{Symbol,Any}(), request)

"""
A context value computed when a template first uses it (and then kept), e.g. the auth
context processor's `user`, so pages that don't show it don't load it.
"""
struct LazyValue
    f::Any
end

function lookup(ctx::Context, name::AbstractString)
    for d in Iterators.reverse(ctx.stack)
        v = get(d, name, NOTFOUND)
        v === NOTFOUND && continue
        v isa LazyValue && (v = d[name] = v.f())
        return v
    end
    UNDEF
end
Base.setindex!(ctx::Context, v, k::AbstractString) = (ctx.stack[end][k] = v)
Base.getindex(ctx::Context, k::AbstractString) = lookup(ctx, k)
push_scope!(ctx::Context, d = Dict{String,Any}()) = push!(ctx.stack, d)
pop_scope!(ctx::Context) = pop!(ctx.stack)
function with_scope(f, ctx::Context, d = Dict{String,Any}())
    push_scope!(ctx, d)
    try
        f()
    finally
        pop_scope!(ctx)
    end
end

"Attribute/key/index lookup used by `{{ a.b.c }}`."
Base.@nospecializeinfer function getattr(@nospecialize(obj), part::AbstractString)
    sym = Symbol(part)
    getattr(obj, part, sym, Val(sym), all(isdigit, part) && !isempty(part) ? parse(Int, part) + 1 : -1)
end
# `sym`, `val` (Val(sym)) and `idx` (1-based index, or -1) are prepared at parse time (Variable).
# Dicts (the common case: context data) have their own method; everything else is compiled once,
# with no specialization on the object or the Val, rather than per type and attribute.
function getattr(obj::Dict{K,V}, part::AbstractString, sym::Symbol, @nospecialize(val), idx::Int) where {K,V}
    if String <: K
        v = get(obj, part, NOTFOUND)
        v === NOTFOUND || return v
    end
    if Symbol <: K
        v = get(obj, sym, NOTFOUND)
        v === NOTFOUND || return v
    end
    if idx > 0 && Int <: K                  # {{ d.1 }}: an integer key too, as Django's
        v = get(obj, idx - 1, NOTFOUND)
        v === NOTFOUND || return v
    end
    getattr_other(obj, part, sym, val, idx)
end
getattr(@nospecialize(obj), part::AbstractString, sym::Symbol, @nospecialize(val), idx::Int) =
    getattr_other(obj, part, sym, val, idx)
Base.@nospecializeinfer function getattr_other(@nospecialize(obj), part::AbstractString, sym::Symbol, @nospecialize(val), idx::Int)
    (obj === nothing || obj === UNDEF) && return UNDEF
    if obj isa AbstractDict && !(obj isa Dict)
        haskey(obj, part) && return obj[part]
        haskey(obj, sym) && return obj[sym]
    end
    r = tattr(obj, val)
    r === NOTFOUND || return r
    if idx > 0 && (obj isa AbstractVector || obj isa Tuple || obj isa NamedTuple)   # {{ pair.0 }}
        return 1 <= idx <= length(obj) ? obj[idx] : UNDEF
    end
    if idx > 0 && obj isa AbstractString                       # {{ word.0 }}: a character, as Python's indexing
        return idx <= length(obj) ? string(obj[nextind(obj, 0, idx)]) : UNDEF
    end
    if obj isa AbstractDict
        part == "items" && return collect(pairs(obj))
        part == "keys" && return collect(keys(obj))
        part == "values" && return collect(values(obj))
    end
    (obj isa Pair && part in ("first", "key")) && return obj.first
    (obj isa Pair && part in ("second", "value")) && return obj.second
    (obj isa Union{AbstractVector,Tuple,AbstractString} && part in ("length", "count")) && return length(obj)
    if obj isa QuerySet                     # {{ author.books.all.0 }}: a related manager's all, count and rows, as Django's
        part == "all" && return obj
        part == "count" && return count(obj)
        if idx > 0
            idx == 1 && return something(first(obj), UNDEF)
            rows = collect(obj)
            return idx <= length(rows) ? rows[idx] : UNDEF
        end
    end
    # (a NamedTuple's field read from the boxed tuple: its own getproperty, specialized, would box a copy each time)
    obj isa NamedTuple && return hasfield(typeof(obj), sym) ? getfield(obj, sym) : UNDEF
    if !(obj isa AbstractDict) && hasproperty(obj, sym)
        return getproperty(obj, sym)
    end
    # a model's Prefetch(...; to_attr) list or instance_cache value, which propertynames doesn't list (#263)
    if obj isa Model && !startswith(part, "__") &&
       (haskey(getfield(obj, :_cache)::Dict{Symbol,Any}, sym) || extra_value(obj, sym) !== NOTFOUND)
        return getproperty(obj, sym)
    end
    UNDEF
end

function resolve_var(v::Variable, ctx::Context)
    val = lookup(ctx, v.parts[1])
    for i in 2:length(v.parts)
        val = getattr(val, v.parts[i], v.syms[i], v.vals[i], v.idx[i])
        val === UNDEF && break
    end
    val === UNDEF && note_undefined_var(v, ctx)
    val
end

# (#513) juango.template: a variable that doesn't resolve is logged at DEBUG, as Django's django.template logs
# "Exception while resolving variable 'author' in template 'name'." (whether the logger wants DEBUG is kept
# here, recomputed when settings change, so a miss costs a load when nobody listens)
const TEMPLATE_VAR_LOGGING = Ref{Int8}(-1)
push!(SETTINGS_CHANGED_HOOKS, () -> (TEMPLATE_VAR_LOGGING[] = -1))
function note_undefined_var(v::Variable, ctx::Context)
    flag = TEMPLATE_VAR_LOGGING[]
    flag == -1 && (flag = TEMPLATE_VAR_LOGGING[] = log_enabled("juango.template", 10) ? Int8(1) : Int8(0))
    flag == 1 || return nothing
    bit = v.parts[1]                        # the part that failed
    val = lookup(ctx, bit)
    for i in 2:length(v.parts)
        val === UNDEF && break
        bit = v.parts[i]
        val = getattr(val, v.parts[i], v.syms[i], v.vals[i], v.idx[i])
    end
    name = get(ctx.render_ctx, :template_name, nothing)
    name = name === nothing || isempty(string(name)) ? "unknown" : string(name)
    log!("juango.template", :debug, "Exception while resolving variable '$bit' in template '$name'.";
         variable = join(v.parts, '.'), template_name = name)
    nothing
end
resolve_var(l::Literal, ::Context) = l.value isa Translated ? SafeString(gettext(l.value.msgid)) : l.value

# An unknown variable is nothing; given to filters it's string_if_invalid ("" by default), except in
# a condition (`ignore_failures`, as Django's `{% if %}`), where it's still nothing.
function eval_fe(fe::FilterExpr, ctx::Context; ignore_failures::Bool = false)
    val = resolve_var(fe.base, ctx)
    val === UNDEF && (val = isempty(fe.filters) || ignore_failures ? nothing : STRING_IF_INVALID[])
    for (f, arg) in fe.filters
        a = arg === nothing ? nothing : resolve_var(arg, ctx)
        a === UNDEF && (a = nothing)
        was_safe = val isa SafeString
        val = f.needs_autoescape ? f.fn(val, a, ctx.autoescape) : f.fn(val, a)
        f.is_safe && (val = keep_safe(was_safe, val))
    end
    val
end

"Django truthiness."
truthy(x) = true
truthy(::Nothing) = false
truthy(::Undefined) = false
truthy(x::Bool) = x
truthy(x::Number) = !iszero(x)
truthy(x::AbstractString) = !isempty(x)
truthy(x::SafeString) = !isempty(x.s)
truthy(x::Union{AbstractArray,AbstractDict,Tuple,AbstractSet,NamedTuple}) = !isempty(x)

# --- nodes ----------------------------------------------------------------------------

abstract type Node end

struct TextNode <: Node
    s::String
end
struct VarNode <: Node
    fe::FilterExpr
    line::Int
end

"A parsed template."
struct Template
    name::String
    nodes::Vector{Node}
    origin::Union{Nothing,String}
end

mutable struct Parser
    tokens::Vector{Token}
    pos::Int
    name::String
    current::Union{Nothing,Token}
    extra::Dict{Symbol,Any}     # :origin, :source, :tags (from {% load %}), :partials
end

const TAGS = Dict{String,Function}()

"""
    register_tag!(name, f)

Register a custom block tag. `f(parser, token)` must return a `Node`; implement
`Juango.render!(io, node, ctx)` for it. Use `parse_nodes(parser, [\"endname\"])`
to parse an enclosed block.
"""
register_tag!(name, f) = (TAGS[string(name)] = f; nothing)

function tsyntax(p::Parser, msg)
    origin = get(p.extra, :origin, nothing)
    line = p.current === nothing ? 0 : p.current.line
    where_ = "in template '$(p.name)'" * (origin === nothing || origin == p.name ? "" : " ($origin)") * (line == 0 ? "" : ", line $line")
    throw(TemplateSyntaxError("$msg ($where_)", p.name, origin, line, get(p.extra, :source, nothing)))
end

"Parse nodes until one of the `until` block tags; returns `(nodes, end_token_contents)`."
function parse_nodes(p::Parser, until::Vector{String} = String[])
    nodes = Node[]
    while p.pos <= length(p.tokens)
        t = p.tokens[p.pos]
        p.pos += 1
        p.current = t
        if t.kind === :text
            push!(nodes, TextNode(t.contents))
        elseif t.kind === :var
            isempty(t.contents) && tsyntax(p, "empty variable tag")
            fe = try
                parse_filter_expr(t.contents)
            catch e
                e isa TemplateSyntaxError ? tsyntax(p, e.msg) : rethrow()
            end
            push!(nodes, VarNode(fe, t.line))
        elseif t.kind === :block
            isempty(t.contents) && tsyntax(p, "empty block tag")
            cmd = first(split(t.contents))
            cmd in until && return nodes, t.contents
            handler = get(TAGS, cmd, nothing)
            handler === nothing && (handler = get(get(p.extra, :tags, Dict{String,Function}()), cmd, nothing))
            handler === nothing && tsyntax(p, isempty(until) ? "invalid block tag '$cmd'" :
                                               "invalid block tag '$cmd', expected $(join(until, " or "))")
            node = try
                handler(p, t)
            catch e
                e isa TemplateSyntaxError && !occursin("in template", e.msg) ? tsyntax(p, e.msg) : rethrow()
            end
            node === nothing || push!(nodes, node)
        end
    end
    isempty(until) || tsyntax(p, "unclosed tag; expected $(join(until, " or "))")
    nodes, nothing
end

"The engine whose templates are being parsed (its `libraries` and `builtins`), or `nothing`."
const PARSE_ENGINE = Base.ScopedValues.ScopedValue{Any}(nothing)
"Parse with an engine's tag libraries and builtins."
with_parse_engine(f, e) = Base.ScopedValues.with(f, PARSE_ENGINE => e)

function Template(src::AbstractString; name = "<string>", origin = nothing)
    p = Parser(tokenize(src), 1, name, nothing, Dict{Symbol,Any}(:origin => origin, :source => src))
    # {% load %} adds library filters for this template only (not for templates it includes or extends)
    filters = Dict{String,TemplateFilter}()
    add_engine_builtins!(p, filters, PARSE_ENGINE[])
    nodes, _ = Base.ScopedValues.with(() -> parse_nodes(p), LOADED_FILTERS => filters)
    Template(name, nodes, origin)
end

Base.show(io::IO, t::Template) = print(io, "<Template ", repr(t.name), ">")

# --- rendering ------------------------------------------------------------------------

render!(io::IO, n::TextNode, ::Context) = write(io, n.s)
"`{{ x }}`'s value as written: localized (numbers, dates and times in the language's format) unless `{% localize off %}`."
output_value(v) = v isa Union{Real,Dates.TimeType} && !(v isa Bool) && localize_output() ? localized_output(v) : v
"`TEMPLATE_STRING_IF_INVALID`: what an unknown variable renders as (`%s` is its name), kept for speed."
const STRING_IF_INVALID = Ref("")
push!(SETTINGS_CHANGED_HOOKS, () -> (STRING_IF_INVALID[] = string(something(get(settings, :TEMPLATE_STRING_IF_INVALID, ""), ""))))
function render!(io::IO, n::VarNode, ctx::Context)
    inv = STRING_IF_INVALID[]
    if !isempty(inv) && n.fe.base isa Variable && resolve_var(n.fe.base, ctx) === UNDEF
        return write(io, replace(inv, "%s" => join(n.fe.base.parts, ".")))     # filters aren't applied, as in Django
    end
    write_value(io, output_value(eval_fe(n.fe, ctx)), ctx.autoescape)
end
function render_nodes(io::IO, nodes::Vector{Node}, ctx::Context)
    i = 0
    try
        for n in nodes
            i += 1
            render!(io, n, ctx)
        end
    catch e
        note_template_error!(e, nodes[i])
        rethrow()
    end
    nothing
end

# Where a template failed while rendering, for the DEBUG error page (http/debugpage.jl): the
# innermost node list that sees the exception records the node's line (variables know theirs),
# and the innermost template that sees it records its name. One `try` per node list, not per node.
mutable struct TemplateErrorInfo
    exception::Any
    line::Int
    name::String
    origin::Union{Nothing,String}
end
function note_template_error!(@nospecialize(e), @nospecialize(n))
    tls = task_local_storage()
    info = get(tls, :juango_template_error, nothing)
    if !(info isa TemplateErrorInfo) || info.exception !== e
        info = TemplateErrorInfo(e, 0, "", nothing)
        tls[:juango_template_error] = info
    end
    info.line == 0 && n isa VarNode && (info.line = n.line)
    nothing
end
"""
What the test client collects while it handles a request (Django's test client listening to `template_rendered`):
every template rendered, in order (rendered, extended, included, rendered to a string), and the contexts they saw.
"""
struct TemplateRecorder
    templates::Vector{String}
    contexts::Vector{Dict{String,Any}}
    lock::ReentrantLock
end
TemplateRecorder() = TemplateRecorder(String[], Dict{String,Any}[], ReentrantLock())
"The recorder of the test client's request being handled, else nothing."
const TEMPLATE_RECORDER = Base.ScopedValues.ScopedValue{Union{Nothing,TemplateRecorder}}(nothing)
"A context's values as one dict (Django's `Context.flatten`): inner layers over outer ones."
function flatten_context(stack)
    d = Dict{String,Any}()
    for layer in stack
        for (k, v) in layer
            d[string(k)] = v
        end
    end
    d
end
"""
A template is being rendered (or extended, or included) with these values: recorded for the test client's request,
and `template_rendered` sent (Django's `instrumented_test_render`) when anything listens. `values` is a function
giving the dict, so nothing is built when nobody wants it.
"""
function note_template_rendered(@nospecialize(t), values::Function)
    rec = TEMPLATE_RECORDER[]
    listening = any_receivers(template_rendered)
    (rec === nothing && !listening) && return nothing
    d = values()::Dict{String,Any}
    rec === nothing || lock(rec.lock) do
        push!(rec.templates, string(t.name))
        push!(rec.contexts, d)
    end
    listening && send(template_rendered, t; template = t, context = d)
    nothing
end

function note_template_name!(@nospecialize(e), t)
    tls = task_local_storage()
    info = get(tls, :juango_template_error, nothing)
    if !(info isa TemplateErrorInfo) || info.exception !== e
        info = TemplateErrorInfo(e, 0, "", nothing)
        tls[:juango_template_error] = info
    end
    isempty(info.name) && (info.name = t.name; info.origin = t.origin)
    nothing
end
function render_nodes(nodes::Vector{Node}, ctx::Context)
    io = IOBuffer()
    render_nodes(io, nodes, ctx)
    take_string!(io)
end

"Sub-node lists of a node (for finding blocks)."
child_nodelists(::Node) = ()

function nodes_of_type(::Type{T}, nodes::Vector{Node}, out = T[]) where {T}
    for n in nodes
        n isa T && push!(out, n)
        for nl in child_nodelists(n)
            nodes_of_type(T, nl, out)
        end
    end
    out
end

"""
    render(t::Template, context=Dict(); request=nothing) -> String

Render a template. If `request` is given, context processors run as well.
"""
function render(t::Template, context = Dict{String,Any}(); request = nothing, autoescape = true, processor_values = nothing,
                context_processors = nothing, engine = nothing)
    base = Dict{String,Any}()
    if request !== nothing
        for cp in something(context_processors, settings.CONTEXT_PROCESSORS)
            merge!(base, to_context_dict(cp(request)))
        end
    end
    processor_values === nothing || merge!(processor_values, base)     # (the test client's response.context)
    ctx = Context([base, to_context_dict(context)], autoescape, Dict{Symbol,Any}(:extends_history => Any[template_skip_key(t)], :template_name => t.name), request)
    engine === nothing || (ctx.render_ctx[:engine] = engine)       # (#577) where its tags look templates up
    rec = current_debug_record()
    rec === nothing || record_template!(rec, t.name, "render", ctx.stack)
    note_template_rendered(t, () -> flatten_context(ctx.stack))
    io = IOBuffer()
    try
        run_nodes(io, t.nodes, ctx)
    catch e
        note_template_name!(e, t)
        rethrow()
    end
    take_string!(io)
end

# --- compiled templates --------------------------------------------------------------------------------
#
# With TEMPLATE_COMPILE (default: when DEBUG is off), each list of nodes a template renders (its
# body, its blocks, an included or parent template) becomes a Julia function: text is written
# directly, `{% if %}` and `{% for %}` become Julia branches and loops, and every other node is a
# call to its `render!` method on a constant node, so nothing is dispatched at run time. Nodes
# without a generator (custom tags included) keep their own `render!`, so behaviour and error
# messages (template name and line) are the same as when interpreting.
#
# Compiling a template (Julia's type inference and code generation) takes tens to hundreds of
# milliseconds, so by default it happens in a background task after the first render, and the
# template is interpreted until its function is ready: no request waits for it.
# `TEMPLATE_COMPILE = :eager` compiles on the first render instead (the tests use it, to check
# compiled output against interpreted output).

"Where compiled templates' functions live."
module CompiledTemplates end

"True while Juango's own precompile workload runs (src/precompile.jl): then its modules may be evaluated into."
const OWN_PRECOMPILE = Ref(false)
"""
Whether code can't be evaluated into Juango's modules now: while another package precompiles (`manage.jl
precompile`'s package running Juango's workload). Templates are interpreted then, not compiled.
"""
eval_closed() = ccall(:jl_generating_output, Cint, ()) == 1 && !OWN_PRECOMPILE[]

# Compiled functions by node list identity: the weak ref lets a template made from a string at
# run time be collected, and tells a reused objectid from the list it was compiled for. Entries
# for collected lists are swept now and then.
mutable struct CompiledEntry
    nodes::WeakRef
    f::Any                     # the function, or `nothing` while it's being compiled
    queued::Bool               # sent to the compile task (a node list is, the second time it's rendered: #367)
end
CompiledEntry(nodes, f) = CompiledEntry(nodes, f, true)
const COMPILED_NODES = Dict{UInt,CompiledEntry}()
const COMPILED_LOCK = ReentrantLock()
const COMPILED_SWEEP = Ref(1024)
"How templates run: `:interpret`, `:background` or `:eager` (from TEMPLATE_COMPILE and DEBUG; kept for speed)."
const COMPILE_TEMPLATES = Ref(:interpret)
function template_compile_mode()
    v = something(get(settings, :TEMPLATE_COMPILE, nothing), !settings.DEBUG)
    v === true ? :background : v === false ? :interpret : v === :eager ? :eager :
        throw(ImproperlyConfigured("TEMPLATE_COMPILE must be true, false, :eager or nothing, not $(repr(v))"))
end
push!(SETTINGS_CHANGED_HOOKS, () -> (COMPILE_TEMPLATES[] = template_compile_mode()))

"Render a list of nodes: through its compiled function when templates are compiled and it's ready."
function run_nodes(io::IO, nodes::Vector{Node}, ctx::Context)
    mode = COMPILE_TEMPLATES[]
    (mode === :interpret || eval_closed()) && return render_nodes(io, nodes, ctx)
    f = compiled_function(nodes, mode === :eager)
    f === nothing ? render_nodes(io, nodes, ctx) : Base.invokelatest(f, io, ctx)
    nothing
end

"""
The compiled function `(io, ctx) -> nothing` for a node list. The first time, it's compiled
now (`eager`) or a background task is started to compile it and `nothing` is returned.
"""
function compiled_function(nodes::Vector{Node}, eager::Bool = true)
    id = objectid(nodes)
    lock(COMPILED_LOCK) do
        e = get(COMPILED_NODES, id, nothing)
        if e !== nothing && e.nodes.value === nodes
            e.f !== nothing && return e.f
            if !eager
                # (#367) compiled in the background the second time it's rendered: a node list parsed afresh for every
                # render (Template(src), a string template) is never compiled, whose functions Julia would never free
                e.queued || (e.queued = true; put!(compile_queue(), (nodes, id)))
                return nothing
            end
        end
        if length(COMPILED_NODES) >= COMPILED_SWEEP[]
            filter!(kv -> kv[2].nodes.value !== nothing, COMPILED_NODES)
            COMPILED_SWEEP[] = max(1024, 2 * length(COMPILED_NODES))
        end
        eager && return (COMPILED_NODES[id] = CompiledEntry(WeakRef(nodes), compile_nodes(nodes))).f
        COMPILED_NODES[id] = CompiledEntry(WeakRef(nodes), nothing, false)
        nothing
    end
end

# One task compiles queued templates, one at a time, so compiling never takes more than one
# thread from the requests.
const COMPILE_QUEUE = Ref{Union{Nothing,Channel{Tuple{Vector{Node},UInt}}}}(nothing)
function compile_queue()
    q = COMPILE_QUEUE[]
    (q !== nothing && isopen(q)) && return q
    q = COMPILE_QUEUE[] = Channel{Tuple{Vector{Node},UInt}}(Inf)
    errormonitor(Threads.@spawn compile_worker(q))
    q
end
function compile_worker(q::Channel{Tuple{Vector{Node},UInt}})
    for (nodes, id) in q
        compile_in_background(nodes, id)
    end
end

function compile_nodes(nodes::Vector{Node})
    f = Core.eval(CompiledTemplates, :((io::IO, ctx) -> ($(gen_nodes(nodes)); nothing)))
    precompile(f, (IOBuffer, Context))       # infer and generate its code now, not on first use
    f
end

function compile_in_background(nodes::Vector{Node}, id::UInt)
    f::Any = try
        compile_nodes(nodes)
    catch e
        @error "Couldn't compile a template; it will be interpreted" exception = (e, catch_backtrace())
        nothing
    end
    store_compiled!(nodes, id, f)
end
Base.@nospecializeinfer function store_compiled!(nodes::Vector{Node}, id::UInt, @nospecialize(f))
    lock(COMPILED_LOCK)
    try
        e = get(COMPILED_NODES, id, nothing)
        if f === nothing
            e !== nothing && e.nodes.value === nodes && delete!(COMPILED_NODES, id)   # try again next time
        elseif e !== nothing && e.nodes.value === nodes
            e.f = f
        end
    finally
        unlock(COMPILED_LOCK)
    end
    nothing
end

"The Julia code that renders `nodes` (with `io` and `ctx` in scope)."
gen_nodes(nodes) = Expr(:block, Any[gen_node(n) for n in nodes]...)
gen_node(n::TextNode) = :($(GlobalRef(Base, :write))(io, $(n.s)))
gen_node(n::Node) = :($(GlobalRef(@__MODULE__, :render!))(io, $(QuoteNode(n)), ctx))   # a constant node: static dispatch

# `{{ var|filter:arg }}`: the variable's parts and the filter functions are constants, so the
# lookups and filter calls aren't looped over or dispatched through `Function` fields.
const _M = @__MODULE__
gen_var(l::Literal) = l.value isa Translated ? :($(GlobalRef(@__MODULE__, :SafeString))($(GlobalRef(@__MODULE__, :gettext))($(l.value.msgid)))) :
                      QuoteNode(l.value)
function gen_var(v::Variable)
    ex = :($(GlobalRef(_M, :lookup))(ctx, $(v.parts[1])))
    val = gensym("v")
    body = Any[:($val = $ex)]
    for i in 2:length(v.parts)
        push!(body, :($val === $(GlobalRef(_M, :UNDEF)) || ($val = $(GlobalRef(_M, :getattr))($val, $(v.parts[i]), $(QuoteNode(v.syms[i])), $(v.vals[i]), $(v.idx[i])))))
    end
    push!(body, :($val === $(GlobalRef(_M, :UNDEF)) && $(GlobalRef(_M, :note_undefined_var))($(QuoteNode(v)), ctx)))
    push!(body, val)
    Expr(:let, Expr(:block), Expr(:block, body...))
end
function gen_fe(fe::FilterExpr; ignore_failures::Bool = false)
    val = gensym("val")
    body = Any[:($val = $(gen_var(fe.base))),
               :($val === $(GlobalRef(_M, :UNDEF)) && ($val = $(isempty(fe.filters) || ignore_failures ? nothing : :($(GlobalRef(_M, :STRING_IF_INVALID))[]))))]
    for (f, arg) in fe.filters
        a = gensym("arg")
        push!(body, arg === nothing ? :($a = nothing) :
                    :($a = $(gen_var(arg)); $a === $(GlobalRef(_M, :UNDEF)) && ($a = nothing)))
        call = f.needs_autoescape ? :($(f.fn)($val, $a, ctx.autoescape)) : :($(f.fn)($val, $a))
        if f.is_safe
            push!(body, :($val = $(GlobalRef(_M, :keep_safe))($val isa $(GlobalRef(_M, :SafeString)), $call)))
        else
            push!(body, :($val = $call))
        end
    end
    push!(body, val)
    Expr(:let, Expr(:block), Expr(:block, body...))
end
keep_safe(was_safe::Bool, v) = was_safe && v isa AbstractString ? SafeString(v) : v
gen_node(n::VarNode) = quote
    if isempty($(GlobalRef(_M, :STRING_IF_INVALID))[])
        $(GlobalRef(_M, :write_value))(io, $(GlobalRef(_M, :output_value))($(gen_fe(n.fe))), ctx.autoescape)
    else
        $(GlobalRef(_M, :render!))(io, $(QuoteNode(n)), ctx)
    end
end

# --- loaders --------------------------------------------------------------------------

const BUILTIN_TEMPLATE_DIR = joinpath(ASSETS_DIR, "templates")
const TEMPLATE_CACHE = Dict{String,Tuple{Float64,Template}}()
const TEMPLATE_LOCK = ReentrantLock()

"Where templates are looked up: TEMPLATE_DIRS, each installed app's `templates/` (APP_DIRS), Juango's own."
template_dirs() = vcat(String[abspath(d) for d in settings.TEMPLATE_DIRS], app_dirs("templates"), [BUILTIN_TEMPLATE_DIR])

function find_template(name::AbstractString, dirs = template_dirs(), tried = String[]; throw_missing = true)
    for d in dirs
        p = normpath(joinpath(d, name))
        within(d, p) || continue
        isfile(p) && return p
        push!(tried, p)
    end
    throw_missing ? throw(TemplateDoesNotExist(String(name), tried)) : nothing
end

# --- template engines ------------------------------------------------------------------------------
#
# TEMPLATES lists the engines templates are looked up in, in order; each gets a chance to find a
# template by name. The default is Juango's own language with TEMPLATE_DIRS:
#
#     configure!(TEMPLATES = [Juango.JuangoTemplates(), Juango.MustacheTemplates(dirs = ["mustache"])])
#
# An engine is any value with a method `Juango.engine_template(engine, name, tried) -> template or
# nothing`; its templates need `render(t, context; request)` and a `name`.

"""
    JuangoTemplates(; dirs = nothing, app_dirs = true, autoescape = true, context_processors = nothing)

Juango's template language (Django's DjangoTemplates): templates from `dirs` (default
`TEMPLATE_DIRS`), each installed app's `templates/` and Juango's own. `from_string(engine, src)`
and `get_template(engine, name)` give templates that render with the engine's options:
`autoescape = false` (Django's OPTIONS autoescape) and `context_processors` (default
`CONTEXT_PROCESSORS`), as Django's engine options.

Django's OPTIONS `libraries` and `builtins`, for this engine's templates only:
- `libraries = Dict("name" => lib)`: more `{% load name %}` names, each a `TagLibrary` or the name of a
  registered one (an alias); they take precedence over the registered libraries of the same name.
- `builtins = [lib, ...]`: libraries (or their names) whose tags and filters every template has without
  `{% load %}`.
`engine_libraries(engine)` and `engine_builtins(engine)` list them.
"""
Base.@kwdef struct JuangoTemplates
    dirs::Union{Nothing,Vector{String}} = nothing
    app_dirs::Bool = true
    autoescape::Bool = true
    context_processors::Union{Nothing,Vector{Any}} = nothing
    libraries::Dict{String,Any} = Dict{String,Any}()
    builtins::Vector{Any} = Any[]
end
JuangoTemplates(dirs, app_dirs) = JuangoTemplates(dirs, app_dirs, true, nothing, Dict{String,Any}(), Any[])
"Whether an engine parses its templates differently from the others (its own libraries or builtins)."
own_libraries(e::JuangoTemplates) = !isempty(e.libraries) || !isempty(e.builtins)
engine_dirs(e) = vcat(String[abspath(d) for d in something(e.dirs, settings.TEMPLATE_DIRS)], e.app_dirs ? app_dirs("templates") : String[])
template_engines() = (t = get(settings, :TEMPLATES, nothing); t === nothing ? Any[JuangoTemplates()] : collect(Any, t))
"Whether templates are read again when their files change: TEMPLATE_CACHE_CHECK_MTIME, or by default only with DEBUG."
check_template_mtime() = something(get(settings, :TEMPLATE_CACHE_CHECK_MTIME, nothing), settings.DEBUG)

"""
    get_template(name) -> Template

Load a template from `settings.TEMPLATE_DIRS` (then Juango's built-in templates).
Templates are cached and reloaded automatically when the file changes. With
`TEMPLATE_CACHE_CHECK_MTIME = false` (for production) a template is read once and the file
isn't checked again.
"""
const TEMPLATE_BY_NAME = Dict{String,Any}()
clear_template_cache!() = lock(() -> (empty!(TEMPLATE_CACHE); empty!(TEMPLATE_BY_NAME); empty!(MUSTACHE_CACHE); nothing), TEMPLATE_LOCK)
push!(SETTINGS_CHANGED_HOOKS, clear_template_cache!)
function get_template(name::AbstractString; skip = nothing)
    occursin('#', name) && return partial_template(name)         # "page.html#partial"
    tried = String[]
    for e in template_engines()
        t = skip === nothing || isempty(skip) ? engine_template(e, name, tried) : engine_template(e, name, tried, skip)
        t === nothing || return t
    end
    throw(TemplateDoesNotExist(String(name), tried))
end
"""
What identifies a template in `{% extends %}`'s history (Django's Origin, #475): a file template's path, or the
template itself (a LocMemTemplates one: two engines may have templates of the same name).
"""
template_skip_key(t) = t isa Template && t.origin !== nothing && !startswith(t.origin, "locmem:") ? t.origin : t
"""
    engine_template(engine, name, tried, skip) -> template or nothing

The template `name` from `engine` that isn't one of `skip` (`template_skip_key`s, the templates `{% extends %}` has
been through, as Django's loaders' `skip`): how a template extends another of the same name. An engine without a
method of its own finds its template as usual, and none if that one is skipped.
"""
function engine_template(e, name::AbstractString, tried, skip)
    t = engine_template(e, name, tried)
    (t === nothing || !(template_skip_key(t) in skip)) && return t
    push!(tried, string(t isa Template ? something(t.origin, name) : name, " (Skipped to avoid recursion)"))
    nothing
end
function engine_template(e::JuangoTemplates, name::AbstractString, tried, skip)
    t = engine_template(e, name, String[])           # (the usual one, from the cache, unless it's skipped)
    t === nothing && return engine_template(e, name, tried)
    template_skip_key(t) in skip || return t
    for d in vcat(engine_dirs(e), [BUILTIN_TEMPLATE_DIR])
        p = normpath(joinpath(d, name))
        within(d, p) || continue
        isfile(p) || (push!(tried, p); continue)
        p in skip && (push!(tried, p * " (Skipped to avoid recursion)"); continue)
        return template_file(e, name, p)
    end
    nothing
end
function engine_template(e::JuangoTemplates, name::AbstractString, tried)
    own = own_libraries(e)
    key = string(objectid(own ? e : e.dirs), ":", name)
    if !check_template_mtime()
        t = lock(() -> get(TEMPLATE_BY_NAME, key, nothing), TEMPLATE_LOCK)
        t === nothing || return t
    end
    p = find_template(name, vcat(engine_dirs(e), [BUILTIN_TEMPLATE_DIR]), tried; throw_missing = false)
    p === nothing && return nothing
    t = template_file(e, name, p)
    lock(() -> (TEMPLATE_BY_NAME[key] = t), TEMPLATE_LOCK)
    t
end
"The template in file `p`, found as `name`: parsed once, and again when the file changes."
function template_file(e::JuangoTemplates, name::AbstractString, p::AbstractString)
    own = own_libraries(e)
    mt = mtime(p)
    lock(TEMPLATE_LOCK) do
        ck = own ? string(objectid(e), "|", p) : p          # (parsed with the engine's libraries)
        c = get(TEMPLATE_CACHE, ck, nothing)
        c !== nothing && c[1] == mt && return c[2]
        t = with_parse_engine(() -> Template(read(p, String); name = String(name), origin = p), own ? e : nothing)
        TEMPLATE_CACHE[ck] = (mt, t)
        t
    end
end

"""
A template from an engine object (`from_string(engine, src)`, `get_template(engine, name)`, as Django's
backend templates): it renders with the engine's options, and takes a dict as its context.
"""
struct EngineTemplate
    engine::Any
    template::Any
end
Base.getproperty(t::EngineTemplate, s::Symbol) = s in (:engine, :template) ? getfield(t, s) : getproperty(getfield(t, :template), s)
"""
    from_string(engine, src) -> template

A template made from source with an engine's options (Django's `engine.from_string`).
"""
from_string(e::JuangoTemplates, src::AbstractString) = EngineTemplate(e, with_parse_engine(() -> Template(src), e))
"""
    get_template(engine, name) -> template

A template found by one engine only, rendering with its options (Django's `engine.get_template`).
"""
function get_template(e, name::AbstractString)
    tried = String[]
    t = engine_template(e, name, tried)
    t === nothing && throw(TemplateDoesNotExist(String(name), tried))
    EngineTemplate(e, t)
end
function render(t::EngineTemplate, context = Dict{String,Any}(); request = nothing, kw...)
    context isa Context && throw(ArgumentError("context must be a dict rather than Context."))
    e = t.engine
    # (#577) the template's {% extends %} and {% include %} look in its engine, as Django's context.template.engine
    tk = t.template isa Template ? (; engine = e) : (;)
    e isa JuangoTemplates || return render(t.template, context; request = request, tk..., kw...)
    render(t.template, context; request = request, autoescape = e.autoescape, context_processors = e.context_processors, tk..., kw...)
end

"""
    LocMemTemplates(templates::Dict{String,String})

Juango templates kept in memory, by name (Django's locmem loader), for tests and generated
templates: `configure!(TEMPLATES = [LocMemTemplates(Dict("base.html" => "...", "page.html" => "{% extends 'base.html' %}..."))])`.
"""
struct LocMemTemplates
    templates::Dict{String,String}
end
LocMemTemplates(templates::AbstractDict) = LocMemTemplates(Dict{String,String}(string(k) => string(v) for (k, v) in templates))
# (#367) parsed once per name and source, as the file loaders cache theirs: a fresh parse for every request would be
# compiled again and again
const LOCMEM_PARSED = Dict{Tuple{String,String},Any}()
const LOCMEM_LOCK = ReentrantLock()
function engine_template(e::LocMemTemplates, name::AbstractString, tried)
    src = get(e.templates, String(name), nothing)
    src === nothing && (push!(tried, "locmem:" * String(name)); return nothing)
    key = (String(name), src)
    lock(LOCMEM_LOCK) do
        get(LOCMEM_PARSED, key, nothing) === nothing || return LOCMEM_PARSED[key]
        length(LOCMEM_PARSED) >= 1000 && empty!(LOCMEM_PARSED)
        LOCMEM_PARSED[key] = Template(src; name = String(name), origin = "locmem:" * String(name))
    end
end

"""
    MustacheTemplates(; dirs = String[], app_dirs = true, extension = ".mustache")

Mustache templates (`{{name}}`, `{{#items}}...{{/items}}`) through Mustache.jl, for names ending
in `extension`. Load the package (`using Mustache`) to enable it; context processors apply as for
Juango templates, and `{{ }}` escapes HTML (`{{{ }}}` doesn't).
"""
Base.@kwdef struct MustacheTemplates
    dirs::Vector{String} = String[]
    app_dirs::Bool = true
    extension::String = ".mustache"
end
"A parsed Mustache template."
struct MustacheTemplate
    name::String
    origin::String
    compiled::Any
end
const MUSTACHE_CACHE = Dict{String,Tuple{Float64,MustacheTemplate}}()
"Parse Mustache source (defined by the Mustache extension)."
mustache_compile(src) = throw(ArgumentError("MustacheTemplates needs Mustache.jl: add `using Mustache` to your project"))
"Render parsed Mustache with a context (defined by the Mustache extension)."
function mustache_render end
function engine_template(e::MustacheTemplates, name::AbstractString, tried)
    endswith(name, e.extension) || return nothing
    p = find_template(name, engine_dirs(e), tried; throw_missing = false)
    p === nothing && return nothing
    mt = mtime(p)
    lock(TEMPLATE_LOCK) do
        c = get(MUSTACHE_CACHE, p, nothing)
        c !== nothing && (c[1] == mt || !check_template_mtime()) && return c[2]
        t = MustacheTemplate(String(name), p, mustache_compile(read(p, String)))
        MUSTACHE_CACHE[p] = (mt, t)
        t
    end
end
function render(t::MustacheTemplate, context = Dict{String,Any}(); request = nothing, autoescape = true, processor_values = nothing)
    ctx = Dict{String,Any}()
    if request !== nothing
        for cp in settings.CONTEXT_PROCESSORS
            merge!(ctx, to_context_dict(cp(request)))
        end
    end
    processor_values === nothing || merge!(processor_values, ctx)
    merge!(ctx, to_context_dict(context))
    rec = current_debug_record()
    rec === nothing || record_template!(rec, t.name, "render", [ctx])
    note_template_rendered(t, () -> copy(ctx))
    mustache_render(t.compiled, Dict{String,Any}(k => (v isa SafeString ? v.s : v) for (k, v) in ctx))
end

"First template in `names` that exists (Django's: a name alone is refused; that's `get_template`)."
function select_template(names)
    names isa AbstractString && throw(ArgumentError("select_template() takes an iterable of template names but got a string: $(repr(String(names))). " *
                                                    "Use get_template() if you want to load a single template by name."))
    isempty(names) && throw(TemplateDoesNotExist("No template names provided", String[]))
    tried = String[]
    for n in names
        try
            return get_template(n)
        catch e
            e isa TemplateDoesNotExist || rethrow()
            append!(tried, isempty(e.tried) ? [String(n)] : e.tried)
        end
    end
    throw(TemplateDoesNotExist(join(names, ", "), tried))
end
"A template by name, or the first of several names that exists (what `render_to_string` and `render` take)."
load_template(name) = name isa AbstractString ? get_template(name) : select_template(name)

"""
    render_to_string(template_name, context=Dict(); request=nothing) -> String
"""
render_to_string(name, context = Dict{String,Any}(); request = nothing) =
    render(load_template(name), context; request = request)
