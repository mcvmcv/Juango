# ORM: models: metadata, registry, @model, abstract models, instance properties --------------

mutable struct ModelMeta
    model::Type
    name::String
    table::String
    fields::Vector{Field}
    ordering::Vector{Any}            # strings ("-created") and OrderBy terms
    verbose_name::AbstractString
    verbose_name_plural::AbstractString
    app::String
    m2m::Vector{Field}
    unique_together::Vector{Vector{Symbol}}
    parent::Any          # multi-table parent or proxy target (a concrete model), else nothing
    proxy::Bool
    extra::Dict{Symbol,Any}   # other Meta options (e.g. indexes)
end

const MODEL_REGISTRY = Dict{Any,ModelMeta}()
const MODEL_LIST = Any[]

# Relations between models (reverse foreign keys, many-to-many, multi-table children) are
# found by scanning every registered model. They change only when models are registered or
# the settings change (INSTALLED_APPS, AUTH_USER_MODEL), so the results are cached. The
# cached vectors are shared: callers must not modify them.
const RELATION_CACHE = Dict{Symbol,IdDict{Any,Any}}()       # kind => model => value (no tuple key to build per lookup)
const RELATION_LOCK = ReentrantLock()
invalidate_relations!() = (lock(() -> empty!(RELATION_CACHE), RELATION_LOCK); nothing)
push!(SETTINGS_CHANGED_HOOKS, invalidate_relations!)
# (No closures over `T`: they'd capture its exact type, and compile again for every model.)
Base.@nospecializeinfer function cached_relations(@nospecialize(f), kind::Symbol, @nospecialize(T))
    lock(RELATION_LOCK)
    try
        byT = get(RELATION_CACHE, kind, nothing)
        byT === nothing && (byT = RELATION_CACHE[kind] = IdDict{Any,Any}())
        v = get(byT, T, NOTFOUND)
        v === NOTFOUND || return v
        return byT[T] = f(T)
    finally
        unlock(RELATION_LOCK)
    end
end

"""
App a model belongs to for migrations: `Meta(app_label=...)`, else `\"juango\"` for Juango's
built-in models, the label of the `App` whose module defines it, or `\"project\"`.
"""
default_app_label(T) = parentmodule(T) === (@__MODULE__) ? "juango" : something(module_app_label(parentmodule(T)), "project")

"Remove a model from the registry (mostly for tests that redefine models), with its many-to-many fields' automatic through models."
Base.@nospecializeinfer function unregister_model!(@nospecialize(T::Type))
    delete!(MODEL_REGISTRY, T)
    filter!(x -> x !== T, MODEL_LIST)
    # (an automatic through model with a foreign key to it would otherwise outlive it)
    for Th in [X for X in MODEL_LIST if X <: AutoThrough && any(f -> f.kind === :fk && f.related === T, modelmeta(X).fields)]
        delete!(MODEL_REGISTRY, Th)
        filter!(x -> x !== Th, MODEL_LIST)
    end
    invalidate_relations!()
    nothing
end

const ABSTRACT_MODELS = Dict{Any,Tuple{Vector{Pair{Symbol,Any}},NamedTuple}}()

"""
    model_supertype(S)

The Julia supertype for `@model struct X <: S`: `S` itself when it is an abstract model,
otherwise `Model` (a concrete parent becomes a multi-table parent or proxy target).
"""
model_supertype(S::Type) = isabstracttype(S) ? (S <: Model ? S : error("$S is not a Juango abstract model")) : Model

"""
    @abstract_model struct TimeStamped
        created = DateTimeField(auto_now_add = true)
        Meta(ordering = ["-created"])
    end

An abstract base model: no table, just fields and `Meta` options that models declared
with `@model struct Post <: TimeStamped` inherit. Abstract models can extend each other, and `Meta(mixins = [...])`
(on a model or an abstract model) takes the fields and options of more of them (Django's multiple inheritance:
the first base with a field gives it, and each option comes from the first base that sets it).

An abstract model may also extend a concrete model (Django's abstract subclass of a concrete model, as Wagtail's
`AbstractForm(Page)`): `@abstract_model struct AbstractForm <: Page ... end`. A model declared `<: AbstractForm` is then
a multi-table child of `Page` with `AbstractForm`'s fields in its own table, and a Julia subtype of `AbstractForm`
(methods for `AbstractForm` apply to it; its Julia supertype is `Model`, as a concrete parent can't be one).
"""
macro abstract_model(expr)
    (expr isa Expr && expr.head === :struct) || error("@abstract_model expects a struct definition")
    name, super = expr.args[2], nothing
    if name isa Expr && name.head === :(<:)
        name, super = name.args
    end
    fieldpairs, metaexpr = parse_model_body(expr.args[3])
    M = GlobalRef(@__MODULE__, :Model)
    sup = super === nothing ? M : :($(GlobalRef(@__MODULE__, :model_supertype))($(esc(super))))
    # (a concrete parent is recorded in the Meta options, for the models declared below it)
    metaexpr = super === nothing ? metaexpr : :(merge($(GlobalRef(@__MODULE__, :abstract_parent_meta))($(esc(super))), $metaexpr))
    quote
        Base.@__doc__ abstract type $(esc(name)) <: $sup end      # (a docstring before @abstract_model documents the type)
        $(GlobalRef(@__MODULE__, :define_abstract_model!))($(esc(name)), Pair{Symbol,Any}[$(fieldpairs...)], $metaexpr)
        $(esc(name))
    end
end

function parse_model_body(body)
    fieldpairs = Expr[]
    metaexpr = :(NamedTuple())
    for line in body.args
        line isa LineNumberNode && continue
        if line isa Expr && line.head === :(=)
            lhs = line.args[1]
            fname = lhs isa Symbol ? lhs : (lhs isa Expr && lhs.head === :(::)) ? lhs.args[1] :
                    error("@model: cannot parse field '$lhs'")
            push!(fieldpairs, :($(QuoteNode(fname)) => $(esc(line.args[2]))))
        elseif line isa Expr && line.head === :call && line.args[1] === :Meta
            kws = [a.head === :kw ? a : error("Meta(...) takes keyword arguments") for a in line.args[2:end]]
            metaexpr = esc(Expr(:tuple, Expr(:parameters, kws...)))
        else
            error("@model: unsupported line in model body: $line")
        end
    end
    fieldpairs, metaexpr
end

"`(_parent = S,)` for an abstract model declared below a concrete model `S`, else no options."
abstract_parent_meta(S::Type) = isabstracttype(S) ? NamedTuple() : (_parent = S,)

"`Meta(mixins = [...])`'s abstract models (checked)."
Base.@nospecializeinfer function mixins_of(@nospecialize(T::Type), @nospecialize(meta::NamedTuple))
    ms = get(meta, :mixins, nothing)
    ms === nothing && return Any[]
    ms = ms isa Type ? Any[ms] : Any[m for m in ms]
    for M in ms
        M isa Type && haskey(ABSTRACT_MODELS, M) || throw(ArgumentError("$T: Meta(mixins = ...) takes abstract models (@abstract_model), not $(repr(M))"))
        get(ABSTRACT_MODELS[M][2], :_parent, nothing) === nothing ||
            throw(ArgumentError("$T: mixin $M extends a concrete model; give it as the supertype (struct $T <: $M) instead"))
    end
    ms
end
"""
The fields and Meta options an abstract model gives the models below it: its supertype chain's and its own
mixins', then its own fields (which replace inherited ones of the same name) and options.
"""
Base.@nospecializeinfer function abstract_resolved(@nospecialize(S::Type))
    fsS, metaS = ABSTRACT_MODELS[S]
    P = supertype(S)
    fs, meta = inherited_abstract(haskey(ABSTRACT_MODELS, P) ? P : nothing, mixins_of(S, metaS))
    filter!(p -> !any(q -> q.first === p.first, fsS), fs)
    append!(fs, fsS)
    # (verbose names are inherited too, as Django's abstract Meta: Meta(verbose_name_plural = "Audits"))
    fs, merge(meta, Base.structdiff(metaS, NamedTuple{(:table, :name, :mixins, :_parent)}))
end
"""
What a model (or abstract model) inherits from its abstract supertype `S` (or `nothing`) and its mixins: as with
Django's multiple inheritance, the first base that has a field gives it (each base resolved depth-first, its own
bases included), and a Meta option comes from the first base that sets it.
"""
Base.@nospecializeinfer function inherited_abstract(@nospecialize(S), mixins::Vector{Any})
    fs, meta = Pair{Symbol,Any}[], NamedTuple()
    for B in (S === nothing ? mixins : vcat(Any[S], mixins))
        fsB, metaB = abstract_resolved(B)
        append!(fs, [p for p in fsB if !any(q -> q.first === p.first, fs)])
        meta = merge(metaB, meta)
    end
    fs, meta
end

"Abstract models above `T`, outermost first."
Base.@nospecializeinfer function abstract_bases(@nospecialize(T::Type))
    out = Any[]
    S = supertype(T)
    while S !== Any
        haskey(ABSTRACT_MODELS, S) && pushfirst!(out, S)
        S = supertype(S)
    end
    out
end

"Metadata for a model type."
Base.@nospecializeinfer function modelmeta(@nospecialize(T::Type))
    m = get(MODEL_REGISTRY, T, nothing)
    m === nothing && error("$T is not a registered model")
    m
end
"All registered model types."
all_models() = copy(MODEL_LIST)

function findfield(meta::ModelMeta, name::Symbol)
    for f in meta.fields
        (f.name === name || attname(f) === name) && return f
    end
    meta.parent === nothing && return nothing
    # multi-table inheritance: the parent's fields too (a proxy of a multi-table child reaches them through it)
    findfield(modelmeta(meta.parent), name)
end

"The model that owns `T`'s table (a proxy's concrete model, else `T`)."
Base.@nospecializeinfer concrete_model(@nospecialize(T::Type)) = (m = modelmeta(T); m.proxy ? concrete_model(m.parent) : T)
"Multi-table parent of `T` (not for proxies), or `nothing`."
Base.@nospecializeinfer table_parent(@nospecialize(T::Type)) = (m = modelmeta(concrete_model(T)); m.parent)
"Multi-table ancestors of `T`, nearest first."
Base.@nospecializeinfer function ancestors(@nospecialize(T::Type))
    out = Any[]
    P = table_parent(T)
    while P !== nothing
        push!(out, P)
        P = table_parent(P)
    end
    out
