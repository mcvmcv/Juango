# StreamField data migrations (Wagtail's wagtail.blocks.migrations): operations that change a StreamField's stored
# JSON (rename, remove or regroup blocks, change their values), and MigrateStreamData, a migration operation that
# applies them to every row of a model and to its revisions.
#
#     Migration(
#         dependencies = [("blog", "0007_blogpage_body")],
#         operations = [
#             MigrateStreamData("blog", "BlogPage", "body", [
#                 (RenameStreamChildrenOperation("field1", "block1"), ""),
#                 (AlterBlockValueOperation("foo"), "block1"),
#             ]; revisions_from = Date(2026, 7, 25)),
#         ],
#     )

const STREAM_MIGRATION_LOGGER = "wagtail.blocks.migrations.migrate_operation"

"""
A change to a block's stored value (Wagtail's `BaseBlockOperation`). An operation of your own is a struct `<: BaseBlockOperation`
with methods of `apply_block_operation(op, block_value)` (the raw value in, the new raw value out: a stream's is a vector of
Dicts of `"type"`, `"value"` and `"id"`, a struct's a Dict, a list's a vector of `"item"` Dicts) and
`operation_name_fragment(op)` (its part of the migration's name).
"""
abstract type BaseBlockOperation end

"""
    apply_block_operation(op, block_value) -> new value

Apply a block operation to a block's raw (stored) value (Wagtail's `operation.apply(block_value)`).
"""
function apply_block_operation end
"An operation's part of a migration name (Wagtail's `operation_name_fragment`)."
function operation_name_fragment end

"""
    RenameStreamChildrenOperation(old_name, new_name)

Rename the children of type `old_name` of a StreamBlock to `new_name`, keeping their values and ids. The block path points
at the StreamBlock, not at the children.
"""
struct RenameStreamChildrenOperation <: BaseBlockOperation
    old_name::String
    new_name::String
end
RenameStreamChildrenOperation(; old_name, new_name) = RenameStreamChildrenOperation(string(old_name), string(new_name))
apply_block_operation(op::RenameStreamChildrenOperation, v) =
    Any[sfm_type(c) == op.old_name ? sfm_set(c, ("type" => op.new_name,)) : c for c in v]
operation_name_fragment(op::RenameStreamChildrenOperation) = "rename_$(op.old_name)_to_$(op.new_name)"

"""
    RenameStructChildrenOperation(old_name, new_name)

Rename the child `old_name` of a StructBlock to `new_name`. The block path points at the StructBlock.
"""
struct RenameStructChildrenOperation <: BaseBlockOperation
    old_name::String
    new_name::String
end
RenameStructChildrenOperation(; old_name, new_name) = RenameStructChildrenOperation(string(old_name), string(new_name))
apply_block_operation(op::RenameStructChildrenOperation, v) =
    sfm_struct(v, ((string(k) == op.old_name ? op.new_name : string(k)) => x for (k, x) in v))
operation_name_fragment(op::RenameStructChildrenOperation) = "rename_$(op.old_name)_to_$(op.new_name)"

"""
    RemoveStreamChildrenOperation(name)

Remove the children of type `name` of a StreamBlock. The block path points at the StreamBlock.
"""
struct RemoveStreamChildrenOperation <: BaseBlockOperation
    name::String
end
RemoveStreamChildrenOperation(; name) = RemoveStreamChildrenOperation(string(name))
apply_block_operation(op::RemoveStreamChildrenOperation, v) = Any[c for c in v if sfm_type(c) != op.name]
operation_name_fragment(op::RemoveStreamChildrenOperation) = "remove_$(op.name)"

"""
    RemoveStructChildrenOperation(name)

Remove the child `name` of a StructBlock. The block path points at the StructBlock.
"""
struct RemoveStructChildrenOperation <: BaseBlockOperation
    name::String
end
RemoveStructChildrenOperation(; name) = RemoveStructChildrenOperation(string(name))
apply_block_operation(op::RemoveStructChildrenOperation, v) = sfm_struct(v, (string(k) => x for (k, x) in v if string(k) != op.name))
operation_name_fragment(op::RemoveStructChildrenOperation) = "remove_$(op.name)"

