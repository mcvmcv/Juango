# ClusterForm: a ModelForm with a formset for each of its model's child relations, children kept in memory until the
# parent is saved (django-modelcluster's forms.py) --------------------------------------------------------------------
#
#     BandForm = clusterform_factory(Band; fields = [:name], formsets = [:members, :albums])
#     form = BandForm(req.POST; instance = band)        # form.formsets["members"]: a ChildFormSet (prefix "members")
#     if is_valid(form)                                 # the band's fields and every formset (nested ones too)
#         save!(form)                                   # the band and its members and albums; commit = false keeps
#     end                                               # the children in memory on the band (a page revision's way)
#
#     # options for each formset, nested formsets for nested clusters:
#     clusterform_factory(Band; fields = [:name],
#                         formsets = Dict(:members => Dict(), :albums => Dict(:fields => [:name], :formsets => [:songs])))
#
# A row of a child formset is itself a ClusterForm (`cfs.forms[1].formsets["songs"]`) with a hidden `id`; a model with
# a `sort_order_field` (Orderable) gets an ORDER field and its rows' order written into `sort_order` on save.

"""
What `clusterform_factory` makes (modelcluster's ClusterForm subclass): `F(data = nothing; files, instance, prefix,
initial, label_suffix, ...)` makes a `ClusterForm`. `F.formsets` lists its formsets' classes by name.
"""
struct ClusterFormClass
    model::Any                   # the model (nothing for a base class, given as `form =` to a factory)
    options::Dict{Symbol,Any}    # the ModelForm's options: fields, exclude, widgets, labels, formfield_callback, ...
    formsets::Vector{Pair{String,Any}}     # formset name => ChildFormSetClass
    formset_rules::Dict{Symbol,Any}        # :formsets, :exclude_formsets (what a subclass for another model applies)
    base::Any                    # the class it was made from (`form =`), or nothing
    name::String
end
Base.show(io::IO, c::ClusterFormClass) = print(io, "<ClusterFormClass ", c.name, ">")

"""
A ModelForm with its child formsets (modelcluster's ClusterForm): `cf.form` is the ModelForm (a `Form`), `cf.formsets`
the `ChildFormSet`s by name (in the model's order of relations), `cf.instance` the object, `cf.class` its
`ClusterFormClass`. `is_valid`, `save!`, `save_m2m!`, `has_changed`, `is_multipart`, `form_media`, `as_p` (and
`as_div`, `as_table`, `as_ul`), `cf[name]` and templates' `{{ form.x }}` take the formsets into account.
"""
mutable struct ClusterForm
    form::Form
    formsets::ODict{String,Any}
    class::ClusterFormClass
    instance::Any
    m2m_pending::Bool            # save!(cf; commit = false): standard many-to-many fields left for save_m2m!(cf)
end
Base.show(io::IO, cf::ClusterForm) = print(io, "<ClusterForm ", cf.class.name, " ", cf.form, ">")
"Whether the form was made by `cls` or a class made from it (Python's `isinstance(form, AlbumForm)`)."
function cluster_form_isa(cf::ClusterForm, cls::ClusterFormClass)
    c = cf.class
    while c !== nothing
        c === cls && return true
        c = c.base
    end
    false
end

"""
What `childformset_factory` and `transientmodelformset_factory` make: `C(data = nothing; instance, queryset, prefix,
files, form_kwargs)` makes a `ChildFormSet`.
"""
struct ChildFormSetClass
    parent_model::Any            # nothing for a transient formset
    model::Type
    fk::Union{Nothing,Juango.Field}
    rel_name::Union{Nothing,Symbol}
    form::ClusterFormClass       # the rows' class
    extra::Int
    can_delete::Bool
    can_order::Bool
    max_num::Union{Nothing,Int}
    validate_max::Bool
    min_num::Int
    validate_min::Bool
    inherit_kwargs::Vector{Symbol}
    absolute_max::Union{Nothing,Int}
end
Base.show(io::IO, c::ChildFormSetClass) = print(io, "<ChildFormSetClass ", nameof(c.model), c.rel_name === nothing ? "" : " ($(c.rel_name))", ">")

