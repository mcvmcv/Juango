# The v3 API's writes (Wagtail's wagtail/api/v3/form_data.py): a JSON payload becomes the data of the object's own editor
# form, narrowed to the writable API fields, so the form's checks (its panels', a page's, `api_base_form_class`'s, the
# InlinePanels' formsets', StreamFields' blocks') run as in the editor. Used by the snippets, pages, images and documents
# endpoints (snippets_v3.jl, pages_v3.jl, media_v3.jl).

"""
    api_base_form_class(Model) -> nothing or a function

The API's own form checks for a model (Wagtail's `api_base_form_class`): `nothing` (the default), or a function
`form -> nothing` that runs after the editor form's own checks (a page's `page_form_clean` included) when the API
writes an object, adding errors with `Juango.add_error!(JuangoCMS.plain_form(form), field, message)` (`form` is a
`ClusterForm` when the model has InlinePanels). `is_deferred_form(form)` tells a draft's save from a publish.

    JuangoCMS.api_base_form_class(::Type{EventPage}) = form -> begin
        pf = JuangoCMS.plain_form(form)
        JuangoCMS.is_deferred_form(form) || !isempty(something(get(pf.cleaned_data, :signup_link, ""), "")) ||
            Juango.add_error!(pf, :signup_link, "This field is required when publishing events via the API.")
    end
"""
api_base_form_class(@nospecialize(T::Type)) = nothing

"The writable API field names of a model (Wagtail's create schema's fields)."
sv3_writable_names(@nospecialize(T)) = String[f.name for f in get_writable_fields_for_model(T)]

"""
The panels of the API's form for a model (Wagtail's `get_api_form_class` with `filter_form_options`): of the editor's
panels as `user` sees them, the FieldPanels of `writable` fields and the InlinePanels of writable child relations (their
children's panels narrowed to the child model's writable API fields, recursively), and a FieldPanel for a writable model
field no panel shows (but one the user's panels hide). `only`: the names a partial update gives.
"""
function sv3_api_panels(@nospecialize(T), handler, user, writable; only = nothing)
    h = user === nothing ? handler : bound_panels(handler, user)
    fps = Dict{Symbol,FieldPanel}(p.field_name => p for p in field_panels(h) if !p.read_only)
    ips = Dict{Symbol,InlinePanel}(ip.relation_name => ip for ip in inline_panels(h))
    hidden = setdiff(Set(p.field_name for p in field_panels(handler)), Set(p.field_name for p in field_panels(h)))
    out = Panel[]
    for name in writable
        only === nothing || name in only || continue
        s = Symbol(name)
        if haskey(ips, s)
            push!(out, sv3_api_inline_panel(T, ips[s]))
        elseif haskey(fps, s)
            push!(out, fps[s])
        elseif !(s in hidden) && (mf = api_model_field(T, name); mf !== nothing && mf[1] === :child)
            push!(out, sv3_api_inline_panel(T, InlinePanel(s)))   # (a writable child relation without a panel: its default one)
        elseif !(s in hidden)
            f = Juango.findfield(modelmeta(T), s)
            f === nothing && (f = Juango.findfield(modelmeta(Juango.concrete_model(T)), s))
            # (a TaggableManager: its tag field, as the editor's)
            f === nothing && (f = Juango.find_generic(taggable_managers(T), s))
            (f !== nothing && f.editable && !f.primary_key) && push!(out, FieldPanel(s))
        end
    end
    ObjectList(out)
end
"An InlinePanel of the API's form: its children's panels narrowed to the child model's writable API fields."
function sv3_api_inline_panel(@nospecialize(T), ip::InlinePanel)
    r = inline_relation(T, ip)
    C = r.model
    cps = inline_child_panels(ip, r)
    narrowed = sv3_api_panels(C, ObjectList(cps), nothing, sv3_writable_names(C))
    InlinePanel(ip.relation_name, narrowed.children, ip.heading, ip.label, ip.min_num, ip.max_num, ip.classname, ip.help_text, nothing)