end
"`T`, its proxy target and its multi-table ancestors: every model whose rows `T`'s rows also are."
Base.@nospecializeinfer lineage(@nospecialize(T::Type)) = unique(vcat(Any[T, concrete_model(T)], ancestors(T)))
"Multi-table children of `T` (models whose table extends `T`'s)."
Base.@nospecializeinfer child_models(@nospecialize(T::Type)) = cached_relations(compute_child_models, :children, T)
Base.@nospecializeinfer compute_child_models(@nospecialize(T::Type)) =      # (a child of a proxy extends the proxy's concrete model's rows)
    Any[C for C in MODEL_LIST if (m = modelmeta(C); !m.proxy && m.parent !== nothing && concrete_model(m.parent) === concrete_model(T))]
"All fields of `T` including inherited multi-table fields, ancestors' first."
Base.@nospecializeinfer function all_fields(@nospecialize(T::Type))
    C = concrete_model(T)
    P = table_parent(C)
    P === nothing ? modelmeta(C).fields : vcat(all_fields(P), modelmeta(C).fields)
end
"Name of the accessor from a parent instance to its multi-table child (`place.restaurant`)."
child_accessor(C::Type) = Symbol(lowercase(modelmeta(C).name))
"Name of the accessor from a child to its parent instance (`restaurant.place_ptr`)."
Base.@nospecializeinfer parent_accessor(@nospecialize(T::Type)) = Symbol(lowercase(modelmeta(table_parent(T)).name), :_ptr)
Base.@nospecializeinfer function getfield_meta(@nospecialize(T::Type), name::Symbol)
    f = findfield(modelmeta(T), name)
    f === nothing && throw(LookupError("$T has no field named '$name'"))
    f
end

"""
The related model's field a foreign key stores, when not its id: its `to_field` (#220), or the related
model's natural primary key (`primary_key = true`, #221). `nothing` for an id.
"""
fk_to_field(f::Field) = getfield(f, :to_field) !== nothing ? getfield(f, :to_field) :
    f.kind === :fk && (R = related_model(f); natural_pk(R)) ? pk_fields(related_model(f))[1].name : nothing
"Whether `V`'s objects are `R`'s: the same model, a proxy of it, or a parent or child in its multi-table lineage."
function in_lineage(@nospecialize(R), @nospecialize(V))
    a, b = concrete_model(R), concrete_model(V)
    a === b || a in lineage(b) || b in lineage(a)
end
"`child.parent = x`: `x` must be the related model (or a proxy, parent or child of it), as Django checks."
function check_related_assignment(f::Field, @nospecialize(T), @nospecialize(v::Model))
    R = related_model(f)
    in_lineage(R, typeof(v)) ||
        throw(ArgumentError("cannot assign $(repr(v)): \"$(nameof(T)).$(f.name)\" must be a \"$(nameof(R))\" instance"))
end
"The related model's field a foreign key stores: its id, or its `to_field` (#220)."
target_name(f::Field) = something(fk_to_field(f), :id)
"The related table's column a foreign key refers to (\"id\", or the `to_field`'s column)."
target_column(f::Field) = fk_to_field(f) === nothing ? "id" : column(getfield_meta(related_model(f), fk_to_field(f)))
"What a foreign key stores for the related object `v`: its id, or its `to_field` value."
# (the stored value: for a to_field that is itself a foreign key, such as a OneToOneField primary key, its id)
target_value(f::Field, v::Model) = fk_to_field(f) === nothing ? (getfield(v, :_data)::Dict{Symbol,Any})[:id] :
    field_data(v, attname(getfield_meta(related_model(f), fk_to_field(f))))

function related_model(f::Field)
    r = f.related
    r === :self && return f.model
    r === :__user_model__ && return get_user_model()        # ForeignKey(USER_MODEL)
    r isa Symbol || r isa AbstractString || return r
    for T in MODEL_LIST
        string(nameof(T)) == string(r) && return T
    end
    error("ForeignKey target '$r' is not a registered model")
end

"The `Meta(...)` options a model takes (#487); `register_meta_options!` adds a package's own."
const MODEL_META_OPTIONS = Set{Symbol}([
    :table, :name, :verbose_name, :verbose_name_plural, :ordering, :app_label, :unique_together, :proxy, :constraints,
    :indexes, :pk, :order_with_respect_to, :default_related_name, :get_latest_by, :history, :managed, :db_table_comment,
    :permissions, :default_permissions, :mixins, :required_db_vendor, :required_db_features, :select_on_save, :db_tablespace,
    :_parent])                                  # (set by @model for a subtype)
# Django's options that Juango spells differently or doesn't have, for the error message
const META_OPTION_HINTS = Dict{Symbol,String}(
    :db_table => "use table", :abstract => "use @abstract_model",
    :base_manager_name => "not supported", :default_manager_name => "not supported",
    :index_together => "use indexes", :swappable => "not supported")

"""
    register_meta_options!(mod, names...)

Let models take more `Meta(...)` options (a package's own, as JuangoCMS's `subpage_types`), read back with
`modelmeta(T).extra[name]`; others raise an error, as Django's. Call it at the top of the package's module, before its
models (`mod` is the package, `@__MODULE__`, so that the options are there again when the precompiled package loads).
"""
function register_meta_options!(mod::Module, names::Symbol...)
    union!(MODEL_META_OPTIONS, names)
    record_for_package!(mod, (:meta_options, Symbol[names...]))
    nothing
end

"Refuse `Meta(...)` options that aren't options (Django's \"'class Meta' got invalid attribute(s)\")."
Base.@nospecializeinfer function check_meta_options(@nospecialize(T::Type), @nospecialize(meta::NamedTuple))
    bad = sort!([k for k in keys(meta) if !(k in MODEL_META_OPTIONS)])
    isempty(bad) && return nothing
    hints = ["$k: $(META_OPTION_HINTS[k])" for k in bad if haskey(META_OPTION_HINTS, k)]
    throw(ArgumentError("$T: 'class Meta' got invalid attribute(s): $(join(bad, ","))" * (isempty(hints) ? "" : " ($(join(hints, "; ")))")))
end

# (model history, contrib/history.jl: here, as models are registered before it is loaded)
"Whether a foreign key is a `HistoricForeignKey` or `HistoricOneToOneField`."
historic_fk(f::Field) = f.form !== nothing && get(f.form, :historic, false) === true

"""
The history a model inherits (simple-history's `inherit = true`): an abstract model's `Meta(history = (inherit = true, ...))`
goes to the models below it, and a concrete model's to its multi-table children, without its `table_name` (nor, for a
child, its `m2m_fields`). Without
`inherit`, an abstract model's history goes to none of them (a warning says so when it's declared).
"""
Base.@nospecializeinfer function inherited_history_meta(@nospecialize(T::Type), @nospecialize(meta::NamedTuple), @nospecialize(own::NamedTuple),
                                                        @nospecialize(parent), proxy::Bool)
    haskey(own, :history) && return meta
    inh(o) = o isa NamedTuple && get(o, :inherit, false) === true
    strip_table(o) = Base.structdiff(o, NamedTuple{(:table_name,)})
    if haskey(meta, :history)                      # (from an abstract base)
        o = meta.history
        return inh(o) ? merge(meta, (history = strip_table(o),)) : Base.structdiff(meta, NamedTuple{(:history,)})
    end
    if parent !== nothing && !proxy
        o = get(modelmeta(parent).extra, :history, false)
        # (not its many-to-many fields: a child's relations are its own)
        inh(o) && return merge(meta, (history = Base.structdiff(strip_table(o), NamedTuple{(:m2m_fields,)}),))
    end
    meta
end
"An abstract model's `Meta(history = ...)` without `inherit = true` gives its models no history: warn, as simple-history does."
Base.@nospecializeinfer function check_abstract_history(@nospecialize(T::Type), @nospecialize(meta::NamedTuple))
    haskey(meta, :history) || return nothing
    o = meta.history
    (o isa NamedTuple && get(o, :inherit, false) === true) ||
        @warn "Historical records added to abstract model ($(nameof(T))) without inherit = true"
    nothing
end