"""
A formset of a parent's child objects, or of objects not necessarily saved (modelcluster's BaseChildFormSet and
BaseTransientModelFormSet). `cfs.forms` are its rows, `ClusterForm`s (made with it); `cfs.formset` the `FormSet` behind it (its
management form, counts and errors); `cfs.instance` the parent. `save!(cfs; commit = false)` puts the rows' objects in
the parent's relation in memory; `commit = true` writes them.
"""
mutable struct ChildFormSet
    class::ChildFormSetClass
    instance::Any
    instances::Vector{Any}       # the objects behind the initial forms
    files::Any
    rows::Dict{String,ClusterForm}
    new_objects::Vector{Any}
    changed_objects::Vector{Any}
    deleted_objects::Vector{Any}
    saved_forms::Vector{ClusterForm}
    formset::FormSet             # (set once the rows' maker can refer to it)
    forms::Vector{ClusterForm}   # the rows (made with the formset)
    ChildFormSet(c, inst, objs, files) = new(c, inst, objs, files, Dict{String,ClusterForm}(), Any[], Any[], Any[], ClusterForm[])
end
Base.show(io::IO, cfs::ChildFormSet) = print(io, "<ChildFormSet ", cfs.class, " ", cfs.formset, ">")

# --- factories --------------------------------------------------------------------------------------------------

const CLUSTER_FORM_OPTION_KEYS = (:fields, :exclude, :widgets, :labels, :help_texts, :field_classes, :formfield_callback,
                                  :extra_fields, :error_messages, :localized_fields, :clean, :media, :auto_id, :label_suffix)

cluster_names(x) = x === nothing ? nothing : x isa AbstractDict ? Symbol[Symbol(k) for k in keys(x)] : Symbol[Symbol(n) for n in x]
function cluster_formset_options(x, name::Symbol)
    x isa AbstractDict || return Dict{Symbol,Any}()
    for (k, v) in x
        Symbol(k) === name || continue
        v isa AbstractDict || return Dict{Symbol,Any}()          # ([] in modelcluster: no options)
        return Dict{Symbol,Any}(Symbol(a) => b for (a, b) in v)
    end
    Dict{Symbol,Any}()
end

"""
    clusterform_factory(Model; form = nothing, fields, exclude, widgets, formsets = nothing, exclude_formsets = nothing,
                        formfield_callback = nothing, labels, help_texts, ...) -> ClusterFormClass

A ClusterForm class for the model (modelcluster's `clusterform_factory`, and a ClusterForm subclass's Meta). The
ModelForm options are a ModelForm's (`widgets` may hold a dict per formset name, for its rows' widgets). Formsets:

- `formsets`: the child relations that get one, a list of names, or a dict of name => options for that formset
  (`fields`, `exclude`, `widgets`, `extra` (3), `min_num`, `max_num`, `validate_min`, `validate_max`, `can_delete`
  (true), `can_order`, `form` (a ClusterFormClass to make its rows from), `formsets` and `exclude_formsets` (the rows'
  own formsets), `inherit_kwargs` (keywords of the ClusterForm passed on to its rows, e.g. `[:label_suffix]`) and
  `formset_name` (the name, and prefix, it goes by, if not the relation's));
- `exclude_formsets`: every child relation but these;
- neither: no formsets at all (as modelcluster).

`form` is a class to start from: its options apply where these don't give others.
"""
function clusterform_factory(@nospecialize(T); form = nothing, formsets = nothing, exclude_formsets = nothing, kw...)
    base = form
    opts = base === nothing ? Dict{Symbol,Any}() : copy(base.options)
    for (k, v) in kw
        opts[k] = v
    end
    rules = base === nothing ? Dict{Symbol,Any}() : copy(base.formset_rules)
    formsets === nothing || (rules[:formsets] = formsets)
    exclude_formsets === nothing || (rules[:exclude_formsets] = exclude_formsets)
    fsets = Pair{String,Any}[]
    if T !== nothing
        # (widgets for a formset's rows: a dict under the relation's name)
        widgets = get(opts, :widgets, nothing)
        child_widgets = Dict{Symbol,Any}()
        if widgets isa AbstractDict
            own = Dict{Symbol,Any}()
            rels = Set(r.name for r in child_relations(T))
            for (k, v) in widgets
                Symbol(k) in rels && v isa AbstractDict ? (child_widgets[Symbol(k)] = v) : (own[Symbol(k)] = v)
            end
            opts[:widgets] = own
        end
        fs_rule, ex_rule = get(rules, :formsets, nothing), get(rules, :exclude_formsets, nothing)
        names, ex = cluster_names(fs_rule), cluster_names(ex_rule)
        for rel in child_relations(T)
            if ex !== nothing && rel.name in ex
                continue
            elseif names !== nothing && !(rel.name in names)
                continue
            elseif names === nothing && ex === nothing
                continue
            end
            o = Dict{Symbol,Any}(:extra => 3, :formfield_callback => get(opts, :formfield_callback, nothing),
                                 :fk_name => rel.field.name, :widgets => get(child_widgets, rel.name, nothing),
                                 :formset_name => string(rel.name))
            merge!(o, cluster_formset_options(fs_rule, rel.name))
            fname = string(pop!(o, :formset_name))
            push!(fsets, fname => childformset_factory(T, rel.model; o...))
        end
    end
    name = T === nothing ? "ClusterForm" : string(nameof(T)) * "Form"
    ClusterFormClass(T, opts, fsets, rules, base, name)