end

"""
The API's bound form for an object (Wagtail's `build_model_form`/`build_page_form` and their update forms): the editor's
form (`page_form`) over the API's panels, bound to the payload's form data. `parent_page` is a page's parent (for its
slug's check). Returns the form and the warnings (what rich text input lost).
"""
function sv3_api_form(@nospecialize(T), handler, user, payload, instance; partial::Bool, deferred::Bool, parent_page = nothing,
                      writable = sv3_writable_names(T))
    only = partial ? Set{String}(sv3_payload_names(T, payload)) : nothing
    panels = sv3_api_panels(T, handler, user, writable; only = only)
    warnings = Any[]
    data = sv3_build_form_data(T, panels, payload, partial ? instance : nothing, warnings)
    form = page_form(T; data = data, instance = instance, parent_page = parent_page, deferred = deferred, handler = panels,
                     for_user = nothing, api_clean = api_base_form_class(T), form_user = user)
    form, warnings
end
"The names a payload gives (a foreign key's `<name>_id` as its name)."
function sv3_payload_names(@nospecialize(T), payload)
    out = String[]
    for k in keys(payload)
        k = string(k)
        if endswith(k, "_id")
            f = Juango.findfield(modelmeta(T), Symbol(chopsuffix(k, "_id")))
            f !== nothing && f.kind === :fk && (push!(out, chopsuffix(k, "_id")); continue)
        end
        push!(out, k)
    end
    out
end
"The payload's value for a field (a foreign key's under its name or `<name>_id`), or `nothing` and false."
function sv3_payload_value(payload, f::Juango.Field)
    name = string(f.name)
    haskey(payload, name) && return payload[name], true
    f.kind === :fk && haskey(payload, name * "_id") && return payload[name * "_id"], true
    nothing, false
end

"""
The form data of a payload for the API's panels (Wagtail's `build_form_data`): each field's value as the editor would
submit it, and for each InlinePanel the formset's data (`sv3_fill_formset!`). `instance` (an update's object): the
relations the payload gives replace its children; one it leaves out is an empty formset, which leaves the children as
they are (not resubmitted from their values, so rich text that doesn't round-trip exactly isn't touched).
"""
function sv3_build_form_data(@nospecialize(T), panels, payload, instance, warnings; prefix = "", data = Dict{String,Any}())
    for p in field_panels(panels)
        f = Juango.findfield(modelmeta(T), p.field_name)
        f === nothing && (f = Juango.findfield(modelmeta(Juango.concrete_model(T)), p.field_name))
        f === nothing && (f = Juango.find_generic(taggable_managers(T), p.field_name))      # (a TaggableManager's tags)
        f === nothing && continue
        v, given = sv3_payload_value(payload, f)
        given || continue
        sv3_set_value!(data, f, prefix * string(f.name), v, warnings)
    end
    for ip in inline_panels(panels)
        name = string(ip.relation_name)
        haskey(payload, name) || (sv3_untouched_formset!(data, prefix * name); continue)
        existing = instance === nothing || instance.pk === nothing ? Any[] : collect(Any, getproperty(instance, ip.relation_name))
        items = payload[name]
        items === nothing && (items = Any[])
        items isa AbstractVector || sv3_invalid("list_type", (name,), "Input should be a valid list")
        sv3_fill_formset!(data, inline_relation(T, ip), ip, items, prefix * name, existing, warnings)
    end
    data
end

"An omitted relation's formset (Wagtail's): no forms, so saving it adds and removes no child."
sv3_untouched_formset!(data, prefix) = (data["$prefix-INITIAL_FORMS"] = "0"; data["$prefix-TOTAL_FORMS"] = "0"; data)