Base.@nospecializeinfer function register_model!(@nospecialize(T::Type), fields::Vector, @nospecialize(meta::NamedTuple = NamedTuple()))
    # inherited from abstract models (the Julia supertype's chain, then Meta(mixins = [...])): their fields come
    # first, their Meta options are defaults
    S0 = supertype(T)
    inherited, imeta = inherited_abstract(haskey(ABSTRACT_MODELS, S0) ? S0 : nothing, mixins_of(T, meta))
    own = meta
    meta = merge(imeta, Base.structdiff(meta, NamedTuple{(:mixins,)}))
    fields = vcat(filter(p -> !any(q -> q.first === p.first, fields), inherited), fields)
    check_meta_options(T, meta)
    parent = get(meta, :_parent, nothing)
    if parent !== nothing && isabstracttype(parent)
        # (declared below an abstract model: the concrete model the nearest abstract base extends, if any)
        parent = nothing
        for S in Iterators.reverse(abstract_bases(T))
            P = get(ABSTRACT_MODELS[S][2], :_parent, nothing)
            P === nothing || (parent = P; break)
        end
    end
    proxy = get(meta, :proxy, false)
    proxy && parent === nothing && error("$T: Meta(proxy=true) needs a concrete parent model (struct $T <: Parent)")
    proxy && !isempty(fields) && error("$T: a proxy model can't add fields")
    meta = inherited_history_meta(T, meta, own, parent, proxy)      # (contrib/history.jl)
    if parent !== nothing
        pm = modelmeta(parent)
        haskey(meta, :ordering) || (meta = merge(meta, (ordering = pm.ordering,)))
        proxy && (meta = merge(meta, (table = pm.table,)))
        haskey(meta, :app_label) || (meta = merge(meta, (app_label = pm.app,)))
    end
    fs = Field[]
    m2m = Field[]
    gfks, grels, fobjs = Field[], Field[], Field[]
    for (name, f) in fields
        f isa Field || error("$T.$name must be a field (CharField(...), ForeignKey(...), ...)")
        f = deepcopy(f)
        f.name = name
        f.model = T
        name in (:id, :pk) && !(name === :id && f.primary_key) && error("$T: '$name' is reserved for the automatic primary key (an id field of its own must be the primary key)")
        # (both or neither, as Django's check fields.E135: without them the column is an unconstrained NUMERIC,
        # which MySQL doesn't have: the check of fields.E130/E132 reports it there)
        f.kind === :decimal && ((f.max_digits === nothing) != (f.decimal_places === nothing)) &&
            throw(ArgumentError("$T.$name: DecimalField’s max_digits and decimal_places must both be defined or both omitted."))
        # related_name = "attached_%(class)s_set" (an abstract model's field): this model's name and app filled in
        for k in (:related_name, :related_query_name)
            v = getfield(f, k)
            v === nothing && continue
            str = string(v)
            occursin("%(", str) || continue
            app = string(get(meta, :app_label, default_app_label(T)))
            setfield!(f, k, Symbol(replace(str, "%(class)s" => lowercase(string(nameof(T))), "%(app_label)s" => lowercase(app))))
        end
        push!(f.kind === :m2m ? m2m : f.kind === :gfk ? gfks : f.kind === :grel ? grels : f.kind === :fobj ? fobjs : fs, f)
    end
    # Meta(constraints = [...]) names with %(app_label)s and %(class)s (an abstract model's constraints)
    if haskey(meta, :constraints) && any(c -> c isa Constraint && occursin("%(", c.name), meta.constraints)
        app = string(get(meta, :app_label, default_app_label(T)))
        meta = merge(meta, (constraints = Any[c isa Constraint ? constraint_for_model(c, app, nameof(T)) : c for c in meta.constraints],))
    end
    # Meta(indexes = [...]) names with %(app_label)s and %(class)s (an abstract model's indexes), as Django's
    if haskey(meta, :indexes) && any(ix -> ix isa Index && ix.name !== nothing && occursin("%(", ix.name), meta.indexes)
        app = lowercase(string(get(meta, :app_label, default_app_label(T))))
        meta = merge(meta, (indexes = Any[ix isa Index && ix.name !== nothing ?
            Index((n === :name ? replace(ix.name, "%(app_label)s" => app, "%(class)s" => lowercase(string(nameof(T)))) : getfield(ix, n)
                   for n in fieldnames(Index))...) : ix for ix in meta.indexes],))
    end
    # code = CharField(max_length = 10, primary_key = true): the key is that field, as Django's (#221)
    pkfs = [f for f in fs if f.primary_key]
    if !isempty(pkfs)
        length(pkfs) == 1 || error("$T: only one field can be primary_key = true (use Meta(pk = CompositePrimaryKey(...)))")
        haskey(meta, :pk) && error("$T: give primary_key = true or Meta(pk = ...), not both")
        parent === nothing || error("$T: a multi-table child can't have its own primary key field")
        pkfs[1].null = false; pkfs[1].db_index = false
        meta = merge(meta, (pk = CompositePrimaryKey(pkfs[1].name),))
    end
    # Meta(order_with_respect_to = :fk): a hidden `_order` column numbering the objects of each parent (Django's)
    owrt = get(meta, :order_with_respect_to, nothing)
    if owrt !== nothing
        k = findfirst(f -> f.name === Symbol(owrt) && f.kind === :fk, fs)
        k === nothing && error("$T: order_with_respect_to = :$owrt must name one of its foreign keys")
        # (no default: a new object is numbered when saved; bulk_create keeps an _order given by hand)
        of = Field(:int; default = nothing, editable = false, blank = true)
        of.name = :_order
        of.model = T
        push!(fs, of)
        haskey(meta, :ordering) || (meta = merge(meta, (ordering = ["_order"],)))
    end
    name = string(get(meta, :name, nameof(T)))
    vname = get(meta, :verbose_name, lowercase(replace(name, r"(?<=[a-z])(?=[A-Z])" => " ")))
    # the table: Meta(table = ...), else <app label>_<model name> as Django's (#240), shortened with a
    # hash past 63 bytes (PostgreSQL's limit for a name)
    app_label = string(get(meta, :app_label, default_app_label(T)))
    m = ModelMeta(T, name, string(get(meta, :table, constraint_name(lowercase(app_label), lowercase(name)))), fs,
                  Any[order_item(o) for o in get(meta, :ordering, String[])],
                  vname isa AbstractString ? vname : string(vname),
                  (vp = get(meta, :verbose_name_plural, nothing); vp === nothing ? string(vname) * "s" : vp isa AbstractString ? vp : string(vp)),
                  string(get(meta, :app_label, default_app_label(T))), m2m,
                  [Symbol.(collect(u)) for u in get(meta, :unique_together, [])],
                  parent, proxy,
                  Dict{Symbol,Any}(k => v for (k, v) in pairs(meta)
                                   if !(k in (:table, :name, :verbose_name, :verbose_name_plural, :ordering, :app_label,
                                              :unique_together, :_parent, :proxy))))
    m.extra[:field_order] = Symbol[name for (name, _) in fields]     # (as declared, many-to-many fields among them)
    isempty(gfks) || (m.extra[:generic_fks] = gfks)
    isempty(grels) || (m.extra[:generic_relations] = grels)
    isempty(fobjs) || (m.extra[:foreign_objects] = fobjs)
    proxy && (m.fields = modelmeta(parent).fields; m.m2m = modelmeta(parent).m2m)
    MODEL_REGISTRY[T] = m
    filter!(x -> !(x === T || modelmeta_or_nothing(x) === nothing ||
                   modelmeta(x).name == name && parentmodule(x) == parentmodule(T)), MODEL_LIST)
    push!(MODEL_LIST, T)
    invalidate_relations!()
    any_receivers(class_prepared) && send(class_prepared, T)
    for f in m2m
        f.through === nothing && (f.through = make_through_model(T, m, f))
    end
    haskey(m.extra, :history) && make_history_model(T, m)      # Meta(history = true): contrib/history.jl
    fill_descriptors!(T)
    T
end
modelmeta_or_nothing(T) = get(MODEL_REGISTRY, T, nothing)

"""
Join model generated for a `ManyToManyField` without `through=`. Each join table is its
own type, `AutoThrough{:post_tags}`, so it is a normal model to the ORM and migrations.
"""
mutable struct AutoThrough{N} <: Model
    _data::Dict{Symbol,Any}
    _cache::Dict{Symbol,Any}
    _db::Any
end
(::Type{AutoThrough{N}})(d::Dict{Symbol,Any}, c::Dict{Symbol,Any}) where {N} = AutoThrough{N}(d, c, nothing)
(::Type{AutoThrough{N}})(; kwargs...) where {N} = construct(AutoThrough{N}; kwargs...)

# (a many-to-many to USER_MODEL names its join column `user_id`, whichever model AUTH_USER_MODEL names)
target_name(f::Field, owner) = f.related === :self ? string(nameof(owner)) : f.related === :__user_model__ ? "User" :
                               f.related isa Type ? string(nameof(f.related)) : string(f.related)

Base.@nospecializeinfer function make_through_model(@nospecialize(T::Type), m::ModelMeta, f::Field)
    # (ManyToManyField(...; db_table); a long name shortened with a hash, as the model's own table's)
    table = something(getfield(f, :db_column), Juango.constraint_name(m.table, string(f.name)))
    tname = target_name(f, T)
    src, dst = lowercase(m.name), lowercase(tname)
    if src == dst
        src, dst = "from_" * src, "to_" * dst
    end
    # Reverse names starting with '+' are hidden (not listed in propertynames).
    # (the many-to-many's db_constraint = false: no FOREIGN KEY constraints on the join table either, as Django's)
    # (the join table in the model's tablespace, its keys' indexes in the many-to-many's db_tablespace, as Django's, #495)
    fts = field_hook(f, :db_tablespace)
    srcf = ForeignKey(T; on_delete = :CASCADE, related_name = Symbol("+", table, "_src"), db_constraint = f.db_constraint, db_tablespace = fts)
    dstf = ForeignKey(f.related === :self ? T : f.related; on_delete = :CASCADE, related_name = Symbol("+", table, "_dst"),
                      db_constraint = f.db_constraint, db_tablespace = fts)
    Th = AutoThrough{Symbol(m.app, ".", table)}
    register_model!(Th, Pair{Symbol,Any}[Symbol(src) => srcf, Symbol(dst) => dstf],
                    (table = table, name = m.name * "_" * string(f.name), app_label = m.app,
                     unique_together = [(Symbol(src), Symbol(dst))],
                     verbose_name = m.name * "-" * tname * " relationship", db_tablespace = get(m.extra, :db_tablespace, nothing)))
    Th
end

"A many-to-many's intermediate model (`through` may name a model defined later)."
function through_model(f::Field)
    t = f.through
    t isa Type && return t
    for T in MODEL_LIST
        modelmeta(T).name == string(t) && return (f.through = T)
    end
    error("ManyToManyField $(f.name): through model '$t' is not a registered model")
end

"""
    through(Model, :field) -> join model

The model behind a many-to-many field (Django's `Post.tags.through`): its join table's model, or the
`through` model you gave. It's an ordinary model, so `objects`, `filter`, `bulk_create` and
`values_list` work on it, and it's the sender of `m2m_changed`:

    connect!(m2m_changed, tags_changed; sender = through(Post, :tags))
    bulk_create([through(Post, :tags)(post_id = p.id, tag_id = t.id) for (p, t) in links])

An automatic join model's two foreign keys are named after the models in lowercase (`post`/`tag`),
or `from_post`/`to_post` for a relation from a model to itself.
"""
Base.@nospecializeinfer function through(@nospecialize(T::Type{<:Model}), name)
    i = findfirst(f -> f.name === Symbol(name), modelmeta(T).m2m)
    i === nothing && throw(ArgumentError("$(nameof(T)) has no many-to-many field '$name'"))
    through_model(modelmeta(T).m2m[i])
end

"The two foreign keys of a many-to-many's intermediate model: (to the owner, to the target)."
function through_fks(f::Field)
    Th, owner, target = through_model(f), f.model, related_model(f)
    if f.through_fields !== nothing           # through_fields = (:event, :invitee): which keys, as Django's
        return getfield_meta(Th, f.through_fields[1]), getfield_meta(Th, f.through_fields[2])
    end
    # (ForeignObjects too: a join model linked by several columns on each side, #283)
    fks = [g for g in vcat(modelmeta(Th).fields, foreign_objects(Th)) if g.kind in (:fk, :fobj)]
    # two keys to the same side (an inviter and an invitee) are ambiguous: Django refuses them without through_fields
    if owner !== target && (count(g -> related_model(g) === target, fks) > 1 || count(g -> related_model(g) === owner, fks) > 1)
        error("$(nameof(owner)).$(f.name): $(nameof(Th)) has more than one foreign key to $(nameof(count(g -> related_model(g) === target, fks) > 1 ? target : owner)); " *
              "say which with through_fields = (:to_$(lowercase(string(nameof(owner)))), :to_$(lowercase(string(nameof(target)))))")
    end
    owner === target && f.through !== nothing && count(g -> related_model(g) === owner, fks) > 2 &&
        error("$(nameof(owner)).$(f.name): $(nameof(Th)) has more than two foreign keys to $(nameof(owner)); say which with through_fields = (:source, :target)")
    if owner === target
        own = [g for g in fks if related_model(g) === owner]      # (not keys to other models: a country beside the person)
        length(own) >= 2 || error("$(nameof(Th)) needs two foreign keys to $(nameof(owner))")
        return own[1], own[2]
    end
    src = findfirst(g -> related_model(g) === owner, fks)
    dst = findfirst(g -> related_model(g) === target, fks)
    (src === nothing || dst === nothing) && error("$(nameof(Th)) needs foreign keys to both $(nameof(owner)) and $(nameof(target))")
    fks[src], fks[dst]