end

"""
    childformset_factory(Parent, Child; form = nothing, fk_name = nothing, fields, exclude, extra = 3, can_order = false,
                         can_delete = true, max_num, validate_max, min_num, validate_min, formfield_callback, widgets,
                         inherit_kwargs, formsets, exclude_formsets) -> ChildFormSetClass

A formset class of the parent's children through their ParentalKey (`fk_name` when there's more than one) (modelcluster's
`childformset_factory`): its rows are ClusterForms (of `form`, a ClusterFormClass, when given; with their own
`formsets` when given), its default prefix "form". A child model with a `sort_order_field` (Orderable) always has
an ORDER field; a unique key allows one child.
"""
function childformset_factory(@nospecialize(P::Type), @nospecialize(T::Type); form = nothing, fk_name = nothing, fields = nothing,
                              exclude = nothing, extra::Integer = 3, can_order::Bool = false, can_delete::Bool = true,
                              max_num = nothing, validate_max::Bool = false, formfield_callback = nothing, widgets = nothing,
                              min_num = nothing, validate_min::Bool = false, inherit_kwargs = nothing, formsets = nothing,
                              exclude_formsets = nothing, absolute_max = nothing, kw...)
    fks = [f for f in all_fields(T) if f.kind === :fk && Juango.in_lineage(P, Juango.related_model(f)) &&
                                       (fk_name === nothing || f.name === Symbol(fk_name))]
    isempty(fks) && throw(ArgumentError("'$(Juango.model_label(T))' has no ForeignKey to '$(Juango.model_label(P))'."))
    length(fks) > 1 && throw(ArgumentError("'$(Juango.model_label(T))' has more than one ForeignKey to '$(Juango.model_label(P))'. You must specify a 'fk_name' attribute."))
    fk = only(fks)
    if fk.unique || fk.one_to_one
        max_num, validate_max = 1, true
    end
    ex = Symbol[Symbol(x) for x in something(exclude, Symbol[])]
    push!(ex, fk.name)
    rowkw = Dict{Symbol,Any}(:exclude => ex)
    fields === nothing || (rowkw[:fields] = fields)
    formfield_callback === nothing || (rowkw[:formfield_callback] = formfield_callback)
    widgets === nothing || (rowkw[:widgets] = widgets)
    merge!(rowkw, Dict{Symbol,Any}(kw))
    row = clusterform_factory(T; form = form, formsets = formsets, exclude_formsets = exclude_formsets, rowkw...)
    rel = nothing
    for r in child_relations(P)
        r.field === fk && (rel = r.name)
    end
    rel === nothing && (rel = Juango.reverse_name(fk))
    ChildFormSetClass(P, T, fk, rel, row, extra, can_delete, can_order || sort_order_field(T) !== nothing, max_num, validate_max,
                      something(min_num, 0), validate_min, Symbol[Symbol(x) for x in something(inherit_kwargs, Symbol[])], absolute_max)
end