"""
A child relation's formset data (Wagtail's `_fill_formset`): the whole set is replaced. Each existing child is an
initial form, kept (and edited) when an item names its key, else deleted; the other items are new forms; ORDER is each
item's place in the list. A nested InlinePanel an item doesn't mention gets an empty formset: its children stay.
"""
function sv3_fill_formset!(data, r, ip::InlinePanel, items, prefix, existing, warnings)
    C = r.model
    pk_name = sv3_pk_name(C)
    index = Dict{Any,Int}()
    for (i, o) in enumerate(existing)
        o.pk === nothing || (index[string(o.pk)] = i)
    end
    data["$prefix-INITIAL_FORMS"] = string(length(existing))
    for (i, o) in enumerate(existing)
        data["$prefix-$(i - 1)-id"] = string(o.pk)
    end
    matched = Dict{Int,Tuple{Int,Any}}()
    new_items = Tuple{Int,Any}[]
    for (pos, item) in enumerate(items)
        item isa AbstractDict || sv3_invalid("dict_type", (string(ip.relation_name), pos - 1), "Input should be a valid dictionary")
        key = get(item, pk_name, nothing)
        i = key === nothing ? nothing : get(index, string(key), nothing)
        if i !== nothing && !haskey(matched, i)
            matched[i] = (pos, item)
        else
            push!(new_items, (pos, item))
        end
    end
    rows = Tuple{Int,Union{Nothing,Int},Any,Any}[]
    for (i, o) in enumerate(existing)
        pos, item = get(matched, i, (nothing, nothing))
        item === nothing && (data["$prefix-$(i - 1)-DELETE"] = "on")
        push!(rows, (i - 1, pos, item, o))
    end
    for (j, (pos, item)) in enumerate(new_items)
        push!(rows, (length(existing) + j - 1, pos, item, nothing))
    end
    data["$prefix-TOTAL_FORMS"] = string(length(rows))
    cps = ObjectList(ip.panels === nothing ? Panel[] : ip.panels)
    ordered = sort_order_field(C) !== nothing
    for (index_, pos, item, obj) in rows
        item_prefix = "$prefix-$index_"
        ordered && pos !== nothing && (data["$item_prefix-ORDER"] = string(pos))
        if item !== nothing
            d = Dict{String,Any}(string(k) => v for (k, v) in item if !(string(k) in Set(string(n.relation_name) for n in inline_panels(cps))))
            sv3_build_form_data(C, ObjectList(Panel[p for p in field_panels(cps)]), d, nothing, warnings; prefix = item_prefix * "-", data = data)
        end
        for nip in inline_panels(cps)
            nprefix = "$item_prefix-$(nip.relation_name)"
            nitems = item === nothing ? nothing : get(item, string(nip.relation_name), nothing)
            # (a nested relation an item doesn't mention: an empty formset, its children left as they are)
            nitems === nothing && (sv3_untouched_formset!(data, nprefix); continue)
            nexisting = obj === nothing ? Any[] : collect(Any, getproperty(obj, nip.relation_name))
            sv3_fill_formset!(data, inline_relation(C, nip), nip, nitems, nprefix, nexisting, warnings)
        end
    end
    data
end