end

"Name of a foreign key's reverse relation (`post_set` or its `related_name`)."
reverse_name(fk::Field) = fk.related_name !== nothing ? fk.related_name :
    something(default_related_name(fk.model),
              fk.one_to_one ? Symbol(lowercase(modelmeta(fk.model).name)) : Symbol(lowercase(modelmeta(fk.model).name), :_set))

"""
    reverse_query_name(f, M = f.model)

The name lookups reach a relation's model by from the other side (Django's query name): the field's
`related_query_name`, else its `related_name`, else `M`'s default_related_name, else `M`'s name in lower case
(not `post_set`). `M` is the model holding the foreign key or many-to-many field.
"""
reverse_query_name(f::Field, @nospecialize(M) = f.model) =
    something(f.related_query_name, f.related_name, default_related_name(M), Symbol(lowercase(modelmeta(M).name)))

"""
The model's `Meta(default_related_name = "...")`, the reverse name of its relations that don't name
one (Django's), with `%(class)s` (or `%(model_name)s`) and `%(app_label)s` filled in; `nothing` without it.
"""
Base.@nospecializeinfer function default_related_name(@nospecialize(M))
    M isa Type || return nothing
    m = modelmeta_or_nothing(M)
    m === nothing && return nothing
    d = get(m.extra, :default_related_name, nothing)
    d === nothing && return nothing
    Symbol(replace(string(d), "%(class)s" => lowercase(m.name), "%(model_name)s" => lowercase(m.name), "%(app_label)s" => lowercase(m.app)))
end

"Many-to-many relations reachable from `T`: (name, field, forward::Bool)."
Base.@nospecializeinfer m2m_relations(@nospecialize(T::Type)) = cached_relations(compute_m2m_relations, :m2m, T)
Base.@nospecializeinfer function compute_m2m_relations(@nospecialize(T::Type))
    out = Tuple{Symbol,Field,Bool}[]
    for f in modelmeta(T).m2m
        push!(out, (f.name, f, true))
    end
    for M in MODEL_LIST, f in modelmeta(M).m2m
        model_in_use(M) || continue
        related_model(f) === T || continue
        push!(out, (f.related_name === nothing ? something(default_related_name(M), Symbol(lowercase(modelmeta(M).name), :_set)) : f.related_name, f, false))
    end
    # a multi-table child has its parents' relations too (its id is the parent row's id): child.related
    P = table_parent(T)
    if P !== nothing
        for r in m2m_relations(P)
            any(x -> x[1] === r[1], out) || push!(out, r)
        end
    end
    out
end
"""
    related_manager_hook(field) -> Union{Nothing,Function}

A package's own related manager for a relation: a `ForeignKey` (for its reverse side), a `ManyToManyField` (for
its forward side) or a `GenericRelation` (given `nothing` for an unsaved object's queryset) whose form options hold `:related_manager => f` (set on the field after it's made:
`fld.form = Dict{Symbol,Any}(:related_manager => f)`) makes `obj.<accessor>` return `f(obj, accessor, queryset)`
instead of the queryset. JuangoCMS's `ParentalKey` uses it for related objects kept in memory until the
parent is saved (django-modelcluster's deferring managers).
"""
related_manager_hook(f) = f.form === nothing ? nothing : get(f.form, :related_manager, nothing)

"""
    related_assign_hook(T, name) -> Union{Nothing,Function}

The setter a package gave a relation of `T` with `:related_manager_set => g` in its field's form options (beside
`:related_manager`): `obj.name = objs` and `T(; name = objs)` call `g(obj, name, objs)` (JuangoCMS's `band.members = [...]`,
kept in memory until the parent is saved). `nothing` when the name isn't such a relation.
"""
Base.@nospecializeinfer function related_assign_hook(@nospecialize(T::Type), s::Symbol)
    for r in m2m_relations(T)
        (r[3] && r[1] === s) || continue
        f = r[2]
        return f.form === nothing ? nothing : get(f.form, :related_manager_set, nothing)
    end
    for (rn, _, rf) in reverse_relations(T)
        (rn === s && !rf.one_to_one) || continue
        return rf.form === nothing ? nothing : get(rf.form, :related_manager_set, nothing)
    end
    g = find_generic(generic_relations(T), s)
    g === nothing || return g.form === nothing ? nothing : get(g.form, :related_manager_set, nothing)
    nothing
end

Base.@nospecializeinfer function find_m2m(@nospecialize(T::Type), name)
    for r in m2m_relations(T)
        string(r[1]) == name && return r
    end
    nothing
end
"""
A many-to-many relation of `T` by its name in lookups (`filter`, `Count`, `values` paths): the
field's name, or for the reverse side its query name: `related_query_name`, else
`related_name`, else the other model's name in lowercase (`filter(Lot; sample__name = "x")`).
"""
Base.@nospecializeinfer function find_m2m_query(@nospecialize(T::Type), name)
    for r in m2m_relations(T)
        f = r[2]
        q = r[3] ? string(r[1]) : string(reverse_query_name(f))
        # (the accessor's name too, unless a related_query_name replaces it, as for reverse foreign keys)
        (q == name || (string(r[1]) == name && (r[3] || f.related_query_name === nothing))) && return r
    end
    nothing
end

"""
The lookup path that reaches the other side of a many-to-many through its join model:
`tags` on Post becomes `+post_tags_src__tag`.
"""
function m2m_path(f::Field, forward::Bool)
    src, dst = through_fks(f)
    forward ? (reverse_name(src), dst.name) : (reverse_name(dst), src.name)
end

# Each @model's own (`model_descriptors(::Type{M})`, defined by the macro, filled by register_model!): its fields'
# descriptors by attribute name (Django's descriptor_class, #593), and whether a read returns the stored value as it is
# (no file field, no descriptor)
mutable struct ModelDescriptors
    plain::Bool
    descs::Dict{Symbol,Any}
end

"""
    @model struct Name
        field = CharField(...)
        other::Int = IntegerField(...)   # type annotations are optional & informational
        Meta(ordering=["-id"], table="custom_table", verbose_name="...")
    end

Define a database-backed model. Instances behave like mutable objects with the
declared fields plus `id`/`pk`. ForeignKeys are exposed as both `obj.author`
(the related object, fetched lazily) and `obj.author_id`. Reverse relations are
available as `obj.post_set` (or the `related_name`).
"""
macro model(expr)
    (expr isa Expr && expr.head === :struct) || error("@model expects a struct definition")
    name, super = expr.args[2], nothing
    if name isa Expr && name.head === :(<:)
        name, super = name.args
    end
    name isa Symbol || error("@model: unsupported struct name $(name)")
    fieldpairs, metaexpr = parse_model_body(expr.args[3])
    M = GlobalRef(@__MODULE__, :Model)
    sup = super === nothing ? M : :($(GlobalRef(@__MODULE__, :model_supertype))($super))
    structdef = Expr(:struct, true, Expr(:(<:), name, sup),
                     Expr(:block, :(_data::Dict{Symbol,Any}), :(_cache::Dict{Symbol,Any}), :(_db::Any)))
    metaexpr = super === nothing ? metaexpr : :(merge((_parent = $(esc(super)),), $metaexpr))
    quote
        Base.@__doc__ $(esc(structdef))                          # (a docstring before @model documents the struct)
        $(esc(name))(; kwargs...) = $(GlobalRef(@__MODULE__, :construct))($(esc(name)); kwargs...)
        $(esc(name))(d::Dict{Symbol,Any}, c::Dict{Symbol,Any}) = $(esc(name))(d, c, nothing)    # (not read from a database yet)
        # (its fields' descriptors, #593: filled when it's registered; an object of its own, a constant in getproperty,
        # which is compiled per model)
        $(GlobalRef(@__MODULE__, :model_descriptors))(::Type{$(esc(name))}) = $(ModelDescriptors(false, Dict{Symbol,Any}()))
        $(GlobalRef(@__MODULE__, :define_model!))($(esc(name)), Pair{Symbol,Any}[$(fieldpairs...)], $metaexpr)
        $(esc(name))
    end
end

# (@model's and @abstract_model's registration, recorded in a precompiling package too: see register_package!)
Base.@nospecializeinfer function define_model!(@nospecialize(T::Type), fields::Vector, @nospecialize(meta::NamedTuple))
    record_for_package!(parentmodule(T), (:model, T, fields, meta))
    register_model!(T, fields, meta)
end
Base.@nospecializeinfer function define_abstract_model!(@nospecialize(T::Type), fields::Vector, @nospecialize(meta::NamedTuple))
    record_for_package!(parentmodule(T), (:abstract, T, fields, meta))
    check_abstract_history(T, meta)
    ABSTRACT_MODELS[T] = (fields, meta)
end

function default_value(f::Field)
    f.generated === nothing || return nothing
    d = f.default
    d isa NoDefault && f.db_default !== nothing && return DB_DEFAULT
    if !(d isa NoDefault)
        v = d isa Function || d isa Type ? d() : d
        # (a file field's default names a stored file: FileField(default = "default.txt"))
        return f.kind in FILE_KINDS && v isa AbstractString ? file_from_db(f, v) : v
    end
    f.kind in FILE_KINDS && return empty_file(f)          # (an empty FieldFile, not nothing, as Django's, #250)
    f.null && return nothing
    (f.kind in STRING_KINDS || f.kind === :filepath) && return ""
    nothing                     # (a BooleanField too, as Django's: it can't be saved so unless it's nullable, #444)
end