"""
    transientmodelformset_factory(Model; form = nothing, fields, exclude, extra = 1, can_delete = false, can_order = false,
                                  max_num, validate_max, min_num, validate_min, ...) -> ChildFormSetClass

A model formset whose objects needn't be saved (modelcluster's `transientmodelformset_factory`): `C(data; queryset =
objs)` takes objects in memory (a FakeQuerySet's, say); an initial row with an empty id is a new object.
`save!(cfs; commit = false)` gives the objects without saving them.
"""
function transientmodelformset_factory(@nospecialize(T::Type); form = nothing, extra::Integer = 1, can_delete::Bool = false,
                                       can_order::Bool = false, max_num = nothing, validate_max::Bool = false, min_num = nothing,
                                       validate_min::Bool = false, absolute_max = nothing, inherit_kwargs = nothing, kw...)
    row = clusterform_factory(T; form = form, kw...)
    ChildFormSetClass(nothing, T, nothing, nothing, row, extra, can_delete, can_order, max_num, validate_max, something(min_num, 0),
                      validate_min, Symbol[Symbol(x) for x in something(inherit_kwargs, Symbol[])], absolute_max)
end

# --- making the forms --------------------------------------------------------------------------------------------

# The TaggableManagers named in a ClusterForm's `fields` (taggit's TaggableManager.formfield): each a `TagField`, given
# to the ModelForm as an extra field where `fields` names it (its widget from `widgets`); with `fields = "__all__"`, every
# editable one `exclude` doesn't name, after the model's fields (as Django's fields_for_model). Returns the managers.
function cluster_tag_fields!(opts::Dict{Symbol,Any}, @nospecialize(T))
    names = get(opts, :fields, nothing)
    gs = if Juango.all_fields_option(names)
        ex = Set(Symbol(x) for x in something(get(opts, :exclude, nothing), Symbol[]))
        Juango.Field[g for g in taggable_managers(T) if g.editable && !(g.name in ex)]
    else
        Juango.Field[g for g in taggable_managers(T) if any(n -> Symbol(n) === g.name, names)]
    end
    isempty(gs) && return gs
    extras = Pair{Symbol,Any}[Symbol(k) => v for (k, v) in something(get(opts, :extra_fields, nothing), Pair{Symbol,Any}[])]
    widgets = get(opts, :widgets, nothing)
    cb = get(opts, :formfield_callback, nothing)
    for g in gs
        any(p -> p.first === g.name, extras) && continue
        tf = taggable_form_field(g)
        widgets isa AbstractDict && (w = get(widgets, g.name, nothing); w === nothing || (tf.widget = w))
        # (the form's formfield_callback has it too, as Django's fields_for_model: the editor's makes it an AdminTagField)
        cb === nothing || (tf = cb(tf); tf === nothing && continue)
        push!(extras, g.name => tf)
    end
    opts[:extra_fields] = extras
    gs
end

function (c::ClusterFormClass)(data = nothing; files = nothing, instance = nothing, prefix = "", initial = Dict{Symbol,Any}(), kw...)
    T = c.model
    T === nothing && throw(ArgumentError("$(c.name) has no model: give it one with clusterform_factory(Model; form = $(c.name))"))
    inst = instance === nothing ? T() : instance
    opts = copy(c.options)
    for (k, v) in kw
        opts[k] = v
    end
    tagfs = cluster_tag_fields!(opts, T)
    f = Juango.ModelForm(T; data = data, files = files, instance = inst, prefix = prefix, initial = initial, opts...)
    # (a TaggableManager's tags: those in memory for a ClusterTaggableManager, cluster/tags.jl)
    for g in tagfs
        haskey(initial, g.name) || (f.initial[g.name] = taggable_initial(inst, g))
    end
    # a ParentalManyToManyField's objects in memory (the ModelForm reads a saved object's only)
    for g in child_m2m_relations(T)
        any(x -> x.name === g.name, f.fields) || continue
        haskey(initial, g.name) && continue
        f.initial[g.name] = Any[o.pk for o in getproperty(inst, g.name)]
    end
    cf = ClusterForm(f, ODict{String,Any}(), c, inst, false)
    for (name, fsc) in c.formsets
        fk = Dict{Symbol,Any}()
        for k in fsc.inherit_kwargs
            v = get(opts, k, nothing)
            v === nothing || (fk[k] = v)
        end
        cf.formsets[name] = fsc(data; files = files, instance = inst, prefix = isempty(prefix) ? name : "$prefix-$name", form_kwargs = fk)
    end
    cf