"""
    StreamChildrenToListBlockOperation(block_name, list_block_name)

Move the children of type `block_name` of a StreamBlock into one new ListBlock child `list_block_name`, added at the
end (none when there are no such children). The items keep their ids. The block path points at the StreamBlock.
"""
struct StreamChildrenToListBlockOperation <: BaseBlockOperation
    block_name::String
    list_block_name::String
end
StreamChildrenToListBlockOperation(; block_name, list_block_name) =
    StreamChildrenToListBlockOperation(string(block_name), string(list_block_name))
function apply_block_operation(op::StreamChildrenToListBlockOperation, v)
    items, out = Any[], Any[]
    for c in v
        sfm_type(c) == op.block_name ? push!(items, sfm_set(c, ("type" => "item",))) : push!(out, c)
    end
    isempty(items) || push!(out, Dict{String,Any}("type" => op.list_block_name, "value" => items))
    out
end
operation_name_fragment(op::StreamChildrenToListBlockOperation) = "$(op.block_name)_to_list_block_$(op.list_block_name)"

"""
    StreamChildrenToStreamBlockOperation(block_names, stream_block_name)

Move the children of the types `block_names` of a StreamBlock into one new StreamBlock child `stream_block_name`, added
at the end (none when there are no such children). The block path points at the StreamBlock.
"""
struct StreamChildrenToStreamBlockOperation <: BaseBlockOperation
    block_names::Vector{String}
    stream_block_name::String
end
StreamChildrenToStreamBlockOperation(names::AbstractVector, stream_block_name) =
    StreamChildrenToStreamBlockOperation(String[string(n) for n in names], string(stream_block_name))
StreamChildrenToStreamBlockOperation(; block_names, stream_block_name) = StreamChildrenToStreamBlockOperation(block_names, stream_block_name)
function apply_block_operation(op::StreamChildrenToStreamBlockOperation, v)
    kids, out = Any[], Any[]
    for c in v
        push!(sfm_type(c) in op.block_names ? kids : out, c)
    end
    isempty(kids) || push!(out, Dict{String,Any}("type" => op.stream_block_name, "value" => kids))
    out
end
operation_name_fragment(op::StreamChildrenToStreamBlockOperation) = join(op.block_names, "_") * "_to_stream_block"

"""
    AlterBlockValueOperation(new_value)

Replace the value of each block the block path points at with `new_value`.
"""
struct AlterBlockValueOperation <: BaseBlockOperation
    new_value::Any
end
AlterBlockValueOperation(; new_value) = AlterBlockValueOperation(new_value)
apply_block_operation(op::AlterBlockValueOperation, v) = deepcopy(op.new_value)
operation_name_fragment(::AlterBlockValueOperation) = "alter_block_value"

"""
    StreamChildrenToStructBlockOperation(block_name, struct_block_name)

Put each child of type `block_name` of a StreamBlock inside a new StructBlock child `struct_block_name`, as its child
`block_name`: `{"type": "char1", "value": "x"}` becomes `{"type": "struct1", "value": {"char1": "x"}}`. The block path
points at the StreamBlock.
"""
struct StreamChildrenToStructBlockOperation <: BaseBlockOperation
    block_name::String
    struct_block_name::String
end
StreamChildrenToStructBlockOperation(; block_name, struct_block_name) =
    StreamChildrenToStructBlockOperation(string(block_name), string(struct_block_name))
apply_block_operation(op::StreamChildrenToStructBlockOperation, v) =
    Any[sfm_type(c) == op.block_name ?
        sfm_set(c, ("type" => op.struct_block_name, "value" => Dict{String,Any}(op.block_name => c["value"]))) : c
        for c in v]
operation_name_fragment(op::StreamChildrenToStructBlockOperation) = "$(op.block_name)_to_struct_block_$(op.struct_block_name)"

"""
    ListChildrenToStructBlockOperation(block_name)

Make each item of a ListBlock a StructBlock holding its old value as the child `block_name` (for a ListBlock whose child
block became a StructBlock). The block path points at the ListBlock.
"""
struct ListChildrenToStructBlockOperation <: BaseBlockOperation
    block_name::String