"""
One field's value in the form data (Wagtail's `_set_field_value`): rich text converted from the API's input formats
(its removals to `warnings`) to the editor's HTML; a StreamField's value converted to its native StreamValue (read back
as it is by its widget); a foreign key's key; a many-to-many's keys; a boolean as the checkbox sends it.
"""
function sv3_set_value!(data, f::Juango.Field, key::AbstractString, v, warnings)
    if is_taggable_manager(f)
        # (a list of tag names, as the edit string the editor's tag widget shows: taggit's edit_string_for_tags, which the
        # field's parse_tags reads back; it has no escape for double quotes, so a name with one is split, as in the admin)
        v === nothing && (v = Any[])
        v isa AbstractVector || sv3_invalid("list_type", (key,), "Input should be a valid list")
        data[key] = Juango.edit_string_for_tags(String[string(x) for x in v])
    elseif sv3_is_rich_text(f)
        features = sv3_rich_text_features(f)
        html = ""
        if v !== nothing
            html, removals = try
                convert_rich_text_input(v; features = features)
            catch e
                e isa RichTextFormatError || rethrow()
                sv3_invalid("value_error", ("body", "data", key), sprint(showerror, e))
            end
            append!(warnings, removals)
        end
        data[key] = from_database_format(EditorHTMLConverter(features), html)
    elseif f.kind === :streamfield
        data[key] = sv3_native_block_value(stream_block(f), v, key, warnings)
    elseif f.kind === :fk || f.kind === :o2o
        v isa AbstractDict && (v = get(v, "id", get(v, "pk", nothing)))
        data[key] = v === nothing ? "" : string(v)
    elseif f.kind === :m2m
        data[key] = String[string(x isa AbstractDict ? get(x, "id", nothing) : x) for x in something(v, Any[])]
    elseif v === nothing
        data[key] = ""
    elseif v isa Bool
        data[key] = v ? "true" : "false"
    elseif v isa AbstractString
        data[key] = v
    elseif v isa Number
        data[key] = string(v)
    else
        data[key] = Juango.JSON.json(v)
    end
    data
end

# --- StreamFields (Wagtail's to_prep_block_value and to_native_block_value) --------------------------------------------

"""
A StreamField's value from the API's JSON shape to the block's stored shape (Wagtail's `to_prep_block_value`): unknown
block types are refused, rich text is converted from the API's input formats (its removals to `warnings`), each value
goes through its block (`to_python`, `get_prep_value`). A `ValidationError` names where (`body-0-value: invalid value`).
"""
function sv3_prep_block_value(b::StreamBlock, value, prefix, warnings)
    value === nothing && return Any[]
    value isa AbstractVector || throw(ValidationError("$prefix: value must be a list"))
    items = Any[]
    for (i, item) in enumerate(value)
        item isa AbstractDict || throw(ValidationError("$prefix: block $(i - 1) must be an object"))
        t = get(item, "type", nothing)
        c = t isa AbstractString ? child_block(b, t) : nothing
        c === nothing && throw(ValidationError("$prefix: unrecognised block type $(sv3_py_repr(t))"))
        haskey(item, "value") || throw(ValidationError("$prefix: block $(i - 1) has no value"))
        child = Dict{String,Any}("type" => t, "value" => sv3_prep_block_value(c, item["value"], "$prefix-$(i - 1)-value", warnings))
        id = get(item, "id", nothing)
        id === nothing || (child["id"] = string(id))
        push!(items, child)
    end
    items
end
function sv3_prep_block_value(b::ListBlock, value, prefix, warnings)
    value === nothing && return Any[]
    value isa AbstractVector || throw(ValidationError("$prefix: value must be a list"))
    out = Any[]
    for (i, item) in enumerate(value)
        p = "$prefix-$(i - 1)-value"
        if item isa AbstractDict && get(item, "type", nothing) == "item" && haskey(item, "value")
            d = Dict{String,Any}(string(k) => v for (k, v) in item)
            d["value"] = sv3_prep_block_value(b.child_block, item["value"], p, warnings)
            push!(out, d)
        else
            push!(out, sv3_prep_block_value(b.child_block, item, p, warnings))
        end
    end
    out
end
function sv3_prep_block_value(b::StructBlock, value, prefix, warnings)
    value === nothing && (value = Dict{String,Any}())
    value isa AbstractDict || throw(ValidationError("$prefix: value must be an object"))
    Dict{String,Any}(name => sv3_prep_block_value(c, get(value, name, nothing), "$prefix-$name", warnings) for (name, c) in b.child_blocks)