Base.@nospecializeinfer function construct(@nospecialize(T::Type{<:Model}); kwargs...)
    any_receivers(pre_init) && send(pre_init, T; kwargs = Dict{Symbol,Any}(kwargs))
    meta = modelmeta(T)
    obj = T(Dict{Symbol,Any}(:id => nothing), Dict{Symbol,Any}())
    data = (getfield(obj, :_data)::Dict{Symbol,Any})
    kw = Dict{Symbol,Any}(kwargs)
    # (a composite key's parts are set after the fields, so pk = (...) wins over them given either way, as Django's)
    cpk = multi_pk(T) && haskey(kw, :pk) ? pop!(kw, :pk) : NOTFOUND
    haskey(kw, :pk) && (kw[natural_pk(T) ? pk_fields(T)[1].name : :id] = pop!(kw, :pk))     # (a natural key's field)
    haskey(kw, :id) && findfield(meta, :id) === nothing && (data[:id] = pop!(kw, :id))     # (a field named id takes its own, #229)
    descs = ANY_DESCRIPTORS[] ? descriptor_table(T) : NO_DESCRIPTORS.descs
    for f in all_fields(T)
        if haskey(kw, f.name)
            setproperty!(obj, f.name, pop!(kw, f.name))
        else
            v = f.kind === :fk && haskey(kw, attname(f)) ? pop!(kw, attname(f)) : default_value(f)
            d = isempty(descs) ? nothing : get(descs, attname(f), nothing)
            # (a field's descriptor sets the default too, as Django's __init__, #593)
            d === nothing ? (data[attname(f)] = v) : descriptor_set!(d, obj, v)
        end
    end
    for g in generic_fks(T)
        haskey(kw, g.name) && set_generic!(obj, g, pop!(kw, g.name))
    end
    cpk === NOTFOUND || set_composite_pk!(obj, cpk)
    for g in foreign_objects(T)
        haskey(kw, g.name) && set_fobj!(obj, g, pop!(kw, g.name))
    end
    for k in collect(keys(kw))                   # computed attributes with a setter (tattr!), a package's relation setter
        h = related_assign_hook(T, k)
        h === nothing || (h(obj, k, pop!(kw, k)); continue)
        Base.inferencebarrier(tattr!)(obj, Val(k), kw[k]) === NOTFOUND || delete!(kw, k)     # (past inference, as below)
    end
    isempty(kw) || throw(ArgumentError("$T got unexpected field(s): $(join(keys(kw), ", "))"))
    any_receivers(post_init) && send(post_init, T; instance = obj)
    obj
end

"""
    instance_cache(obj) -> Dict{Symbol,Any}

A place on one model object for values that aren't fields and are never saved: memoised
results, or values a view computes for its template. `obj.name` and `{{ obj.name }}` find them
after the fields and relations.

    get!(() -> expensive_total(order), instance_cache(order), :total)
    instance_cache(post)[:comment_count] = n            # then {{ post.comment_count }}
"""
Base.@nospecializeinfer instance_cache(@nospecialize(m::Model)) =
    get!(Dict{Symbol,Any}, (getfield(m, :_cache)::Dict{Symbol,Any}), :__extra)::Dict{Symbol,Any}
Base.@nospecializeinfer function extra_value(@nospecialize(m::Model), s::Symbol)
    x = get((getfield(m, :_cache)::Dict{Symbol,Any}), :__extra, nothing)
    x === nothing ? NOTFOUND : get(x::Dict{Symbol,Any}, s, NOTFOUND)
end

"Reverse FK relations pointing at model `T`: Vector of (name, Model, Field)."
Base.@nospecializeinfer reverse_relations(@nospecialize(T::Type)) = cached_relations(compute_reverse_relations, :reverse, T)
Base.@nospecializeinfer function compute_reverse_relations(@nospecialize(T::Type))
    out = Tuple{Symbol,Any,Field}[]
    lin = lineage(T)
    for M in MODEL_LIST
        (modelmeta(M).proxy || !model_in_use(M)) && continue
        for f in modelmeta(M).fields
            f.kind === :fk || continue
            # (a key to a proxy of this model, or of a parent, is a relation of it too, as Django)
            R = related_model(f)
            R in lin || any(L -> concrete_model(R) === concrete_model(L), lin) || continue
            push!(out, (reverse_name(f), M, f))
        end
    end
    out
end

"""
The foreign keys a deletion of `T`'s rows has to deal with: those pointing at `T`'s concrete model or
any proxy of it (`FooImage.my_image` to the proxy `Image` refers to `File`'s rows), or at a
multi-table ancestor's rows through `T`. (`reverse_relations` gives a model's own accessors.)
"""
Base.@nospecializeinfer deletion_referrers(@nospecialize(T::Type)) = cached_relations(compute_deletion_referrers, :delref, T)
Base.@nospecializeinfer function compute_deletion_referrers(@nospecialize(T::Type))
    out = Tuple{Symbol,Any,Field}[]
    C = concrete_model(T)
    for M in MODEL_LIST
        (modelmeta(M).proxy || !model_in_use(M)) && continue
        for f in modelmeta(M).fields
            f.kind === :fk || continue
            concrete_model(related_model(f)) === C || continue
            push!(out, (reverse_name(f), M, f))
        end
    end
    out
end

"""
The stored value of a concrete field (by attribute name), loading the object's deferred
fields (see `only`/`defer`) with one query if it isn't loaded yet.
"""
Base.@nospecializeinfer function field_data(@nospecialize(m::Model), a::Symbol)
    data = (getfield(m, :_data)::Dict{Symbol,Any})
    v = get(data, a, NOTFOUND)
    v === NOTFOUND || return v
    load_deferred!(m)              # (all the deferred fields, in one query: Django loads one at a time)
    data[a]
end

"""
Reading deferred field `a` of `m`: `FETCH_RAISE` refuses; with `FETCH_PEERS` the peers that lack it
load their deferred fields too, in one query (keeping values set since).
"""
Base.@nospecializeinfer function deferred_fetch!(@nospecialize(m::Model), a::Symbol)
    check_fetch!(m, a)
    sib = peers_of(m)
    (sib === nothing || length(sib) < 2) && return
    T = typeof(m)
    is_composite(T) && return
    need = Any[o for o in sib if typeof(o) === T && !haskey((getfield(o, :_data)::Dict{Symbol,Any}), a) &&
                                 (getfield(o, :_data)::Dict{Symbol,Any})[:id] !== nothing]
    length(need) < 2 && return
    ids = unique(Any[(getfield(o, :_data)::Dict{Symbol,Any})[:id] for o in need])
    fresh = Dict{Any,Any}()
    for r in with_db(() -> fetch(filter(base_objects(T); id__in = ids)), instance_db(m))
        fresh[(getfield(r, :_data)::Dict{Symbol,Any})[:id]] = r
    end
    for o in need
        r = get(fresh, (getfield(o, :_data)::Dict{Symbol,Any})[:id], nothing)
        r === nothing && continue                          # (a peer deleted since: left to load on its own)
        take_unloaded!(o, r)
    end
    nothing
end

# The values `fresh` (a copy read from the database) has that `m` lacks, stored on `m`; a field with a descriptor
# through it, as Django's refresh_from_db: setattr(m, attname, getattr(fresh, attname)) (#595)
Base.@nospecializeinfer function take_unloaded!(@nospecialize(m::Model), @nospecialize(fresh::Model))
    data = getfield(m, :_data)::Dict{Symbol,Any}
    descs = ANY_DESCRIPTORS[] ? descriptor_table(typeof(m)) : NO_DESCRIPTORS.descs
    for (k, v) in getfield(fresh, :_data)::Dict{Symbol,Any}
        haskey(data, k) && continue
        d = isempty(descs) ? nothing : get(descs, k, nothing)
        d === nothing ? (data[k] = v) : descriptor_set!(d, m, descriptor_get(d, fresh))
    end
    m
end

"FETCH_PEERS on a reverse one-to-one (`place.restaurant`): every peer's row in one query, a missing one remembered too."
Base.@nospecializeinfer function reverse_one_peers!(@nospecialize(sib::Vector), @nospecialize(T::Type), s::Symbol,
                                                    @nospecialize(M::Type), rf::Field, db)
    need = Any[o for o in sib if typeof(o) === T && !haskey((getfield(o, :_cache)::Dict{Symbol,Any}), s) && target_value(rf, o) !== nothing]
    isempty(need) && return
    vals = unique(Any[target_value(rf, o) for o in need])
    rows = with_db(() -> fetch(filter(objects(M), Q(Symbol(attname(rf), "__in") => vals))), db)
    remember_siblings!(rows, FETCH_PEERS)
    by = Dict{Any,Any}(field_data(r, attname(rf)) => r for r in rows)
    for o in need
        r = get(by, target_value(rf, o), nothing)
        (getfield(o, :_cache)::Dict{Symbol,Any})[s] = PrefetchedList(r === nothing ? Any[] : Any[r])
        r === nothing || ((getfield(r, :_cache)::Dict{Symbol,Any})[rf.name] = o)
    end
end

"Fetch an object's unloaded fields from the database (keeping the values already loaded)."
Base.@nospecializeinfer function load_deferred!(@nospecialize(m::Model))
    T = typeof(m)
    data = (getfield(m, :_data)::Dict{Symbol,Any})
    data[:id] === nothing && throw(ArgumentError("$(nameof(T)) has no value for a deferred field and isn't saved"))
    take_unloaded!(m, with_db(() -> get(base_objects(T); id = data[:id]), instance_db(m)))
end

"The fields of an object that `only`/`defer` (or `raw`) left unloaded."
Base.@nospecializeinfer deferred_fields(@nospecialize(m::Model)) = Symbol[attname(f) for f in all_fields(typeof(m)) if !haskey((getfield(m, :_data)::Dict{Symbol,Any}), attname(f))]

# --- field descriptors (Django's Field.descriptor_class, #593) ---------------------------------------------------

"""
    FieldDescriptor

The supertype of a field's descriptor (Django's `Field.descriptor_class`): a field made with `descriptor_class = D`
gets `D(field)` on each model it's on (`field` that model's field), and `obj.<attname>` calls
`Juango.descriptor_get(d, obj)`, `obj.<attname> = v` (and the constructor's value or default, and each row read from
the database) `Juango.descriptor_set!(d, obj, v)`:

    struct Upper <: Juango.FieldDescriptor
        field::Juango.Field
    end
    Juango.descriptor_get(d::Upper, obj) = uppercase(Juango.instance_value(obj, d.field))
    Juango.descriptor_set!(d::Upper, obj, v) = Juango.set_instance_value!(obj, d.field, String(strip(v)))
    ShoutField(; kw...) = CharField(; descriptor_class = Upper, kw...)

The defaults are Django's `DeferredAttribute`'s: the stored value (a deferred field loaded first), and an ordinary
assignment. `instance_value`/`set_instance_value!` are the stored value itself (Django's `instance.__dict__[attname]`),
which queries use; `save!`, `bulk_create` and `bulk_update` write what the get gives (a key field's too, #603), `refresh!` and deferred loading set through the set, and
`obj.pk` reads and sets the key field's through its descriptor (#595). A descriptor is on the attribute name: a foreign key's is on
`obj.author_id`, not on the related object.
"""
abstract type FieldDescriptor end