end
ListChildrenToStructBlockOperation(; block_name) = ListChildrenToStructBlockOperation(string(block_name))
apply_block_operation(op::ListChildrenToStructBlockOperation, v) =
    Any[sfm_set(c, ("value" => Dict{String,Any}(op.block_name => c["value"]),)) for c in formatted_list_children(v)]
operation_name_fragment(op::ListChildrenToStructBlockOperation) = "list_block_items_to_$(op.block_name)"

sfm_type(c) = c isa AbstractDict ? get(c, "type", nothing) : nothing
"A copy of a stored block (a Dict) with some keys set, keeping its order of keys."
function sfm_set(c::AbstractDict, kvs)
    d = sfm_struct(c, (string(k) => x for (k, x) in c))
    for (k, x) in kvs
        d[k] = x
    end
    d
end
"A Dict of the same kind as `like` (the parsed JSON's, which keeps the order of keys) with these pairs."
function sfm_struct(like, pairs)
    d = like isa AbstractDict ? empty(like, String, Any) : Dict{String,Any}()
    for (k, x) in pairs
        d[k] = x
    end
    d
end

# --- walking the stored data along a block path ---------------------------------------------------------------------

"""
The block path of a stream data migration names a block that isn't in the StreamField's definition (Wagtail's
`InvalidBlockDefError`). `instance` (`(model_name, id)`) and `revision` (`(id, created_at)`) say where it was found.
"""
struct InvalidBlockDefError <: Exception
    msg::String
    instance::Union{Nothing,Tuple{String,Any}}
    revision::Union{Nothing,Tuple{Any,Any}}
end
InvalidBlockDefError(msg::AbstractString = ""; instance = nothing, revision = nothing) = InvalidBlockDefError(string(msg), instance, revision)
function Base.showerror(io::IO, e::InvalidBlockDefError)
    print(io, "InvalidBlockDefError: ", invalid_block_def_message(e))
end
function invalid_block_def_message(e::InvalidBlockDefError)
    s = ""
    if e.instance !== nothing
        s *= "Invalid block def in $(e.instance[1]) object ($(e.instance[2]))"
        e.revision !== nothing && (s *= " for revision id ($(e.revision[1])) created at $(e.revision[2])")
        isempty(e.msg) || (s *= "\n")
    end
    s * e.msg
end

"""
    formatted_list_children(list_value)

A ListBlock's stored items in the current format (`{"type": "item", "value": ..., "id": ...}`): items of the format before
Wagtail 2.16 (plain values) are wrapped (Wagtail's `formatted_list_child_generator`).
"""
function formatted_list_children(v)
    isempty(v) && return Any[]
    f = first(v)
    old = !(f isa AbstractDict) || get(f, "type", nothing) != "item"
    old ? Any[Dict{String,Any}("type" => "item", "value" => c) for c in v] : collect(Any, v)
end

"""
    map_block_value(block_value, block_def, block_path, operation)

Apply `operation` to the values `block_path` (a vector of block names, from below `block_def`) points at in a block's
stored value, keeping the rest (Wagtail's `utils.map_block_value`). A ListBlock's child is named "item" in the path.
"""
function map_block_value(v, @nospecialize(b::Block), path::AbstractVector, op)
    isempty(path) && return apply_block_operation(op, v)
    if b isa StreamBlock
        out = Any[]
        for c in v
            if sfm_type(c) != path[1]
                push!(out, c)
            else
                cb = child_block(b, c["type"])
                cb === nothing && throw(InvalidBlockDefError("No current block def named $(c["type"])"))
                push!(out, sfm_set(c, ("value" => map_block_value(get(c, "value", nothing), cb, path[2:end], op),)))
            end
        end
        out
    elseif b isa ListBlock
        Any[sfm_set(c, ("value" => map_block_value(get(c, "value", nothing), b.child_block, path[2:end], op),))
            for c in formatted_list_children(v)]
    elseif b isa StructBlock
        out = sfm_struct(v, ())
        for (k, x) in v
            k = string(k)
            if k != path[1]
                out[k] = x
            else
                cb = child_block(b, k)
                cb === nothing && throw(InvalidBlockDefError("No current block def named $k"))
                out[k] = map_block_value(x, cb, path[2:end], op)
            end
        end
        out
    else
        throw(ArgumentError("Unexpected Structural Block: $(repr(v))"))
    end