end
sv3_prep_block_value(b::ImageBlock, value, prefix, warnings) = sv3_prep_block_value(b.struct_block, value, prefix, warnings)
# (a typed table's cells, each through its column's block: rich text converted from the API's formats)
function sv3_prep_block_value(b::TypedTableBlock, value, prefix, warnings)
    value === nothing || value isa AbstractDict || throw(ValidationError("$prefix: value must be an object"))
    for c in something(value === nothing ? nothing : get(value, "columns", nothing), Any[])
        t = c isa AbstractDict ? get(c, "type", nothing) : nothing
        (t isa AbstractString && child_block(b, t) !== nothing) ||
            throw(ValidationError("$prefix: unrecognised column type $(sv3_py_repr(t))"))
    end
    map_child_values(b, value, (cb, v, path) -> sv3_prep_block_value(cb, v, "$prefix-$path", warnings))
end
sv3_prep_block_value(b::StaticBlock, value, prefix, warnings) = value
function sv3_prep_block_value(b::FieldBlock, value, prefix, warnings)
    if b.kind === :richtext && value !== nothing
        value, removals = try
            convert_rich_text_input(value; features = block_option(b, :features))
        catch e
            e isa RichTextFormatError || rethrow()
            throw(APIValidationError(Any[sv3_error("rich_text_format_error", (prefix,), e.msg)]))
        end
        append!(warnings, removals)
        return value
    end
    sv3_prep_other_block(b, value, prefix)
end
sv3_prep_block_value(b::Block, value, prefix, warnings) = sv3_prep_other_block(b, value, prefix)
function sv3_prep_other_block(b::Block, value, prefix)
    try
        return get_prep_value(b, to_python(b, value))
    catch e
        e isa Union{ArgumentError,MethodError,InexactError,ErrorException,KeyError,BoundsError,TypeError} || rethrow()
        throw(ValidationError("$prefix: invalid value"))
    end
end
sv3_py_repr(t) = t === nothing ? "None" : t isa AbstractString ? "'" * t * "'" : string(t)

"A StreamField's value from the API's JSON shape to its native StreamValue (Wagtail's `to_native_block_value`)."
function sv3_native_block_value(b::StreamBlock, value, prefix, warnings)
    prep = sv3_prep_block_value(b, value, prefix, warnings)
    try
        native = to_python(b, prep)
        get_prep_value(b, native)            # (every child converted now: a wrongly shaped value fails here)
        return native
    catch e
        e isa Union{ArgumentError,MethodError,InexactError,ErrorException,KeyError,BoundsError,TypeError} || rethrow()
        throw(ValidationError("$prefix: invalid value"))
    end
end

# --- errors ---------------------------------------------------------------------------------------------------------------

"""
A form's errors as the API's (Wagtail's `FormValidationError.from_form`): each field's (`loc` the field, `type` the
error's code), and each formset's (`loc` the relation, and the row's index for a row's).
"""
function sv3_form_errors(form)
    errs = Any[]
    sv3_collect_form_errors!(errs, form, Any[])
    APIValidationError(errs)
end
function sv3_collect_form_errors!(errs, form, path)
    pf = plain_form(form)
    for (k, msgs) in pf.errors
        codes = Juango.error_codes(pf, k)
        for (i, m) in enumerate(msgs)
            c = i <= length(codes) && !isempty(codes[i]) ? codes[i] : "invalid"
            push!(errs, ODict{String,Any}("type" => c, "loc" => Any[path..., string(k)], "msg" => m))
        end
    end
    form isa ClusterForm || return errs
    for (name, cfs) in cf_formsets_pairs(form)
        name == "comments" && continue
        for m in Juango.non_form_errors(cfs)
            push!(errs, ODict{String,Any}("type" => "invalid", "loc" => Any[path..., name], "msg" => m))
        end
        for (i, row) in enumerate(cfs.forms)
            sv3_collect_form_errors!(errs, row, Any[path..., name, i - 1])
        end
    end
    errs
end