end

function (c::ChildFormSetClass)(data = nothing; instance = nothing, queryset = nothing, prefix = "form", files = nothing,
                                form_kwargs = nothing, initial = [])
    T = c.model
    inst = c.parent_model === nothing ? nothing : instance === nothing ? c.parent_model() : instance
    objs = queryset !== nothing ? collect(Any, queryset) :
           inst !== nothing ? collect(Any, getproperty(inst, c.rel_name)) : collect(Any, objects(T))
    cfs = ChildFormSet(c, inst, objs, files)
    make = (d, p, init, _; kw...) -> cluster_row_form(cfs, d, p, kw)
    cfs.formset = Juango.new_formset(make; prefix = prefix, data = data, initial = [Dict{Symbol,Any}() for _ in objs],
                                     instances = Any[], extra = c.extra, min_num = c.min_num, max_num = c.max_num,
                                     validate_min = c.validate_min, validate_max = c.validate_max, can_delete = c.can_delete,
                                     can_order = c.can_order, clean = fs -> cluster_validate_unique!(cfs),
                                     name = string(nameof(T)) * "FormSet", form_kwargs = form_kwargs, absolute_max = c.absolute_max)
    cfs.forms = ClusterForm[cfs.rows[f.prefix] for f in Juango.build_forms!(cfs.formset)]
    cfs
end

# A row: its object (the initial forms': the one the submitted id names, a new one for an empty id), as a ClusterForm,
# with the object's key in a hidden `id` input.
function cluster_row_form(cfs::ChildFormSet, d, p::AbstractString, kw)
    c = cfs.class
    T = c.model
    fs = cfs.formset
    i = tryparse(Int, String(last(split(p, '-'))))
    obj = nothing
    if i !== nothing && i < Juango.initial_form_count(fs)
        if d !== nothing
            raw = get(d, "$p-id", nothing)
            raw isa AbstractVector && (raw = isempty(raw) ? nothing : first(raw))
            s = raw === nothing ? "" : strip(string(raw))
            if !isempty(s)
                id = Juango.parse_pk(T, s)
                j = id === nothing ? nothing : findfirst(o -> o.pk !== nothing && o.pk == id, cfs.instances)
                j === nothing || (obj = cfs.instances[j])
            end
        elseif i < length(cfs.instances)
            obj = cfs.instances[i+1]
        end
    end
    obj === nothing && (obj = T())
    cf = c.form(d; files = cfs.files, instance = obj, prefix = p, kw...)
    idf = Juango.CharField(max_length = nothing, required = false, widget = :hidden)
    idf.name = :id
    cf.form.initial[:id] = obj.pk === nothing ? "" : string(obj.pk)
    push!(cf.form.fields, idf)
    cfs.rows[p] = cf
    cf.form
end

"The rows of a child formset, as ClusterForms."
cluster_rows(cfs::ChildFormSet) = cfs.forms

# --- validation --------------------------------------------------------------------------------------------------

"The field sets a model's rows mustn't repeat (Django's `_get_unique_checks(include_meta_constraints=True)`)."
function cluster_unique_checks(@nospecialize(T::Type))
    out = Vector{Symbol}[]
    for M in unique!(Any[Juango.concrete_model(T); Juango.ancestors(T)])
        foreach(u -> push!(out, collect(Symbol, u)), modelmeta(M).unique_together)
        for c in Juango.model_constraints(M)
            c isa Juango.UniqueConstraint && c.condition === nothing && isempty(c.expressions) && !isempty(c.fields) &&
                push!(out, collect(Symbol, c.fields))
        end
    end
    Juango.natural_pk(T) || push!(out, [:id])
    for f in all_fields(T)
        (f.unique || f.primary_key) && push!(out, [f.name])
    end
    unique!(out)
end