end

sfm_stream_block(b::StreamBlock) = b
sfm_stream_block(f::Juango.Field) = stream_block(f)
sfm_stream_block(t::Tuple) = stream_block(t[1], Symbol(t[2]))

"""
    apply_changes_to_raw_data(raw_data, block_path_str, operation; streamfield) -> new raw data

Apply a block operation to a StreamField's stored data (a vector of top-level Dicts) at `block_path_str`: the names of the
blocks from the top level down to the block whose value the operation gets, joined with "." (`""` for the top-level
stream itself; a ListBlock's child is `item`: `"list1.item.stream1"`). `streamfield` gives the blocks' definitions: the
field (`Juango.getfield_meta(BlogPage, :body)`), its StreamBlock, or `(BlogPage, :body)` (Wagtail's
`utils.apply_changes_to_raw_data`). A name in the path that the definition doesn't have, met in the data, is an
`InvalidBlockDefError`.
"""
function apply_changes_to_raw_data(raw_data, block_path_str::AbstractString, operation; streamfield)
    path = isempty(block_path_str) ? String[] : String.(split(block_path_str, "."))
    map_block_value(raw_data, sfm_stream_block(streamfield), path, operation)
end
apply_changes_to_raw_data(raw_data, block_path_str::AbstractString, operation, streamfield) =
    apply_changes_to_raw_data(raw_data, block_path_str, operation; streamfield)

# --- MigrateStreamData: the migration operation ---------------------------------------------------------------------

"""
    MigrateStreamData(app_name, model_name, field_name, operations_and_block_paths;
                      revisions_from = nothing, chunk_size = 1024, stream_block = nothing, hints = (;))

A migration operation that changes the stored data of a StreamField (Wagtail's `MigrateStreamData`): each
`(operation, block_path)` of `operations_and_block_paths` is applied in turn to the field of every row of the model, and
of its revisions when it has them (a page type, or a model with `RevisionMixin` or `DraftStateMixin`). With
`revisions_from` (a Date or DateTime) only the revisions created from then on are changed, and the live and latest
revisions always. A revision without the field (made before the field was added) is left alone. Rows whose field is
NULL (JSON `null`) are left alone.

A block path that doesn't fit the definition is an `InvalidBlockDefError` naming the object (and the revision); in a
revision that isn't the live or latest one it is logged (logger `wagtail.blocks.migrations.migrate_operation`) and that
revision is skipped. Unapplying the migration does nothing to the data, as Wagtail's.

The blocks' definitions are today's (the model's field as it is now), where Wagtail takes the historical model's:
Juango's migration state doesn't keep a StreamField's blocks. A migration that must work after the field's blocks change
again can give the definition as it was with `stream_block` (a StreamBlock, or the blocks as for `StreamField`).
"""
struct MigrateStreamData <: Juango.Migrations.Operation
    app_name::String
    model_name::String
    field_name::String
    operations_and_block_paths::Vector{Tuple{Any,String}}
    revisions_from::Any
    chunk_size::Int
    stream_block::Union{Nothing,StreamBlock}
    hints::NamedTuple
end
function MigrateStreamData(app_name, model_name, field_name, operations_and_block_paths; revisions_from = nothing,
                           chunk_size::Integer = 1024, stream_block = nothing, hints = (;))
    sb = stream_block === nothing || stream_block isa StreamBlock ? stream_block : StreamBlock(stream_block)
    MigrateStreamData(string(app_name), string(model_name), string(field_name),
                      Tuple{Any,String}[(op, string(p)) for (op, p) in operations_and_block_paths], revisions_from,
                      Int(chunk_size), sb, (; hints...))