"Django's default descriptor of a field's attribute: the stored value (see `FieldDescriptor`)."
struct DeferredAttribute <: FieldDescriptor
    field::Field
end

"""
    descriptor_get(d::FieldDescriptor, obj)

What `obj.<attname>` gives for a field with the descriptor `d` (Django's `__get__`): by default the stored value.
"""
descriptor_get(@nospecialize(d::FieldDescriptor), @nospecialize(obj)) = instance_value(obj, d.field)
"""
    descriptor_set!(d::FieldDescriptor, obj, v)

What `obj.<attname> = v` does for a field with the descriptor `d` (Django's `__set__`): by default Juango's assignment.
"""
descriptor_set!(@nospecialize(d::FieldDescriptor), @nospecialize(obj), @nospecialize(v)) = assign_field!(obj, d.field, v)

"""
    instance_value(obj, field)

The value stored on `obj` for `field` (by its attribute name), past any descriptor: a deferred field is loaded first.
"""
Base.@nospecializeinfer function instance_value(@nospecialize(m::Model), f::Field)
    a = attname(f)
    haskey((getfield(m, :_data)::Dict{Symbol,Any}), a) || deferred_fetch!(m, a)     # (the fetch mode decides)
    v = field_data(m, a)
    v isa FieldFile && bind_file!(v, m)
    v
end
"""
    set_instance_value!(obj, field, v)

Store `v` as `obj`'s value for `field`, as it is (Django's `instance.__dict__[field.attname] = v`): no descriptor, no conversion.
"""
Base.@nospecializeinfer set_instance_value!(@nospecialize(m::Model), f::Field, @nospecialize(v)) =
    ((getfield(m, :_data)::Dict{Symbol,Any})[attname(f)] = v; nothing)

# Other models (generated join and history models) share this one: no descriptors, the file check on each read.
# ANY_DESCRIPTORS: whether any model has a descriptor, so the paths that aren't compiled per model (setproperty!, row
# loading, templates) pay one load when none has.
const NO_DESCRIPTORS = ModelDescriptors(false, Dict{Symbol,Any}())
const ANY_DESCRIPTORS = Ref(false)
model_descriptors(@nospecialize(T)) = NO_DESCRIPTORS
# A model's attname => descriptor Dict, past inference from code not compiled per model (a model's own method would
# otherwise throw away its callers' code, #321)
Base.@nospecializeinfer descriptor_table(@nospecialize(T)) = (Base.inferencebarrier(model_descriptors)(T)::ModelDescriptors).descs

"The descriptor of `T`'s attribute `a` when its field has a descriptor_class, else nothing."
Base.@nospecializeinfer descriptor_for(@nospecialize(T), a::Symbol) =
    ANY_DESCRIPTORS[] ? get(descriptor_table(T), a, nothing) : nothing

"""
    field_descriptor(M, name) -> FieldDescriptor

The descriptor of model `M`'s field attribute `name` (Django's `M.name`, or `M.author_id` for a foreign key): the
field's `descriptor_class` one, else a `DeferredAttribute`.
"""
Base.@nospecializeinfer function field_descriptor(@nospecialize(M::Type), name::Symbol)
    d = descriptor_for(M, name)
    d === nothing || return d
    for f in all_fields(M)
        (attname(f) === name || (f.kind !== :fk && f.name === name)) && return DeferredAttribute(f)
    end
    throw(ArgumentError("$(nameof(M)) has no field attribute '$name'"))
end

# register_model!: the descriptors of T's fields (inherited ones too), made once per model, and whether its reads
# are plain (no file field to bind, no descriptor)
Base.@nospecializeinfer function fill_descriptors!(@nospecialize(T::Type))
    md = Base.inferencebarrier(model_descriptors)(T)::ModelDescriptors
    md === NO_DESCRIPTORS && return nothing              # (a generated model: its fields' plain values)
    tbl = md.descs
    empty!(tbl)
    files = false
    for f in all_fields(T)
        f.kind in FILE_KINDS && (files = true)
        D = f.kind === :m2m ? nothing : field_hook(f, :descriptor_class)
        D === nothing && continue
        tbl[attname(f)] = D(f)
        ANY_DESCRIPTORS[] = true
    end
    md.plain = !files && isempty(tbl)
    nothing
end

# obj.<attname> of a field with a descriptor: its get (`v` the stored value, returned for any other name)
@noinline Base.@nospecializeinfer function described_get(@nospecialize(m::Model), s::Symbol, @nospecialize(v))
    d = get(descriptor_table(typeof(m)), s, nothing)
    d === nothing ? v : descriptor_get(d, m)
end

# A model built from a database row: each stored value through its field's descriptor (Django's __init__ setattr)
Base.@nospecializeinfer function load_descriptors!(@nospecialize(obj::Model))
    tbl = descriptor_table(typeof(obj))
    isempty(tbl) && return obj
    data = getfield(obj, :_data)::Dict{Symbol,Any}
    for (a, d) in tbl
        haskey(data, a) && descriptor_set!(d, obj, data[a])
    end
    obj
end

# A field's value is a lookup in the object's Dict; everything else (relations, display
# values, ...) goes through `model_property`, compiled once for every model.
# (`model_descriptors` of a concrete model is a constant: a model with no file field and no field descriptor checks
# one Bool, as it checked the value's type before, #593)
function Base.getproperty(m::Model, s::Symbol)        # small: compiled per model
    v = get((getfield(m, :_data)::Dict{Symbol,Any}), s, NOTFOUND)
    v === NOTFOUND && return model_property(m, s)
    md = model_descriptors(typeof(m))
    md.plain && return v
    v isa FieldFile && bind_file!(v, m)                 # (obj.file.instance === obj, as Django's FileDescriptor)
    isempty(md.descs) || return described_get(m, s, v)
    v