# modelcluster's BaseChildFormSet.validate_unique: among the valid rows not being deleted, for the fields they have
function cluster_validate_unique!(cfs::ChildFormSet)
    fs = cfs.formset
    rows = [f for f in fs.forms if isempty(f.errors) && !Juango.marked_delete(fs, f)]
    errs = String[]
    for chk in cluster_unique_checks(cfs.class.model)
        seen = Set{Any}()
        for f in rows
            vals = Any[]
            for n in chk
                haskey(f.cleaned_data, n) || continue
                v = f.cleaned_data[n]
                push!(vals, v isa Model ? v.pk : v == "" && n === :id ? nothing : v)
            end
            (isempty(vals) || any(v -> v === nothing, vals)) && continue
            if vals in seen
                names = string.(chk)
                push!(errs, Juango.interpolate(length(names) == 1 ? Juango.gettext("Please correct the duplicate data for %(field)s.") :
                                               Juango.gettext("Please correct the duplicate data for %(field)s, which must be unique."),
                                               Dict("field" => Juango.text_list(names))))
                f.errors[:__all__] = [Juango.gettext("Please correct the duplicate values below.")]
                foreach(n -> delete!(f.cleaned_data, n), chk)
            end
            push!(seen, vals)
        end
    end
    foreach(m -> Juango.add_error!(fs, m), errs)
    nothing
end

"Whether the form and all its formsets (theirs too) are valid."
function Juango.is_valid(cf::ClusterForm)
    ok = is_valid(cf.form)
    for cfs in values(cf.formsets)
        ok = is_valid(cfs) & ok
    end
    ok
end
"Whether the formset and its rows (their own formsets too, but for rows being deleted) are valid."
function Juango.is_valid(cfs::ChildFormSet)
    fs = cfs.formset
    ok = is_valid(fs)
    fs.data === nothing && return false
    for f in fs.forms
        Juango.marked_delete(fs, f) && continue
        for sub in values(cfs.rows[f.prefix].formsets)
            ok = is_valid(sub) & ok
        end
    end
    ok
end

"Whether the form's data, or any of its formsets' rows', differs from its initial values (a saved row ticked for deletion too, as Django's DELETE in `changed_data`)."
function Juango.has_changed(cf::ClusterForm)
    for cfs in values(cf.formsets), r in cluster_rows(cfs)
        has_changed(r) && return true
        cluster_row_deleted(cfs, r) && return true
    end
    has_changed(cf.form)
end
cluster_row_deleted(cfs::ChildFormSet, r::ClusterForm) =
    cfs.formset.data !== nothing && r.instance.pk !== nothing && Juango.marked_delete(cfs.formset, r.form)
Juango.has_changed(cfs::ChildFormSet) = cfs.formset.data !== nothing && any(r -> has_changed(r) || cluster_row_deleted(cfs, r), cluster_rows(cfs))

# --- saving --------------------------------------------------------------------------------------------------------

cluster_m2m_value(@nospecialize(f::Juango.Field), v) =
    (vs = collect(Any, something(v, Any[])); isempty(vs) || vs[1] isa Model ? vs :
     collect(Any, filter(base_objects(Juango.related_model(f)); id__in = vs)))

# a ClusterForm's standard many-to-many fields (not ParentalManyToManyFields), once its object is saved
function cluster_save_standard_m2m!(cf::ClusterForm)
    obj = cf.instance
    T = typeof(obj)
    for g in modelmeta(Juango.concrete_model(T)).m2m
        is_parental_m2m(g) && continue
        any(x -> x.name === g.name, cf.form.fields) && haskey(cf.form.cleaned_data, g.name) || continue
        set!(getproperty(obj, g.name), cluster_m2m_value(g, cf.form.cleaned_data[g.name]))
    end
    for g in taggable_managers(T)                         # (a plain TaggableManager's tags, as taggit's save_form_data)
        is_cluster_tags(g) && continue
        any(x -> x.name === g.name, cf.form.fields) && haskey(cf.form.cleaned_data, g.name) || continue
        Juango.set_tags!(obj, cf.form.cleaned_data[g.name]; manager = g.name)
    end
    cf.m2m_pending = false
    obj
end