end
MigrateStreamData(; app_name, model_name, field_name, operations_and_block_paths, kw...) =
    MigrateStreamData(app_name, model_name, field_name, operations_and_block_paths; kw...)

Juango.Migrations.forwards(op::MigrateStreamData, b, from, to, deferred) =
    Any[() -> migrate_stream_data!(op, Juango.HistoricalApps(Juango.copy_state(from)))]
Juango.Migrations.backwards(op::MigrateStreamData, b, from, to, deferred) = Any[]       # (Wagtail's reverse_code does nothing)
Juango.Migrations.describe(op::MigrateStreamData) = "Migrate the StreamField data of $(op.app_name).$(op.model_name).$(op.field_name)"
Juango.Migrations.op_category(::MigrateStreamData) = "p"
"(Wagtail's `migration_name_fragment`: the operations' fragments, each once, in order.)"
Juango.Migrations.name_fragment(op::MigrateStreamData) = join(unique(String[operation_name_fragment(o) for (o, _) in op.operations_and_block_paths]), "_")

"The StreamBlock a MigrateStreamData works with: its own, else the model's field as it is today."
function migration_stream_block(op::MigrateStreamData)
    op.stream_block === nothing || return op.stream_block
    T = try
        Juango.get_model(op.app_name * "." * op.model_name)
    catch
        throw(ArgumentError("MigrateStreamData: there's no model $(op.app_name).$(op.model_name) today; give the field's blocks as stream_block"))
    end
    f = Juango.getfield_meta(T, Symbol(op.field_name))
    (f !== nothing && f.kind === :streamfield) ||
        throw(ArgumentError("MigrateStreamData: $(op.app_name).$(op.model_name) has no StreamField $(op.field_name) today; give its blocks as stream_block"))
    stream_block(f)
end

sfm_json(v) = v === nothing ? nothing : v isa AbstractString ? Juango.JSON.parse(v) : v
sfm_q(s) = Juango.quote_name(Juango.backend(), s)

"Apply the operations of `op` to the data: returns the new data (`InvalidBlockDefError`s pass through)."
function sfm_apply(op::MigrateStreamData, sb::StreamBlock, raw)
    for (o, p) in op.operations_and_block_paths
        raw = apply_changes_to_raw_data(raw, p, o; streamfield = sb)
    end
    raw
end

"A model's table and the tables of its multi-table parents, as they are in the migration state."
function sfm_table_chain(apps, t)
    chain = Any[t]
    while chain[end].parent !== nothing && haskey(apps.state, chain[end].parent)
        push!(chain, apps.state[chain[end].parent])
    end
    chain
end

"A datetime as UTC without a zone, to compare (a Date is its midnight)."
sfm_utc(d::Date) = DateTime(d)
sfm_utc(d::DateTime) = d
sfm_utc(d::Juango.TimeZones.ZonedDateTime) = DateTime(d, Juango.TimeZones.UTC)
sfm_utc(d) = (z = Juango.parse_aware_datetime(string(d)); z === nothing ? DateTime(string(d)) : DateTime(z, Juango.TimeZones.UTC))