end
Base.@nospecializeinfer function model_property(@nospecialize(m::Model), s::Symbol)
    data = (getfield(m, :_data)::Dict{Symbol,Any})
    if s === :pk
        T0 = typeof(m)
        multi_pk(T0) && return live_pk(m)
        if ANY_DESCRIPTORS[]                             # (the key field's descriptor, as Django's _get_pk_val, #595)
            d = get(descriptor_table(T0), natural_pk(T0) ? attname(pk_fields(T0)[1]) : :id, nothing)
            d === nothing || return descriptor_get(d, m)
        end
        # (a key field of its own: its value now, as Django's pk, set or not; else the stored id)
        natural_pk(T0) && (v = get(data, attname(pk_fields(T0)[1]), nothing); v !== nothing) && return v
        return data[:id]
    end
    s in (:_data, :_cache) && return getfield(m, s)
    T = typeof(m)
    if any(f -> attname(f) === s, all_fields(T))
        d = descriptor_for(T, s)
        d === nothing || return descriptor_get(d, m)      # (a deferred field with a descriptor, #593)
        haskey(data, s) || deferred_fetch!(m, s)          # (a deferred field: the fetch mode decides)
        v = field_data(m, s)
        v isa FieldFile && bind_file!(v, m)
        return v
    end
    f = findfield(modelmeta(T), s)
    if f !== nothing && f.kind === :fk
        id = field_data(m, attname(f))
        cache = (getfield(m, :_cache)::Dict{Symbol,Any})
        if id === nothing
            # an unsaved object assigned (child.parent = p, p not saved yet): that object, as Django's descriptor gives it
            c = get(cache, s, nothing)
            c isa Model && (getfield(c, :_data)::Dict{Symbol,Any})[:id] === nothing && return c
            note_eager_use(T, s)          # (a select_related on a NULL key was still read, #262)
            return nothing
        end
        if historic_fk(f)                                # (from an object as it was: the related one as it was then)
            r = historic_forward(m, f, id)
            r === NOTFOUND || return r
        end
        c = get(cache, s, nothing)
        (c !== nothing && target_value(f, c) == id) && (note_eager_use(T, s); return c)
        check_fetch!(m, s)
        sib = get(cache, :__siblings, nothing)
        if sib !== nothing                               # FETCH_PEERS (AUTO_PREFETCH): load it for the whole queryset at once
            auto_prefetch!(sib, f, s, instance_db(m))
            c = get(cache, s, nothing)
            c === nothing || return c
        end
        note_lazy_load(T, s, :fk, m)
        obj = with_db(() -> get(base_objects(related_model(f)); (target_name(f) => id,)...), instance_db(m))
        inherit_fetch_mode!(obj, m)
        cache[s] = obj
        f.one_to_one && ((getfield(obj, :_cache)::Dict{Symbol,Any})[reverse_name(f)] = PrefetchedList(Any[m]))   # (r.place.restaurant: no query)
        return obj
    end
    cache = (getfield(m, :_cache)::Dict{Symbol,Any})
    pre = get(cache, s, NOTFOUND)
    g = find_generic(generic_fks(T), s)
    g === nothing || return get_generic(m, g)
    g = find_generic(foreign_objects(T), s)
    g === nothing || return get_fobj(m, g)
    r = find_reverse_fobj(T, s)
    if r !== nothing
        qs = with_fetch_mode(fobj_queryset(m, r[2], r[3]), m)
        return pre isa PrefetchedList ? chain(qs; cache = pre.items) : qs
    end
    g = find_generic(generic_relations(T), s)
    if g !== nothing
        h = related_manager_hook(g)          # (a package's manager: JuangoCMS's ClusterTaggableManager)
        # (an unsaved object's: no queryset, the package's manager doesn't query for it)
        h === nothing || data[:id] !== nothing || return h(m, s, nothing)
        qs = with_fetch_mode(generic_queryset(m, g), m)
        qs = pre isa PrefetchedList ? chain(qs; cache = pre.items, owner = qs.owner) : qs
        return h === nothing ? qs : h(m, s, qs)
    end
    mm = find_m2m(T, string(s))
    if mm !== nothing
        qs = with_fetch_mode(m2m_queryset(m, mm[2], mm[3], s), m)
        h = mm[3] ? related_manager_hook(mm[2]) : nothing
        pre isa PrefetchedList && (note_eager_use(T, s); qs = chain(qs; cache = pre.items, owner = qs.owner); return h === nothing ? qs : h(m, s, qs))
        h === nothing || return h(m, s, qs)          # (the package's manager: a query only if it runs one)
        note_lazy_load(T, s, :reverse, m)
        return qs
    end
    for (rn, M, rf) in reverse_relations(T)
        rn === s || continue
        if historic_fk(rf)                               # (a HistoricForeignKey's reverse side from an object as it was)
            r = historic_reverse(m, rf, M)
            r === NOTFOUND || return r
        end
        # an unsaved object's related manager can't be queried, as Django's (4.1+) (#274); a key whose (to_field)
        # value is still NULL has no related rows; add! asks for a value
        base = !rf.one_to_one && getproperty(m, :pk) === nothing ?
                   filter(objects(M), Q(:AND, Any[UnsavedRelation("'$(nameof(T))' instance needs to have a primary key value before this relationship can be used.")], false)) :
               target_value(rf, m) === nothing ? none(M) : filter(objects(M), Q(attname(rf) => target_value(rf, m)))
        qs = chain(base; db = instance_db(m),
                   owner = rf.one_to_one ? nothing : ReverseFKOwner(rf, M, m, rn),
                   known = target_value(rf, m) === nothing ? nothing : Dict{Symbol,Dict{Any,Any}}(rf.name => Dict{Any,Any}(target_value(rf, m) => m)),
                   fetch_mode = get(getfield(m, :_cache)::Dict{Symbol,Any}, :__fetch_mode, nothing))
        if rf.one_to_one
            pre isa PrefetchedList && (note_eager_use(T, s); return isempty(pre.items) ? nothing : pre.items[1])
            check_fetch!(m, s)
            sib = peers_of(m)
            if sib !== nothing && length(sib) > 1 && target_value(rf, m) !== nothing     # FETCH_PEERS: every peer's at once
                reverse_one_peers!(sib, T, s, M, rf, instance_db(m))
                pre = get(getfield(m, :_cache)::Dict{Symbol,Any}, s, NOTFOUND)
                pre isa PrefetchedList && return isempty(pre.items) ? nothing : pre.items[1]
            end
            note_lazy_load(T, s, :fk, m)
            r = first(qs)
            # remembered either way (a missing one too: no second query), and the other side points back
            (getfield(m, :_cache)::Dict{Symbol,Any})[s] = PrefetchedList(r === nothing ? Any[] : Any[r])
            r === nothing || ((getfield(r, :_cache)::Dict{Symbol,Any})[rf.name] = m)
            return r
        end
        h = related_manager_hook(rf)
        pre isa PrefetchedList && (note_eager_use(T, s); qs = chain(qs; cache = pre.items, owner = qs.owner); return h === nothing ? qs : h(m, s, qs))
        h === nothing || return h(m, s, qs)          # (the package's manager: a query only if it runs one)
        note_lazy_load(T, s, :reverse, m)
        return qs
    end
    for C in child_models(T)
        child_accessor(C) === s || continue
        # prefetch_related(:child) or select_related(:child): the child, or nothing
        pre isa PrefetchedList && return isempty(pre.items) ? nothing : pre.items[1]
        pre === NOTFOUND || return pre
        c = first(filter(base_objects(C); id = data[:id]))
        inherit_fetch_mode!(c, m)
        # the parent's loaded relations go with it (grand_parent.parent.place: no query), as Django
        if c !== nothing
            ccache = getfield(c, :_cache)::Dict{Symbol,Any}
            for (k, v) in getfield(m, :_cache)::Dict{Symbol,Any}
                (startswith(string(k), "__") || haskey(ccache, k) || mti_child(T, k) !== nothing) && continue
                ccache[k] = v
            end
        end
        return c
    end
    if table_parent(T) !== nothing && s === parent_accessor(T)
        pre === NOTFOUND || return pre
        p = get(base_objects(table_parent(T)); id = data[:id])
        inherit_fetch_mode!(p, m)
        return p
    end
    pre === NOTFOUND || return pre isa PrefetchedList ? (note_eager_use(T, s); pre.items) : pre    # Prefetch(...; to_attr)
    x = extra_value(m, s)
    x === NOTFOUND || return x                                             # instance_cache(obj)
    df = display_field(T, s)
    df === nothing || return get_display(m, df.name)                     # obj.get_status_display
    nb = adjacent_field(T, s)
    nb === nothing || return adjacent_by(m, nb[1], nb[2])                  # obj.get_next_by_created
    r = tattr(m, Val(s))
    r === NOTFOUND || return r
    rg = find_reverse_generic(T, s)          # link.targets (a GenericRelation's related_query_name): its owners
    rg === nothing || return filter(objects(rg[1]), Q(rg[2].name => m))
    throw(ArgumentError("$(T) has no attribute '$s'"))
end

# The database an unsaved object takes when related to `v`: the routers' write database told `v` (Django's
# instance hint), else `v`'s.
Base.@nospecializeinfer hinted_write_db(@nospecialize(m::Model), @nospecialize(v::Model)) =
    isempty(routers()) ? instance_db(v) : route_write(typeof(m); instance = v)

Base.@nospecializeinfer router_prevents(@nospecialize(v::Model)) =
    ArgumentError("Cannot assign \"<$(nameof(typeof(v))): $(string(v))>\": the current database router prevents this relation.")

# obj.author = x stores x's key through the descriptor of author_id, if it has one (as Django's, #593)
Base.@nospecializeinfer function store_key!(@nospecialize(m::Model), f::Field, @nospecialize(x))
    d = descriptor_for(typeof(m), attname(f))
    d === nothing ? ((getfield(m, :_data)::Dict{Symbol,Any})[attname(f)] = x) : descriptor_set!(d, m, x)
    nothing
end
# A concrete field's attribute set as setproperty! sets it (its last steps, for that case): the default descriptor's set
Base.@nospecializeinfer function assign_field!(@nospecialize(m::Model), f::Field, @nospecialize(v))
    data = (getfield(m, :_data)::Dict{Symbol,Any})
    s = attname(f)
    if f.kind in FILE_KINDS && (v === nothing || v isa AbstractString)       # (cleared, or a stored file's name)
        data[s] = v === nothing ? empty_file(f) : file_from_db(f, v)
        return nothing
    end
    if f.kind === :fk                                    # (a cached related object for another key is dropped)
        cache = (getfield(m, :_cache)::Dict{Symbol,Any})
        c = get(cache, f.name, nothing)
        (c isa Model && (v === nothing || target_value(f, c) != v)) && delete!(cache, f.name)
    end
    data[s] = coerce_value(f, v)
    nothing
end

Base.@nospecializeinfer function Base.setproperty!(@nospecialize(m::Model), s::Symbol, @nospecialize(v))
    if ANY_DESCRIPTORS[]                                 # a field's descriptor_class (#593)
        # (obj.pk = v: the key field's, as Django's _set_pk_val, #595)
        a = s === :pk && !multi_pk(typeof(m)) ? (natural_pk(typeof(m)) ? attname(pk_fields(typeof(m))[1]) : :id) : s
        d = get(descriptor_table(typeof(m)), a, nothing)
        d === nothing || (descriptor_set!(d, m, v); return v)
    end
    data = (getfield(m, :_data)::Dict{Symbol,Any})
    # (pk = ... on a model with a natural primary key sets that field, as Django; a composite key, its fields)
    s === :pk && multi_pk(typeof(m)) && return set_composite_pk!(m, v)
    s === :pk && (s = natural_pk(typeof(m)) ? pk_fields(typeof(m))[1].name : :id)
    g = find_generic(generic_fks(typeof(m)), s)
    g === nothing || return set_generic!(m, g, v)
    g = find_generic(foreign_objects(typeof(m)), s)
    g === nothing || return set_fobj!(m, g, v)
    f = findfield(modelmeta(typeof(m)), s)
    if f !== nothing && f.kind === :fk && s === f.name
        if v === nothing
            store_key!(m, f, nothing)
            delete!((getfield(m, :_cache)::Dict{Symbol,Any}), s)
        elseif v isa Model
            check_related_assignment(f, typeof(m), v)
            # an object of another database: refused here, as Django's descriptor does (unless a router allows it);
            # an unsaved object without one takes the related object's (Django's db_for_write instance hint). A router's
            # allow_relation = false refuses any pair, unsaved objects and one database's too, as Django's.
            if instance_db(m) === nothing && getfield(m, :_data)[:id] === nothing && !is_composite(typeof(m))
                instance_db(v) === nothing || db_pinned() || set_instance_db!(m, hinted_write_db(m, v))
                isempty(routers()) || ask_routers(allow_relation, v, m) !== false || throw(router_prevents(v))
            else
                let a = something(instance_db(m), "default"), b = something(instance_db(v), "default")
                    ok = isempty(routers()) ? nothing : ask_routers(allow_relation, v, m)
                    ok === true || (ok === nothing && a == b) || throw(router_prevents(v))
                end
            end
            f.one_to_one && ((getfield(v, :_cache)::Dict{Symbol,Any})[reverse_name(f)] = PrefetchedList(Any[m]))
            # an unsaved object's key isn't known yet (a to_field may hold a value it will change): taken at save
            store_key!(m, f, (getfield(v, :_data)::Dict{Symbol,Any})[:id] === nothing ? nothing : target_value(f, v))
            (getfield(m, :_cache)::Dict{Symbol,Any})[s] = v
        else
            store_key!(m, f, v)
        end
        return v
    end
    # obj.image = nothing (or "") clears it: an empty FieldFile, as Django's descriptor; a name is a stored file (#250)
    if f !== nothing && f.kind in FILE_KINDS && s === f.name && (v === nothing || v isa AbstractString)
        data[attname(f)] = v === nothing ? empty_file(f) : file_from_db(f, v)
        return v
    end
    if f === nothing && s !== :id && (v isa Model || v === nothing)
        # place.restaurant = r: the reverse side of a one-to-one points r's key at place (not saved), as Django;
        # = nothing clears the key of the one it had (if loaded), which the caller then saves
        for (rn, R, rf) in reverse_relations(typeof(m))
            (rn === s && rf.one_to_one) || continue
            cache = (getfield(m, :_cache)::Dict{Symbol,Any})
            if v === nothing
                old = get(cache, s, nothing)
                old isa PrefetchedList && !isempty(old.items) && setproperty!(old.items[1], rf.name, nothing)
                cache[s] = PrefetchedList(Any[])
            else
                in_lineage(R, typeof(v)) ||
                    throw(ArgumentError("cannot assign $(repr(v)): \"$(nameof(typeof(m))).$s\" must be a \"$(nameof(R))\" instance"))
                # an unsaved object without a database takes the other's (Django's instance hint), then the link is
                # checked as a forward assignment
                if instance_db(m) === nothing && getfield(m, :_data)[:id] === nothing && instance_db(v) !== nothing && !db_pinned()
                    set_instance_db!(m, hinted_write_db(m, v))
                end
                setproperty!(v, rf.name, m)
                cache[s] = PrefetchedList(Any[v])
            end
            return v
        end
    end
    if f === nothing && s !== :id
        h = related_assign_hook(typeof(m), s)            # a package's relation setter (JuangoCMS: band.members = [...])
        h === nothing || (h(m, s, v); return v)
        # (tattr! past inference: a project's own methods would throw away the callers' compiled code, #321)
        Base.inferencebarrier(tattr!)(m, Val(s), v) === NOTFOUND && throw(ArgumentError(
            "$(typeof(m)) has no field '$s' (for a value that isn't saved use Juango.instance_cache(obj)[:$s] = v; " *
            "for a computed attribute define Juango.tattr!(::$(nameof(typeof(m))), ::Val{:$s}, v))"))
        return v
    end
    f !== nothing && f.kind === :m2m &&
        throw(ArgumentError("direct assignment to the many-to-many set '$s' is prohibited: use set!(obj.$s, ...) instead"))
    # parent.bestchild_id = x: a cached bestchild for another key is dropped (as Django), so it isn't saved back
    if f !== nothing && f.kind === :fk && s === attname(f)
        cache = (getfield(m, :_cache)::Dict{Symbol,Any})
        c = get(cache, f.name, nothing)
        (c isa Model && (v === nothing || target_value(f, c) != v)) && delete!(cache, f.name)
    end
    data[s] = f === nothing ? v : coerce_value(f, v)