"""
    save!(cf::ClusterForm; commit = true) -> instance

Copy the form's data onto its object, its ParentalManyToManyFields' in memory, and save its formsets into the object's
relations in memory (modelcluster's ClusterForm.save). `commit = true` then saves the object (which writes its child
objects, theirs too) and its standard many-to-many fields; `commit = false` leaves all in memory (the object's
`save!` writes them later; `save_m2m!(cf)` its standard many-to-many fields).
"""
function Juango.save!(cf::ClusterForm; commit::Bool = true)
    inst = save!(cf.form; commit = false)
    cf.instance = inst
    for g in child_m2m_relations(typeof(inst))
        any(x -> x.name === g.name, cf.form.fields) && haskey(cf.form.cleaned_data, g.name) || continue
        set!(getproperty(inst, g.name)::DeferringRelatedManager, cluster_m2m_value(g, cf.form.cleaned_data[g.name]))
    end
    for g in cluster_tag_relations(typeof(inst))          # (a ClusterTaggableManager's tags: in memory)
        any(x -> x.name === g.name, cf.form.fields) && haskey(cf.form.cleaned_data, g.name) || continue
        set!(getproperty(inst, g.name)::ClusterTagManager, cf.form.cleaned_data[g.name])
    end
    for cfs in values(cf.formsets)
        cfs.instance = inst
        save!(cfs; commit = false)
    end
    if commit
        save!(inst)
        cluster_save_standard_m2m!(cf)
    else
        cf.m2m_pending = true
    end
    inst
end
"`save_m2m!(cf)`: after `save!(cf; commit = false)` and saving the object, its standard many-to-many fields."
Juango.save_m2m!(cf::ClusterForm) = cluster_save_standard_m2m!(cf)

"""
    save!(cfs::ChildFormSet; commit = true) -> Vector of the saved (new and changed) objects

modelcluster's BaseChildFormSet.save: the changed and new rows saved with `commit = false` (their own formsets too),
the order of the rows written into `sort_order` (for an ORDER field and an Orderable model), and the parent's
relation in memory updated: objects without an id dropped (the rows stand for them), the saved ones added, those
ticked for deletion removed. `commit = true` writes the relation. A transient formset just saves (and deletes) its
objects when committing. `cfs.new_objects`, `changed_objects` and `deleted_objects` list them.
"""
function Juango.save!(cfs::ChildFormSet; commit::Bool = true)
    fs = cfs.formset
    is_valid(cfs) || throw(ArgumentError("cannot save a formset with errors"))
    empty!(cfs.new_objects); empty!(cfs.changed_objects); empty!(cfs.deleted_objects); empty!(cfs.saved_forms)
    saved = Any[]
    n0 = Juango.initial_form_count(fs)
    for (i, f) in enumerate(fs.forms)
        cf = cfs.rows[f.prefix]
        if i - 1 < n0
            if Juango.marked_delete(fs, f)
                cf.instance.pk === nothing && continue    # (nothing to delete for an object not in the database)
                push!(cfs.deleted_objects, cf.instance)
            elseif has_changed(cf)
                obj = save!(cf; commit = false)
                push!(cfs.changed_objects, obj); push!(saved, obj); push!(cfs.saved_forms, cf)
            end
        else
            (has_changed(cf) && !Juango.marked_delete(fs, f)) || continue
            obj = save!(cf; commit = false)
            push!(cfs.new_objects, obj); push!(saved, obj); push!(cfs.saved_forms, cf)
        end
    end
    c = cfs.class
    if c.parent_model === nothing                          # a transient formset
        if commit
            atomic() do
                foreach(delete!, cfs.deleted_objects)
                for cf in cfs.saved_forms
                    save!(cf.instance)
                    cluster_save_standard_m2m!(cf)
                end
            end
        end
        return saved
    end
    sof = sort_order_field(c.model)
    if fs.can_order && sof !== nothing
        for (j, f) in enumerate(Juango.ordered_forms(fs))
            setproperty!(cfs.rows[f.prefix].instance, sof, j - 1)
        end
    end
    mgr = getproperty(cfs.instance, c.rel_name)::DeferringRelatedManager
    noid = Any[o for o in mgr if o.pk === nothing]
    isempty(noid) || remove!(mgr, noid...)
    add!(mgr, saved...)
    isempty(cfs.deleted_objects) || remove!(mgr, cfs.deleted_objects...)
    if commit
        commit!(mgr)
        foreach(cf -> cf.instance.pk === nothing || cluster_save_standard_m2m!(cf), cfs.saved_forms)
    end
    saved