function migrate_stream_data!(op::MigrateStreamData, apps)
    sb = migration_stream_block(op)
    hm = Juango.get_model(apps, op.app_name, op.model_name)
    t = hm.table
    Juango.hascolumn(t, op.field_name) ||
        throw(ArgumentError("MigrateStreamData: $(op.model_name) had no column $(op.field_name) at this point in history"))
    tbl, col, idc = sfm_q(t.name), sfm_q(op.field_name), sfm_q("id")
    # (the tables holding the live and latest revision of each row: the page's for a page type)
    chain = sfm_table_chain(apps, t)
    rev_cols = Tuple{String,String}[(x.name, c) for x in chain for c in ("live_revision_id", "latest_revision_id") if Juango.hascolumn(x, c)]
    has_revisions = !isempty(rev_cols) && any(x -> x.app == "cms" && lowercase(x.model) == "revision", values(apps.state))
    field_revision_ids = Set{Int}()
    last_id = nothing
    while true
        rows = last_id === nothing ?
            Juango.execute("SELECT $idc, $col FROM $tbl ORDER BY $idc LIMIT $(op.chunk_size)") :
            Juango.execute("SELECT $idc, $col FROM $tbl WHERE $idc > ? ORDER BY $idc LIMIT $(op.chunk_size)", Any[last_id])
        isempty(rows) && break
        last_id = rows[end][:id]
        ids = Any[r[:id] for r in rows]
        if has_revisions
            for (rt, rc) in rev_cols
                ph = join(fill("?", length(ids)), ", ")
                for r in Juango.execute("SELECT $(sfm_q(rc)) FROM $(sfm_q(rt)) WHERE $idc IN ($ph)", ids)
                    v = r[Symbol(rc)]
                    v === nothing || push!(field_revision_ids, Int(v))
                end
            end
        end
        for r in rows
            raw = sfm_json(r[Symbol(op.field_name)])
            raw === nothing && continue
            new = try
                sfm_apply(op, sb, raw)
            catch e
                e isa InvalidBlockDefError || rethrow()
                throw(InvalidBlockDefError(e.msg, (op.model_name, r[:id]), nothing))
            end
            Juango.execute_changes("UPDATE $tbl SET $col = ? WHERE $idc = ?", Any[Juango.JSON.json(new), r[:id]])
        end
        length(rows) < op.chunk_size && break
    end
    has_revisions || return nothing
    migrate_stream_revisions!(op, sb, field_revision_ids)
end

"The revisions' part of MigrateStreamData (Wagtail's DefaultRevisionQueryMaker)."
function migrate_stream_revisions!(op::MigrateStreamData, sb, field_revision_ids)
    T = try Juango.get_model(op.app_name * "." * op.model_name) catch; nothing end
    ct = if T !== nothing
        get_for_model(T)
    else
        first(filter(objects(ContentType); app_label = op.app_name, model = lowercase(op.model_name)))
    end
    ct === nothing && return nothing
    rt, idc = sfm_q(modelmeta(Revision).table), sfm_q("id")
    from = op.revisions_from === nothing ? nothing : sfm_utc(op.revisions_from)
    last_id = nothing
    while true
        ps = Any[ct.id]
        last_id === nothing || push!(ps, last_id)
        rows = Juango.execute("SELECT $idc, $(sfm_q("object_id")), $(sfm_q("created_at")), $(sfm_q("content")) FROM $rt " *
                              "WHERE $(sfm_q("content_type_id")) = ?" * (last_id === nothing ? "" : " AND $idc > ?") *
                              " ORDER BY $idc LIMIT $(op.chunk_size)", ps)
        isempty(rows) && break
        last_id = rows[end][:id]
        for r in rows
            rid = Int(r[:id])
            live_or_latest = rid in field_revision_ids
            created = Juango.historical_value(Juango.Column("created_at", :datetime), r[:created_at])
            (from === nothing || live_or_latest || sfm_utc(created) >= from) || continue
            content = sfm_json(r[:content])
            content isa AbstractDict || continue
            haskey(content, op.field_name) || continue        # (a revision made before the field was added)
            stored = content[op.field_name]
            raw = sfm_json(stored)
            raw === nothing && continue
            new = try
                sfm_apply(op, sb, raw)
            catch e
                e isa InvalidBlockDefError || rethrow()
                err = InvalidBlockDefError("", (op.model_name, r[:object_id]), (rid, created))
                live_or_latest && throw(InvalidBlockDefError(e.msg, err.instance, err.revision))
                Juango.log!(STREAM_MIGRATION_LOGGER, :error, invalid_block_def_message(err) * "\n" *
                            "JuangoCMS.InvalidBlockDefError: " * e.msg; exception = e)
                continue
            end
            content[op.field_name] = stored isa AbstractString ? Juango.JSON.json(new) : new    # (as it was stored)
            Juango.execute_changes("UPDATE $rt SET $(sfm_q("content")) = ? WHERE $idc = ?", Any[Juango.JSON.json(content), rid])
        end
        length(rows) < op.chunk_size && break
    end
    nothing
end