end

coerce_value(f::Field, v) = extension_kind(f.kind) ? kind_coerce(Val(f.kind), f, v) : v
coerce_value(f::Field, v::SafeString) = extension_kind(f.kind) ? kind_coerce(Val(f.kind), f, v) : v.s

# `{{ obj.field }}`: a model's fields are a Dict lookup (relations and the rest go the long way, through getattr_other)
Base.@nospecializeinfer function getattr(@nospecialize(obj::Model), part::AbstractString, sym::Symbol, @nospecialize(val), idx::Int)
    v = get((getfield(obj, :_data)::Dict{Symbol,Any}), sym, NOTFOUND)
    v === NOTFOUND || return ANY_DESCRIPTORS[] ? described_get(obj, sym, v) : v      # (a field's descriptor, #593)
    v = extra_value(obj, sym)
    v === NOTFOUND ? getattr_other(obj, part, sym, val, idx) : v
end

# The same for every instance of a model, so worked out once per model (with the relations).
Base.@nospecializeinfer Base.propertynames(@nospecialize(m::Model), private::Bool = false) = propertynames_of(typeof(m))
# `{{ obj.attr }}` asks this for each lookup that isn't a field
Base.@nospecializeinfer Base.hasproperty(@nospecialize(m::Model), s::Symbol) =
    s in (cached_relations(property_set, :propertyset, typeof(m))::Set{Symbol}) || extra_value(m, s) !== NOTFOUND ||
    haskey((getfield(m, :_data)::Dict{Symbol,Any}), s)          # an annotation or extra() value the row has (#190)
Base.@nospecializeinfer propertynames_of(@nospecialize(T)) = cached_relations(compute_propertynames, :propertynames, T)
Base.@nospecializeinfer compute_propertynames(@nospecialize(T)) = Tuple(property_list(T))
Base.@nospecializeinfer property_set(@nospecialize(T)) = Set{Symbol}(property_list(T))
Base.@nospecializeinfer function property_list(@nospecialize(T))
    names = Symbol[:id, :pk]
    for f in all_fields(T)
        push!(names, attname(f))
        f.kind === :fk && push!(names, f.name)
        f.choices === nothing || push!(names, Symbol("get_", f.name, "_display"))
        f.kind in (:date, :datetime) && !f.null && push!(names, Symbol("get_next_by_", f.name), Symbol("get_previous_by_", f.name))
    end
    append!(names, [r[1] for r in reverse_relations(T) if !startswith(string(r[1]), "+")])
    append!(names, first.(m2m_relations(T)))
    append!(names, child_accessor.(child_models(T)))
    append!(names, [g.name for g in vcat(generic_fks(T), generic_relations(T), foreign_objects(T))])
    append!(names, first.(reverse_foreign_objects(T)))
    table_parent(T) === nothing || push!(names, parent_accessor(T))
    names
end

# (a proxy and its concrete model are equal for the same key, as Django; a multi-table parent and child aren't; an
# object without a key, or a composite key with a part missing, equals only itself)
Base.@nospecializeinfer function Base.:(==)(@nospecialize(a::Model), @nospecialize(b::Model))
    a === b && return true
    concrete_model(typeof(a)) === concrete_model(typeof(b)) || return false
    k = set_pk(a)
    k !== nothing && k == set_pk(b)
end
"""
    copy(obj)

Another instance with the same field values (Django's `copy.copy(instance)`): its loaded related
objects aren't shared, so pointing the copy's key elsewhere leaves the original alone.
"""
Base.@nospecializeinfer function Base.copy(@nospecialize(m::Model))
    typeof(m)(copy(getfield(m, :_data)::Dict{Symbol,Any}), Dict{Symbol,Any}(), getfield(m, :_db))
end
Base.@nospecializeinfer Base.hash(@nospecialize(m::Model), h::UInt) = (k = set_pk(m); k === nothing ? objectid(m) ⊻ h : hash((concrete_model(typeof(m)), k), h))
"""
A model's text: the nearest ancestor's own `show` for a proxy or a multi-table child (Django's subclass inherits
`__str__`: #294), shown on an instance of that model made from the object's values; else "Name object (id)".
"""
function Base.show(io::IO, m::Model)
    a = show_ancestor(m)
    a === nothing ? print(io, nameof(typeof(m)), " object (", something(m.id, "unsaved"), ")") : show(io, a)
end
const GENERIC_MODEL_SHOW = Tuple{typeof(show),IO,Model}
"An instance of the nearest proxied or table-parent model with a `show` of its own, from `m`'s values; or `nothing`."
Base.@nospecializeinfer function show_ancestor(@nospecialize(m::Model))
    T = typeof(m)
    P = concrete_model(T) === T ? table_parent(T) : concrete_model(T)
    while P !== nothing
        if which(show, Tuple{IO,P}).sig !== GENERIC_MODEL_SHOW
            d = getfield(m, :_data)::Dict{Symbol,Any}
            keep = Set{Symbol}(attname(f) for f in all_fields(P))
            push!(keep, :id)
            return P(Dict{Symbol,Any}(k => v for (k, v) in d if k in keep), Dict{Symbol,Any}())
        end
        P = table_parent(P)
    end
    nothing
end
function Base.show(io::IO, ::MIME"text/plain", m::Model)
    print(io, "<", nameof(typeof(m)), ": ")
    show(io, m)
    print(io, ">")
end

"""
    get_absolute_url(obj)

Override for your models to give them a canonical URL (used by generic views and
the admin's "View on site" link). Available in templates as `obj.get_absolute_url`.
"""
get_absolute_url(::Model) = nothing

"""
    absolute_url(obj)

`obj`'s URL: `settings.ABSOLUTE_URL_OVERRIDES["app.model"](obj)` when that's set for its model (the label in
lowercase, as Django's), else its `get_absolute_url` (`nothing` without one). What Juango's own code calls.
"""
function absolute_url(@nospecialize(x))
    if x isa Model
        ov = get(settings, :ABSOLUTE_URL_OVERRIDES, nothing)
        if ov !== nothing && !isempty(ov)
            f = get(ov, lowercase(model_label(typeof(x))), nothing)
            f === nothing || return f(x)
        end
    end
    applicable(get_absolute_url, x) ? get_absolute_url(x) : nothing
end
"`(field, next)` for `get_next_by_<field>` / `get_previous_by_<field>` on a non-null date field."
Base.@nospecializeinfer function adjacent_field(@nospecialize(T), s::Symbol)
    str = string(s)
    for (pre, next) in (("get_next_by_", true), ("get_previous_by_", false))
        startswith(str, pre) || continue
        f = findfield(modelmeta(T), Symbol(str[length(pre)+1:end]))
        f !== nothing && f.kind in (:date, :datetime) && !f.null && return (f.name, next)
    end
    nothing
end

"The field behind `get_<name>_display`, when it has choices."
Base.@nospecializeinfer function display_field(@nospecialize(T), s::Symbol)
    str = string(s)
    (startswith(str, "get_") && endswith(str, "_display")) || return nothing
    f = findfield(modelmeta(T), Symbol(chop(str; head = 4, tail = 8)))
    f !== nothing && f.choices !== nothing ? f : nothing
end

"""
    get_display(obj, :field)

The label of the field's current value (Django's `obj.get_FOO_display()`), or the value itself
when it isn't one of the choices. Also `obj.get_status_display`, in Julia and in templates.
"""
Base.@nospecializeinfer function get_display(@nospecialize(m::Model), name::Symbol)
    f = findfield(modelmeta(typeof(m)), name)
    f === nothing && throw(ArgumentError("$(typeof(m)) has no field '$name'"))
    v = getproperty(m, attname(f))
    v === nothing && return nothing
    r = choice_label(field_choices(f), v)
    # a list that isn't a choice is shown as text (Django's force_str keeps only numbers and such as they are)
    r === v && v isa Union{AbstractVector,Tuple} ? string(v) : r
end

Base.@nospecializeinfer function tattr(@nospecialize(m::Model), ::Val{:get_absolute_url})
    u = absolute_url(m)
    u === nothing ? NOTFOUND : u
end
Base.@nospecializeinfer tattr(@nospecialize(m::Model), ::Val{:verbose_name}) = modelmeta(typeof(m)).verbose_name
# Computed attributes through the model's ancestry: `tattr(::Type{P}, obj, ::Val{name})` of each parent model (multi-table
# or proxy) and the model itself, nearest first. A multi-table child or a proxy isn't a Julia subtype of its parent, so a
# parent's `tattr(p::P, ...)` doesn't reach it; this does (JuangoCMS's page.url for every page type).
Base.@nospecializeinfer function tattr(@nospecialize(m::Model), @nospecialize(v::Val))
    T = typeof(m)
    while T !== nothing
        r = tattr(T, m, v)
        r === NOTFOUND || return r
        T = modelmeta(T).parent
    end
    NOTFOUND
end
Base.@nospecializeinfer tattr(@nospecialize(m::Model), ::Val{:pk_string}) = pk_string(m)