end

# --- reading and rendering -------------------------------------------------------------------------------------------

Base.getindex(cf::ClusterForm, name::Union{Symbol,AbstractString}) = cf.form[name]
Juango.is_multipart(cf::ClusterForm) = is_multipart(cf.form) || any(is_multipart, values(cf.formsets))
Juango.is_multipart(cfs::ChildFormSet) = (rows = cluster_rows(cfs); isempty(rows) ? is_multipart(empty_form(cfs)) : any(is_multipart, rows))
"The form's media and its formsets' (modelcluster's ClusterForm.media)."
Juango.form_media(cf::ClusterForm) = reduce(+, (Juango.form_media(cfs) for cfs in values(cf.formsets)); init = Juango.form_media(cf.form))
Juango.form_media(cfs::ChildFormSet) = (rows = cluster_rows(cfs); Juango.form_media(isempty(rows) ? empty_form(cfs) : rows[1]))

for fn in (:as_p, :as_div, :as_table, :as_ul)
    @eval Juango.$fn(cf::ClusterForm) = SafeString(Juango.$fn(cf.form).s * join(Juango.$fn(cfs).s for cfs in values(cf.formsets)))
    @eval Juango.$fn(cfs::ChildFormSet) = SafeString(Juango.management_form(cfs.formset).s * join([Juango.$fn(r).s for r in cluster_rows(cfs)], "\n"))
end
Juango.__html__(cf::ClusterForm) = Juango.as_div(cf).s
Juango.__html__(cfs::ChildFormSet) = Juango.as_div(cfs).s

"An extra row with `__prefix__` in place of its index (for adding rows with JavaScript), as a ClusterForm."
function Juango.empty_form(cfs::ChildFormSet)
    f = Juango.empty_form(cfs.formset)
    cfs.rows[f.prefix]
end
Juango.management_form(cfs::ChildFormSet) = Juango.management_form(cfs.formset)
Juango.non_form_errors(cfs::ChildFormSet) = Juango.non_form_errors(cfs.formset)
Juango.errors(cfs::ChildFormSet) = Juango.errors(cfs.formset)
Juango.total_form_count(cfs::ChildFormSet) = Juango.total_form_count(cfs.formset)
Juango.initial_form_count(cfs::ChildFormSet) = Juango.initial_form_count(cfs.formset)
Juango.deleted_forms(cfs::ChildFormSet) = ClusterForm[cfs.rows[f.prefix] for f in Juango.deleted_forms(cfs.formset)]
Juango.ordered_forms(cfs::ChildFormSet) = ClusterForm[cfs.rows[f.prefix] for f in Juango.ordered_forms(cfs.formset)]
Juango.get_queryset(cfs::ChildFormSet) = cfs.instances
Base.length(cfs::ChildFormSet) = length(Juango.build_forms!(cfs.formset))
Base.iterate(cfs::ChildFormSet, st = (cluster_rows(cfs), 1)) = st[2] > length(st[1]) ? nothing : (st[1][st[2]], (st[1], st[2] + 1))
Base.getindex(cfs::ChildFormSet, i::Integer) = cluster_rows(cfs)[i]
Base.eltype(::Type{ChildFormSet}) = ClusterForm

function Juango.tattr(cf::ClusterForm, v::Val{S}) where {S}
    S === :formsets && return cf.formsets
    S === :instance && return cf.instance
    S === :media && return Juango.form_media(cf)
    S === :is_multipart && return is_multipart(cf)
    S in (:as_p, :as_div, :as_table, :as_ul) && return getfield(Juango, S)(cf)
    Juango.tattr(cf.form, v)
end
function Juango.tattr(cfs::ChildFormSet, v::Val{S}) where {S}
    S === :forms && return cluster_rows(cfs)
    S === :empty_form && return Juango.empty_form(cfs)
    S === :instance && return cfs.instance
    S in (:as_p, :as_div, :as_table, :as_ul) && return getfield(Juango, S)(cfs)
    Juango.tattr(cfs.formset, v)
end
